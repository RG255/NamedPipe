Function Write-PipePolicyEvent
{
	<#
		.SYNOPSIS
		Records a request-policy event in the server diagnostics buffer and the Application Event Log (source NamedPipe).

		.DESCRIPTION
		0.20. One place for the request-policy events other than the Audit record (4514, Write-PipePolicyAuditEvent):

		  Audit             4514  Warning      a function-call request the policy would have refused (script-text Audit records use Write-PipePolicyAuditEvent)
		  Refused           4515  Warning      a request was refused under Enforce
		  LoadFailure       4516  Error        the policy file could not be used; every request is refused
		  Learn             4517  Information  learn mode started, stopped or was not allowed
		  EntryIgnored      4518  Warning      a policy file entry was ignored (never-allow list, bad name)
		  NoPolicy          4519  Warning      no policy is in force for this server
		  CoSkipped         4520  Warning      0.21: a co-consumer named by the primary policy is not installed or was refused, and is skipped
		  CoLoaded          4521  Information  0.21: a co-consumer was loaded; its functions run under its own policy

		The text must never contain request arguments, parameter values, output or a path outside the consumer folder name: callers pass
		command names, function names and reason categories only. Never throws.

		.PARAMETER Kind
		Which event to write.

		.PARAMETER Text
		The message text.

		.OUTPUTS
		System.String - the text that was recorded.
	#>
	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one audit record; there is nothing to preview.')]
	[CmdletBinding()]
	[OutputType([String])]
	Param (
		[Parameter(Mandatory)]
		[ValidateSet('Audit', 'Refused', 'LoadFailure', 'Learn', 'EntryIgnored', 'NoPolicy', 'CoSkipped', 'CoLoaded')]
		[String]$Kind,

		[Parameter(Mandatory)]
		[String]$Text
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Id = 4519
		$Private:Type = 'Warning'
		Switch ($Kind)
		{
			'Audit'        { $Private:Id = 4514; $Private:Type = 'Warning' }
			'Refused'      { $Private:Id = 4515; $Private:Type = 'Warning' }
			'LoadFailure'  { $Private:Id = 4516; $Private:Type = 'Error' }
			'Learn'        { $Private:Id = 4517; $Private:Type = 'Information' }
			'EntryIgnored' { $Private:Id = 4518; $Private:Type = 'Warning' }
			'NoPolicy'     { $Private:Id = 4519; $Private:Type = 'Warning' }
			'CoSkipped'    { $Private:Id = 4520; $Private:Type = 'Warning' }
			'CoLoaded'     { $Private:Id = 4521; $Private:Type = 'Information' }
		}
		If ($Text.Length -gt 2000) { $Text = $Text.Substring(0, 2000) }
		Add-ServerLogEntry -Message $Text
		Write-PipeEventLogEntry -EventId $Private:Id -EntryType $Private:Type -Text $Text
		$Text
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Write-PipePolicyEvent: recording a request-policy event failed - the policy decision itself is not affected' -ErrorRecord $_
	}
}
