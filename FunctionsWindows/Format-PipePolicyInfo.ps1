Function Format-PipePolicyInfo
{
	<#
		.SYNOPSIS
		Builds the one-line description of the request policy a server enforces, as reported by the health pipe's POLICY command.

		.DESCRIPTION
		0.21. The line holds counts, modes and module names only: never a command or function list, a path or a request. It is kept
		under 900 characters because the health pipe answers one short line.
		Form: policy=<none|file|file+client|client|failed>;mode=<Audit|Enforce|none>;functions=<n>;commands=<n>;learn=<yes|no>;co=<Name:Mode:n,...>;skipped=<Name,...>[;script=<Audit|Enforce>] (script= only when the session has a script-text policy, which can be stricter than mode=)

		.PARAMETER Policy
		The effective primary policy hashtable, or $null.

		.PARAMETER Source
		Where it came from (none, file, file+client, client, failed).

		.PARAMETER LearnActive
		Whether learn mode is running.

		.PARAMETER CoConsumer
		The loaded co-consumer records (Name, Mode, Policy).

		.PARAMETER Skipped
		Names of co-consumers that were not installed or were refused.

		.PARAMETER ScriptPolicy
		0.22.1. The session's script-text policy (it can be Enforce while the primary's own Mode is Audit).

		.OUTPUTS
		System.String
	#>
	[CmdletBinding()]
	[OutputType([String])]
	Param (
		[AllowNull()]$Policy = $null,
		[AllowEmptyString()][String]$Source = 'none',
		[Bool]$LearnActive = $false,
		[AllowNull()]$CoConsumer = @(),
		[AllowNull()]$Skipped = @(),
		[AllowNull()]$ScriptPolicy = $null
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Mode = 'none'
		$Private:Functions = 0
		$Private:Commands = 0
		If ($null -ne $Policy)
		{
			$Private:Mode = [String]$Policy['Mode']
			$Private:Functions = @($Policy['AllowedFunctions']).Count
			$Private:Commands = @($Policy['AllowedCommands']).Count
		}
		$Private:Learn = 'no'
		If ($LearnActive) { $Private:Learn = 'yes' }
		$Private:Co = @(@($CoConsumer) | Where-Object { $_ } | ForEach-Object { '{0}:{1}:{2}' -f ($_.Name -replace '[^\w\.\-]', '?'), $_.Mode, @($_.Policy['AllowedFunctions']).Count }) -join ','
		$Private:Skip = @(@($Skipped) | Where-Object { $_ } | ForEach-Object { [String]$_ -replace '[^\w\.\-]', '?' }) -join ','
		$Private:ScriptPart = ''
		If ($null -ne $ScriptPolicy) { $Private:ScriptPart = ';script=' + [String]$ScriptPolicy['Mode'] }
		$Private:Line = ('policy={0};mode={1};functions={2};commands={3};learn={4};co={5};skipped={6}' -f ($Source -replace '[^\w\+\-]', '?'), $Private:Mode, $Private:Functions, $Private:Commands, $Private:Learn, $Private:Co, $Private:Skip) + $Private:ScriptPart
		If ($Private:Line.Length -gt 900) { $Private:Line = $Private:Line.Substring(0, 900) }
		$Private:Line
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Format-PipePolicyInfo: describing the request policy failed - the health pipe reports an unknown policy' -ErrorRecord $_
		'policy=unknown'
	}
}
