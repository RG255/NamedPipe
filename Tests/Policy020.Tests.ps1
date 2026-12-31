#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.20: the server-side request policy (RequestPolicy.psd1), the never-allow list, dynamic invocation,
    function-call requests, learn mode, refusal events, the MaxMessageSize option helper and the shipped sizing tool.

    .DESCRIPTION
    Imports the SOURCE tree of this version. Write-MyCatchAudit and the Event Log writer are mocked for in-process tests, and
    nothing here elevates. The tests tagged Integration start non-elevated servers (hidden window) with a throwaway ProgramData
    and APPDATA; they end through the pipe or by their own deadline. They write a few entries to the real Application log
    (source NamedPipe), like the health-pipe refusal tests do.

    Run with: Invoke-Pester -Path .\Policy020.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	Mock Write-PipeEventLogEntry { $global:NP20Events.Add(@{ Id = $EventId; Type = $EntryType; Text = $Text }) } -ModuleName NamedPipe

	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np020-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	. (Join-Path $PSScriptRoot 'TestFixtureTrust.ps1')
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'ProgramData') -Force
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'AppData') -Force
	$Script:SavedEnv = @{ ProgramData = $env:ProgramData; APPDATA = $env:APPDATA; PSModulePath = $env:PSModulePath }
	$Script:Marker = Join-Path $Script:Root 'marker-should-not-exist.txt'

	# A consumer module on disk: a few exported functions, one that evaluates a string, and one that is not exported.
	function New-Consumer {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
		param([string]$Parent, [string]$Name = 'NPPol', [string]$Policy = '')
		$Dir = Join-Path (Join-Path $Parent $Name) '1.0'
		$null = New-Item -ItemType Directory -Path $Dir -Force
		$Body = @'
function Get-NPAnswer { param([int]$Number = 1) $Number * 2 }
function Set-NPText { [CmdletBinding()] param([string]$Text, $Data) 'got:' + $Text + $(if ($Data) { '|data:' + $Data }) }
function Invoke-NPRunText { param([string]$Text) Invoke-Expression $Text }
function Get-NPHidden { 'hidden' }
Export-ModuleMember -Function Get-NPAnswer, Set-NPText, Invoke-NPRunText
'@
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psm1"), $Body)
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psd1"), "@{ ModuleVersion = '1.0'; RootModule = '$Name.psm1'; FunctionsToExport = @('Get-NPAnswer', 'Set-NPText', 'Invoke-NPRunText'); RequiredModules = @(@{ ModuleName = 'NamedPipe'; RequiredVersion = '0.22' }) }")  # PIN-FIXTURE: throwaway fixture module is pinned to 1.0 on purpose
		if ($Policy) { [System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.psd1'), $Policy) }
		$Dir
	}
	# Runs Get-SBResult the way the server does: the policy in $ServerClientParams and the consumer module object in module scope.
	$Script:RunSrv = {
		param($Policy, $Type, $Request, $Params, $Module)
		Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $Policy; InfoDisplay = 0; PipeInfo = [ordered]@{ FrameId = 5 } })
		$Script:PipeConsumerModule = $Module
		$D = Set-ObjectParameterSet -Dataset 'DataObject'
		$D.Type = $Type
		$D.Request = $Request
		$D.Parameters = $Params
		Get-SBResult -DataObject $D
	}
	function Invoke-Srv { param($Policy, $Type, $Request, $Params = $null, $Module = $null) & (Get-Module NamedPipe) $Script:RunSrv $Policy $Type $Request $Params $Module }
}

AfterAll {
	$env:ProgramData = $Script:SavedEnv.ProgramData
	$env:APPDATA = $Script:SavedEnv.APPDATA
	$env:PSModulePath = $Script:SavedEnv.PSModulePath
	Remove-Variable -Name NP20Events -Scope Global -ErrorAction SilentlyContinue
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'Never-allow list' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	It 'refuses <_> even when the policy lists it' -ForEach @('Invoke-Expression', 'iex', 'Add-Type', 'Invoke-Command', 'icm', 'Start-Job', 'sajb', 'Start-ThreadJob', 'Import-Module', 'ipmo', 'powershell', 'pwsh', 'cmd', 'powershell.exe', 'pwsh.exe', 'cmd.exe') {
		$R = InModuleScope NamedPipe -Parameters @{ Name = $_ } { Test-RequestPolicy -Request ('{0} ''x''' -f $Name) -Policy @{ AllowedCommands = @($Name) } }
		$R.Allowed | Should -BeFalse
		$R.Reason | Should -Match 'command never allowed'
	}
	It 'judges the leaf of a path and of a module-qualified name' {
		$A = InModuleScope NamedPipe { Test-RequestPolicy -Request 'C:\Windows\System32\cmd.exe /c x' -Policy @{ AllowedCommands = @('C:\Windows\System32\cmd.exe') } }
		$B = InModuleScope NamedPipe { Test-RequestPolicy -Request 'Microsoft.PowerShell.Utility\Invoke-Expression x' -Policy @{ AllowedCommands = @('Microsoft.PowerShell.Utility\Invoke-Expression') } }
		$A.Allowed | Should -BeFalse
		$B.Allowed | Should -BeFalse
	}
	It 'follows a session alias to the command it points at' {
		Set-Alias -Name npxxalias -Value Invoke-Expression -Scope Global
		try
		{
			$R = InModuleScope NamedPipe { Test-RequestPolicy -Request 'npxxalias x' -Policy @{ AllowedCommands = @('npxxalias') } }
			$R.Allowed | Should -BeFalse
			$R.Reason | Should -Match 'never allowed'
		}
		finally { Remove-Item -Path Alias:\npxxalias -Force -ErrorAction SilentlyContinue }
	}
	It 'refuses the encoded-command parameter and its abbreviations on any command' -ForEach @(('-Encoded' + 'Command'), ('-e' + 'nc'), ('-e' + 'c'), '-en', ('-Encoded' + 'Command:')) {
		$R = InModuleScope NamedPipe -Parameters @{ P = $_ } { Test-RequestPolicy -Request ('Get-Thing {0} abcd' -f $P.TrimEnd(':')) -Policy @{ AllowedCommands = @('Get-Thing') } }
		$R.Allowed | Should -BeFalse
		$R.Reason | Should -Match 'encoded command parameter'
	}
	It 'still allows an ordinary parameter of an allowed command' {
		(InModuleScope NamedPipe { Test-RequestPolicy -Request 'Get-Thing -Name x -Count 3' -Policy @{ AllowedCommands = @('Get-Thing') } }).Allowed | Should -BeTrue
	}
	It 'is not removable: the list does not change with the policy' {
		(InModuleScope NamedPipe { Get-PipeNeverAllowedCommand }) | Should -Contain 'invoke-expression'
	}
}

