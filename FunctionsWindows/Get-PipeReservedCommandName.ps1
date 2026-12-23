Function Get-PipeReservedCommandName
{
	<#
		.SYNOPSIS
		Returns the command names a co-consumer must not export: the primary module's exports and the commands its policy allows.

		.DESCRIPTION
		0.22. Script-text requests run in the shared session, so a co-consumer exporting a name the primary exports, or one the
		primary's AllowedCommands lists, could answer in its place. Resolve-PipeCoConsumer refuses such a co-consumer.

		.PARAMETER Policy
		The primary's policy hashtable, or $null.

		.PARAMETER Module
		The primary consumer module object, or $null.
		0.22.1: throws when the list cannot be built, so the caller refuses every co-consumer instead of checking against an empty list.

		.OUTPUTS
		System.String[]
	#>
	[CmdletBinding()]
	[OutputType([String[]])]
	Param (
		[AllowNull()]$Policy = $null,
		[AllowNull()]$Module = $null
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Names = [System.Collections.Generic.List[String]]::new()
		If ($null -ne $Module) { ForEach ($Private:K in $Module.ExportedCommands.Keys) { $Private:Names.Add([String]$Private:K) } }
		If ($null -ne $Policy) { ForEach ($Private:C in @($Policy['AllowedCommands'])) { If ($Private:C) { $Private:Names.Add([String]$Private:C) } } }
		Return [String[]]@($Private:Names | Select-Object -Unique)
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Get-PipeReservedCommandName: listing the reserved command names failed - the caller refuses every co-consumer' -ErrorRecord $_
		Throw ('the reserved command names could not be listed ({0})' -f $_.Exception.Message)
	}
}
