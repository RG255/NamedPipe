#!/usr/bin/env pwsh
#requires -Version 5.0
<#
    .SYNOPSIS
    Live check of what an ELEVATED server may load (0.20). Run by hand from a NON-ELEVATED shell.

    .DESCRIPTION
    Without -Deployed it uses the source tree of this version:
      1. an elevated session is refused, with no UAC prompt, because the tree is not admin-only;
      2. with AllowUntrustedModulePath it warns and starts (ONE UAC prompt, it may be on the taskbar).
      Needs (0.22): an administrator must first set the machine-wide DWORD HKLM\SOFTWARE\NamedPipe\AllowUntrustedModulePath = 1;
      without it the elevated server ignores the switch, warns, and refuses to start from the source tree. Remove the value afterwards.
    With -Deployed it uses the NamedPipe 0.22 installed under Program Files: an elevated session starts with no
    warning (ONE UAC prompt), and the server's module path and loaded NamedPipe copy are checked.

    Run under powershell.exe and under pwsh.exe.

    .PARAMETER Deployed
    Check the deployed copy instead of the source tree.

    .EXAMPLE
    pwsh.exe -NoProfile -File .\Test-ElevatedCodePath.ps1

    .EXAMPLE
    pwsh.exe -NoProfile -File .\Test-ElevatedCodePath.ps1 -Deployed
#>
[CmdletBinding()]
Param ([Switch]$Deployed)

$Script:Failed = 0
function Assert-Case
{
	param([string]$Label, [bool]$Condition)
	if ($Condition) { Write-Host ('[PASS] {0}' -f $Label) -ForegroundColor Green }
	else { Write-Host ('[FAIL] {0}' -f $Label) -ForegroundColor Red; $Script:Failed++ }
}

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))
{
	Write-Host 'SKIP: this shell is already elevated. Run from a non-elevated shell.' -ForegroundColor Yellow
	exit 0
}

Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
if ($Deployed)
{
	$Folder = 'WindowsPowerShell\Modules'
	if ($PSVersionTable.PSVersion.Major -gt 5) { $Folder = 'PowerShell\Modules' }
	$Manifest = Join-Path -Path $env:ProgramFiles -ChildPath "$Folder\NamedPipe\0.22\NamedPipe.psd1"
}
else { $Manifest = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'NamedPipe.psd1' }
Import-Module -Name $Manifest -Force -ErrorAction Stop

function Start-Elevated
{
	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Starting the elevated session is the purpose of this live check.')]
	param([hashtable]$Extra = @{})
	$Options = @{ AdminRequired = $true; WindowStyle = 'Minimized' } + $Extra
	Start-PipeSession -MyParameters ([ordered]@{}) -Options $Options -WarningVariable +Script:Warnings
}

function Test-Elevated
{
	param($Session)
	$Params = $Session.SendRequestParams
	$Ask = {
		param([string]$Command)
		$Params.Type = 'ScriptBlock'
		$Params.DataObject = $Command | Send-Request @Params
		$Params.DataObject.Result
	}
	try
	{
		Assert-Case 'Server is elevated' ((& $Ask '([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)') -eq $true)
		$Loaded = @(& $Ask '(Get-Module NamedPipe).ModuleBase')
		Assert-Case ('One NamedPipe copy in the server: {0}' -f ($Loaded -join '; ')) ($Loaded.Count -eq 1 -and $Loaded[0] -eq (Split-Path -Path $Manifest -Parent))
		$ModulePath = [string](& $Ask '$env:PSModulePath')
		Write-Host ('  server PSModulePath: {0}' -f $ModulePath) -ForegroundColor DarkGray
		if ($Deployed)
		{ Assert-Case 'Server module path holds nothing under the user profile' ($ModulePath -notlike "*$env:USERPROFILE*") }
	}
	finally
	{
		$Params.Type = 'ExitPipe'
		$null = $null | Send-Request @Params
	}
}

$Script:Warnings = @()
if ($Deployed)
{
	Test-Elevated (Start-Elevated)
	Assert-Case 'No AllowUntrustedModulePath warning' (@($Script:Warnings | Where-Object { "$_" -match 'AllowUntrustedModulePath' }).Count -eq 0)
}
else
{
	$Refused = ''
	try { $null = Start-Elevated } catch { $Refused = $_.Exception.Message }
	Assert-Case 'Refused from the source tree (no UAC prompt should have appeared)' ($Refused -match 'not admin-only')
	Test-Elevated (Start-Elevated -Extra @{ AllowUntrustedModulePath = $true })
	Assert-Case 'The override warned' (@($Script:Warnings | Where-Object { "$_" -match 'AllowUntrustedModulePath is set' }).Count -gt 0)
}

if ($Script:Failed) { Write-Host ('{0} check(s) FAILED' -f $Script:Failed) -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed' -ForegroundColor Green
