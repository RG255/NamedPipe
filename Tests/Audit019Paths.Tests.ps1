#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.19: every file, manifest entry, PowerShell executable and module path an elevated server loads from.

    .DESCRIPTION
    Imports the SOURCE tree of this version. Nothing here elevates or starts a server. The throwaway trees are in the temp
    folder; so that a clean tree can exist there, the current user is added to the trusted accounts for these tests only
    and a rule for Everyone marks what must be reported.

    Run with: Invoke-Pester -Path .\Audit019Paths.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	$Global:NPTrusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	Mock Get-MyTrustedSid { $Global:NPTrusted } -ModuleName NamedPipe

	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np019p-' + [guid]::NewGuid().ToString('N'))
	$Script:SavedModulePath = $env:PSModulePath
	. (Join-Path $PSScriptRoot 'TestFixtureTrust.ps1')
	# Whoever holds rights on the temp folder and its parents (this account, another account running the tests, a profile owned by another SID) is trusted for these tests only.
	$Global:NPTrusted = @($Global:NPTrusted) + @(Get-FixtureTrustedSid -Path $Script:Root)

	function New-TestFile {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
		param([string]$Path, [string]$Value = '', [switch]$Open)
		$null = New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force
		Set-Content -LiteralPath $Path -Value $Value
		if ($Open) { Grant-Everyone $Path }
		$Path
	}
	function Grant-Everyone { param([string]$Path) $null = & "$env:SystemRoot\System32\icacls.exe" $Path /grant '*S-1-1-0:(M)'; if ($LASTEXITCODE) { throw "icacls failed for $Path" } }
	function New-Tree {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
		param([string]$Name, [string]$Extra = '')
		$Dir = Join-Path $Script:Root "$Name\Mod\1.0"
		$null = New-TestFile (Join-Path $Dir 'Mod.psm1') 'function Get-Mod { 1 }'
		$null = New-TestFile (Join-Path $Dir 'Mod.psd1') "@{ ModuleVersion = '1.0'; RootModule = 'Mod.psm1'; $Extra }"
		$null = New-TestFile (Join-Path $Dir 'Sub\a.ps1') '1'
		$null = New-TestFile (Join-Path $Dir 'Sub\Deep\b.ps1') '2'
		$Dir
	}
	function Find-In { param([string]$Path) @(& (Get-Module NamedPipe) { param($p) Test-ServerCodePathTrusted -Path $p } $Path) }
}

AfterAll {
	$env:PSModulePath = $Script:SavedModulePath
	Remove-Variable -Name NPTrusted -Scope Global -ErrorAction SilentlyContinue
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Test-ServerCodePathTrusted checks every file and folder' {
	It 'passes a clean tree when an account other than the current user holds rights on the fixture''s parent' {
		$null = New-Item -ItemType Directory -Path $Script:Root -Force
		$null = & "$env:SystemRoot\System32\icacls.exe" $Script:Root /grant '*S-1-5-32-559:(M)'
		$Global:NPTrusted = @($Global:NPTrusted) + @(Get-FixtureTrustedSid -Path $Script:Root)
		$Dir = New-Tree 'foreign-parent'
		Find-In $Dir | Should -BeNullOrEmpty
	}
	It 'passes a clean tree' {
		$Dir = New-Tree 'clean'
		Find-In $Dir | Should -BeNullOrEmpty
	}
	It 'reports a changeable <_>' -ForEach @('Mod.psm1', 'Sub\a.ps1', 'Sub\Deep', 'Sub\Deep\b.ps1') {
		$Dir = New-Tree ('open-' + ($_ -replace '\W', ''))
		$Target = Join-Path $Dir $_
		Grant-Everyone $Target
		(Find-In $Dir) -join "`n" | Should -BeLike "*${Target}: *"
	}
}