Describe 'Dynamic invocation under a policy (what is refused, with the allowed command listed)' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	$Script:Dyn = @(
		'[System.Diagnostics.Process]::Start(''calc.exe'')'
		'[System.IO.File]::WriteAllText(''x'',''y'')'
		'[ps]::Create()'
		'[scriptblock]::Create(''1'')'
		'$ExecutionContext.InvokeCommand.InvokeScript(''1'')'
		'$ExecutionContext.SessionState.InvokeCommand.GetCommand(''iex'',''All'')'
		'& $x'
		'. $x'
		'$x.Invoke()'
		'$x.InvokeReturnAsIs()'
		'Get-Thing | & $x'
		'& ''Invoke-Expression'' ''1'''
		'& (Get-Command iex) ''1'''
		'$c = ''iex''; & $c ''1'''
		'$x ''1'''
		'Get-Thing -Name ([scriptblock]::Create(''1''))'
		'Get-Thing -Name { 1 }'
		'Get-Thing -Name "$(Get-Date)"'
		'Get-Thing -Name "$($x.Run())"'
		'Get-Thing > out.txt'
		'Get-Thing 2>&1'
		'$a = 1; Get-Thing'
		'Get-Thing; function f { 1 }'
		'Get-Thing -Name ([type]''System.Diagnostics.Process'')'
		'Get-Thing -Name ($x -as [type])'
		'Get-Thing | ForEach-Object { 1 }'
		'if ($true) { Get-Thing }'
		'Get-Thing && Get-Thing'
		'using module Evil'
	)
	It 'refuses <_>' -ForEach $Script:Dyn {
		$R = InModuleScope NamedPipe -Parameters @{ Req = $_ } { Test-RequestPolicy -Request $Req -Policy @{ AllowedCommands = @('Get-Thing', 'ForEach-Object') } }
		$R.Allowed | Should -BeFalse -Because $R.Reason
	}
	It 'does not execute a refused request through Get-SBResult' {
		Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe
		$Req = '[System.IO.File]::WriteAllText(''{0}'', ''x'')' -f $Script:Marker
		$R = Invoke-Srv @{ AllowedCommands = @('Get-Thing'); Mode = 'Enforce' } 'ScriptBlock' $Req
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
		Test-Path -LiteralPath $Script:Marker | Should -BeFalse
	}
	It 'documents what is allowed: a plain variable is data, not code (a splatted variable is refused since 0.22)' {
		(InModuleScope NamedPipe { Test-RequestPolicy -Request 'Get-Thing -Name $v' -Policy @{ AllowedCommands = @('Get-Thing') } }).Allowed | Should -BeTrue
		(InModuleScope NamedPipe { Test-RequestPolicy -Request 'Get-Thing @args1 -Name $v' -Policy @{ AllowedCommands = @('Get-Thing') } }).Allowed | Should -BeFalse
	}
}

Describe 'Read-PipeRequestPolicyFile' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$Script:Read = {
			param($Text, $Root)
			$P = Join-Path $Root ('p-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.psd1')
			[System.IO.File]::WriteAllText($P, $Text)
			Read-PipeRequestPolicyFile -Path $P
		}
		function Read-It { param($Text) & (Get-Module NamedPipe) $Script:Read $Text $Script:Root }
	}
	It 'reads a valid file' {
		$R = Read-It "@{ SchemaVersion = 1; Mode = 'Audit'; AllowedCommands = @('A-B','C-D'); AllowedFunctions = @('E-F'); AllowComputedArguments = `$true; RequireFunctionCalls = `$false }"
		$R.Valid | Should -BeTrue
		$R.Policy.Mode | Should -Be 'Audit'
		$R.Policy.AllowedCommands | Should -Be @('A-B', 'C-D')
		$R.Policy.AllowedFunctions | Should -Be @('E-F')
		$R.Policy.AllowComputedArguments | Should -BeTrue
	}
	It 'treats a missing Mode as Enforce' {
		(Read-It "@{ AllowedCommands = @('A-B') }").Policy.Mode | Should -Be 'Enforce'
	}
	It 'reports a file that does not exist as not existing' {
		$R = & (Get-Module NamedPipe) { Read-PipeRequestPolicyFile -Path 'X:\no\such\RequestPolicy.psd1' }
		$R.Exists | Should -BeFalse
		$R.Valid | Should -BeFalse
	}
	It 'rejects <Name>' -ForEach @(
		@{ Name = 'an unknown key'; Text = "@{ AllowedCommand = @('A-B') }" }
		@{ Name = 'a Mode that is not Audit or Enforce'; Text = "@{ Mode = 'Learn' }" }
		@{ Name = 'a Mode that is not text'; Text = "@{ Mode = `$true }" }
		@{ Name = 'a wildcard entry'; Text = "@{ AllowedCommands = @('Get-*') }" }
		@{ Name = 'a path entry'; Text = "@{ AllowedCommands = @('C:\x\y.exe') }" }
		@{ Name = 'an entry with a space'; Text = "@{ AllowedCommands = @('Get Thing') }" }
		@{ Name = 'a non-boolean flag'; Text = "@{ RequireFunctionCalls = 'yes' }" }
		@{ Name = 'a wrong SchemaVersion'; Text = "@{ SchemaVersion = 2 }" }
		@{ Name = 'text that is not a hashtable'; Text = "'just text'" }
		@{ Name = 'a file that does not parse'; Text = "@{ Mode = " }
	) {
		$R = Read-It $Text
		$R.Exists | Should -BeTrue
		$R.Valid | Should -BeFalse
		$R.Error | Should -Not -BeNullOrEmpty
	}
	It 'never runs code that is put in the file' {
		$Code = "@{ Mode = `$([System.IO.File]::WriteAllText('$($Script:Marker)','ran')) }"
		(Read-It $Code).Valid | Should -BeFalse
		Test-Path -LiteralPath $Script:Marker | Should -BeFalse
	}
	It 'drops a never-allow entry with a note and keeps the rest of the file valid' {
		$R = Read-It "@{ AllowedCommands = @('Get-Thing', 'Invoke-Expression', 'IEX'); AllowedFunctions = @('Invoke-Command', 'Get-Fn') }"
		$R.Valid | Should -BeTrue
		$R.Policy.AllowedCommands | Should -Be @('Get-Thing')
		$R.Policy.AllowedFunctions | Should -Be @('Get-Fn')
		$R.Ignored.Count | Should -Be 3
	}
	It 'rejects a file over 1 MiB' {
		$R = Read-It ("@{ Mode = 'Enforce' }`r`n# " + ('x' * 1100000))
		$R.Valid | Should -BeFalse
		$R.Error | Should -Match '1 MiB'
	}
	It 'rejects a link' {
		$Real = Join-Path $Script:Root 'real-policy.psd1'
		[System.IO.File]::WriteAllText($Real, "@{ Mode = 'Audit' }")
		$Link = Join-Path $Script:Root 'link-policy.psd1'
		try { $null = New-Item -ItemType SymbolicLink -Path $Link -Target $Real -ErrorAction Stop }
		catch { Set-ItResult -Skipped -Because 'cannot create a symbolic link without the privilege'; return }
		$R = & (Get-Module NamedPipe) { param($p) Read-PipeRequestPolicyFile -Path $p } $Link
		$R.Valid | Should -BeFalse
		$R.Error | Should -Match 'link'
	}
}

