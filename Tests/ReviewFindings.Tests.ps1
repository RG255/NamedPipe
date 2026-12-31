#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for the repo review findings 9-12: common parameters in requests, a reply that cannot be serialized, the session
    secret of an elevated server, and falsy Data in script text.

    .DESCRIPTION
    Imports the SOURCE tree of this version. Write-MyCatchAudit and the Event Log writer are mocked, ProgramData and APPDATA are
    throwaway, nothing here elevates, and the one test that starts a process runs it with a time limit.

    Run with: Invoke-Pester -Path .\ReviewFindings.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	Mock Write-PipeEventLogEntry { } -ModuleName NamedPipe

	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np022f-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'ProgramData') -Force
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'AppData') -Force
	$Script:SavedEnv = @{ ProgramData = $env:ProgramData; APPDATA = $env:APPDATA }
	$env:ProgramData = Join-Path $Script:Root 'ProgramData'
	$env:APPDATA = Join-Path $Script:Root 'AppData'

	# A throwaway module with the given source, imported globally so the server-side lookups find its functions.
	function Import-TestModule {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates and imports a throwaway module.')]
		param([string]$Name, [string]$Source, [string[]]$Export)
		$Dir = Join-Path (Join-Path $Script:Root $Name) '1.0'
		$null = New-Item -ItemType Directory -Path $Dir -Force
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psm1"), ($Source + "`r`nExport-ModuleMember -Function " + ($Export -join ', ')))
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psd1"), ("@{{ ModuleVersion = '1.0'; RootModule = '{0}.psm1'; FunctionsToExport = @({1}) }}" -f $Name, (($Export | ForEach-Object { "'$_'" }) -join ', ')))
		Import-Module (Join-Path $Dir "$Name.psd1") -Force -Global -PassThru
	}
}

