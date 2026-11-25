#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for the health-pipe catch record's spill fallback (Write-HealthPipeCatchRecord).

    .DESCRIPTION
    When the persisted catch-audit file cannot be written (access denied), the record goes to this process's spill file instead.
    ProgramData points at a throwaway folder and the persisted target is made unwritable by an ACL deny on a folder created here
    (removed afterwards), so nothing is written to the real catch-audit locations. No test starts a server or a pipe.

    Run with: Invoke-Pester -Path .\HealthPipeSpill.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module (Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1') -Force

	$Script:Scratch = Join-Path ([System.IO.Path]::GetTempPath()) ('np18hs-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	$null = New-Item -ItemType Directory -Path $Script:Scratch -Force
	$Script:SavedProgramData = $env:ProgramData
	$Script:SavedVerbose = $env:MyCatchAuditVerbose

	# A persisted-file target the current user may not create or append to (ACL deny on its folder).
	$Script:DeniedDir = Join-Path $Script:Scratch 'denied'
	$null = New-Item -ItemType Directory -Path $Script:DeniedDir -Force
	$Script:DeniedFile = Join-Path $Script:DeniedDir 'CatchAudit.jsonl'
	$Script:Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
	$Script:DenyRule = [System.Security.AccessControl.FileSystemAccessRule]::new($Script:Me, 'CreateFiles, AppendData, WriteData', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
	$Acl = Get-Acl -LiteralPath $Script:DeniedDir
	$Acl.AddAccessRule($Script:DenyRule)
	Set-Acl -LiteralPath $Script:DeniedDir -AclObject $Acl

	$Script:WritableFile = Join-Path $Script:Scratch 'writable.jsonl'

	InModuleScope 'NamedPipe' {
		Function Script:New-HealthPipeSpillTestError { Try { throw 'health pipe spill boom' } Catch { return $_ } }
		# One fixed call site, so CallerLocation is identical whichever path the record takes.
		Function Script:Invoke-HealthPipeSpillProbe
		{
			Param ($Path, $Err)
			Write-HealthPipeCatchRecord -PersistPath $Path -Source 'test: spill' -ErrorRecord $Err
		}
	}
}

AfterAll {
	$env:ProgramData = $Script:SavedProgramData
	$env:MyCatchAuditVerbose = $Script:SavedVerbose
	Try
	{
		$Acl = Get-Acl -LiteralPath $Script:DeniedDir
		[void]$Acl.RemoveAccessRule($Script:DenyRule)
		Set-Acl -LiteralPath $Script:DeniedDir -AclObject $Acl
	}
	Catch { Write-Warning -Message ('Could not remove the test deny rule: {0}' -f $_.Exception.Message) }
	Remove-Item -LiteralPath $Script:Scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Write-HealthPipeCatchRecord spill fallback' {
	BeforeEach {
		$env:MyCatchAuditVerbose = $null
		# Fresh throwaway ProgramData per test; the spill folder is created below it on demand.
		$Script:CaseDir = Join-Path $Script:Scratch ([guid]::NewGuid().ToString('N').Substring(0, 8))
		$null = New-Item -ItemType Directory -Path $Script:CaseDir -Force
		$env:ProgramData = $Script:CaseDir
		If (Test-Path -LiteralPath $Script:WritableFile) { Remove-Item -LiteralPath $Script:WritableFile -Force }
		InModuleScope 'NamedPipe' {
			$Script:HealthPipeSpillWarned = $false
			$Global:MyCatchAuditSpillLines = 0
			$Global:MyCatchAuditSpillBytes = 0
		}
	}

	It 'writes exactly one valid spill line when the persisted write is denied, and nothing persisted' {
		$Warn = @(InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:DeniedFile } {
				Param ($Path)
				Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			} 3>&1)
		$Warn.Count | Should -Be 0
		Test-Path -LiteralPath $Script:DeniedFile | Should -BeFalse

		$Read = InModuleScope 'NamedPipe' { Read-MyCatchAuditSpill }
		@($Read.Files).Count | Should -Be 1
		$Read.Files[0].Status | Should -Be 'Ok'
		$Read.RejectedCount | Should -Be 0
		@($Read.Entries).Count | Should -Be 1
		$Read.Entries[0].Source | Should -Be 'test: spill'
		$Read.Entries[0].Message | Should -Be 'health pipe spill boom'
		(Get-Content -LiteralPath (Join-Path (Join-Path $Script:CaseDir 'CatchAudit\Spill') $Read.Files[0].Name)).Count | Should -Be 1
	}

	It 'writes no spill when the persisted write succeeds' {
		InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:WritableFile } {
			Param ($Path)
			Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
		}
		@(Get-Content -LiteralPath $Script:WritableFile).Count | Should -Be 1
		(@(Get-Content -LiteralPath $Script:WritableFile)[0] | ConvertFrom-Json).Origin | Should -Be 'HealthPipeListener'
		Test-Path -LiteralPath (Join-Path $Script:CaseDir 'CatchAudit\Spill') | Should -BeFalse
	}

	It 'does not throw and warns once when the spill also fails' {
		# 'CatchAudit' is a FILE under this ProgramData, so the spill folder cannot be created.
		$null = New-Item -ItemType File -Path (Join-Path $Script:CaseDir 'CatchAudit') -Force
		$Threw = $false
		$Warn = @()
		Try
		{
			$Warn = @(InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:DeniedFile } {
					Param ($Path)
					$Err = New-HealthPipeSpillTestError
					Invoke-HealthPipeSpillProbe -Path $Path -Err $Err
					Invoke-HealthPipeSpillProbe -Path $Path -Err $Err
				} 3>&1)
		}
		Catch { $Threw = $true }
		$Threw | Should -BeFalse
		$Warn.Count | Should -Be 1
		"$($Warn[0])" | Should -Match 'spill file could not be written'
	}

	It 'does not spill, and stays silent, for a failure that is not an access denial' {
		$Missing = Join-Path (Join-Path $Script:CaseDir 'NoSuchDir') 'log.jsonl'
		$Warn = @(InModuleScope 'NamedPipe' -Parameters @{ Path = $Missing } {
				Param ($Path)
				Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			} 3>&1)
		$Warn.Count | Should -Be 0
		Test-Path -LiteralPath (Join-Path $Script:CaseDir 'CatchAudit\Spill') | Should -BeFalse
	}

	It 'carries the same record content on both paths (only Id, Timestamp and Origin differ)' {
		InModuleScope 'NamedPipe' -Parameters @{ Denied = $Script:DeniedFile; Ok = $Script:WritableFile } {
			Param ($Denied, $Ok)
			$Err = New-HealthPipeSpillTestError
			Invoke-HealthPipeSpillProbe -Path $Ok -Err $Err
			Invoke-HealthPipeSpillProbe -Path $Denied -Err $Err
		}
		$Persisted = @(Get-Content -LiteralPath $Script:WritableFile)[0] | ConvertFrom-Json
		$Spill = InModuleScope 'NamedPipe' { (Read-MyCatchAuditSpill).Entries[0] }

		$Persisted.PSObject.Properties.Name | Should -Contain 'Origin'
		ForEach ($Field in 'Source', 'CallerLocation', 'ExceptionType', 'Message', 'ScriptName', 'LineNumber', 'ProcessId', 'UserName', 'MachineName', 'IsTeardown')
		{ $Spill.$Field | Should -Be $Persisted.$Field -Because "field $Field must match across paths" }
		$Persisted.Id | Should -Not -Be $Spill.Id
		([DateTime]$Spill.Timestamp).Year | Should -BeGreaterThan 2019
		[String]$Spill.Origin | Should -Be 'Spill'
	}

	It 'refuses to append once the existing spill file holds 1000 lines, whatever this runspace has counted' {
		$Probe = InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:DeniedFile } {
			Param ($Path)
			$SpillFile = Get-MyCatchAuditSpillPath -File
			[System.IO.File]::WriteAllLines($SpillFile, [string[]](1..1000 | ForEach-Object { '{}' }))
			Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			$SpillFile
		}
		@(Get-Content -LiteralPath $Probe).Count | Should -Be 1000
	}
	It 'refuses to append once the existing spill file would pass 1,000,000 bytes' {
		$Probe = InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:DeniedFile } {
			Param ($Path)
			$SpillFile = Get-MyCatchAuditSpillPath -File
			[System.IO.File]::WriteAllText($SpillFile, ('x' * 999900) + "`r`n")
			Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			$SpillFile
		}
		(Get-Item -LiteralPath $Probe).Length | Should -BeLessOrEqual 1000000
		@(Get-Content -LiteralPath $Probe).Count | Should -Be 1
	}
	It 'still appends when the existing spill file is under both caps' {
		$Probe = InModuleScope 'NamedPipe' -Parameters @{ Path = $Script:DeniedFile } {
			Param ($Path)
			Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			Invoke-HealthPipeSpillProbe -Path $Path -Err (New-HealthPipeSpillTestError)
			Get-MyCatchAuditSpillPath -File
		}
		@(Get-Content -LiteralPath $Probe).Count | Should -Be 2
	}
	It 'spills from a bare runspace that dot-sources the helpers, as the health-pipe listener does' {
		$Fw = Join-Path $Script:ModulePath 'FunctionsWindows\Write-HealthPipeCatchRecord.ps1'
		$Vd = Join-Path $Script:ModulePath 'Functions\vendored'
		$Rs = [RunspaceFactory]::CreateRunspace()
		$Rs.Open()
		Try
		{
			$Ps = [PowerShell]::Create()
			$Ps.Runspace = $Rs
			$null = $Ps.AddScript({
					param($Helper, $SpillPathFn, $SpillFn, $Path)
					. $Helper
					. $SpillPathFn
					. $SpillFn
					Try { throw 'bare runspace boom' } Catch { Write-HealthPipeCatchRecord -PersistPath $Path -Source 'test: bare runspace' -ErrorRecord $_ }
				}).AddArgument($Fw).AddArgument((Join-Path $Vd 'Get-MyCatchAuditSpillPath.ps1')).AddArgument((Join-Path $Vd 'Write-MyCatchAuditSpill.ps1')).AddArgument($Script:DeniedFile)
			$null = $Ps.Invoke()
			$Ps.HadErrors | Should -BeFalse
			$Ps.Dispose()
		}
		Finally { $Rs.Dispose() }

		$Read = InModuleScope 'NamedPipe' { Read-MyCatchAuditSpill }
		@($Read.Entries).Count | Should -Be 1
		$Read.RejectedCount | Should -Be 0
		$Read.Entries[0].Source | Should -Be 'test: bare runspace'
	}
}