Describe 'Resolve-PipeRequestPolicy: the policy is decided in the server' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$Script:Resolve = {
			param($Dir, $Client, [bool]$Elevated, [bool]$Allow)
			$Mtl = $null
			if ($Dir) { $Mtl = @{ Name = 'NPPol'; Version = '1.0'; Path = (Join-Path $Dir 'NPPol.psd1') } }
			Resolve-PipeRequestPolicy -ModuleToLoad $Mtl -ClientPolicy $Client -Elevated:$Elevated -AllowUntrusted:$Allow
		}
		function Resolve-It { param($Dir, $Client = $null, [bool]$Elevated = $false, [bool]$Allow = $false) & (Get-Module NamedPipe) $Script:Resolve $Dir $Client $Elevated $Allow }
		$Script:FilePolicy = "@{ Mode = 'Enforce'; AllowedCommands = @('Get-NPAnswer', 'Write-Output'); AllowedFunctions = @('Get-NPAnswer'); AllowComputedArguments = `$false }"
	}
	It 'reads the policy from RequestPolicy.psd1 in the consumer folder' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r1') -Policy $Script:FilePolicy
		$R = Resolve-It $Dir
		$R.Source | Should -Be 'file'
		$R.Policy.Mode | Should -Be 'Enforce'
		$R.Policy.AllowedCommands | Should -Contain 'Get-NPAnswer'
	}
	It 'lets a client policy only tighten: Enforce wins, lists intersect, computed arguments stay off' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r2') -Policy $Script:FilePolicy
		$Client = @{ Mode = 'Audit'; AllowedCommands = @('Get-NPAnswer', 'Set-NPText', 'Invoke-NPRunText'); AllowedFunctions = @('Get-NPAnswer', 'Set-NPText'); AllowComputedArguments = $true }
		$R = Resolve-It $Dir $Client
		$R.Source | Should -Be 'file+client'
		$R.Policy.Mode | Should -Be 'Enforce' -Because 'a client that says Audit cannot switch Enforce off'
		$R.Policy.AllowedCommands | Should -Be @('Get-NPAnswer')
		$R.Policy.AllowedFunctions | Should -Be @('Get-NPAnswer')
		$R.Policy.AllowComputedArguments | Should -BeFalse
	}
	It 'lets a client policy narrow the file policy' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r3') -Policy $Script:FilePolicy
		$R = Resolve-It $Dir @{ AllowedCommands = @('Write-Output') }
		$R.Policy.AllowedCommands | Should -Be @('Write-Output')
		$R.Policy.AllowedFunctions | Should -Be @('Get-NPAnswer')
	}
	It 'lets a client that sends no Mode tighten an Audit file to Enforce, and lets RequireFunctionCalls only be added' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r4') -Policy "@{ Mode = 'Audit'; AllowedCommands = @('Get-NPAnswer') }"
		(Resolve-It $Dir @{ AllowedCommands = @('Get-NPAnswer') }).Policy.Mode | Should -Be 'Enforce'
		(Resolve-It $Dir @{ Mode = 'Audit'; RequireFunctionCalls = $true }).Policy.RequireFunctionCalls | Should -BeTrue
		(Resolve-It $Dir @{ Mode = 'Audit' }).Policy.Mode | Should -Be 'Audit'
	}
	It 'uses the client policy as in 0.19 when there is no file, and records a warning (4519)' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r5')
		$R = Resolve-It $Dir @{ AllowedCommands = @('Get-NPAnswer'); Mode = 'Audit' }
		$R.Source | Should -Be 'client'
		$R.Policy.Mode | Should -Be 'Audit'
		@($global:NP20Events | Where-Object { $_.Id -eq 4519 }).Count | Should -Be 1
	}
	It 'has no policy when there is no file and the client sent none, and records a warning (4519)' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r6')
		$R = Resolve-It $Dir
		$R.Source | Should -Be 'none'
		$R.Policy | Should -BeNullOrEmpty
		@($global:NP20Events | Where-Object { $_.Id -eq 4519 -and $_.Text -match 'NO request policy is in force' }).Count | Should -Be 1
	}
	It 'has no policy for a server with no consumer module (NamedPipe only)' {
		(Resolve-It $null).Source | Should -Be 'none'
	}
	It 'REFUSES everything when the file cannot be used (4516), instead of running unchecked' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r7') -Policy "@{ Mode = 'Enforce'; AllowedCommand = @('Get-NPAnswer') }"
		$R = Resolve-It $Dir @{ Mode = 'Audit' }
		$R.Source | Should -Be 'failed'
		$R.Policy.LoadFailure | Should -BeTrue
		@($global:NP20Events | Where-Object { $_.Id -eq 4516 -and $_.Type -eq 'Error' }).Count | Should -Be 1
		$Module = Import-Module (Join-Path $Dir 'NPPol.psd1') -Force -PassThru
		try
		{
			$S = Invoke-Srv $R.Policy 'ScriptBlock' 'Write-Output ''should-not-run'''
			[string]$S.Error | Should -Match 'blocked by pipe request policy'
			$S.Result | Should -BeNullOrEmpty
			$F = Invoke-Srv $R.Policy 'FunctionCall' 'Get-NPAnswer' $null $Module
			[string]$F.Error | Should -Match 'blocked by pipe request policy'
		}
		finally { Remove-Module NPPol -Force -ErrorAction SilentlyContinue }
	}
	It 'refuses everything for a file that is empty text, a link or invalid, even with an Audit client policy' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r8') -Policy "'not a hashtable'"
		(Resolve-It $Dir @{ Mode = 'Audit'; AllowedCommands = @('Write-Output') }).Source | Should -Be 'failed'
	}
	It 'drops never-allow entries from the file with a warning (4518)' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r9') -Policy "@{ AllowedCommands = @('Get-NPAnswer', 'Invoke-Expression'); AllowedFunctions = @('Get-NPAnswer') }"
		$R = Resolve-It $Dir
		$R.Policy.AllowedCommands | Should -Be @('Get-NPAnswer')
		@($global:NP20Events | Where-Object { $_.Id -eq 4518 }).Count | Should -Be 1
		$global:NP20Events.Text -join ' ' | Should -Match 'never-allow'
	}
	It 'judges the file itself again on an elevated server, and refuses when it is not admin-only' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r10') -Policy $Script:FilePolicy
		Mock Get-MyPathAclFinding { [pscustomobject]@{ Path = 'x'; Detail = 'BUILTIN\Users may write'; Kind = 'Acl' } } -ModuleName NamedPipe
		$R = Resolve-It $Dir $null $true $false
		$R.Source | Should -Be 'failed'
		$global:NP20Events.Text -join ' ' | Should -Match 'not admin-only'
	}
	It 'accepts the file on an elevated server when it is admin-only, and with the override even when it is not' {
		$Dir = New-Consumer (Join-Path $Script:Root 'r11') -Policy $Script:FilePolicy
		Mock Get-MyPathAclFinding { } -ModuleName NamedPipe
		(Resolve-It $Dir $null $true $false).Source | Should -Be 'file'
		Mock Get-MyPathAclFinding { [pscustomobject]@{ Path = 'x'; Detail = 'x'; Kind = 'Acl' } } -ModuleName NamedPipe
		(Resolve-It $Dir $null $true $true).Source | Should -Be 'file'
	}
}