Describe 'Test-ServerCodePathTrusted follows manifest entries out of the module folder' {
	It 'reports a changeable <Key> target' -ForEach @(
		@{ Key = 'NestedModules'; File = 'out\o.psm1' }
		@{ Key = 'ScriptsToProcess'; File = 'out\s.ps1' }
		@{ Key = 'RequiredAssemblies'; File = 'out\r.dll' }
		@{ Key = 'TypesToProcess'; File = 'out\t.ps1xml' }
		@{ Key = 'FormatsToProcess'; File = 'out\f.ps1xml' }
	) {
		$Dir = New-Tree "mf-$Key" "$Key = '..\..\out\$(Split-Path $File -Leaf)'"
		$Target = New-TestFile (Join-Path $Script:Root "mf-$Key\$File") '1' -Open
		(Find-In $Dir) -join "`n" | Should -BeLike "*${Target}: *"
	}
	It 'follows a full path and a nested manifest outside' {
		$Far = New-TestFile (Join-Path $Script:Root 'mf-far\x.ps1') '1' -Open
		$null = New-TestFile (Join-Path $Script:Root 'mf-nest\out\n.psd1') "@{ ModuleVersion = '1.0'; ScriptsToProcess = @('$Far') }"
		$Dir = New-Tree 'mf-nest' "NestedModules = @(@{ ModuleName = '..\..\out\n.psd1'; ModuleVersion = '1.0' })"
		(Find-In $Dir) -join "`n" | Should -BeLike "*${Far}: *"
	}
	It 'reports an entry that does not exist' {
		$Dir = New-Tree 'mf-missing' "ScriptsToProcess = '..\..\nothere.ps1'"
		(Find-In $Dir) -join "`n" | Should -BeLike '*nothere.ps1*'
	}
	It 'reports a manifest that is not plain data' {
		$Dir = New-Tree 'mf-code' 'ScriptsToProcess = $(Get-Date)'
		(Find-In $Dir) -join "`n" | Should -BeLike '*Mod.psd1*'
	}
	It 'passes clean entries inside and outside, and ignores a module or assembly name' {
		$null = New-TestFile (Join-Path $Script:Root 'mf-ok\out\s.ps1') '1'
		$Dir = New-Tree 'mf-ok' "ScriptsToProcess = '..\..\out\s.ps1'; NestedModules = 'Sub\a.ps1'; RequiredAssemblies = 'System.Xml'; RequiredModules = 'Microsoft.PowerShell.Utility'"
		Find-In $Dir | Should -BeNullOrEmpty
	}
}

