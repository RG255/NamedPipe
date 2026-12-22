#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.21: co-consumer sessions (the CoConsumers key of RequestPolicy.psd1).

    .DESCRIPTION
    Imports the SOURCE tree of this version. Write-MyCatchAudit and the Event Log writer are mocked, ProgramData and APPDATA are
    throwaway, and nothing here elevates: the elevated admin-only check is exercised by mocking Test-ServerCodePathTrusted, and the
    elevation entry points are mocked to throw. The tests tagged Integration start non-elevated servers (hidden window) that end
    through the pipe or by their own deadline.

    Run with: Invoke-Pester -Path .\CoConsumer021.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe
	Mock Write-PipeEventLogEntry { $global:NP21Events.Add(@{ Id = $EventId; Type = $EntryType; Text = $Text }) } -ModuleName NamedPipe
	# Nothing in these tests elevates: every session is non-elevated and the admin-only check is mocked.

	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np021-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'ProgramData') -Force
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'AppData') -Force
	$Script:Plant = Join-Path $Script:Root 'plant'
	$Script:SavedEnv = @{ ProgramData = $env:ProgramData; APPDATA = $env:APPDATA; PSModulePath = $env:PSModulePath }
	$env:ProgramData = Join-Path $Script:Root 'ProgramData'
	$env:APPDATA = Join-Path $Script:Root 'AppData'
	$env:PSModulePath = $Script:Plant + ';' + $Script:SavedEnv.PSModulePath

	# A throwaway module: every function in $Funcs returns 'Name:Function'. $Policy is the text of its RequestPolicy.psd1 ('' = no file).
	function New-Mod {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files for one test.')]
		param([string]$Name, [string[]]$Funcs, [string]$Policy = '', [string]$Version = '1.0')
		$Dir = Join-Path (Join-Path $Script:Plant $Name) $Version
		$null = New-Item -ItemType Directory -Path $Dir -Force
		$Body = (($Funcs | ForEach-Object { 'function {0} {{ ''{1}:{0}'' }}' -f $_, $Name }) -join "`r`n") + "`r`nExport-ModuleMember -Function " + ($Funcs -join ', ')
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psm1"), $Body)
		[System.IO.File]::WriteAllText((Join-Path $Dir "$Name.psd1"), ("@{{ ModuleVersion = '{0}'; RootModule = '{1}.psm1'; FunctionsToExport = @({2}) }}" -f $Version, $Name, (($Funcs | ForEach-Object { "'$_'" }) -join ', ')))
		if ($Policy) { [System.IO.File]::WriteAllText((Join-Path $Dir 'RequestPolicy.psd1'), $Policy) }
		$Dir
	}
	$null = New-Mod 'NPCoA' @('Get-CoAThing', 'Get-CoAOther', 'Get-Shared') "@{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-CoAThing', 'Get-Shared') }"
	$null = New-Mod 'NPCoB' @('Get-CoBThing', 'Get-Shared') "@{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-CoBThing', 'Get-Shared') }"
	$null = New-Mod 'NPCoAudit' @('Get-AuditThing', 'Get-AuditOther') "@{ Mode = 'Audit'; AllowedCommands = @(); AllowedFunctions = @('Get-AuditThing') }"
	$null = New-Mod 'NPCoNoPol' @('Get-NoPolThing')
	$null = New-Mod 'NPCoBadPol' @('Get-BadPolThing') "@{ Mode = 'Enforce'; Typo = 1 }"
	$null = New-Mod 'NPPrim' @('Get-PrimThing', 'Get-Shared') "@{ Mode = 'Enforce'; AllowedCommands = @('Write-Output'); AllowedFunctions = @('Get-PrimThing', 'Get-Shared'); CoConsumers = @('NPCoA', 'NPNotInstalled') }"

	# Runs Resolve-PipeCoConsumer in module scope; it sets the module's $Script:PipeCoConsumers like the server start does.
	$Script:RunRes = {
		param($Names, $Primary, $Elevated)
		Resolve-PipeCoConsumer -Names $Names -RunningBase ([String]$ExecutionContext.SessionState.Module.ModuleBase) -PrimaryName $Primary -Elevated:$Elevated
	}
	function Invoke-ResolveCo { param([string[]]$Names, [string]$Primary = 'NPPrim', [bool]$Elevated = $false) & (Get-Module NamedPipe) $Script:RunRes $Names $Primary $Elevated }
	# Runs Get-SBResult the way the server does: the primary module object in module scope, the co-consumers from the last Invoke-Res.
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
	function Remove-TestModule { [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only unloads throwaway modules.')] param() Remove-Module NPCoA, NPCoB, NPCoAudit, NPCoNoPol, NPCoBadPol, NPPrim, NPPol, NPCoLive -Force -ErrorAction SilentlyContinue }
}

AfterAll {
	$env:ProgramData = $Script:SavedEnv.ProgramData
	$env:APPDATA = $Script:SavedEnv.APPDATA
	$env:PSModulePath = $Script:SavedEnv.PSModulePath
	Remove-Variable -Name NP21Events -Scope Global -ErrorAction SilentlyContinue
	Remove-TestModule
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'CoConsumers key of RequestPolicy.psd1' {
	It 'is read as a clean, de-duplicated list of module names' {
		$P = Join-Path $Script:Root 'rp1.psd1'
		[System.IO.File]::WriteAllText($P, "@{ Mode = 'Enforce'; CoConsumers = @('VaultTools', 'vaulttools', 'Other.Mod') }")
		$R = InModuleScope NamedPipe -Parameters @{ P = $P } { Read-PipeRequestPolicyFile -Path $P }
		$R.Valid | Should -BeTrue
		@($R.Policy.CoConsumers) | Should -Be @('VaultTools', 'Other.Mod')
	}
	It 'is empty when the key is absent' {
		$P = Join-Path $Script:Root 'rp2.psd1'
		[System.IO.File]::WriteAllText($P, "@{ Mode = 'Enforce' }")
		$R = InModuleScope NamedPipe -Parameters @{ P = $P } { Read-PipeRequestPolicyFile -Path $P }
		$R.Valid | Should -BeTrue
		@($R.Policy.CoConsumers).Count | Should -Be 0
	}
	It 'makes the whole file invalid for <Case>' -ForEach @(
		@{ Case = 'a path'; Text = "@{ CoConsumers = @('C:\Evil\Mod') }" }
		@{ Case = 'a wildcard'; Text = "@{ CoConsumers = @('Vault*') }" }
		@{ Case = 'NamedPipe itself'; Text = "@{ CoConsumers = @('NamedPipe') }" }
		@{ Case = 'a non-string'; Text = '@{ CoConsumers = @(1, 2) }' }
		@{ Case = 'more than 20 names'; Text = ("@{{ CoConsumers = @({0}) }}" -f ((1..21 | ForEach-Object { "'Mod$_'" }) -join ', ')) }
	) {
		$P = Join-Path $Script:Root ('rp-bad-{0}.psd1' -f [guid]::NewGuid().ToString('N').Substring(0, 6))
		[System.IO.File]::WriteAllText($P, $Text)
		$R = InModuleScope NamedPipe -Parameters @{ P = $P } { Read-PipeRequestPolicyFile -Path $P }
		$R.Valid | Should -BeFalse
	}
	It 'comes only from the admin-only file: a client policy cannot add a co-consumer' {
		$Dir = Join-Path (Join-Path $Script:Plant 'NPPrim') '1.0'
		$Mod = InModuleScope NamedPipe -Parameters @{ Dir = $Dir } {
			$Fake = @{ Name = 'NPPrim'; Version = '1.0'; Path = (Join-Path $Dir 'NPPrim.psd1') }
			$Pol = Resolve-PipeRequestPolicy -ModuleToLoad $Fake -ClientPolicy @{ Mode = 'Audit'; CoConsumers = @('NPCoB'); AllowedFunctions = @('Get-Shared') }
			$Pol
		}
		@($Mod.Policy.CoConsumers) | Should -Be @('NPCoA', 'NPNotInstalled')
	}
}

Describe 'Resolve-PipeCoConsumer' {
	BeforeEach { $global:NP21Events = [System.Collections.Generic.List[object]]::new(); Remove-TestModule }
	AfterAll { Remove-TestModule }
	It 'loads an installed co-consumer with its own policy and event 4521' {
		$R = Invoke-ResolveCo @('NPCoA')
		@($R.Loaded).Count | Should -Be 1
		$R.Loaded[0].Name | Should -Be 'NPCoA'
		$R.Loaded[0].Mode | Should -Be 'Enforce'
		@($R.Loaded[0].Policy.AllowedFunctions) | Should -Contain 'Get-CoAThing'
		(Get-Module NPCoA) | Should -Not -BeNullOrEmpty
		@($global:NP21Events | Where-Object { $_.Id -eq 4521 }).Count | Should -Be 1
		@($global:NP21Events | Where-Object { $_.Id -eq 4521 })[0].Type | Should -Be 'Information'
	}
	It 'skips a co-consumer that is not installed (event 4520) and carries on with the rest' {
		$R = Invoke-ResolveCo @('NPNotInstalled', 'NPCoA')
		@($R.Loaded | ForEach-Object Name) | Should -Be @('NPCoA')
		@($R.Skipped) | Should -Be @('NPNotInstalled')
		$E = @($global:NP21Events | Where-Object { $_.Id -eq 4520 })
		$E.Count | Should -Be 1
		$E[0].Type | Should -Be 'Warning'
		$E[0].Text | Should -Match 'NPNotInstalled'
	}
	It 'refuses a co-consumer with no RequestPolicy.psd1 (4516) and does not import it' {
		$R = Invoke-ResolveCo @('NPCoNoPol')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPCoNoPol | Should -BeNullOrEmpty
		$E = @($global:NP21Events | Where-Object { $_.Id -eq 4516 })
		$E.Count | Should -Be 1
		$E[0].Text | Should -Match 'NPCoNoPol'
		$E[0].Text | Should -Match 'no RequestPolicy.psd1'
	}
	It 'refuses a co-consumer whose policy file is unusable (4516) and does not import it' {
		$R = Invoke-ResolveCo @('NPCoBadPol')
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPCoBadPol | Should -BeNullOrEmpty
		@($global:NP21Events | Where-Object { $_.Id -eq 4516 }).Count | Should -Be 1
	}
	It 'refuses a co-consumer folder that is not admin-only when the server is elevated (4516), without importing it' {
		Mock Test-ServerCodePathTrusted { @([PSCustomObject]@{ Detail = 'Users can write here' }) } -ModuleName NamedPipe
		$R = Invoke-ResolveCo @('NPCoA') 'NPPrim' $true
		@($R.Loaded).Count | Should -Be 0
		Get-Module NPCoA | Should -BeNullOrEmpty
		@($global:NP21Events | Where-Object { $_.Id -eq 4516 }).Count | Should -Be 1
	}
	It 'ignores NamedPipe, the primary itself, duplicates and invalid names' {
		$R = Invoke-ResolveCo @('NamedPipe', 'NPPrim', 'NPCoA', 'npcoa', 'a b', 'C:\x')
		@($R.Loaded).Count | Should -Be 1
		@($global:NP21Events | Where-Object { $_.Id -in 4516, 4520 }).Count | Should -Be 0
	}
	It 'does not chain: a co-consumer''s own CoConsumers list is not followed' {
		$null = New-Mod 'NPCoChain' @('Get-ChainThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-ChainThing'); CoConsumers = @('NPCoB') }"
		$R = Invoke-ResolveCo @('NPCoChain')
		@($R.Loaded | ForEach-Object Name) | Should -Be @('NPCoChain')
		Get-Module NPCoB | Should -BeNullOrEmpty
		Remove-Module NPCoChain -Force -ErrorAction SilentlyContinue
	}
	It 'prefers the version named in LiveVersion.psd1 over a newer one' {
		$null = New-Mod 'NPCoVer' @('Get-VerThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-VerThing') }" '1.0'
		$null = New-Mod 'NPCoVer' @('Get-VerThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-VerThing') }" '2.0'
		[System.IO.File]::WriteAllText((Join-Path (Join-Path $Script:Plant 'NPCoVer') 'LiveVersion.psd1'), "@{ LiveVersion = '1.0' }")
		$R = Invoke-ResolveCo @('NPCoVer')
		$R.Loaded[0].Version | Should -Be '1.0'
		Remove-Module NPCoVer -Force -ErrorAction SilentlyContinue
	}
}