AfterAll {
	$env:ProgramData = $Script:SavedEnv.ProgramData
	$env:APPDATA = $Script:SavedEnv.APPDATA
	Remove-Module NPRev9, NPRev12 -Force -ErrorAction SilentlyContinue
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Finding 9: common parameters' {
	BeforeAll {
		$Src = @(
			'function Get-WriteErr { [CmdletBinding()] param([string]$Verb, [string]$Text) Write-Error ''bad thing''; ''after'' }'
			'function Get-OwnAbbrev { [CmdletBinding()] param([string]$Info, [string]$Out) "$Info$Out" }'
			'function Get-ThrowErr { [CmdletBinding()] param() throw ''thrown''; ''after'' }'
		) -join "`r`n"
		$Script:Rev9 = Import-TestModule 'NPRev9' $Src @('Get-WriteErr', 'Get-ThrowErr', 'Get-OwnAbbrev')
		$Script:Run9 = {
			param($Type, $Request, $Params, $Policy, $Mod)
			Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $Policy; InfoDisplay = 0; PipeInfo = [ordered]@{ FrameId = 5 } })
			$Script:PipeConsumerModule = $Mod
			$Script:PipeScriptPolicy = $null
			$Script:PipeCoConsumers = @()
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Type = $Type
			$D.Request = $Request
			$D.Parameters = $Params
			Get-SBResult -DataObject $D
		}
		$Script:Pol9 = @{ Mode = 'Enforce'; AllowedCommands = @('Get-WriteErr', 'Get-ThrowErr'); AllowedFunctions = @('Get-WriteErr', 'Get-ThrowErr') }
	}
	AfterAll { InModuleScope NamedPipe { $Script:PipeConsumerModule = $null } }

	It 'function call: ErrorAction = <V> is <Expect>' -ForEach @(
		@{ V = 'Stop'; Expect = 'accepted' }, @{ V = 'stop'; Expect = 'accepted' }, @{ V = [int][System.Management.Automation.ActionPreference]::Stop; Expect = 'accepted' }, @{ V = [System.Management.Automation.ActionPreference]::Stop; Expect = 'accepted' }, @{ V = [int][System.Management.Automation.ActionPreference]::SilentlyContinue; Expect = 'refused' }, @{ V = [int][System.Management.Automation.ActionPreference]::Continue; Expect = 'refused' }, @{ V = [int][System.Management.Automation.ActionPreference]::Inquire; Expect = 'refused' }, @{ V = 4; Expect = 'refused' },
		@{ V = 'SilentlyContinue'; Expect = 'refused' }, @{ V = 'Ignore'; Expect = 'refused' }, @{ V = 'Continue'; Expect = 'refused' }, @{ V = $null; Expect = 'refused' }
	) {
		$R = InModuleScope NamedPipe -Parameters @{ V = $V; M = $Script:Rev9 } { $Script:PipeConsumerModule = $M; Resolve-PipeFunctionCall -Name 'Get-WriteErr' -Parameters @{ ErrorAction = $V } -Policy @{ Mode = 'Audit'; AllowedFunctions = @('Get-WriteErr') } }
		If ($Expect -eq 'accepted') { $R.Allowed | Should -BeTrue }
		Else { $R.Allowed | Should -BeFalse; $R.Reason | Should -Match 'common parameter' }
	}
	It 'function call: <K> is refused' -ForEach @(
		@{ K = 'Debug' }, @{ K = 'WarningAction' }, @{ K = 'InformationAction' }, @{ K = 'ProgressAction' }, @{ K = 'ErrorVariable' }, @{ K = 'WarningVariable' },
		@{ K = 'OutVariable' }, @{ K = 'OutBuffer' }, @{ K = 'PipelineVariable' }, @{ K = 'InformationVariable' }
	) {
		$R = InModuleScope NamedPipe -Parameters @{ K = $K; M = $Script:Rev9 } { $Script:PipeConsumerModule = $M; Resolve-PipeFunctionCall -Name 'Get-WriteErr' -Parameters @{ $K = 'x' } -Policy @{ Mode = 'Audit'; AllowedFunctions = @('Get-WriteErr') } }
		$R.Allowed | Should -BeFalse
		$R.Reason | Should -Match 'common parameter'
	}
	It 'function call: a declared parameter named like an abbreviation of a common one is not refused' {
		$R = InModuleScope NamedPipe -Parameters @{ M = $Script:Rev9 } { $Script:PipeConsumerModule = $M; Resolve-PipeFunctionCall -Name 'Get-OwnAbbrev' -Parameters @{ Info = 'a'; Out = 'b' } -Policy @{ Mode = 'Enforce'; AllowedFunctions = @('Get-OwnAbbrev') } }
		$R.Allowed | Should -BeTrue
	}
	It 'function call: Verbose is accepted' {
		(InModuleScope NamedPipe -Parameters @{ M = $Script:Rev9 } { $Script:PipeConsumerModule = $M; Resolve-PipeFunctionCall -Name 'Get-WriteErr' -Parameters @{ Verbose = $true } -Policy @{ Mode = 'Audit'; AllowedFunctions = @('Get-WriteErr') } }).Allowed | Should -BeTrue
	}
	It 'every name PowerShell lists as a common parameter is classified (only Verbose and ErrorAction Stop pass)' {
		ForEach ($N in (@([System.Management.Automation.PSCmdlet]::CommonParameters) + @('ProgressAction') | Select-Object -Unique))
		{
			$Kind = InModuleScope NamedPipe -Parameters @{ N = $N } { Resolve-PipeCommonParameter -Name $N }
			$Kind | Should -Be $N
			$Pass = InModuleScope NamedPipe -Parameters @{ N = $N } { Test-PipeCommonParameterValue -Name $N -Value 'Stop' }
			If ($N -in 'Verbose', 'ErrorAction') { $Pass | Should -BeTrue } Else { $Pass | Should -BeFalse -Because $N }
		}
	}
	It 'end to end (<F>): plain and Stop give an error, SilentlyContinue is refused and the function does not run' -ForEach @(@{ F = 'Get-WriteErr' }, @{ F = 'Get-ThrowErr' }) {
		$Plain = & (Get-Module NamedPipe) $Script:Run9 'FunctionCall' $F $null $Script:Pol9 $Script:Rev9
		[string]$Plain.Error | Should -Not -BeNullOrEmpty
		$Stop = & (Get-Module NamedPipe) $Script:Run9 'FunctionCall' $F @{ ErrorAction = 'Stop' } $Script:Pol9 $Script:Rev9
		[string]$Stop.Error | Should -Not -BeNullOrEmpty
		$Quiet = & (Get-Module NamedPipe) $Script:Run9 'FunctionCall' $F @{ ErrorAction = 'SilentlyContinue' } $Script:Pol9 $Script:Rev9
		[string]$Quiet.Error | Should -Match 'common parameter'
		$Quiet.Result | Should -BeNullOrEmpty
	}
	It 'the refusal also holds in Audit mode (a malformed request is refused whatever the Mode)' {
		$Audit = @{ Mode = 'Audit'; AllowedCommands = @('Get-WriteErr'); AllowedFunctions = @('Get-WriteErr') }
		$R = & (Get-Module NamedPipe) $Script:Run9 'FunctionCall' 'Get-WriteErr' @{ ErrorAction = 'SilentlyContinue' } $Audit $Script:Rev9
		[string]$R.Error | Should -Match 'common parameter'
	}
	It 'script text: <Text> is refused' -ForEach @(
		@{ Text = 'Get-WriteErr -ErrorAction SilentlyContinue' }, @{ Text = 'Get-WriteErr -ea SilentlyContinue' }, @{ Text = 'Get-WriteErr -ea:SilentlyContinue' },
		@{ Text = 'Get-WriteErr -ErrorAction:Ignore' }, @{ Text = 'Get-WriteErr -ErrorAction Continue' }, @{ Text = 'Get-WriteErr -ErrorAction $x' }, @{ Text = 'Get-WriteErr -ErrorAction' },
		@{ Text = 'Get-WriteErr -ErrorA Continue' }, @{ Text = 'Get-WriteErr -Debug' }, @{ Text = 'Get-WriteErr -db' }, @{ Text = 'Get-WriteErr -WarningAction Stop' },
		@{ Text = 'Get-WriteErr -wa Stop' }, @{ Text = 'Get-WriteErr -ov x' }, @{ Text = 'Get-WriteErr -OutVariable x' }, @{ Text = 'Get-WriteErr -ev e' },
		@{ Text = 'Get-WriteErr -pv p' }, @{ Text = 'Get-WriteErr -ob 5' }, @{ Text = 'Get-WriteErr -Err Stop' }, @{ Text = 'Get-WriteErr -ProgressAction Ignore' },
		@{ Text = 'Get-WriteErr @h' }
	) {
		$R = InModuleScope NamedPipe -Parameters @{ T = $Text } { Test-RequestPolicy -Request $T -Policy @{ AllowedCommands = @('Get-WriteErr') } }
		$R.Allowed | Should -BeFalse
	}
	It 'script text: <Text> is allowed' -ForEach @(
		@{ Text = 'Get-WriteErr -ErrorAction Stop' }, @{ Text = 'Get-WriteErr -ea Stop' }, @{ Text = 'Get-WriteErr -ea:Stop' }, @{ Text = 'Get-WriteErr -ErrorAction ''stop''' },
		@{ Text = 'Get-WriteErr -Verbose' }, @{ Text = 'Get-WriteErr -vb' }, @{ Text = 'Get-WriteErr -Text hello' }, @{ Text = 'Get-WriteErr -Verb x' }
	) {
		$R = InModuleScope NamedPipe -Parameters @{ T = $Text } { Test-RequestPolicy -Request $T -Policy @{ AllowedCommands = @('Get-WriteErr') } }
		$R.Allowed | Should -BeTrue -Because $R.Reason
	}
}

