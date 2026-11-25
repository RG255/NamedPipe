#Requires -Modules Pester
<#
	.SYNOPSIS
	Pester 5 tests that the vendored spill-import offer and the shared admin-only path check are wired into NamedPipe
	and stay internal.

	.DESCRIPTION
	Nothing here touches the real catch-audit folder (ProgramData is redirected to a temp folder, the file refuses to
	run if the redirect did not take) and nothing elevates: the elevation, the interactivity check, the prompt and the
	admin-only path check are mocked.

	Run:  Invoke-Pester -Path .\SpillImportWiring.Tests.ps1 -Output Detailed      (PowerShell 5.1 and 7)
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	$Script:SavedExportAll = $env:NAMEDPIPE_EXPORT_ALL
	$Script:SavedProgramData = $env:ProgramData
	$env:NAMEDPIPE_EXPORT_ALL = '0'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force -ErrorAction Stop

	$Script:Root = Join-Path ([IO.Path]::GetTempPath()) ('NPWiringTest-' + [Guid]::NewGuid().ToString('N'))
	$null = New-Item -ItemType Directory -Path $Script:Root -Force
	$env:ProgramData = $Script:Root
	If ($env:ProgramData -ne $Script:Root -or $env:ProgramData -like 'C:\ProgramData*') { Throw 'ProgramData redirect did not take - refusing to run against the real catch-audit folder' }
	$Script:Folder = Join-Path (Join-Path $Script:Root 'CatchAudit') 'Spill'
	$Script:Gl = @('MyCatchAuditLog', 'MyCatchAuditLogDropped', 'MyCatchAuditUnpersisted', 'MyCatchAuditUnpersistedDropped', 'MyCatchAuditUnpersistedOverflowWarned',
		'MyCatchAuditSpillLines', 'MyCatchAuditSpillBytes', 'MyCatchAuditSpillDropped', 'MyCatchAuditSpilled', 'MyCatchAuditSpillWarned', 'MyCatchAuditSpillFailWarned', 'MyCatchAuditRelayAvailable', 'MyCatchAuditNoticeShown')

	$Script:Internal = @('Request-MyCatchAuditSpillImport', 'Test-MyCatchAuditInteractive', 'Invoke-MyElevatedScript', 'Get-MyTrustedSid',
		'Expand-MyFileRight', 'Get-MyAclPolicy', 'Get-MyAclFinding', 'Get-MyPathAclFinding', 'Test-MyAdminOnlyPath')
	# The exported set before the nine vendored names were added (the manifest FunctionsToExport list).
	$Script:ExpectedExport = (Import-PowerShellDataFile -LiteralPath $Script:Manifest).FunctionsToExport

	Function Script:InMod { Param ([ScriptBlock]$Block, [Object[]]$ArgumentList = @()) & (Get-Module NamedPipe) $Block @ArgumentList }
}

