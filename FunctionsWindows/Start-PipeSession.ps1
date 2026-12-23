Function Start-PipeSession
{
	<#
		.SYNOPSIS
		Sets up a complete named pipe session (server + client) in a single call.

		.DESCRIPTION
		Replaces the ~20 lines of boilerplate required to establish a named pipe
		session. Creates MyOptions, ServerClientParams, and SendRequestParams,
		starts the server process, connects the client, and returns both parameter
		objects ready for use with Send-Request.

		Stores ModuleToLoad info into ServerClientParams so the spawned server
		imports the correct module (e.g. VHD). Defaults to NamedPipe itself.
		Consumer modules override via Options: @{ $StrModuleToLoad = @{Name='VHD'; Version='0.1'} }

		.PARAMETER MyParameters
		The caller's bound parameters, typically $PSCmdlet.MyInvocation.BoundParameters.
		These flow through Set-ObjectParameterSet to configure the pipe session.

		.PARAMETER Options
		Optional hashtable of overrides to apply to MyOptions after initial creation.
		Example: @{ $StrAdminRequired = $True; $StrWindowStyle = $StrMinimized }
		MaxMessageSize limits one serialized message (characters). An elevated server only starts when NamedPipe and the
		consumer module are in administrator-only folders and PowerShell itself is too; AllowUntrustedModulePath = $true
		(development only) warns instead.

		.PARAMETER AccessList
		Optional string array of pipe security identifiers.
		Format: 'DOMAIN\User:Allow:ReadWrite'
		If not provided, defaults to the current user only.

		.EXAMPLE
		$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters
		$ServerClientParams = $Session.$StrServerClientParams
		$SendRequestParams  = $Session.$StrSendRequestParams

		.EXAMPLE
		$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
			$StrAdminRequired = $True
			$StrWindowStyle   = $StrMinimized
		}

		.OUTPUTS
		Ordered hashtable with keys $StrServerClientParams and $StrSendRequestParams.
	#>

	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The session is what a caller running with -WhatIf needs in order to preview; it must always start.')]
	[CmdletBinding()]
	Param(
		[Parameter(Mandatory)]
		[System.Collections.IDictionary]$MyParameters,
		[HashTable]$Options = @{},
		[String[]]$AccessList
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	# Step 1: Create MyOptions from caller's bound parameters
	$Private:MyOptions = Set-ObjectParameterSet -Dataset $StrMyOptions -MyParameters $MyParameters

	# Step 2: Apply any overrides
	foreach ($Private:Key in $Options.Keys)
	{$Private:MyOptions.$Private:Key = $Options[$Private:Key]}

	# Step 3: Handle AccessList - pass through MyOptions so Set-ObjectParameterSet Server picks it up
	if ($AccessList)
	{$Private:MyOptions.$StrAccessIdentifier = $AccessList}
	elseif (-not $MyParameters.$StrAccessIdentifier)
	{
		# Default to current user only
		$Private:MyOptions.$StrAccessIdentifier = @(
			'{0}:Allow:ReadWrite' -f [Security.Principal.WindowsIdentity]::GetCurrent().Name
		)
	}

	# Step 4: Create ServerClientParams (server side) and SendRequestParams
	$Private:ServerClientParams = Set-ObjectParameterSet -Server -Dataset $StrServerClientParams -MyParameters $Private:MyOptions -MyOptions $Private:MyOptions
	# Carry the CLIENT's function-trace settings across to a spawned server (2026-09-16). Environment
	# variables ARE inherited by a normally-spawned child process, but NOT across a -Verb RunAs
	# elevation boundary (that goes through a separate broker process which gives the new process a
	# fresh environment, not inherited from the caller) - confirmed live as the reason a genuinely
	# UAC-elevated NamedPipe server produced zero trace output despite the client having tracing on.
	# ServerClientParams already crosses this exact boundary via ConvertTo-Serial/-SerialData
	# regardless of elevation, so stamping these two values onto it here and restoring them from it in
	# Start-PipeServerOrClient.ps1's spawn bootstrap (before the module even loads) reaches the
	# elevated side reliably either way. $env:MyFunctionTraceSessionId's own doc already claimed this
	# mechanism existed - it did not; this is that mechanism, finally built for real.
	$Private:ServerClientParams.FunctionTraceEnabled   = $env:MyFunctionTraceEnabled
	$Private:ServerClientParams.FunctionTraceSessionId = $env:MyFunctionTraceSessionId
	$Private:ServerClientParams.FunctionTraceFilter    = $env:MyFunctionTraceFilter
	$Private:SendRequestParams = Set-ObjectParameterSet -Dataset $StrSendRequestParams -MyParameters $Private:ServerClientParams

	# Debug output
	If ($Private:ServerClientParams.$StrInfoDisplay -band 2)
	{
		Show-VerboseData -Object $Private:ServerClientParams.$StrPipeParams -Display -Title 'Initial PipeParam'
		Show-VerboseData -Object $Private:ServerClientParams -Display -Title 'ServerClient Parameters'
		Show-VerboseData -Object $Private:ServerClientParams.$StrModuleToLoad -Display -Title 'Module to load in Spawned process'
		Show-VerboseData -Object $Private:SendRequestParams.$StrDataObject -Display -Title 'DataObject Before Server started'
	}

	# Step 6: Start the server
	$Private:SendRequestParams.$StrDataObject.$StrServerPID = Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $Private:ServerClientParams -Encoding Utf8)
	# The client connects only to a pipe served by the process just started (checked before it sends the nonce).
	$Private:ServerClientParams.$StrExpectedServerPid = [uint32]$Private:SendRequestParams.$StrDataObject.$StrServerPID
	If ($Private:ServerClientParams.$StrInfoDisplay -band 2)
	{Show-VerboseData -Object $Private:SendRequestParams.$StrDataObject -Display -Title 'DataObject Before Client started'}

	# Step 7: Switch to client and connect
	$Private:ServerClientParams = Set-ObjectParameterSet -Client -Dataset $StrServerClientParams -MyParameters $Private:ServerClientParams -MyOptions $Private:MyOptions

	$Private:SendRequestParams.$StrDataObject.$StrClientPID = $Pid
	$Private:SendRequestParams.$StrDataObject.$StrClientUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name

	$Private:ServerClientParams.$StrPipeInfo = Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $Private:ServerClientParams -Encoding Utf8)
	$Private:SendRequestParams.$StrPipeInfo = $Private:ServerClientParams.$StrPipeInfo

	If ($Private:ServerClientParams.$StrInfoDisplay -band 2)
	{Show-VerboseData -Object $Private:ServerClientParams.$StrPipeInfo -Display -Title 'PipeInfo after Client Started'}

	# Step 8: Error check
	if ($Private:ServerClientParams.$StrPipeInfo.$StrError)
	{
		$Private:ServerClientParams.$StrPipeInfo[0] | Write-Host
		# This is the CLIENT's own initial connection setup, checked before Start-PipeSession ever
		# returns a usable session - there is no working session/pipe yet for this to collapse, only a
		# failed attempt to establish one.
		throw 'Start-PipeSession: A fatal error has occurred, cannot continue!'
	}

	# Step 8a (0.22.1): RedactPattern bit 4 (a consumer ScriptBlock) is no longer run, so a session that still sets it shows its request text hidden.
	$Private:RedactOption = $Private:ServerClientParams.$StrRedactPattern
	If ($Private:RedactOption -is [System.Collections.IDictionary] -and ([Int]$Private:RedactOption['Option'] -band $RedactBitCommand))
	{ Write-Warning -Message 'NamedPipe: RedactPattern.Command (bit 4) is no longer supported and is not run; the server hides the whole request text in its display and trace lines instead. Use the built-in scrubbing (bit 1) or a Pattern (bit 2).' }

	# Step 8b (0.22): the server opens its health pipe only after it has loaded the policy and any co-consumers, so wait (at most 10 s,
	# best effort) until it answers; a Test-PipeSession right after this call is then reliable. Stops early when the server process has gone.
	$Private:ReadyPipeInfo = $Private:ServerClientParams.$StrPipeInfo
	If ($Private:ReadyPipeInfo.$StrPipe -and $Private:ReadyPipeInfo.$StrPipe.IsConnected)
	{
		$Private:ReadyDeadline = [DateTime]::UtcNow.AddSeconds(10)
		$Private:ReadyPid = [uint32]$Private:ServerClientParams.$StrExpectedServerPid
		$Private:Ready = $false
		$Private:ServerGone = $false
		While (-not $Private:Ready -and -not $Private:ServerGone -and [DateTime]::UtcNow -lt $Private:ReadyDeadline)
		{
			$Private:Ready = [Bool](Test-PipeSession -PipeInfo $Private:ReadyPipeInfo -TimeoutMs 500)
			If ($Private:Ready) { Break }
			If ($Private:ReadyPid -ne 0 -and -not (Get-Process -Id $Private:ReadyPid -ErrorAction SilentlyContinue)) { $Private:ServerGone = $true; Break }
			Start-Sleep -Milliseconds 200
		}
		If (-not $Private:Ready)
		{
			If ($Private:ServerGone) { Write-Warning -Message ('NamedPipe: the server process (PID {0}) has exited; the session is not usable.' -f $Private:ReadyPid) }
			Else { Write-Warning -Message 'NamedPipe: the server did not answer within 10 seconds; the session may not be ready yet.' }
		}
	}

	# Step 9: Return both parameter objects
	[Ordered]@{
		$StrServerClientParams = $Private:ServerClientParams
		$StrSendRequestParams  = $Private:SendRequestParams
	}
}