Describe 'Finding 10: a reply that cannot be serialized' {
	BeforeAll {
		$Script:Pipe10 = {
			param([string]$Mode)
			$Name = 'np22t-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
			$Srv = [System.IO.Pipes.NamedPipeServerStream]::new($Name, 'InOut', 1, 'Byte', 'Asynchronous')
			$Cli = [System.IO.Pipes.NamedPipeClientStream]::new('.', $Name, 'InOut', 'Asynchronous')
			$Wait = $Srv.WaitForConnectionAsync()
			$Cli.Connect(5000)
			$null = $Wait.Wait(5000)
			$Writer = [System.IO.StreamWriter]::new($Srv)
			$Writer.AutoFlush = $true
			$PipeInfo = [ordered]@{ InfoDisplay = 0; ChunkSize = 0; Depth = 4; MaxMessageSize = 0; FrameKey = 'k'; FrameId = 5; Writer = $Writer; Pipe = $Srv }
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.ServerPID = $PID
			$D.Result = 'x'
			If ($Mode -eq 'progress') { $D.ProgressInfo = 'working' }
			$Reader = [System.IO.StreamReader]::new($Cli)
			$Task = $Reader.ReadLineAsync()
			$null = Send-Data -DataObject $D -PipeInfo $PipeInfo
			$Done = $Task.Wait(5000)
			$Line = $null
			If ($Done) { $Line = $Task.Result }
			$Connected = $Srv.IsConnected
			$Cli.Dispose()
			$Srv.Dispose()
			[pscustomobject]@{ Done = $Done; Line = $Line; Connected = $Connected }
		}
	}
	AfterAll { Remove-Variable NP22Calls, NP22Frames -Scope Global -ErrorAction SilentlyContinue }

	It 'sends a short error reply in place of the result (the client does not wait)' {
		Mock ConvertTo-PipeFrame { 'FRAME:' + $Payload } -ModuleName NamedPipe
		$global:NP22Calls = 0
		Mock ConvertTo-Serial { $global:NP22Calls++; If ($global:NP22Calls -eq 1) { throw 'cannot serialize' }; 'SHORTREPLY' } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) $Script:Pipe10 'final'
		$R.Done | Should -BeTrue
		$R.Line | Should -Be 'FRAME:SHORTREPLY'
	}
	It 'closes the connection when the error reply cannot be serialized either (the client sees the end of the stream)' {
		Mock ConvertTo-PipeFrame { 'FRAME:' + $Payload } -ModuleName NamedPipe
		Mock ConvertTo-Serial { throw 'cannot serialize' } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) $Script:Pipe10 'final'
		$R.Done | Should -BeTrue
		$R.Line | Should -BeNullOrEmpty
		$R.Connected | Should -BeFalse
	}
	It 'a failed progress message writes nothing and does not close the connection' {
		Mock ConvertTo-PipeFrame { 'FRAME:' + $Payload } -ModuleName NamedPipe
		Mock ConvertTo-Serial { throw 'cannot serialize' } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) $Script:Pipe10 'progress'
		$R.Done | Should -BeFalse
		$R.Connected | Should -BeTrue
	}
	It 'closes the connection when part of the reply was already written' {
		Mock ConvertTo-Serial { , @([pscustomobject]@{ IsChunked = $true; TotalLength = 10 }, [pscustomobject]@{ IsChunked = $true; TotalLength = 10 }) } -ModuleName NamedPipe
		$global:NP22Frames = 0
		Mock ConvertTo-PipeFrame { $global:NP22Frames++; If ($global:NP22Frames -gt 1) { throw 'second chunk fails' }; 'FRAME:chunk1' } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) $Script:Pipe10 'final'
		$R.Done | Should -BeTrue
		$R.Connected | Should -BeFalse
	}
}

