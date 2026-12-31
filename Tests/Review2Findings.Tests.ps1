<#
	Tests for findings 275 and 276 of the second whole-repo review: path redaction keeps the line numbers of a crash, and
	Enable-PipeRequestLearning resolves a relative folder from the current one and wants a real module folder.
	Nothing here elevates; the administrator flag and the ACL check are faked and every file is in a throwaway folder.
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module (Join-Path $Script:ModulePath 'NamedPipe.psd1') -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	$Script:PatternOf = {
		Param ($File, $Test)
		$Ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Script:ModulePath $File), [ref]$null, [ref]$null)
		@($Ast.FindAll({ Param ($N) $N -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $N.Value -like $Test }, $true))[0].Value
	}
}

Describe 'Path redaction of a server crash (275)' {
	BeforeAll {
		$Script:Trace = "at Send-Data, C:\Users\some one\Modules\NamedPipe\Send-Data.ps1: line 120`r`nat <ScriptBlock>, \\nas\share\x\Start.ps1: line 44`nat Invoke-Thing, D:\a\b.ps1: line 7"
	}
	It 'Start-PipeServerOrClient: every caller and line number stays, every path goes' {
		$Pattern = & $Script:PatternOf 'FunctionsWindows\Start-PipeServerOrClient.ps1' '(`?:`[A-Za-z`]:*line*'
		$Out = $Script:Trace -replace $Pattern, '<path-redacted>'
		$Out | Should -Be "at Send-Data, <path-redacted>: line 120`r`nat <ScriptBlock>, <path-redacted>: line 44`nat Invoke-Thing, <path-redacted>: line 7"
	}
	It 'Save-ServerLog: the same, and the text it already redacted is unchanged' {
		$Pattern = & $Script:PatternOf 'FunctionsWindows\Save-ServerLog.ps1' '(`?:`[A-Za-z`]:*line*'
		$Out = [regex]::Replace($Script:Trace, $Pattern, '<path-redacted>')
		$Out | Should -Not -Match 'some one|nas|\\'
		@([regex]::Matches($Out, ': line \d+')).Count | Should -Be 3
		[regex]::Replace($Out, $Pattern, '<path-redacted>') | Should -Be $Out
	}
	It 'a path without a line number is removed to the end of its line' {
		$Pattern = & $Script:PatternOf 'FunctionsWindows\Save-ServerLog.ps1' '(`?:`[A-Za-z`]:*line*'
		[regex]::Replace("Cannot find C:\Users\some one\x.txt because`r`nnext", $Pattern, '<path-redacted>') | Should -Be "Cannot find <path-redacted>`r`nnext"
	}
}

Describe 'Enable-PipeRequestLearning -ModuleFolder (276)' {
	BeforeEach {
		$Script:Base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
		$Script:Mod = Join-Path $Script:Base 'MyMod\1.0'
		$null = New-Item -ItemType Directory -Path $Script:Mod -Force
		[System.IO.File]::WriteAllText((Join-Path $Script:Mod 'MyMod.psd1'), '@{}')
		$Script:Learn = Join-Path $Script:Mod 'RequestPolicy.learn.psd1'
		Mock Get-MyPathAclFinding { } -ModuleName NamedPipe
		Mock Write-PipePolicyEvent { } -ModuleName NamedPipe
		# The read-only module flag is hidden by a local variable of the same name in the scope that calls the function.
		$Script:Learning = { Param ($P) & (Get-Module NamedPipe) { Param ($P) Set-Variable -Name Administrator -Value $true -Scope Local; Enable-PipeRequestLearning @P } $P }
	}
	It 'a relative folder is the one of the current location, not of the process' {
		Push-Location -LiteralPath $Script:Mod
		Try { $Out = & $Script:Learning @{ ModuleFolder = '.'; Hours = 1 } } Finally { Pop-Location }
		$Out | Should -Be $Script:Learn
		Test-Path -LiteralPath $Script:Learn | Should -BeTrue
	}
	It 'refuses a folder without a manifest of its own name' {
		$Plain = Join-Path $Script:Base 'Plain'
		$null = New-Item -ItemType Directory -Path $Plain
		[System.IO.File]::WriteAllText((Join-Path $Plain 'Other.psd1'), '@{}')
		{ & $Script:Learning @{ ModuleFolder = $Plain } } | Should -Throw '*not a module folder*'
		@(Get-ChildItem -LiteralPath $Plain).Count | Should -Be 1
	}
	It '-Stop removes the switch and returns its path' {
		$null = & $Script:Learning @{ ModuleFolder = $Script:Mod; Hours = 1 }
		& $Script:Learning @{ ModuleFolder = ($Script:Mod + '\'); Stop = $true } | Should -Be $Script:Learn
		Test-Path -LiteralPath $Script:Learn | Should -BeFalse
	}
	It '-Stop with nothing to remove says so and returns nothing' {
		$W = @()
		$Out = & $Script:Learning @{ ModuleFolder = $Script:Mod; Stop = $true } 3>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.WarningRecord]) { $W += "$_" } else { $_ } }
		$Out | Should -BeNullOrEmpty
		($W -join ' ') | Should -Match 'learn mode is not on'
	}
}