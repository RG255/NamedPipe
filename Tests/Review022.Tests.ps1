#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.22: provider-qualified variables and a trailing & refused, the longer never-allow list, no consumer
    ScriptBlock run by the server, a separate script-text policy, co-consumer name clashes, RequirePolicyFile (fail closed when the
    policy file is missing), the machine-wide override for untrusted paths, and importing the module from any folder name.

    .DESCRIPTION
    Imports the SOURCE tree of this version. Write-MyCatchAudit and the Event Log writer are mocked, ProgramData and APPDATA are
    throwaway, and nothing here elevates. The tests tagged Integration start non-elevated servers (hidden window) that end
    through the pipe or by their own deadline.

    Run with: Invoke-Pester -Path .\Review022.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	Mock Write-PipeEventLogEntry { $global:NP22Events.Add(@{ Id = $EventId; Type = $EntryType; Text = $Text }) } -ModuleName NamedPipe
	$global:NP22Events = [System.Collections.Generic.List[object]]::new()

	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np022-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'ProgramData') -Force
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'AppData') -Force
	$Script:Plant = Join-Path $Script:Root 'plant'
	$Script:SavedEnv = @{ ProgramData = $env:ProgramData; APPDATA = $env:APPDATA; PSModulePath = $env:PSModulePath }
	$env:ProgramData = Join-Path $Script:Root 'ProgramData'
	$env:APPDATA = Join-Path $Script:Root 'AppData'
	$env:PSModulePath = $Script:Plant + ';' + $Script:SavedEnv.PSModulePath
	$Script:Marker = Join-Path $Script:Root 'marker-should-not-exist.txt'

	# A throwaway module: every function in $Funcs returns 'Name:Function'. $Policy is the text of its RequestPolicy.psd1 ('' = none).
	function New-Mod {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
		param([string]$Name, [string[]]$Funcs, [string]$Policy = '', [string]$Export = '')
		$Dir = Join-Path (Join-Path $Script:Plant $Name) '1.0'
		$null = New-Item -ItemType Directory -Path $Dir -Force
		$Body = (($Funcs | ForEach-Object { 'function {0} {{ ''{1}:{0}'' }}' -f $_, $Name }) -join "`r`n") + "`r`nExport-ModuleMember -Function " + ($Funcs -join ', ')
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psm1"), $Body)
		$List = if ($Export) { $Export } else { ($Funcs | ForEach-Object { "'$_'" }) -join ', ' }
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psd1"), ("@{{ ModuleVersion = '1.0'; RootModule = '{0}.psm1'; FunctionsToExport = @({1}) }}" -f $Name, $List))
		if ($Policy) { [System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.psd1'), $Policy) }
		$Dir
	}
	$Script:RunRes = {
		param($Names, $Primary, $Reserved)
		Resolve-PipeCoConsumer -Names $Names -RunningBase ([String]$ExecutionContext.SessionState.Module.ModuleBase) -PrimaryName $Primary -ReservedName $Reserved
	}
	function Invoke-ResolveCo { param([string[]]$Names, [string]$Primary = 'NPPrim', [string[]]$Reserved = @()) & (Get-Module NamedPipe) $Script:RunRes $Names $Primary $Reserved }
	function Remove-TestModule { [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only unloads throwaway modules.')] param() Remove-Module NPCoClash, NPCoStar, NPCoOk, NPPrim, NPPolLive, NPCoLive, NPNoPol -Force -ErrorAction SilentlyContinue }
}

AfterAll {
	$env:ProgramData = $Script:SavedEnv.ProgramData
	$env:APPDATA = $Script:SavedEnv.APPDATA
	$env:PSModulePath = $Script:SavedEnv.PSModulePath
	Remove-Variable -Name NP22Events -Scope Global -ErrorAction SilentlyContinue
	Remove-TestModule
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Test-RequestPolicy: provider-qualified variables and a trailing &' {
	It 'refuses <Text> as a provider-qualified variable' -ForEach @(
		@{ Text = 'Write-Output ${C:\Windows\win.ini}' }
		@{ Text = 'Write-Output $env:PATH' }
		@{ Text = 'Write-Output $function:Get-Date' }
		@{ Text = 'Write-Output "x ${C:\Windows\win.ini} y"' }
	) {
		$R = InModuleScope NamedPipe -Parameters @{ T = $Text } { Test-RequestPolicy -Request $T -Policy @{ AllowedCommands = @('Write-Output'); AllowComputedArguments = $true } }
		$R.Allowed | Should -BeFalse
		$R.Reason | Should -Match 'provider-qualified variable'
	}
	It 'still allows ordinary variables and literals' {
		$R = InModuleScope NamedPipe { Test-RequestPolicy -Request 'Write-Output $true -InputObject $null' -Policy @{ AllowedCommands = @('Write-Output') } }
		$R.Allowed | Should -BeTrue
	}
	It 'refuses a trailing & (a background job in PowerShell 7)' -Skip:($PSVersionTable.PSVersion.Major -lt 7) {
		$R = InModuleScope NamedPipe { Test-RequestPolicy -Request 'Write-Output 1 &' -Policy @{ AllowedCommands = @('Write-Output') } }
		$R.Allowed | Should -BeFalse
	}
	It 'refuses <_> even when the policy lists it' -ForEach @('Start-Process', 'saps', 'start', 'New-Object', 'Set-Alias', 'sal', 'New-Alias', 'nal', 'wscript', 'cscript.exe', 'mshta', 'rundll32.exe', 'regsvr32', 'Invoke-Item', 'ii', 'Invoke-CimMethod', 'Invoke-WmiMethod', 'msiexec') {
		$R = InModuleScope NamedPipe -Parameters @{ Name = $_ } { Test-RequestPolicy -Request ('{0} x' -f $Name) -Policy @{ AllowedCommands = @($Name) } }
		$R.Allowed | Should -BeFalse
		$R.Reason | Should -Match 'command never allowed'
	}
}

Describe 'Get-SBResult: a start option never runs code in the server' {
	BeforeAll {
		$Script:CmdScript = Join-Path $Script:Root 'redact.ps1'
		[System.IO.File]::WriteAllText($Script:CmdScript, ('param($s) New-Item -ItemType File -Path ''{0}'' -Force | Out-Null; $s' -f $Script:Marker))
		Mock Send-ProgressInfo { } -ModuleName NamedPipe
		$Script:RunRedact = {
			param($Cfg)
			Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $null; InfoDisplay = 1; RedactPattern = $Cfg; PipeInfo = [ordered]@{ FrameId = 5 } })
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Request = 'Write-Output ok'
			Get-SBResult -DataObject $D
		}
	}
	It 'does not run RedactPattern.Command (bit 4)' {
		$R = & (Get-Module NamedPipe) $Script:RunRedact @{ Option = 4; Command = $Script:CmdScript }
		$R.Result | Should -Be 'ok'
		Test-Path -LiteralPath $Script:Marker | Should -BeFalse
	}
	It 'still applies a consumer regex Pattern (bit 2)' {
		$R = & (Get-Module NamedPipe) $Script:RunRedact @{ Option = 2; Pattern = 'ok' }
		$R.Result | Should -Be 'ok'
		Should -Invoke Send-ProgressInfo -ModuleName NamedPipe -ParameterFilter { $String -match '<redacted>' }
	}
}

Describe 'RequirePolicyFile (fail closed when the policy file is missing)' {
	BeforeEach { $global:NP22Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$null = New-Mod 'NPNoPol' @('Get-NoPolThing')
		$null = New-Mod 'NPCoOk' @('Get-OkThing') "@{ Mode = 'Audit'; AllowedFunctions = @('Get-OkThing') }"
		$Script:NoPolPath = Join-Path (Join-Path (Join-Path $Script:Plant 'NPNoPol') '1.0') 'NPNoPol.psd1'
		$Script:OkPath = Join-Path (Join-Path (Join-Path $Script:Plant 'NPCoOk') '1.0') 'NPCoOk.psd1'
		$Script:Decide = {
			param($Mtl, $Client)
			Resolve-PipeRequestPolicy -ModuleToLoad $Mtl -ClientPolicy $Client
		}
	}
	It 'refuses everything when there is no file and the client asked for RequirePolicyFile' {
		$R = & (Get-Module NamedPipe) $Script:Decide @{ Name = 'NPNoPol'; Version = '1.0'; Path = $Script:NoPolPath } @{ RequirePolicyFile = $true }
		$R.Source | Should -Be 'failed'
		$R.Policy.Mode | Should -Be 'Enforce'
		$R.Policy.RequireFunctionCalls | Should -BeTrue
		@($R.Policy.AllowedFunctions).Count | Should -Be 0
		@($global:NP22Events | Where-Object { $_.Id -eq 4516 }).Count | Should -Be 1
	}
	It 'keeps today''s behaviour (no policy, warning 4519) without the option' {
		$R = & (Get-Module NamedPipe) $Script:Decide @{ Name = 'NPNoPol'; Version = '1.0'; Path = $Script:NoPolPath } $null
		$R.Source | Should -Be 'none'
		$R.Policy | Should -BeNullOrEmpty
		@($global:NP22Events | Where-Object { $_.Id -eq 4519 }).Count | Should -Be 1
	}
	It 'leaves an existing policy file unchanged: the option alone is not a client policy (Audit stays Audit)' {
		$R = & (Get-Module NamedPipe) $Script:Decide @{ Name = 'NPCoOk'; Version = '1.0'; Path = $Script:OkPath } @{ RequirePolicyFile = $true }
		$R.Source | Should -Be 'file'
		$R.Policy.Mode | Should -Be 'Audit'
	}
	It 'only tightens: RequirePolicyFile = $false changes nothing' {
		$R = & (Get-Module NamedPipe) $Script:Decide @{ Name = 'NPNoPol'; Version = '1.0'; Path = $Script:NoPolPath } @{ RequirePolicyFile = $false }
		$R.Source | Should -Be 'none'
	}
}

Describe 'Resolve-PipeCoConsumer: names that clash with the primary' {
	BeforeEach { $global:NP22Events = [System.Collections.Generic.List[object]]::new(); Remove-TestModule }
	AfterAll { Remove-TestModule }
	BeforeAll {
		$Pol = "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-ClashThing') }"
		$null = New-Mod 'NPCoClash' @('Get-ClashThing', 'Get-PrimThing') $Pol
		$null = New-Mod 'NPCoStar' @('Get-StarThing', 'Get-PrimThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-StarThing') }" "'*'"
		$null = New-Mod 'NPCoOk' @('Get-OkThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-OkThing') }"
	}
	It 'refuses a co-consumer that exports a name the primary exports, and does not import it (4516)' {
		$R = Invoke-ResolveCo @('NPCoClash') 'NPPrim' @('Get-PrimThing')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPCoClash | Should -BeNullOrEmpty
		@($global:NP22Events | Where-Object { $_.Id -eq 4516 -and $_.Text -match 'clashes' }).Count | Should -Be 1
	}
	It 'refuses a co-consumer that exports a command the primary policy allows' {
		$R = Invoke-ResolveCo @('NPCoClash') 'NPPrim' @('Get-ClashThing')
		@($R.Loaded).Count | Should -Be 0
	}
	It 'removes a module again when the clash only shows after the import (the manifest exports everything)' {
		$R = Invoke-ResolveCo @('NPCoStar') 'NPPrim' @('Get-PrimThing')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPCoStar | Should -BeNullOrEmpty
		@($global:NP22Events | Where-Object { $_.Id -eq 4516 }).Count | Should -Be 1
	}
	It 'loads a co-consumer with no clash' {
		$R = Invoke-ResolveCo @('NPCoOk') 'NPPrim' @('Get-PrimThing')
		@($R.Loaded | ForEach-Object Name) | Should -Be @('NPCoOk')
	}
	It 'refuses a second co-consumer that exports a name an earlier one exports' {
		$null = New-Mod 'NPCoClash' @('Get-OkThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-OkThing') }"
		$R = Invoke-ResolveCo @('NPCoOk', 'NPCoClash') 'NPPrim' @()
		@($R.Loaded | ForEach-Object Name) | Should -Be @('NPCoOk')
	}
}