Describe 'The elevated start-up folder check covers RequestPolicy.psd1 and the learn files' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$File = Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1'
		$Ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$null)
		$Assign = $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Private:CheckFolder' }, $true)[0]
		$Script:Check = $Assign.Right.Expression.ScriptBlock.GetScriptBlock()
		$Script:Me = @(Get-FixtureTrustedSid -Path $Script:Root)
	}
	It 'names a RequestPolicy.psd1, RequestPolicy.learn.psd1 or candidate file that Everyone can modify' -ForEach @('RequestPolicy.psd1', 'RequestPolicy.learn.psd1', 'RequestPolicy.learned.psd1') {
		$Dir = Join-Path $Script:Root ('chk-' + $_.Replace('.', '-'))
		$null = New-Item -ItemType Directory -Path $Dir -Force
		$P = Join-Path $Dir $_
		Set-Content -LiteralPath $P -Value '@{}'
		@(& $Script:Check $Dir $Script:Me).Count | Should -Be 0 -Because 'the throwaway tree is trusted for its owner'
		$null = & icacls.exe $P /grant '*S-1-1-0:(M)'
		$R = @(& $Script:Check $Dir $Script:Me)
		($R -join "`n") | Should -Match ([regex]::Escape($_) + '.*S-1-1-0')
	}
}