Describe 'Finding 12: falsy Data reaches script text' {
	BeforeAll {
		$null = Import-TestModule 'NPRev12' 'function Get-NPDataEcho { param($Data) @{ Seen = $Data; IsNull = ($null -eq $Data) } }' @('Get-NPDataEcho')
		$Script:Run12 = {
			param($Data)
			Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $null; InfoDisplay = 0; PipeInfo = [ordered]@{ FrameId = 5 } })
			$Script:PipeScriptPolicy = $null
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Request = 'Get-NPDataEcho'
			$D.Data = $Data
			Get-SBResult -DataObject $D
		}
	}
	It 'passes Data = <Name> to the request' -ForEach @(@{ Name = '0'; V = 0 }, @{ Name = '$false'; V = $false }, @{ Name = 'empty string'; V = '' }) {
		$R = & (Get-Module NamedPipe) $Script:Run12 $V
		[string]$R.Error | Should -BeNullOrEmpty
		$R.Result.IsNull | Should -BeFalse
		$R.Result.Seen | Should -Be $V
	}
	It 'passes nothing when Data is $null' {
		$R = & (Get-Module NamedPipe) $Script:Run12 $null
		$R.Result.IsNull | Should -BeTrue
	}
}

Describe 'Finding 11: the session secret stays off the command line when the client is already elevated' {
	It 'leaves the nonce off the spawn command line' {
		$Copy = Join-Path $Script:Root 'f11\NamedPipe\0.22'
		$null = New-Item -ItemType Directory -Path $Copy -Force
		Get-ChildItem -LiteralPath $Script:ModulePath -Exclude '.git', 'Tests', 'Examples' | Copy-Item -Destination $Copy -Recurse -Force
		# The copy believes the client is elevated; the spawn itself is a function that only records the argument string.
		$Vars = Join-Path $Copy 'Functions\DefineVariables.ps1'
		$Text = [System.IO.File]::ReadAllText($Vars)
		$Old = '([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]''Administrator'')'
		$Text.Contains($Old) | Should -BeTrue
		[System.IO.File]::WriteAllText($Vars, $Text.Replace($Old, '$true'), [System.Text.UTF8Encoding]::new($true))
		$Out = Join-Path $Script:Root 'f11-args.txt'
		$Child = Join-Path $Script:Root 'f11-child.ps1'
		$Lines = @(
			"`$ErrorActionPreference = 'Stop'"
			"Import-Module '$(Join-Path $Copy 'NamedPipe.psd1')' -Force -WarningAction SilentlyContinue"
			'& (Get-Module NamedPipe) {'
			"	function Start-Process { param(`$FilePath, `$Passthru, `$WindowStyle, `$wait, `$Verb, `$Argumentlist) Set-Content -LiteralPath '$Out' -Value `$Argumentlist; [pscustomobject]@{ Id = 4 } }"
			"	`$S = Set-ObjectParameterSet -Server -Dataset 'ServerClientParams' -MyParameters ([pscustomobject]@{ WindowStyle = 'Hidden'; AllowUntrustedModulePath = `$true })"
			'	$null = Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $S -Encoding Utf8)'
			'}'
		)
		[System.IO.File]::WriteAllLines($Child, $Lines)
		$Exe = (Get-Process -Id $PID).Path
		$P = Start-Process -FilePath $Exe -ArgumentList @('-NoProfile', '-NonInteractive', '-File', $Child) -PassThru -WindowStyle Hidden
		If (-not $P.WaitForExit(90000)) { Stop-Process -Id $P.Id -Force; throw 'the child did not finish' }
		Test-Path -LiteralPath $Out | Should -BeTrue
		$Arg = [System.IO.File]::ReadAllText($Out)
		$Serial = ([regex]::Match($Arg, '-SerialData (.+)$', 'Singleline')).Groups[1].Value.Trim()
		$Params = InModuleScope NamedPipe -Parameters @{ S = $Serial } { ConvertFrom-Serial -Text $S }
		$Params.NonceViaPipe | Should -BeTrue
		[string]$Params.Nonce | Should -BeNullOrEmpty
		[int]$Params.ExpectedClientPid | Should -BeGreaterThan 0
	}
}