Describe 'Resolve-PipeCoConsumer: an identical shared function is allowed, anything else is refused' {
	BeforeEach { $global:NP22Events = [System.Collections.Generic.List[object]]::new(); Remove-TestModule; Remove-Module NPShPrim, NPShSame, NPShDiff, NPShCmd -Force -ErrorAction SilentlyContinue }
	AfterAll { Remove-Module NPShPrim, NPShSame, NPShDiff, NPShCmd -Force -ErrorAction SilentlyContinue }
	BeforeAll {
		# Modules whose shared helper has a fixed text, so two modules can carry the same definition.
		function New-ShMod {
			[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
			param([string]$Name, [string]$Helper, [string]$Body = "'shared'", [string]$Own = '')
			$Dir = Join-Path (Join-Path $Script:Plant $Name) '1.0'
			$null = New-Item -ItemType Directory -Path $Dir -Force
			$Own2 = if ($Own) { "function $Own { '$Name`:$Own' }" } else { '' }
			[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psm1"), "function $Helper { $Body }`r`n$Own2`r`nExport-ModuleMember -Function $Helper" + $(if ($Own) { ", $Own" } else { '' }))
			$Fn = if ($Own) { "'$Helper', '$Own'" } else { "'$Helper'" }
			[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psd1"), "@{ ModuleVersion = '1.0'; RootModule = '$Name.psm1'; FunctionsToExport = @($Fn) }")
			$Pol = "@{ Mode = 'Enforce'; AllowedFunctions = @($Fn) }"
			[System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.psd1'), $Pol)
			Join-Path $Dir "$Name.psd1"
		}
		$Script:ShPrimPath = New-ShMod 'NPShPrim' 'Get-SharedHelper'
		$null = New-ShMod 'NPShSame' 'Get-SharedHelper' -Own 'Get-SameOwn'
		$null = New-ShMod 'NPShDiff' 'Get-SharedHelper' -Body "'shareD'"
		$null = New-ShMod 'NPShCmd' 'Get-Culture'
	}
	It 'allows a co-consumer whose shared function is identical, and the primary''s copy stays the one that runs' {
		$null = Import-Module $Script:ShPrimPath -Force -Global
		$R = Invoke-ResolveCo @('NPShSame') 'NPShPrim' @('Get-SharedHelper')
		@($R.Loaded | ForEach-Object Name) | Should -Be @('NPShSame')
		(Get-Command Get-SharedHelper).ModuleName | Should -Be 'NPShPrim'
		(Get-Command Get-SameOwn).ModuleName | Should -Be 'NPShSame'
		@($global:NP22Events | Where-Object { $_.Id -eq 4516 }).Count | Should -Be 0
	}
	It 'refuses a shared function that differs by one character, names the command and gives both hashes (4516)' {
		$null = Import-Module $Script:ShPrimPath -Force -Global
		$R = Invoke-ResolveCo @('NPShDiff') 'NPShPrim' @('Get-SharedHelper')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPShDiff | Should -BeNullOrEmpty
		(Get-Command Get-SharedHelper).ModuleName | Should -Be 'NPShPrim'
		$E = @($global:NP22Events | Where-Object { $_.Id -eq 4516 })
		$E.Count | Should -Be 1
		$E[0].Text | Should -Match 'Get-SharedHelper differs'
		([regex]::Matches($E[0].Text, '[0-9A-F]{64}') | ForEach-Object Value | Sort-Object -Unique).Count | Should -Be 2
	}
	It 'refuses a clash with a cmdlet (no loaded module owns the name)' {
		$R = Invoke-ResolveCo @('NPShCmd') 'NPShPrim' @('Get-Culture')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPShCmd | Should -BeNullOrEmpty
		(Get-Command Get-Culture).CommandType | Should -Be 'Cmdlet'
		@($global:NP22Events | Where-Object { $_.Id -eq 4516 -and $_.Text -match 'cmdlet' }).Count | Should -Be 1
	}
}

Describe '0.22.1 follow-ups' {
	It 'RedactPattern bit 4 hides the whole display line instead of showing it unredacted' {
		Mock Send-ProgressInfo { } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) $Script:RunRedact @{ Option = 4; Command = $Script:CmdScript }
		$R.Result | Should -Be 'ok'
		Should -Invoke Send-ProgressInfo -ModuleName NamedPipe -ParameterFilter { $String -match 'hidden: RedactPattern.Command is no longer supported' }
		Should -Not -Invoke Send-ProgressInfo -ModuleName NamedPipe -ParameterFilter { $String -match 'Write-Output ok' }
	}
	It 'Get-PipeReservedCommandName throws instead of returning an empty list' {
		Mock Select-Object { throw 'boom' } -ModuleName NamedPipe
		{ InModuleScope NamedPipe { Get-PipeReservedCommandName -Policy @{ AllowedCommands = @('x') } } } | Should -Throw
	}
	It 'Format-PipePolicyInfo adds the script-text mode only when there is a script-text policy' {
		InModuleScope NamedPipe { Format-PipePolicyInfo -Policy @{ Mode = 'Audit' } -ScriptPolicy @{ Mode = 'Enforce' } } | Should -Match ';script=Enforce$'
		InModuleScope NamedPipe { Format-PipePolicyInfo -Policy @{ Mode = 'Audit' } } | Should -Not -Match 'script='
	}
	It 'Get-PipeRequestStatus -Policy reports ScriptMode' {
		Mock Invoke-PipeHealthCommand { if ($Command -eq 'POLICY') { 'POLICY:policy=file;mode=Audit;functions=1;commands=0;learn=no;co=;skipped=;script=Enforce' } else { 'STATUS:idle' } } -ModuleName NamedPipe
		(Get-PipeRequestStatus -PipeInfo ([PSCustomObject]@{}) -Policy).Policy.ScriptMode | Should -Be 'Enforce'
	}
	It 'Start-PipeSession warns about bit 4 and stops waiting when the server has gone (source check)' {
		$Text = Get-Content -LiteralPath (Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeSession.ps1') -Raw
		$Text | Should -Match 'RedactPattern\.Command \(bit 4\) is no longer supported'
		$Text | Should -Match 'has exited; the session is not usable'
		$Text | Should -Match 'did not answer within 10 seconds'
	}
	It 'the server loads no co-consumer when the reserved names cannot be listed (source check)' {
		$Text = Get-Content -LiteralPath (Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1') -Raw
		$Text | Should -Match 'If \(\$null -eq \$Private:Reserved\)'
	}
}
Describe 'Get-PipeReservedCommandName' {
	It 'lists the module exports and the commands the policy allows' {
		$M = [PSCustomObject]@{ ExportedCommands = @{ 'Get-A' = 1; 'Get-B' = 1 } }
		$R = InModuleScope NamedPipe -Parameters @{ M = $M } { Get-PipeReservedCommandName -Policy @{ AllowedCommands = @('Write-Output', 'get-a') } -Module $M }
		@($R | Sort-Object -Unique) | Should -Contain 'Write-Output'
		@($R) | Should -Contain 'Get-B'
	}
	It 'copes with nothing' {
		@(InModuleScope NamedPipe { Get-PipeReservedCommandName }).Count | Should -Be 0
	}
}

Describe 'Script-text policy is separate from the primary policy' {
	BeforeEach { $global:NP22Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe
		Remove-TestModule
		$null = New-Mod 'NPPrim' @('Get-PrimThing', 'Get-Unlisted') "@{ Mode = 'Audit'; AllowedFunctions = @('Get-PrimThing') }"
		$Script:Prim = Import-Module (Join-Path (Join-Path (Join-Path $Script:Plant 'NPPrim') '1.0') 'NPPrim.psd1') -Force -PassThru
		$Script:RunSrv = {
			param($Policy, $ScriptPolicy, $Type, $Request, $Module)
			Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $Policy; InfoDisplay = 0; PipeInfo = [ordered]@{ FrameId = 5 } })
			$Script:PipeConsumerModule = $Module
			$Script:PipeScriptPolicy = $ScriptPolicy
			$Script:PipeCoConsumers = @()
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Type = $Type
			$D.Request = $Request
			Get-SBResult -DataObject $D
		}
	}
	AfterAll { Remove-TestModule; InModuleScope NamedPipe { $Script:PipeScriptPolicy = $null } }
	It 'an Enforce script-text policy does not turn the primary''s Audit function calls into refusals' {
		$Primary = @{ Mode = 'Audit'; AllowedCommands = @(); AllowedFunctions = @('Get-PrimThing') }
		$Strict = @{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-PrimThing') }
		$R = & (Get-Module NamedPipe) $Script:RunSrv $Primary $Strict 'FunctionCall' 'Get-Unlisted' $Script:Prim
		[string]$R.Error | Should -BeNullOrEmpty
		$R.Result | Should -Be 'NPPrim:Get-Unlisted'
	}
	It 'script text is judged by the script-text policy (Enforce), not by the primary''s Audit' {
		$Primary = @{ Mode = 'Audit'; AllowedCommands = @(); AllowedFunctions = @('Get-PrimThing') }
		$Strict = @{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-PrimThing') }
		$R = & (Get-Module NamedPipe) $Script:RunSrv $Primary $Strict 'ScriptBlock' 'Get-Date' $Script:Prim
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
	}
	It 'without a separate script-text policy the primary policy judges script text as before' {
		$Primary = @{ Mode = 'Audit'; AllowedCommands = @(); AllowedFunctions = @('Get-PrimThing') }
		$R = & (Get-Module NamedPipe) $Script:RunSrv $Primary $null 'ScriptBlock' 'Get-Date' $Script:Prim
		[string]$R.Error | Should -BeNullOrEmpty
	}
}

Describe 'Loader and server source checks' {
	It 'the loader finds the manifest beside itself, not by the parent folder name' {
		$Text = Get-Content -LiteralPath (Join-Path $Script:ModulePath 'InitialiseModule.psm1') -Raw
		$Text | Should -Match "Join-Path -Path \`$ModuleScriptRoot -ChildPath 'NamedPipe\.psd1'"
	}
	It 'imports from a folder whose parent is not called NamedPipe (an extracted archive)' {
		$Dest = Join-Path $Script:Root 'extracted\pkg'
		$null = New-Item -ItemType Directory -Path $Dest -Force
		foreach ($Item in 'Functions', 'FunctionsLinux', 'FunctionsMacOS', 'FunctionsWindows', 'InitialiseModule.psm1', 'NamedPipe.psd1')
		{ Copy-Item -LiteralPath (Join-Path $Script:ModulePath $Item) -Destination $Dest -Recurse -Force }
		$Exe = (Get-Process -Id $PID).Path
		$Cmd = "try { Import-Module -Name '$(Join-Path $Dest 'NamedPipe.psd1')' -Force -ErrorAction Stop -WarningAction SilentlyContinue; 'OK ' + (Get-Command -Module NamedPipe).Count } catch { 'FAILED ' + `$_.Exception.Message }"
		$Out = (& $Exe -NoProfile -NonInteractive -Command $Cmd 2>&1 | ForEach-Object { "$_" }) -join "`n"
		$Out | Should -Match '^OK \d+'
	}
	It 'the elevated bootstrap honours AllowUntrustedModulePath only with the machine-wide registry value' {
		$Text = Get-Content -LiteralPath (Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1') -Raw
		$Text | Should -Match "HKEY_LOCAL_MACHINE\\SOFTWARE\\NamedPipe', 'AllowUntrustedModulePath'"
		$Text | Should -Match '\$Private:MachineAllowsUntrusted'
	}
	It 'the health pipe STOP is sent only to this process''s own listener' {
		$Text = Get-Content -LiteralPath (Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1') -Raw
		$Text | Should -Match 'Get-PipePeerProcessId -Pipe \$StopClient -Peer Server\) -ne \[uint32\]\$PID'
	}
	It 'the leftover HealthPipeTest.ps1 is gone' {
		Test-Path -LiteralPath (Join-Path $PSScriptRoot 'HealthPipeTest.ps1') | Should -BeFalse
	}
}

Describe 'Live server: co-consumer trust and fail-closed policy' -Tag 'Integration' {
	BeforeEach { $global:NP22Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Remove-TestModule
		$null = New-Mod 'NPCoLive' @('Get-LiveThing') "@{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-LiveThing') }"
		$null = New-Mod 'NPPolLive' @('Get-LivePrim', 'Get-LiveUnlisted') "@{ Mode = 'Audit'; AllowedCommands = @('Write-Output'); AllowedFunctions = @('Get-LivePrim'); CoConsumers = @('NPCoLive') }"
		$null = New-Mod 'NPNoPol' @('Get-NoPolThing')
		function Start-Live {
			[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that starts its own throwaway session.')]
			param([string]$Name, [hashtable]$Extra = @{})
			$Opts = @{ WindowStyle = 'Hidden'; ClientConnectTimeout = 30000; ModuleToLoad = @{ Name = $Name; Version = '1.0' } }
			foreach ($K in $Extra.Keys) { $Opts[$K] = $Extra[$K] }
			Start-PipeSession -MyParameters ([ordered]@{}) -Options $Opts
		}
		function Send-Live {
			param($Session, [string]$Type, [string]$Request, $Params = $null)
			$Srp = $Session.SendRequestParams
			$Srp.Type = $Type
			$Srp.DataObject.Parameters = $Params
			$Srp.DataObject = $Request | Send-Request @Srp
			$Srp.DataObject
		}
		function Stop-Live { [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that ends its own throwaway session.')] param($Session) try { $Srp = $Session.SendRequestParams; $Srp.Type = 'ExitPipe'; $null = $null | Send-Request @Srp } catch { Write-Warning ('exit request failed: {0}' -f $_.Exception.Message) } }
	}
	It 'an Enforce co-consumer does not make the primary''s own function calls Enforce, but script text is Enforce' {
		$S = Start-Live 'NPPolLive'
		try
		{
			(Send-Live $S 'FunctionCall' 'Get-LiveUnlisted').Result | Should -Be 'NPPolLive:Get-LiveUnlisted'
			(Send-Live $S 'FunctionCall' 'Get-LiveThing').Result | Should -Be 'NPCoLive:Get-LiveThing'
			[string](Send-Live $S 'ScriptBlock' 'Get-Date').Error | Should -Match 'blocked by pipe request policy'
			(Test-PipeSession -PipeInfo $S.ServerClientParams) | Should -BeTrue
		}
		finally { Stop-Live $S }
	}
	It 'a session that requires the policy file refuses every request when the file is missing' {
		$S = Start-Live 'NPNoPol' @{ RequestPolicy = @{ RequirePolicyFile = $true } }
		try
		{
			[string](Send-Live $S 'ScriptBlock' 'Write-Output 1').Error | Should -Match 'blocked by pipe request policy'
			[string](Send-Live $S 'FunctionCall' 'Get-NoPolThing').Error | Should -Match 'blocked by pipe request policy'
		}
		finally { Stop-Live $S }
	}
	It 'without the option the same module still runs (today''s behaviour)' {
		$S = Start-Live 'NPNoPol'
		try { (Send-Live $S 'FunctionCall' 'Get-NoPolThing').Result | Should -Be 'NPNoPol:Get-NoPolThing' }
		finally { Stop-Live $S }
	}
}