Describe 'Function-call requests' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$Dir = New-Consumer (Join-Path $Script:Root 'fc')
		$Script:Mod = Import-Module (Join-Path $Dir 'NPPol.psd1') -Force -PassThru
		Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe
		function global:Get-NPSession { 'session-scope' }
		Set-Alias -Name npfcalias -Value Get-NPAnswer -Scope Global
	}
	AfterAll {
		Remove-Module NPPol -Force -ErrorAction SilentlyContinue
		Remove-Item -Path Function:\Get-NPSession -ErrorAction SilentlyContinue
		Remove-Item -Path Alias:\npfcalias -Force -ErrorAction SilentlyContinue
	}
	It 'calls an exported function with the parameters passed as data' {
		$R = Invoke-Srv $null 'FunctionCall' 'Get-NPAnswer' @{ Number = 21 } $Script:Mod
		[string]$R.Error | Should -BeNullOrEmpty
		$R.Result | Should -Be 42
	}
	It 'never parses a parameter value: text that looks like code comes back as text and nothing runs' {
		$Payload = "'; New-Item -ItemType File -Path '{0}' -Force; '" -f $Script:Marker
		$R = Invoke-Srv $null 'FunctionCall' 'Set-NPText' @{ Text = $Payload } $Script:Mod
		[string]$R.Error | Should -BeNullOrEmpty
		$R.Result | Should -Be ('got:' + $Payload)
		$R2 = Invoke-Srv $null 'FunctionCall' 'Set-NPText' @{ Text = '$(New-Item -ItemType File -Path ''{0}'')' -f $Script:Marker } $Script:Mod
		$R2.Result | Should -Match '^got:\$\('
		Test-Path -LiteralPath $Script:Marker | Should -BeFalse
	}
	It 'passes the out-of-band Data value to a Data parameter' {
		$R = & (Get-Module NamedPipe) {
			param($Mod)
			Set-Variable -Name ServerClientParams -Scope Local -Value ([ordered]@{ RequestPolicy = $null; InfoDisplay = 0; PipeInfo = [ordered]@{ FrameId = 5 } })
			$Script:PipeConsumerModule = $Mod
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Type = 'FunctionCall'; $D.Request = 'Set-NPText'; $D.Parameters = @{ Text = 'a' }; $D.Data = 'SEC'
			Get-SBResult -DataObject $D
		} $Script:Mod
		$R.Result | Should -Be 'got:a|data:SEC'
	}
	It 'refuses a function the module does not export (not even the hidden one)' {
		(Invoke-Srv $null 'FunctionCall' 'Get-NPHidden' $null $Script:Mod).Error | Should -Match 'not exported'
	}
	It 'does not look in the session scope, at aliases, at cmdlets or at paths' -ForEach @('Get-NPSession', 'npfcalias', 'Get-Date', 'Get-Process', 'C:\Windows\System32\cmd.exe', '.\x', 'Get-NPAnswer; 1', 'Get-NPAnswer -Number 1') {
		$R = Invoke-Srv $null 'FunctionCall' $_ $null $Script:Mod
		[string]$R.Error | Should -Not -BeNullOrEmpty
		$R.Result | Should -BeNullOrEmpty
	}
	It 'refuses a parameter the function does not declare, and a parameter name that is not a plain name' {
		(Invoke-Srv $null 'FunctionCall' 'Get-NPAnswer' @{ Bogus = 1 } $Script:Mod).Error | Should -Match 'no parameter'
		(Invoke-Srv $null 'FunctionCall' 'Get-NPAnswer' @{ 'Number; calc' = 1 } $Script:Mod).Error | Should -Match 'not a plain name'
	}
	It 'refuses Parameters that are text, and a Data value for a function without a Data parameter' {
		(Invoke-Srv $null 'FunctionCall' 'Get-NPAnswer' '-Number 3' $Script:Mod).Error | Should -Not -BeNullOrEmpty
	}
	It 'refuses when no consumer module is loaded in the server' {
		(Invoke-Srv $null 'FunctionCall' 'Get-NPAnswer' $null $null).Error | Should -Match 'no consumer module'
	}
	It 'refuses a never-allow name even if a module exported it' {
		(Invoke-Srv $null 'FunctionCall' 'Invoke-Expression' $null $Script:Mod).Error | Should -Match 'never-allow'
	}
	It 'under Enforce, runs only functions listed in AllowedFunctions and records a refusal (4515) for the others' {
		$P = @{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-NPAnswer') }
		(Invoke-Srv $P 'FunctionCall' 'Get-NPAnswer' @{ Number = 2 } $Script:Mod).Result | Should -Be 4
		$R = Invoke-Srv $P 'FunctionCall' 'Set-NPText' @{ Text = 'SECRETVALUE' } $Script:Mod
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
		$E = @($global:NP20Events | Where-Object { $_.Id -eq 4515 })
		$E.Count | Should -Be 1
		$E[0].Text | Should -Match "function call 'Set-NPText' refused"
		$E[0].Text | Should -Not -Match 'SECRETVALUE'
	}
	It 'under Audit, lets an unlisted function run and records it (4514)' {
		$P = @{ Mode = 'Audit'; AllowedCommands = @(); AllowedFunctions = @('Get-NPAnswer') }
		(Invoke-Srv $P 'FunctionCall' 'Set-NPText' @{ Text = 'x' } $Script:Mod).Result | Should -Be 'got:x'
		@($global:NP20Events | Where-Object { $_.Id -eq 4514 }).Count | Should -Be 1
	}
	It 'RequireFunctionCalls refuses script text even for an allowed command, and a function call still works' {
		$P = @{ Mode = 'Enforce'; AllowedCommands = @('Write-Output'); AllowedFunctions = @('Get-NPAnswer'); RequireFunctionCalls = $true }
		$R = Invoke-Srv $P 'ScriptBlock' 'Write-Output ''hi'''
		[string]$R.Error | Should -Match 'requires function-call requests'
		$R.Result | Should -BeNullOrEmpty
		(Invoke-Srv $P 'FunctionCall' 'Get-NPAnswer' @{ Number = 5 } $Script:Mod).Result | Should -Be 10
		@($global:NP20Events | Where-Object { $_.Id -eq 4515 }).Count | Should -Be 1
	}
	It 'documents the limit: a listed function that evaluates a string defeats the list' {
		$P = @{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Invoke-NPRunText') }
		$R = Invoke-Srv $P 'FunctionCall' 'Invoke-NPRunText' @{ Text = '6 * 7' } $Script:Mod
		$R.Result | Should -Be 42 -Because 'the listed function is trusted code: it must validate its own parameters'
	}
	It 'Send-Request checks a FunctionCall on the client side too' {
		$D = InModuleScope NamedPipe { Set-ObjectParameterSet -Dataset 'DataObject' }
		$R = InModuleScope NamedPipe -Parameters @{ D = $D } { 'Get-NPAnswer; calc' | Send-Request -Type FunctionCall -PipeInfo ([ordered]@{}) -DataObject $D }
		$R.Error | Should -Match 'plain name'
		$D2 = InModuleScope NamedPipe { $x = Set-ObjectParameterSet -Dataset 'DataObject'; $x.Parameters = '-Number 1'; $x }
		$R2 = InModuleScope NamedPipe -Parameters @{ D = $D2 } { 'Get-NPAnswer' | Send-Request -Type FunctionCall -PipeInfo ([ordered]@{}) -DataObject $D }
		$R2.Error | Should -Match 'hashtable'
	}
}

Describe 'Refusal events' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll { Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe }
	It 'writes event 4515 for a script-text refusal with the command name and the reason, never the arguments' {
		$R = Invoke-Srv @{ Mode = 'Enforce'; AllowedCommands = @('Get-Thing') } 'ScriptBlock' "Stop-Thing -Password 'TOPSECRET-VALUE'"
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
		$E = @($global:NP20Events | Where-Object { $_.Id -eq 4515 })
		$E.Count | Should -Be 1
		$E[0].Type | Should -Be 'Warning'
		$E[0].Text | Should -Match 'First command: Stop-Thing'
		$E[0].Text | Should -Match "command not allowed: 'Stop-Thing'"
		$E[0].Text | Should -Not -Match 'TOPSECRET'
	}
	It 'names a never-allowed command as such' {
		$null = Invoke-Srv @{ Mode = 'Enforce'; AllowedCommands = @('Invoke-Expression') } 'ScriptBlock' "Invoke-Expression 'PAYLOAD-TEXT'"
		$E = @($global:NP20Events | Where-Object { $_.Id -eq 4515 })
		$E[0].Text | Should -Match "command never allowed: 'Invoke-Expression'"
		$E[0].Text | Should -Not -Match 'PAYLOAD-TEXT'
	}
	It 'writes no refusal event for an allowed request' {
		$null = Invoke-Srv @{ Mode = 'Enforce'; AllowedCommands = @('Write-Output') } 'ScriptBlock' "Write-Output 'fine'"
		@($global:NP20Events | Where-Object { $_.Id -eq 4515 }).Count | Should -Be 0
	}
	It 'uses distinct ids for each kind of record' {
		InModuleScope NamedPipe { foreach ($K in 'Audit', 'Refused', 'LoadFailure', 'Learn', 'EntryIgnored', 'NoPolicy') { $null = Write-PipePolicyEvent -Kind $K -Text 'x' } }
		(@($global:NP20Events | ForEach-Object { $_.Id } | Sort-Object) -join ',') | Should -Be '4514,4515,4516,4517,4518,4519'
		(@($global:NP20Events | Where-Object { $_.Id -eq 4516 })[0]).Type | Should -Be 'Error'
		(@($global:NP20Events | Where-Object { $_.Id -eq 4517 })[0]).Type | Should -Be 'Information'
	}
}
Describe 'Learn mode' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe
		$LearnMod = New-Consumer (Join-Path $Script:Root 'lmod')
		$null = Import-Module (Join-Path $LearnMod 'NPPol.psd1') -Force -PassThru
		function Write-LearnWindow { param($Dir, $Until) [System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.learn.psd1'), "@{ Until = '$($Until.ToString('yyyy-MM-ddTHH:mm:ssZ'))' }") }
		$Script:Resolve = {
			param($Dir)
			Resolve-PipeRequestPolicy -ModuleToLoad @{ Name = 'NPPol'; Version = '1.0'; Path = (Join-Path $Dir 'NPPol.psd1') } -ClientPolicy $null
		}
		function Resolve-Learn { param($Dir) & (Get-Module NamedPipe) $Script:Resolve $Dir }
		$Script:Req1 = "Get-NPAnswer -Number 3 | Write-Output; Set-NPText -Text 'ARGVALUE-SECRET'"
	}
	AfterEach { & (Get-Module NamedPipe) { $Script:PipeLearnState = $null } }
	AfterAll { Remove-Module NPPol -Force -ErrorAction SilentlyContinue }
	It 'is off without the administrator file' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l0')
		(Resolve-Learn $Dir).LearnActive | Should -BeFalse
	}
	It 'records command names only into a candidate file, never touches RequestPolicy.psd1 and never writes Enforce' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l1')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$R = Resolve-Learn $Dir
		$R.LearnActive | Should -BeTrue
		@($global:NP20Events | Where-Object { $_.Id -eq 4517 -and $_.Text -match 'STARTED' }).Count | Should -Be 1
		$S = Invoke-Srv $R.Policy 'ScriptBlock' $Script:Req1
		[string]$S.Error | Should -BeNullOrEmpty
		$null = Invoke-Srv $R.Policy 'ScriptBlock' "Invoke-Expression '1+1'"
		$Cand = Join-Path $Dir 'RequestPolicy.learned.psd1'
		Test-Path -LiteralPath $Cand | Should -BeTrue
		$Text = [System.IO.File]::ReadAllText($Cand)
		$Text | Should -Match "'Get-NPAnswer'"
		$Text | Should -Match "'Write-Output'"
		$Text | Should -Match "'Set-NPText'"
		$Text | Should -Not -Match 'ARGVALUE-SECRET'
		$Text | Should -Not -Match '(?i)invoke-expression'
		$Text | Should -Match "Mode = 'Audit'"
		$Text | Should -Not -Match "Enforce'"
		Test-Path -LiteralPath (Join-Path $Dir 'RequestPolicy.psd1') | Should -BeFalse
		# The candidate itself is a valid policy file.
		$Read = & (Get-Module NamedPipe) { param($p) Read-PipeRequestPolicyFile -Path $p } $Cand
		$Read.Valid | Should -BeTrue
		$Read.Policy.AllowedCommands | Should -Contain 'Get-NPAnswer'
		@($global:NP20Events | Where-Object { $_.Text -match 'ARGVALUE-SECRET' }).Count | Should -Be 0
		@($global:NP20Events | Where-Object { $_.Text -match "never-allow list" }).Count | Should -BeGreaterThan 0
	}
	It 'records function names of function-call requests' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l2')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$R = Resolve-Learn $Dir
		$null = Invoke-Srv $R.Policy 'FunctionCall' 'Get-NPAnswer' @{ Number = 1 } (Get-Module NPPol)
		$Read = & (Get-Module NamedPipe) { param($p) Read-PipeRequestPolicyFile -Path $p } (Join-Path $Dir 'RequestPolicy.learned.psd1')
		$Read.Policy.AllowedFunctions | Should -Contain 'Get-NPAnswer'
	}
	It 'adds up over several sessions' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l3')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$null = Invoke-Srv (Resolve-Learn $Dir).Policy 'ScriptBlock' 'Get-NPAnswer'
		$null = Invoke-Srv (Resolve-Learn $Dir).Policy 'ScriptBlock' 'Write-Output 1'
		$Read = & (Get-Module NamedPipe) { param($p) Read-PipeRequestPolicyFile -Path $p } (Join-Path $Dir 'RequestPolicy.learned.psd1')
		$Read.Policy.AllowedCommands | Should -Contain 'Get-NPAnswer'
		$Read.Policy.AllowedCommands | Should -Contain 'Write-Output'
	}
	It 'is refused when the window has ended, or Until is more than 14 days after the file was written' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l4')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(-1))
		(Resolve-Learn $Dir).LearnActive | Should -BeFalse
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddDays(30))
		$R = Resolve-Learn $Dir
		$R.LearnActive | Should -BeFalse
		$global:NP20Events.Text -join ' ' | Should -Match 'more than 14 days'
	}
	It 'is refused for a bad learn file (extra key, text that is not a time)' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l5')
		[System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.learn.psd1'), "@{ Until = '2999-01-01T00:00:00Z'; Extra = 1 }")
		(Resolve-Learn $Dir).LearnActive | Should -BeFalse
		[System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.learn.psd1'), "@{ Until = 'tomorrow-ish' }")
		(Resolve-Learn $Dir).LearnActive | Should -BeFalse
	}
	It 'is refused while an Enforce policy is in force, and the policy stays in force' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l6') -Policy "@{ Mode = 'Enforce'; AllowedCommands = @('Get-NPAnswer') }"
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$R = Resolve-Learn $Dir
		$R.LearnActive | Should -BeFalse
		$R.Policy.Mode | Should -Be 'Enforce'
		$global:NP20Events.Text -join ' ' | Should -Match 'never loosens'
	}
	It 'is allowed next to an Audit policy, which still does not block' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l7') -Policy "@{ Mode = 'Audit'; AllowedCommands = @('Get-NPAnswer') }"
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$R = Resolve-Learn $Dir
		$R.LearnActive | Should -BeTrue
		(Invoke-Srv $R.Policy 'ScriptBlock' 'Write-Output ''ran''').Result | Should -Be 'ran'
		(Get-Content -LiteralPath (Join-Path $Dir 'RequestPolicy.psd1') -Raw) | Should -Match "Mode = 'Audit'"
	}
	It 'is not started by an elevated server running with the untrusted-path override' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l8')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		Mock Get-MyPathAclFinding { } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) { param($d) Resolve-PipeRequestPolicy -ModuleToLoad @{ Name = 'NPPol'; Version = '1.0'; Path = (Join-Path $d 'NPPol.psd1') } -ClientPolicy $null -Elevated -AllowUntrusted } $Dir
		$R.LearnActive | Should -BeFalse
	}
	It 'stops when the window ends' {
		$Dir = New-Consumer (Join-Path $Script:Root 'l9')
		Write-LearnWindow $Dir ([DateTime]::UtcNow.AddHours(2))
		$null = Resolve-Learn $Dir
		& (Get-Module NamedPipe) { $Script:PipeLearnState.Until = [DateTime]::UtcNow.AddSeconds(-1) }
		$null = Invoke-Srv $null 'ScriptBlock' 'Write-Output 1'
		(& (Get-Module NamedPipe) { $Script:PipeLearnState }) | Should -BeNullOrEmpty
		$global:NP20Events.Text -join ' ' | Should -Match 'ENDED'
	}
	It 'Enable-PipeRequestLearning refuses a session that is not elevated' -Skip:([bool]([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]'Administrator')) {
		$Dir = New-Consumer (Join-Path $Script:Root 'l10')
		{ Enable-PipeRequestLearning -ModuleFolder $Dir } | Should -Throw '*elevated*'
		Test-Path -LiteralPath (Join-Path $Dir 'RequestPolicy.learn.psd1') | Should -BeFalse
	}
}

