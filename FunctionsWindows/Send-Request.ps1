Function Send-Request
{
	<#
    .SYNOPSIS
    Assembles and sends a request from the client to the server through the named pipe.

    .DESCRIPTION
    Prepares a DataObject with the specified request and type, sends it to the server
    via Send-Data, and waits for the response. Handles error conditions and progress
    information from the server.

    This function is the primary client-side interface for communicating with the server.
    It supports three request types: ScriptBlock (execute commands), Security (query pipe ACLs),
    and ExitPipe (close the connection).

    Typically called using pipeline syntax:
      'Get-Process' | Send-Request @SendRequestParams

    .PARAMETER Request
    The command string or scriptblock text to send to the server for execution.
    Accepts pipeline input. For ExitPipe requests, pass $Null or an empty string.

    .PARAMETER Type
    The type of request: 'ScriptBlock' to execute commands, 'FunctionCall' to call a function of the
    consumer module by name (0.20: the request text is only the function name and the parameters,
    set on DataObject.Parameters as a hashtable, are passed as data and never parsed), 'Security' to
    query pipe access control, or 'ExitPipe' to close the connection.

    .PARAMETER PipeInfo
    The pipe connection object containing Writer, Reader, and connection metadata.

    .PARAMETER DataObject
    The data structure used for client-server communication. Contains fields for
    request, result, error, parameters, and process identity information.

    .PARAMETER NoExitOnError
    When specified, Send-Request also writes a server-side error's text to the
    information stream (shown on the console) as the response arrives. It never
    closes the connection either way: the DataObject, with its Error property, is
    always returned to the caller, who decides what to do. Leave it off when the
    caller reports the error itself, or the same text is shown twice.

    .PARAMETER TimeoutSeconds
    Inactivity limit in seconds (0 = wait for ever, the default). Each progress message from the
    server (Send-ProgressInfo) restarts it. On expiry the request is cancelled; if the server does
    not honour the cancel within CancelGraceSeconds the server is killed unless NoKillOnTimeout is set.
    A timed-out request is abandoned, not rolled back.

    .PARAMETER MaxRuntimeSeconds
    Absolute limit in seconds for the whole request (0 = none, the default). Progress messages
    cannot extend it. Expiry is handled the same way as TimeoutSeconds.

    .PARAMETER CancelGraceSeconds
    How long, in seconds (1 to 600, default 5), to wait for the server to honour a cancel before
    escalating to a kill.

    .PARAMETER NoKillOnTimeout
    When the cancel is not honoured, return instead of killing the server. The session then has an
    unresolved request: Send-Request refuses further requests on it, so call Stop-PipeSession
    (-Force if needed) and start a new session.

    .EXAMPLE
    $SendRequestParams.DataObject = 'Get-Process | Select-Object -First 5' |
    Send-Request @SendRequestParams
    Sends a ScriptBlock request to execute Get-Process on the server.

    .EXAMPLE
    $SendRequestParams.DataObject.Parameters = @{ Name = 'Sample'; Count = 3 }
    $SendRequestParams.Type = 'FunctionCall'
    $SendRequestParams.DataObject = 'Get-MyModuleThing' | Send-Request @SendRequestParams
    Calls the function Get-MyModuleThing, exported by the consumer module the server loaded, with
    -Name 'Sample' -Count 3 passed as data.

    .EXAMPLE
    $SendRequestParams.Type = 'Security'
    $SendRequestParams.DataObject = '' | Send-Request @SendRequestParams
    Queries the pipe's security/ACL information.

    .EXAMPLE
    $SendRequestParams.Type = 'ExitPipe'
    $SendRequestParams.DataObject = $Null | Send-Request @SendRequestParams
    Closes the pipe connection and exits the server.

    .INPUTS
    System.String - The request command via pipeline.

    .OUTPUTS
    The DataObject with the server's response in the Result property,
    or error information in the Error property.
  #>


	[CmdletBinding()]
	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseProcessBlockForPipelineCommand', '', Justification = 'Send-Request takes exactly one request string per call by design (never a multi-item pipeline); the end block is intentional.')]
	param
	(
		[Parameter(ValueFromPipeline ,Mandatory,HelpMessage = 'Please supply the request String')]
		[Allowemptystring()]
		[String]$Request,
		[Parameter(Mandatory,HelpMessage = 'Please supply the Type For this command')]
		[Validateset('Security', 'ScriptBlock', 'FunctionCall', 'ExitPipe', 'Disconnect', 'Handoff')]
		[Validatescript({
				$_ -imatch $StrSecurity -or
				$_ -imatch $StrScriptBlock -or
				$_ -imatch $StrFunctionCall -or
				$_ -imatch $StrExitPipe -or
				$_ -imatch $StrDisconnect -or
				$_ -imatch $StrHandoff
			})]
		[String]$Type,
		[Parameter(Mandatory,HelpMessage = 'Please supply the PipeInfo Object')]
		$PipeInfo,
		[Parameter(Mandatory,HelpMessage = 'Please supply the Data Object')]
		$DataObject,
		[Switch]$NoExitOnError,
		[ValidateRange(0, 86400)]
		[Int]$TimeoutSeconds = 0,
		[ValidateRange(0, 86400)]
		[Int]$MaxRuntimeSeconds = 0,
		[ValidateRange(1, 600)]
		[Int]$CancelGraceSeconds = 5,
		[Switch]$NoKillOnTimeout
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:ProgressInfo = $False
	$DataObject.$StrType = $Type
	$DataObject.$StrRequest = $Request

	if ($Type -eq $StrScriptBlock -and $Request)
	{
		$Private:errors = $null
		$null = [System.Management.Automation.Language.Parser]::ParseInput($Request, [ref]$null, [ref]$Private:errors)
		if ($Private:errors -and $Private:errors.Count -gt 0)
		{
			$DataObject.$StrError = "Client-side syntax validation failed: $($Private:errors[0].Message)"
			return $DataObject
		}
	}

	# 0.20: a function-call request is a plain function name plus a parameter dictionary. Checked here as well as on the server,
	# so a mistake is reported without a round trip.
	If ($Type -eq $StrFunctionCall)
	{
		$Private:FnParams = $DataObject.$StrParameters
		If ($Request -notmatch '^[A-Za-z_][A-Za-z0-9_\-\.]{0,127}$')
		{
			$DataObject.$StrError = 'Send-Request: a FunctionCall request needs the plain name of a function as its request text (no script, spaces or parameters).'
			return $DataObject
		}
		If ($null -ne $Private:FnParams -and $Private:FnParams -isnot [System.Collections.IDictionary] -and $Private:FnParams -isnot [PSCustomObject])
		{
			$DataObject.$StrError = 'Send-Request: the Parameters of a FunctionCall request must be a hashtable, an ordered dictionary or a PSCustomObject, not text.'
			return $DataObject
		}
	}

	# Code review 2026-10-20: a previous timed request whose CANCEL was not honoured (-NoKillOnTimeout) leaves its
	# response still owed on this pipe (PendingRead). Sending now would make Receive-Data hand that stale response to
	# THIS request and desync the stream for the rest of the session, so refuse and say why.
	If ($null -ne $PipeInfo.$StrPendingRead)
	{
		$DataObject.$StrError = 'Send-Request: an earlier timed request on this session is still unresolved (its cancel was not honoured). Stop-PipeSession and start a new session; sending another request here would return the earlier request''s answer.'
		return $DataObject
	}

	# 0.16 timeouts (both 0 = unbounded, the historic behaviour). Armed on PipeInfo for THIS call only; Receive-Data
	# enforces them per read and Resolve-PipeRequestTimeout escalates (CANCEL, then KILL) when one expires.
	$Private:RequestObject = $DataObject
	$Private:Timed = ($TimeoutSeconds -gt 0 -or $MaxRuntimeSeconds -gt 0)
	If ($Private:Timed)
	{
		$PipeInfo.$StrReadTimeoutMs = [int]($TimeoutSeconds * 1000)
		$PipeInfo.$StrDeadlineTicks = If ($MaxRuntimeSeconds -gt 0) { [DateTime]::UtcNow.AddSeconds($MaxRuntimeSeconds).Ticks } Else { [long]0 }
		$PipeInfo.$StrTimedOut      = $null
	}
	Try
	{
		$DataObject = Send-Data -DataObject $DataObject -PipeInfo $PipeInfo
		do
		{
			If ($Private:ProgressInfo)
			{$DataObject = Receive-Data -PipeInfo $PipeInfo -ErrorAction Stop}
			# A timed read expired (on the first read inside Send-Data, or on a later one): CANCEL, wait, then KILL
			# unless -NoKillOnTimeout. A honoured cancel returns the server's own Cancelled response and the session
			# stays open for the caller to decide; otherwise the original request object comes back with Error set.
			If ($PipeInfo.$StrTimedOut)
			{
				$DataObject = Resolve-PipeRequestTimeout -PipeInfo $PipeInfo -RequestObject $Private:RequestObject -Reason $PipeInfo.$StrTimedOut -GraceSeconds $CancelGraceSeconds -NoKill:$NoKillOnTimeout
			}
			$Private:ProgressInfo = $False
			if ($DataObject.$Strerror)
			{
				If ($NoExitOnError)
				{Write-Information -MessageData $DataObject.Error -InformationAction Continue}
				# Always return DataObject with error to caller - never auto-exit the pipe.
				# Callers check $DataObject.$StrError and decide what to do (rollback, Stop-PipeSession, etc.)
			}
			If ($DataObject.$StrProgressInfo)
			{
				$Private:ProgressInfo = $True
				Switch ($DataObject.$StrType)
				{
					$StrConsole
					{Write-Information -MessageData ('{0}' -f $DataObject.$StrProgressInfo) -InformationAction Continue}
					$StrConsoleStop
					{Write-Information -MessageData ('{0}' -f $DataObject.$StrProgressInfo) -InformationAction stop}
				}
			}
		}
		while ($Private:ProgressInfo)
	}
	Finally
	{
		If ($Private:Timed)
		{
			$PipeInfo.$StrReadTimeoutMs = 0
			$PipeInfo.$StrDeadlineTicks = [long]0
			$PipeInfo.$StrTimedOut      = $null
		}
	}
	# Rotate completed request to Last* fields so stale data doesn't confuse debugging
	$DataObject.$StrLastRequest    = $DataObject.$StrRequest
	$DataObject.$StrLastParameters = $DataObject.$StrParameters
	$DataObject.$StrLastData       = $DataObject.$StrData
	$DataObject.$StrRequest        = $Null
	$DataObject.$StrParameters     = $Null
	$DataObject.$StrData           = $Null
	$DataObject
}
