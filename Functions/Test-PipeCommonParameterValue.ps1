Function Test-PipeCommonParameterValue
{
	<#
		.SYNOPSIS
		Decides whether a common parameter in a request is acceptable: Verbose always, ErrorAction only as Stop, every other one never.

		.DESCRIPTION
		0.22. ErrorAction = SilentlyContinue / Ignore / Continue would let a failure inside an allowed function come back as success, and the
		*Variable, *Action and Debug parameters change what the function writes or where. Stop is accepted because consumers send it.
		The value may arrive deserialized: the text Stop in any case, the ActionPreference value, or its number (taken from the enum, 1).

		.PARAMETER Name
		The common parameter's full name (from Resolve-PipeCommonParameter).

		.PARAMETER Value
		The value the request carries.

		.OUTPUTS
		Boolean - $true when it may be passed on.
	#>
	[CmdletBinding()]
	[OutputType([Boolean])]
	Param (
		[Parameter(Mandatory)][String]$Name,
		[AllowNull()]$Value = $null
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }
	Try
	{
		If ($Name -ieq 'Verbose') { Return $true }
		If ($Name -ieq 'ErrorAction')
		{
			If ($null -eq $Value) { Return $false }
			$Private:Text = ([String]$Value).Trim()
			Return ($Private:Text -ieq 'Stop' -or $Private:Text -eq [String][Int][System.Management.Automation.ActionPreference]::Stop)
		}
		$false
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Test-PipeCommonParameterValue: judging a common parameter failed - it is refused' -ErrorRecord $_
		$false
	}
}