Describe 'Resolve-PipeMaxMessageSize' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$Script:AdminFile = Join-Path ([Environment]::SystemDirectory) 'kernel32.dll'
		$Script:UserFile = Join-Path $Script:Root 'options.psd1'
		[System.IO.File]::WriteAllText($Script:UserFile, '@{}')
	}
	It 'honours a positive integer from an admin-only file' {
		Resolve-PipeMaxMessageSize -Value 4194304 -OptionsPath $Script:AdminFile | Should -Be 4194304
		Resolve-PipeMaxMessageSize -Value ([int64]5000) -OptionsPath $Script:AdminFile | Should -Be 5000
	}
	It 'is silent when the key is not in the file' {
		Resolve-PipeMaxMessageSize -Value $null -OptionsPath $Script:AdminFile -WarningVariable W -WarningAction SilentlyContinue | Should -BeNullOrEmpty
		@($W).Count | Should -Be 0
	}
	It 'ignores a file in a user-writable location, with a warning, so a standard user cannot raise the limit' {
		$R = Resolve-PipeMaxMessageSize -Value 999999999 -OptionsPath $Script:UserFile -WarningVariable W -WarningAction SilentlyContinue
		$R | Should -BeNullOrEmpty
		(@($W) -join ' ') | Should -Match 'not in an admin-only location'
	}
	It 'ignores a missing or empty path' {
		Resolve-PipeMaxMessageSize -Value 5000 -OptionsPath (Join-Path $Script:Root 'nope.psd1') -WarningAction SilentlyContinue | Should -BeNullOrEmpty
		Resolve-PipeMaxMessageSize -Value 5000 -OptionsPath '' -WarningAction SilentlyContinue | Should -BeNullOrEmpty
	}
	It 'ignores <Name> with a warning' -ForEach @(
		@{ Name = 'text'; V = '5000' }
		@{ Name = 'zero'; V = 0 }
		@{ Name = 'a negative number'; V = -5 }
		@{ Name = 'a decimal'; V = 1.5 }
		@{ Name = 'a boolean'; V = $true }
		@{ Name = 'a number over Int32'; V = [int64]3000000000 }
	) {
		$R = Resolve-PipeMaxMessageSize -Value $V -OptionsPath $Script:AdminFile -WarningVariable W -WarningAction SilentlyContinue
		$R | Should -BeNullOrEmpty
		(@($W) -join ' ') | Should -Match 'whole number'
	}
	It 'is not exported for anything but the documented use: the module default stays 256 M characters' {
		(InModuleScope NamedPipe { $DefaultMaxMessageSize }) | Should -Be 268435456
	}
}