Describe 'Resolve-PipeServerExecutable' {
	BeforeAll {
		$Script:Name = 'pwsh.exe'
		if ($PSVersionTable.PSVersion.Major -le 5) { $Script:Name = 'powershell.exe' }
		# PowerShell may have been started through a link such as 'current'; the module works with the real folder.
		$RealHome = $(if ((Get-Item -LiteralPath $PSHOME).Target) { [String]@((Get-Item -LiteralPath $PSHOME).Target)[0] } else { $PSHOME })
		$Script:Real = Join-Path $RealHome $Script:Name
		function Resolve-Exe { param([string]$Path, [switch]$Elevated, [switch]$Allow) & (Get-Module NamedPipe) { param($p, $e, $a) Resolve-PipeServerExecutable -Path $p -Elevated:$e -AllowUntrusted:$a } $Path $Elevated $Allow }
	}
	It 'accepts the installed PowerShell for an elevated server' {
		Resolve-Exe $Script:Real -Elevated | Should -Be $Script:Real
	}
	It 'follows a junction, so the real executable is the one checked and started' {
		$Link = Join-Path $Script:Root 'exe-link'
		$null = New-Item -ItemType Directory -Path $Script:Root -Force
		$null = New-Item -ItemType Junction -Path $Link -Target $PSHOME
		try { Resolve-Exe (Join-Path $Link $Script:Name) -Elevated | Should -Be $Script:Real }
		finally { [System.IO.Directory]::Delete($Link) }
	}
	It 'refuses a user-writable executable, warns with the override and does not look when not elevated' {
		$Fake = New-TestFile (Join-Path $Script:Root "exe-user\$($Script:Name)") 'x' -Open
		{ Resolve-Exe $Fake -Elevated } | Should -Throw '*refusing*'
		Mock Write-Warning { } -ModuleName NamedPipe
		Resolve-Exe $Fake -Elevated -Allow | Should -Be $Fake
		Should -Invoke Write-Warning -ModuleName NamedPipe -Times 1
		Resolve-Exe $Fake | Should -Be $Fake
	}
	It 'refuses a changeable file under the Modules folder beside the executable' {
		$Fake = New-TestFile (Join-Path $Script:Root "exe-mod\$($Script:Name)") 'x'
		$null = New-TestFile (Join-Path $Script:Root 'exe-mod\Modules\M\M.psm1') '1' -Open
		{ Resolve-Exe $Fake -Elevated } | Should -Throw '*refusing*'
	}
	It 'is called before the server process is started' {
		$Text = [System.IO.File]::ReadAllText((Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1'))
		$Text.IndexOf('Resolve-PipeServerExecutable -Path $Executable') | Should -BeGreaterThan 0
		$Text.IndexOf('Resolve-PipeServerExecutable -Path $Executable') | Should -BeLessThan $Text.IndexOf('(Start-Process @ProcessInfo).Id')
	}
}

Describe 'Wildcard characters in a module path' {
	It 'refuses a consumer path with [ or ], which Import-Module would read as a pattern' {
		$null = New-TestFile (Join-Path $Script:Root 'br\m[1]\Mod.psm1') '1'
		$Path = Join-Path $Script:Root 'br\m[1]\Mod.psm1'
		{ & (Get-Module NamedPipe) { param($p, $b) Resolve-PipeServerModule -ModuleToLoad @{ Name = 'Mod'; Path = $p } -RunningBase $b } $Path $Script:ModulePath } | Should -Throw '*wildcard*'
	}
}

Describe 'Module paths of an elevated server' {
	BeforeAll {
		function Select-Entry { param([string]$List) & (Get-Module NamedPipe) { param($p) Select-PipeTrustedModulePath -PSModulePath $p } $List }
	}
	It 'drops an entry that holds a changeable module' {
		$Good = Join-Path $Script:Root 'sel-good'
		$Bad = Join-Path $Script:Root 'sel-bad'
		$null = New-TestFile (Join-Path $Good 'M\1.0\M.psm1') '1'
		$null = New-TestFile (Join-Path $Bad 'M\1.0\M.psm1') '1' -Open
		Select-Entry "$Good;$Bad" | Should -Be $Good
	}
	It 'prefers an admin-only copy of the asked version for an elevated server' {
		$A = Join-Path $Script:Root 'two-a'
		$B = Join-Path $Script:Root 'two-b'
		foreach ($Base in $A, $B) {
			$null = New-TestFile (Join-Path $Base 'NPTwo\1.0\NPTwo.psm1') '1' -Open:($Base -eq $A)
			$null = New-TestFile (Join-Path $Base 'NPTwo\1.0\NPTwo.psd1') "@{ ModuleVersion = '1.0'; RootModule = 'NPTwo.psm1' }"
		}
		$env:PSModulePath = "$A;$B;$($Script:SavedModulePath)"
		try {
			$Resolve = { param($b, $e) Resolve-PipeServerModule -ModuleToLoad @{ Name = 'NPTwo'; Version = '1.0' } -RunningBase $b -Elevated:$e }
			(& (Get-Module NamedPipe) $Resolve $Script:ModulePath $false).Path | Should -BeLike "$A*"
			Mock Test-ServerCodePathTrusted { if ($Path -like "*two-a*") { 'finding' } } -ModuleName NamedPipe
			(& (Get-Module NamedPipe) $Resolve $Script:ModulePath $true).Path | Should -BeLike "$B*"
		}
		finally { $env:PSModulePath = $Script:SavedModulePath }
	}
}