Describe 'Function calls across the primary and its co-consumers' {
	BeforeEach { $global:NP21Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Mock Write-PipePolicyAuditEvent { } -ModuleName NamedPipe
		Remove-TestModule
		$Script:Prim = Import-Module (Join-Path (Join-Path (Join-Path $Script:Plant 'NPPrim') '1.0') 'NPPrim.psd1') -Force -PassThru
		$null = Invoke-ResolveCo @('NPCoA', 'NPCoAudit')
		$Script:PrimPolicy = @{ Mode = 'Enforce'; AllowedCommands = @('Write-Output'); AllowedFunctions = @('Get-PrimThing') }
	}
	AfterAll { Remove-TestModule }
	It 'runs a co-consumer function listed in its own AllowedFunctions, though the primary policy does not list it' {
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-CoAThing' $null $Script:Prim
		[string]$R.Error | Should -BeNullOrEmpty
		$R.Result | Should -Be 'NPCoA:Get-CoAThing'
	}
	It 'still runs the primary''s own function under the primary policy' {
		(Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-PrimThing' $null $Script:Prim).Result | Should -Be 'NPPrim:Get-PrimThing'
	}
	It 'refuses a co-consumer function that its own AllowedFunctions does not list, naming the co-consumer (4515)' {
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-CoAOther' $null $Script:Prim
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
		$R.Result | Should -BeNullOrEmpty
		$E = @($global:NP21Events | Where-Object { $_.Id -eq 4515 })
		$E.Count | Should -Be 1
		$E[0].Text | Should -Match 'co-consumer NPCoA'
	}
	It 'refuses a function that is outside every AllowedFunctions list' -ForEach @('Get-Date', 'Get-Process', 'Get-Nothing') {
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' $_ $null $Script:Prim
		[string]$R.Error | Should -Not -BeNullOrEmpty
		$R.Result | Should -BeNullOrEmpty
	}
	It 'refuses a name exported by the primary and a co-consumer as ambiguous, even when both list it' {
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-Shared' $null $Script:Prim
		$R.Result | Should -BeNullOrEmpty
		[string]$R.Error | Should -Match 'blocked by pipe request policy'
		@($global:NP21Events | Where-Object { $_.Id -eq 4515 })[0].Text | Should -Match 'more than one'
	}
	It 'refuses the second of two co-consumers that export the same name (0.22: refused at import, so the name is not ambiguous)' {
		$null = Invoke-ResolveCo @('NPCoA', 'NPCoB')
		$R = Invoke-Srv $null 'FunctionCall' 'Get-Shared' $null $null
		$R.Result | Should -Be 'NPCoA:Get-Shared'
		[string](Invoke-Srv $null 'FunctionCall' 'Get-CoBThing' $null $null).Error | Should -Not -BeNullOrEmpty
	}
	It 'judges a co-consumer function by the co-consumer''s own Mode: Audit lets it run, the primary''s Enforce does not apply' {
		$null = Invoke-ResolveCo @('NPCoAudit')
		(Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-AuditOther' $null $Script:Prim).Result | Should -Be 'NPCoAudit:Get-AuditOther'
	}
	It 'applies the never-allow list to co-consumer names too' {
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Invoke-Expression' $null $Script:Prim
		[string]$R.Error | Should -Match 'never-allow'
	}
	It 'sees no co-consumer function once the list is empty (nothing leaks from an earlier session)' {
		$null = Invoke-ResolveCo @()
		$R = Invoke-Srv $Script:PrimPolicy 'FunctionCall' 'Get-CoAThing' $null $Script:Prim
		[string]$R.Error | Should -Match 'not exported'
	}
}

Describe 'Health pipe policy line' {
	It 'Format-PipePolicyInfo reports counts, modes and names only' {
		$Co = @([PSCustomObject]@{ Name = 'NPCoA'; Mode = 'Enforce'; Policy = @{ AllowedFunctions = @('A', 'B') } })
		$L = InModuleScope NamedPipe -Parameters @{ Co = $Co } { Format-PipePolicyInfo -Policy @{ Mode = 'Audit'; AllowedFunctions = @('x'); AllowedCommands = @('c1', 'c2') } -Source 'file' -CoConsumer $Co -Skipped @('Gone') }
		$L | Should -Be 'policy=file;mode=Audit;functions=1;commands=2;learn=no;co=NPCoA:Enforce:2;skipped=Gone'
	}
	It 'Format-PipePolicyInfo copes with no policy at all' {
		(InModuleScope NamedPipe { Format-PipePolicyInfo }) | Should -Be 'policy=none;mode=none;functions=0;commands=0;learn=no;co=;skipped='
	}
	It 'Get-PipeRequestStatus -Policy parses the POLICY reply' {
		Mock Invoke-PipeHealthCommand { if ($Command -eq 'POLICY') { 'POLICY:policy=file;mode=Enforce;functions=3;commands=0;learn=no;co=NPCoA:Enforce:2,NPCoB:Audit:1;skipped=Gone' } else { 'STATUS:idle' } } -ModuleName NamedPipe
		$S = Get-PipeRequestStatus -PipeInfo ([PSCustomObject]@{}) -Policy
		$S.State | Should -Be 'Idle'
		$S.Policy.Source | Should -Be 'file'
		$S.Policy.Mode | Should -Be 'Enforce'
		$S.Policy.Functions | Should -Be 3
		@($S.Policy.CoConsumers).Count | Should -Be 2
		$S.Policy.CoConsumers[1].Mode | Should -Be 'Audit'
		@($S.Policy.Skipped) | Should -Be @('Gone')
	}
	It 'Get-PipeRequestStatus without -Policy leaves Policy empty' {
		Mock Invoke-PipeHealthCommand { 'STATUS:idle' } -ModuleName NamedPipe
		(Get-PipeRequestStatus -PipeInfo ([PSCustomObject]@{})).Policy | Should -BeNullOrEmpty
	}
}

Describe 'Event ids 4520 and 4521' {
	BeforeEach { $global:NP21Events = [System.Collections.Generic.List[object]]::new() }
	It 'CoSkipped is 4520 (Warning) and CoLoaded is 4521 (Information)' {
		InModuleScope NamedPipe { $null = Write-PipePolicyEvent -Kind CoSkipped -Text 'skipped'; $null = Write-PipePolicyEvent -Kind CoLoaded -Text 'loaded' }
		($global:NP21Events | Where-Object { $_.Id -eq 4520 }).Type | Should -Be 'Warning'
		($global:NP21Events | Where-Object { $_.Id -eq 4521 }).Type | Should -Be 'Information'
	}
}

Describe 'Live server: co-consumers in a real session' -Tag 'Integration' {
	BeforeEach { $global:NP21Events = [System.Collections.Generic.List[object]]::new() }
	BeforeAll {
		Remove-TestModule
		$null = New-Mod 'NPCoLive' @('Get-LiveThing', 'Get-LiveOther') "@{ Mode = 'Enforce'; AllowedCommands = @(); AllowedFunctions = @('Get-LiveThing') }"
		$null = New-Mod 'NPPolLive' @('Get-LivePrim') "@{ Mode = 'Audit'; AllowedCommands = @('Get-LivePrim', 'Write-Output'); AllowedFunctions = @('Get-LivePrim'); CoConsumers = @('NPCoLive', 'NPMissingLive') }"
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
	It 'serves the co-consumer under its own policy, reports it, skips the missing one, and applies the stricter mode to script text' {
		# The primary asks for Audit; the co-consumer is Enforce, so Enforce wins for script text and the primary's AllowedCommands apply.
		$S = Start-Live 'NPPolLive'
		try
		{
			(Send-Live $S 'FunctionCall' 'Get-LiveThing').Result | Should -Be 'NPCoLive:Get-LiveThing'
			[string](Send-Live $S 'FunctionCall' 'Get-LiveOther').Error | Should -Match 'blocked by pipe request policy'
			(Send-Live $S 'FunctionCall' 'Get-LivePrim').Result | Should -Be 'NPPolLive:Get-LivePrim'
			[string](Send-Live $S 'ScriptBlock' 'Get-Date').Error | Should -Match 'blocked by pipe request policy'
			$St = Get-PipeRequestStatus -PipeInfo $S.ServerClientParams -Policy
			# The status line reports the primary's own policy (Audit); script text is Enforce through the separate script-text policy (checked above).
			$St.Policy.Mode | Should -Be 'Audit'
			@($St.Policy.CoConsumers | ForEach-Object Name) | Should -Be @('NPCoLive')
			@($St.Policy.Skipped) | Should -Be @('NPMissingLive')
		}
		finally { Stop-Live $S }
	}
	It 'a client cannot add a co-consumer through the session options' {
		$null = New-Mod 'NPCoExtra' @('Get-ExtraThing') "@{ Mode = 'Enforce'; AllowedFunctions = @('Get-ExtraThing') }"
		$S = Start-Live 'NPPolLive' @{ RequestPolicy = @{ CoConsumers = @('NPCoExtra'); AllowedFunctions = @('Get-ExtraThing') } }
		try
		{
			[string](Send-Live $S 'FunctionCall' 'Get-ExtraThing').Error | Should -Match 'not exported'
		}
		finally { Stop-Live $S }
	}
}