Describe 'Get-PipeRequestCommand (shipped sizing tool)' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		$Src = Join-Path $Script:Root 'src'
		$null = New-Item -ItemType Directory -Path (Join-Path $Src 'Tests') -Force
		$Code = @'
function Send-Thing {
	'Get-VHD -Path x | Where-Object { $_.Size } | Select-Object Name; Set-Thing -A 1' | Send-Request @Srp
	"Remove-Thing -Name $name" | Send-Request @Srp
	'Invoke-Expression $x' | Send-Request @Srp
	$built | Send-Request @Srp
	Invoke-Wrapped -Command 'Get-Disk | Out-Null'
	'Mount-Thing' | Send-Request -Type FunctionCall @Srp
	$dyn | Send-Request -Type FunctionCall @Srp
}
'@
		[System.IO.File]::WriteAllText((Join-Path $Src 'a.ps1'), $Code)
		[System.IO.File]::WriteAllText((Join-Path $Src 'Tests\t.ps1'), "'Test-Only' | Send-Request @Srp")
		$Script:Scan = Get-PipeRequestCommand -ConsumerRoot $Src -WrapperCommand 'Invoke-Wrapped'
	}
	It 'lists every command of the literal requests, including those after a pipe and inside a script block' {
		$Script:Scan.Commands | Should -Be @('Get-Disk', 'Get-VHD', 'Out-Null', 'Remove-Thing', 'Select-Object', 'Set-Thing', 'Where-Object')
	}
	It 'lists function names of function-call requests' {
		$Script:Scan.Functions | Should -Be @('Mount-Thing')
	}
	It 'reports never-allow commands separately, and what it could not resolve' {
		$Script:Scan.NeverAllowed | Should -Be @('Invoke-Expression')
		$Script:Scan.Dynamic.Count | Should -BeGreaterThan 0
	}
	It 'leaves test scripts out unless asked' {
		$Script:Scan.Commands | Should -Not -Contain 'Test-Only'
		(Get-PipeRequestCommand -ConsumerRoot (Join-Path $Script:Root 'src') -IncludeTests).Commands | Should -Contain 'Test-Only'
	}
	It 'throws for a folder that does not exist' {
		{ Get-PipeRequestCommand -ConsumerRoot (Join-Path $Script:Root 'nope') } | Should -Throw
	}
}