AfterAll {
	$env:ProgramData = $Script:SavedProgramData
	If ($null -eq $Script:SavedExportAll) { Remove-Item Env:\NAMEDPIPE_EXPORT_ALL -ErrorAction SilentlyContinue } Else { $env:NAMEDPIPE_EXPORT_ALL = $Script:SavedExportAll }
	ForEach ($g in $Script:Gl) { Remove-Variable -Name $g -Scope Global -ErrorAction SilentlyContinue }
	If ($Script:Root -and (Test-Path -LiteralPath $Script:Root)) { Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'Vendored spill-import and admin-only helpers' {

	It 'every helper is loaded inside the module' {
		ForEach ($Name in ($Script:Internal + @('Format-EscapedLiteral', 'Read-MyCatchAuditSpill', 'Import-MyCatchAuditSpill')))
		{
			$Found = InMod { param($n) Get-Command -Name $n -CommandType Function -ErrorAction SilentlyContinue } @($Name)
			$Found | Should -Not -BeNullOrEmpty -Because "$Name must be loaded by the module loader"
		}
	}

	It 'none of the nine new names is exported' {
		$Exported = @((Get-Module NamedPipe).ExportedFunctions.Keys)
		ForEach ($Name in $Script:Internal) { $Exported | Should -Not -Contain $Name }
	}

	It 'the exported function set is exactly the manifest list' {
		$Exported = @((Get-Module NamedPipe).ExportedFunctions.Keys | Sort-Object)
		$Exported | Should -Be @($Script:ExpectedExport | Sort-Object)
	}

	It 'has an explicit $false entry for each new name, so an unlisted default can never export them' {
		$Table = InMod { $script:FunctionExportTable }
		ForEach ($Name in $Script:Internal) { $Table.ContainsKey($Name) | Should -BeTrue -Because $Name; $Table[$Name] | Should -BeFalse -Because $Name }
	}

	It 'stays internal even when the table is bypassed with NAMEDPIPE_EXPORT_ALL (the manifest list still gates)' {
		$env:NAMEDPIPE_EXPORT_ALL = '1'
		try
		{
			Import-Module $Script:Manifest -Force -ErrorAction Stop
			$Exported = @((Get-Module NamedPipe).ExportedFunctions.Keys)
			ForEach ($Name in $Script:Internal) { $Exported | Should -Not -Contain $Name }
		}
		finally
		{
			$env:NAMEDPIPE_EXPORT_ALL = '0'
			Import-Module $Script:Manifest -Force -ErrorAction Stop
		}
	}
}

Describe 'Get-MyCatchAuditLog -ImportSpill resolves its helpers in a fresh import' {

	BeforeAll {
		Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
		Import-Module $Script:Manifest -Force -ErrorAction Stop
	}

	BeforeEach {
		ForEach ($g in $Script:Gl) { Remove-Variable -Name $g -Scope Global -ErrorAction SilentlyContinue }
		If (Test-Path -LiteralPath (Join-Path $Script:Root 'CatchAudit')) { Remove-Item -LiteralPath (Join-Path $Script:Root 'CatchAudit') -Recurse -Force -ErrorAction SilentlyContinue }
		$null = New-Item -ItemType Directory -Path $Script:Folder -Force
		$Entry = [Ordered]@{
			Id = 'abcd1234'; Timestamp = [DateTime]::UtcNow.ToString('o'); Source = 'test source'; CallerLocation = 'Fn (x.ps1: line 1)'
			ExceptionType = 'System.InvalidOperationException'; Message = 'boom'; ScriptName = 'x.ps1'; LineNumber = 7; ProcessId = 4242
			UserName = 'someone'; MachineName = 'PC1'; IsTeardown = $false
		} | ConvertTo-Json -Compress
		[IO.File]::WriteAllLines((Join-Path $Script:Folder 'Spill-alice-100.jsonl'), @($Entry))
		Mock Test-MyCatchAuditElevated -ModuleName NamedPipe { $false }
		Mock Test-MyCatchAuditInteractive -ModuleName NamedPipe { $true }
		Mock Read-Host -ModuleName NamedPipe { 'y' }
		Mock Test-MyAdminOnlyPath -ModuleName NamedPipe { $true }
		Mock Invoke-MyElevatedScript -ModuleName NamedPipe { 0 }
		Mock Write-MyCatchAudit -ModuleName NamedPipe { }
	}

	It 'has the -ImportSpill switch' {
		(Get-Command -Name Get-MyCatchAuditLog).Parameters.ContainsKey('ImportSpill') | Should -BeTrue
		(Get-Command -Name Show-MyCatchAuditSummary).Parameters.ContainsKey('ImportSpill') | Should -BeTrue
	}

	It 'a non-interactive run prints one line and neither asks nor elevates' {
		Mock Test-MyCatchAuditInteractive -ModuleName NamedPipe { $false }
		$Info = & { Get-MyCatchAuditLog -ImportSpill } 3>$null 6>&1
		(@($Info | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" }) -join "`n") | Should -Match 'not an interactive console'
		Should -Not -Invoke Read-Host -ModuleName NamedPipe
		Should -Not -Invoke Invoke-MyElevatedScript -ModuleName NamedPipe
	}

	It 'answering no elevates nothing and leaves the spill file' {
		Mock Read-Host -ModuleName NamedPipe { 'n' }
		$null = & { Get-MyCatchAuditLog -ImportSpill } 3>$null 6>$null
		Should -Invoke Read-Host -ModuleName NamedPipe -Times 1 -Exactly
		Should -Not -Invoke Invoke-MyElevatedScript -ModuleName NamedPipe
		Test-Path -LiteralPath (Join-Path $Script:Folder 'Spill-alice-100.jsonl') | Should -BeTrue
	}

	It 'answering yes checks the module files, then elevates exactly once (mocked, no UAC)' {
		$null = & { Get-MyCatchAuditLog -ImportSpill } 3>$null 6>$null
		Should -Invoke Test-MyAdminOnlyPath -ModuleName NamedPipe -Times 1 -Exactly -ParameterFilter { $Path -like '*NamedPipe.psd1' }
		Should -Invoke Invoke-MyElevatedScript -ModuleName NamedPipe -Times 1 -Exactly
	}

	It 'refuses without prompting when the module files are not admin-only (a repo copy)' {
		Mock Test-MyAdminOnlyPath -ModuleName NamedPipe { $false }
		$Info = & { Get-MyCatchAuditLog -ImportSpill } 3>$null 6>&1
		(@($Info | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" }) -join "`n") | Should -Match 'not in an admin-only location'
		Should -Not -Invoke Read-Host -ModuleName NamedPipe
		Should -Not -Invoke Invoke-MyElevatedScript -ModuleName NamedPipe
	}
}
