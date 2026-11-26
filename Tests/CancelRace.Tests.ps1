#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for Get-SBResult when a CANCEL meets a request that is finishing, running or failing.

    .DESCRIPTION
    Imports the SOURCE tree of this version and gives the module the request state a pipe server would publish, so the
    request runs as a nested pipeline without a pipe. Each request sets the cancel flag (or stops its own pipeline) itself,
    which makes the cancel-versus-complete cases repeatable instead of a matter of timing. No pipe, no elevation.

    Run with: Invoke-Pester -Path .\CancelRace.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:Manifest = Join-Path -Path (Split-Path -Parent $PSScriptRoot) -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe

	Function Script:Invoke-Request
	{
		Param ([String]$Request)
		InModuleScope NamedPipe -Parameters @{ Text = $Request } {
			Param ($Text)
			$D = Set-ObjectParameterSet -Dataset 'DataObject'
			$D.Request = $Text
			Get-SBResult -DataObject $D
		}
	}
}

AfterAll {
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
}

Describe 'Get-SBResult cancel versus complete' {
	BeforeEach {
		# The same shape the server loop publishes; the global copy lets the request text reach it.
		$Global:NPCancelState = [hashtable]::Synchronized(@{
				Ps = $null; Id = 0; Sequence = 0; StartTicks = [long]0; CancelRequested = $false; DeniedCount = 0; PipeInfo = $null
			})
		InModuleScope NamedPipe { $Script:PipeRequestState = $Global:NPCancelState }
	}
	AfterEach {
		InModuleScope NamedPipe { $Script:PipeRequestState = $null }
		Remove-Variable -Name NPCancelState -Scope Global -ErrorAction SilentlyContinue
	}

	It 'runs the request through the published state (the cancel cases below depend on it)' {
		$R = Invoke-Request '[bool]$global:NPCancelState.Ps'
		$R.Result | Should -BeTrue
		$Global:NPCancelState.Sequence | Should -Be 1
	}

	It 'keeps the real result when the cancel arrives but the request still completes' {
		$R = Invoke-Request '$global:NPCancelState.CancelRequested = $true; 42'
		$R.Result | Should -Be 42
		$R.Error | Should -BeNullOrEmpty
		$R.Cancelled | Should -Not -BeTrue
	}

	It 'reports cancelled, with no result, when the request is stopped part-way' {
		$Watch = [System.Diagnostics.Stopwatch]::StartNew()
		$R = Invoke-Request '$global:NPCancelState.CancelRequested = $true; $null = $global:NPCancelState.Ps.BeginStop($null, $null); Start-Sleep -Seconds 20; 42'
		$Watch.Stop()
		$Watch.Elapsed.TotalSeconds | Should -BeLessThan 10
		$R.Result | Should -BeNullOrEmpty
		[string]$R.Error | Should -Match 'Request cancelled by the client'
		$R.Cancelled | Should -BeTrue
	}

	It 'marks a request cancelled, and keeps its error, when it is cancelled and then throws' {
		$R = Invoke-Request '$global:NPCancelState.CancelRequested = $true; throw ''boom-after-cancel'''
		$R.Result | Should -BeNullOrEmpty
		($R.Error | Out-String) | Should -Match 'boom-after-cancel'
		$R.Cancelled | Should -BeTrue
	}

	It 'does not mark an ordinary failure as cancelled' {
		$R = Invoke-Request 'throw ''plain-failure'''
		($R.Error | Out-String) | Should -Match 'plain-failure'
		$R.Cancelled | Should -Not -BeTrue
	}

	It 'clears the published state, so the next request is not marked cancelled (after: <Name>)' -ForEach @(
		@{ Name = 'a late cancel'; First = '$global:NPCancelState.CancelRequested = $true; 1' }
		@{ Name = 'a stop'; First = '$global:NPCancelState.CancelRequested = $true; $null = $global:NPCancelState.Ps.BeginStop($null, $null); Start-Sleep -Seconds 20' }
		@{ Name = 'a cancel then a throw'; First = '$global:NPCancelState.CancelRequested = $true; throw ''x''' }
	) {
		$null = Invoke-Request $First
		$Global:NPCancelState.CancelRequested | Should -BeFalse
		$Global:NPCancelState.Ps | Should -BeNullOrEmpty
		$Global:NPCancelState.Id | Should -Be 0
		$R = Invoke-Request '''next'''
		$R.Result | Should -Be 'next'
		$R.Error | Should -BeNullOrEmpty
		$R.Cancelled | Should -Not -BeTrue
	}
}