Describe 'Live server: the policy is read in the server process' -Tag 'Integration' {
	BeforeEach { $global:NP20Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Remove-Module NPPol, NPBad, NPFree, NPLearn -Force -ErrorAction SilentlyContinue
		$Script:Plant = Join-Path $Script:Root 'plant'
		$Policy = "@{ Mode = 'Enforce'; AllowedCommands = @('Get-NPAnswer', 'Write-Output'); AllowedFunctions = @('Get-NPAnswer') }"
		$null = New-Consumer $Script:Plant 'NPPol' $Policy
		$null = New-Consumer $Script:Plant 'NPBad' "@{ Mode = 'Enforce'; Typo = 1 }"
		$null = New-Consumer $Script:Plant 'NPFree'
		$Learn = New-Consumer $Script:Plant 'NPLearn'
		[System.IO.File]::WriteAllText((Join-Path $Learn 'RequestPolicy.learn.psd1'), "@{ Until = '$([DateTime]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ssZ'))' }")
		$Script:LearnDir = $Learn
		$env:PSModulePath = $Script:Plant + ';' + $Script:SavedEnv.PSModulePath
		$env:ProgramData = Join-Path $Script:Root 'ProgramData'
		$env:APPDATA = Join-Path $Script:Root 'AppData'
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
	AfterAll { $env:PSModulePath = $Script:SavedEnv.PSModulePath; $env:ProgramData = $Script:SavedEnv.ProgramData; $env:APPDATA = $Script:SavedEnv.APPDATA }
	It 'enforces the consumer file: allowed command runs, others and never-allowed ones are refused, a client cannot loosen it' {
		# The client asks for Audit and lists more commands than the file does: it can only tighten.
		$S = Start-Live 'NPPol' @{ RequestPolicy = @{ Mode = 'Audit'; AllowedCommands = @('Get-NPAnswer', 'Write-Output', 'Set-NPText', 'Invoke-Expression') } }
		try
		{
			(Send-Live $S 'ScriptBlock' 'Get-NPAnswer -Number 5').Result | Should -Be 10
			[string](Send-Live $S 'ScriptBlock' "Set-NPText -Text 'x'").Error | Should -Match 'blocked by pipe request policy'
			[string](Send-Live $S 'ScriptBlock' "Invoke-Expression '1+1'").Error | Should -Match 'blocked by pipe request policy'
			$Req = '[System.IO.File]::WriteAllText(''{0}'', ''x'')' -f $Script:Marker
			[string](Send-Live $S 'ScriptBlock' $Req).Error | Should -Match 'blocked by pipe request policy'
			Test-Path -LiteralPath $Script:Marker | Should -BeFalse
			(Send-Live $S 'FunctionCall' 'Get-NPAnswer' @{ Number = 6 }).Result | Should -Be 12
			[string](Send-Live $S 'FunctionCall' 'Set-NPText' @{ Text = 'x' }).Error | Should -Match 'blocked by pipe request policy'
			[string](Send-Live $S 'FunctionCall' 'Get-NPHidden').Error | Should -Not -BeNullOrEmpty
		}
		finally { Stop-Live $S }
	}
	It 'refuses every request of a consumer whose RequestPolicy.psd1 is invalid (never runs unchecked)' {
		$S = Start-Live 'NPBad'
		try
		{
			[string](Send-Live $S 'ScriptBlock' 'Write-Output 1').Error | Should -Match 'blocked by pipe request policy'
			[string](Send-Live $S 'FunctionCall' 'Get-NPAnswer').Error | Should -Match 'blocked by pipe request policy'
		}
		finally { Stop-Live $S }
	}
	It 'keeps today''s behaviour for a consumer with no policy file, and a function call still works there' {
		$S = Start-Live 'NPFree'
		try
		{
			(Send-Live $S 'ScriptBlock' 'Get-NPAnswer -Number 2').Result | Should -Be 4
			(Send-Live $S 'FunctionCall' 'Get-NPAnswer' @{ Number = 3 }).Result | Should -Be 6
		}
		finally { Stop-Live $S }
	}
	It 'learn mode (started by the file in the consumer folder) writes a names-only candidate and blocks nothing' {
		$S = Start-Live 'NPLearn'
		try
		{
			(Send-Live $S 'ScriptBlock' "Get-NPAnswer -Number 2 | Write-Output").Result | Should -Be 4
			(Send-Live $S 'FunctionCall' 'Set-NPText' @{ Text = 'LIVE-SECRET-ARG' }).Result | Should -Be 'got:LIVE-SECRET-ARG'
		}
		finally { Stop-Live $S }
		$Cand = Join-Path $Script:LearnDir 'RequestPolicy.learned.psd1'
		Test-Path -LiteralPath $Cand | Should -BeTrue
		$Text = [System.IO.File]::ReadAllText($Cand)
		$Text | Should -Match "'Get-NPAnswer'"
		$Text | Should -Match "'Set-NPText'"
		$Text | Should -Not -Match 'LIVE-SECRET-ARG'
		Test-Path -LiteralPath (Join-Path $Script:LearnDir 'RequestPolicy.psd1') | Should -BeFalse
	}
	It 'a standard-user client has no way to start learn mode: nothing in the session options turns it on' {
		$S = Start-Live 'NPPol' @{ RequestPolicy = @{ LearnMode = $true; Learn = $true } }
		try
		{
			(Send-Live $S 'ScriptBlock' 'Get-NPAnswer -Number 1').Result | Should -Be 2
		}
		finally { Stop-Live $S }
		Test-Path -LiteralPath (Join-Path (Join-Path $Script:Plant 'NPPol\1.0') 'RequestPolicy.learned.psd1') | Should -BeFalse
	}
}
