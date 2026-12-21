Function Write-PipePolicyAuditEvent
{
	<#
		.SYNOPSIS
		Records, in the Application Event Log, that a request policy running in Audit mode would have blocked a request.

		.DESCRIPTION
		0.18. Called by Get-SBResult when RequestPolicy.Mode is 'Audit' and the policy check fails; the request then runs unchanged.
		Writes one Warning entry (source NamedPipe, event id 4514) and a line in the server diagnostics log buffer. The text carries the
		request id, the first command name and the blocking reasons without the request text or any argument value (see
		Format-PipePolicyReason). Never throws.

		.PARAMETER Reason
		The Reason string returned by Test-RequestPolicy.

		.PARAMETER Request
		The assembled request text; only the first command name is taken from it.

		.PARAMETER RequestId
		The frame id of the request being answered (0 if unknown).

		.OUTPUTS
		System.String - the text that was recorded.
	#>
	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one audit record; there is nothing to preview.')]
	[CmdletBinding()]
	[OutputType([string])]
	Param (
		[Parameter(Mandatory)]
		[AllowEmptyString()]
		[String]$Reason,

		[Parameter(Mandatory)]
		[AllowEmptyString()]
		[String]$Request,

		[Int]$RequestId = 0
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Summary = Format-PipePolicyReason -Reason $Reason -Request $Request
		$Private:Text = 'NamedPipe request policy AUDIT (PID {0}, request {1}): would have blocked, request allowed to run. First command: {2}. Reasons: {3}' -f $PID, $RequestId, $Private:Summary.Command, $Private:Summary.Reasons
		Add-ServerLogEntry -Message $Private:Text
		Write-PipeEventLogEntry -EventId 4514 -EntryType Warning -Text $Private:Text
		$Private:Text
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Write-PipePolicyAuditEvent: building the audit record failed - the request still runs (Audit mode never blocks)' -ErrorRecord $_
	}
}
