Function Send-Data
{
	<#
		.SYNOPSIS
		Serializes and sends a DataObject through the named pipe, with optional chunking for large data.

		.DESCRIPTION
		Takes a DataObject, serializes it, and writes it to the pipe. For large objects,
		chunking can be enabled to split the data into smaller pieces for reliable transfer.

		ChunkSize and Depth values are read from PipeInfo, which inherits them from
		ServerClientParams during pipe setup.

		When chunking is enabled:
		- Data is split into chunks of specified size
		- Each chunk is sent as a separate message
		- Progress can be reported during transfer
		- Receiver reassembles chunks automatically

		.PARAMETER DataObject
		The object containing instructions/data to send. Typically includes request type,
		parameters, and data fields.

		.PARAMETER PipeInfo
		The pipe connection object containing Writer, Reader, ChunkSize, Depth and InfoDisplay.

		.EXAMPLE
		Send-Data -DataObject $MyData -PipeInfo $PipeInfo
		Sends data using ChunkSize and Depth from PipeInfo.

		.NOTES
		Version: 2.04 2026-02-05
		- ChunkSize and Depth now sourced from PipeInfo (set via ServerClientParams)
		- Removed hardcoded parameter defaults in favour of data structure values

		.INPUTS
		DataObject - The data structure to send
		PipeInfo - The pipe connection information (includes ChunkSize, Depth, InfoDisplay)

		.OUTPUTS
		Returns DataObject with results (if client) or sends response (if server).
	#>

	[CmdletBinding(PositionalBinding = $False)]
	Param (
		[Parameter(Mandatory, HelpMessage = 'Please supply the PipeObject Object')]
		$DataObject,

		[Parameter(Mandatory, HelpMessage = 'Please supply the PipeInfo Object')]
		$PipeInfo
	)

	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	If ($DataObject.$StrServerPID -eq $PID)
	{
		# This is executed for the server, sending its RESPONSE back to the client. Request/
		# Parameters/Data are rotated to Last* and cleared because they were only ever inputs to
		# THIS request, now fulfilled. .Error is deliberately left untouched here - Get-SBResult
		# may have just set it to report a genuine failure, and this is the one hop that failure
		# has to reach the client on; clearing it here would silently erase every error result.
		$DataObject.$StrFromServerOrClient = $StrServer
		$DataObject.$StrLastRequest = $DataObject.$StrRequest
		$DataObject.$StrLastParameters = $DataObject.$StrParameters
		$DataObject.$StrRequest = $Null
		$DataObject.$StrParameters = $Null
		$DataObject.$StrData = $Null
	}
	else
	{
		# This is executed for the client, sending a new REQUEST to the server. .Error (and
		# .Result) are cleared here, not just Request/Parameters/Data, because this DataObject is
		# commonly reused across multiple dispatches on the same session (see the lazy-create-
		# and-reuse pattern in Docs\UsingFromScripts.md) - without this, a prior call's genuine failure would
		# still be sitting in .Error when a LATER, successful call returns, since nothing on the
		# success path ever resets it. This is why consumer code does not need to null .Error
		# before each Send-Request call - it already happens here, once, in the one place that
		# covers every caller.
		$DataObject.$StrFromServerOrClient = $StrClient
		$DataObject.$StrLastRequest = $Null
		$DataObject.$StrLastParameters = $Null
		$DataObject.$StrLastData = $Null
		$DataObject.$StrResult = $Null
		$DataObject.$StrError = $Null
	}

	# 0.17 integrity frame: every line written below is wrapped by ConvertTo-PipeFrame with a frame id, the payload
	# length and its SHA-256, and Receive-Data verifies all three. A client request gets a new id and remembers it as
	# the id the response must carry; the server answers (and sends progress) with the id of the request it last
	# accepted. Both ends are always the same module version, so there is no unframed fallback.
	If ($DataObject.$StrServerPID -eq $PID)
	{ $Private:FrameId = [int]$PipeInfo.$StrFrameId; $Private:FrameDir = 'S' }
	Else
	{
		$Private:FrameDir = 'C'
		$Private:FrameId = [int]$PipeInfo.$StrFrameSeq + 1
		$PipeInfo.$StrFrameSeq = $Private:FrameId
		$PipeInfo.$StrExpectFrameId = $Private:FrameId
	}

	# Note: Removed pre-serialization size validation (v2.02 > v2.03)
	# Pre-serializing just to check size caused OutOfMemory on complex objects.
	# ConvertTo-Serial handles chunking automatically based on ChunkSize parameter.
	# If ChunkSize=0, data is sent as single message (backward compatible).
	# If ChunkSize>0, data is chunked if it exceeds that size.

	# 0.22: what the server catch below needs - whether a byte of this message was written, and whether it is a progress message.
	$Private:Written = $false
	$Private:IsProgress = $null -ne $DataObject.$StrProgressInfo -and [String]$DataObject.$StrProgressInfo -ne ''
	Try
	{
		# InfoDisplay bitmask: 1=server/client progress, 2=Show-VerboseData, 4=debug output
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitVerbose)
		{
			Show-VerboseData -Object $DataObject -Display -Title 'Send-Data: DataObject'
		}
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{
			Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: About to serialize (ChunkSize=$($PipeInfo.$StrChunkSize), Depth=$($PipeInfo.$StrDepth))" -ForegroundColor Yellow
		}

		# Serialize with chunking and depth settings from PipeInfo
		$serialized = ConvertTo-Serial -Object $DataObject -ChunkSize $PipeInfo.$StrChunkSize -Depth $PipeInfo.$StrDepth -Encoding Utf8

		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{
			Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Serialized, type=$($serialized.GetType().Name), length=$($serialized.Length)" -ForegroundColor Yellow
		}

		# The peer refuses a message over MaxMessageSize, so it is not sent. A client gets the error back and keeps its
		# session; a server answers with the error in place of the result, so the client is not left waiting.
		$Private:MaxSize = [int]$PipeInfo.$StrMaxMessageSize
		If ($Private:MaxSize -le 0) { $Private:MaxSize = $DefaultMaxMessageSize }
		$Private:Length = If ($serialized -is [array]) { [long]$serialized[0].TotalLength } Else { [long]([string]$serialized).Length }
		If ($Private:Length -gt $Private:MaxSize)
		{
			$Private:TooBig = 'Send-Data: the message is {0} characters, over the MaxMessageSize limit of {1}. It was not sent.' -f $Private:Length, $Private:MaxSize
			$DataObject.$StrError = $Private:TooBig
			If ($DataObject.$StrServerPID -ne $PID) { Return $DataObject }
			$DataObject.$StrResult = $Null
			$DataObject.$StrLastRequest = $Null
			$DataObject.$StrLastParameters = $Null
			$DataObject.$StrLastData = $Null
			If ($DataObject.$StrProgressInfo) { $DataObject.$StrProgressInfo = $Private:TooBig }
			$serialized = ConvertTo-Serial -Object $DataObject -ChunkSize $PipeInfo.$StrChunkSize -Depth $PipeInfo.$StrDepth -Encoding Utf8
		}

		# Warning if serialized data is suspiciously small (may indicate truncation)
		if ($serialized -is [string] -and $serialized.Length -lt 100 -and $DataObject.Keys.Count -gt 3)
		{
			Write-Warning "Send-Data: Serialized data is very small ($($serialized.Length) chars). Consider increasing Depth if data appears truncated."
		}

		# Check if we got chunks or a single string
		if ($serialized -is [array] -and $serialized[0].IsChunked)
		{
			# Chunked transfer - send each chunk
			$totalChunks = $serialized.Count
			$chunkNum = 0

			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Chunked transfer, $totalChunks chunks" -ForegroundColor Yellow
			}

			foreach ($chunk in $serialized)
			{
				$chunkNum++

				# The chunk WRAPPER is scalars plus a Data string that is ALREADY Base64 text - putting it
				# through ConvertTo-Serial's full PSSerializer/CliXml path (as before 2026-09-15) doubles
				# the encoding cost of every chunk for no benefit, since none of these fields need CliXml's
				# type fidelity. A plain 'JCHUNK:'-prefixed ConvertTo-Json is cheaper on both CPU and wire
				# bytes; Receive-Data's matching change decodes by that prefix, falling back to the full
				# ConvertFrom-Serial path for a genuinely non-chunked (unprefixed, raw Base64) line - see
				# its own comment. The reassembled payload itself still round-trips through full
				# PSSerializer fidelity once, after all chunks are back together - only the per-chunk
				# TRANSPORT wrapper is now lightweight.
				$chunkLine = ConvertTo-PipeFrame -Payload ('JCHUNK:' + ($chunk | ConvertTo-Json -Compress)) -Direction $Private:FrameDir -Id $Private:FrameId -Key $PipeInfo.$StrFrameKey
				$Private:Written = $true
				$PipeInfo.$StrWriter.WriteLine($chunkLine)
				$PipeInfo.$StrWriter.Flush()

				# Report progress if InfoDisplay enabled
				if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
				{
					Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Sent chunk $chunkNum of $totalChunks" -ForegroundColor Cyan
				}
			}
		}
		else
		{
			# Single message - send as-is (backward compatible)
			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Single message, about to WriteLine" -ForegroundColor Yellow
			}
			$Private:Written = $true
			$PipeInfo.$StrWriter.WriteLine((ConvertTo-PipeFrame -Payload ([string]$serialized) -Direction $Private:FrameDir -Id $Private:FrameId -Key $PipeInfo.$StrFrameKey))
			$PipeInfo.$StrWriter.Flush()
			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Flush done" -ForegroundColor Green
			}
		}

		$DataObject.$StrProgressinfo = $Null

		If ($DataObject.$StrServerPID -ne $PID)
		{
			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Client waiting for response..." -ForegroundColor Yellow
			}
			Receive-Data -PipeInfo $PipeInfo -ErrorAction Stop
		}
		else
		{
			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Send-Data: Server send complete, returning" -ForegroundColor Green
			}
		}
	}
	catch
	{
		Write-MyCatchAudit -Source 'Send-Data: sending the request failed (the error is returned to the caller in .Error)' -ErrorRecord $_
		$DataObject.$StrError = NamedPipe\Get-MyError -Return
		If ($DataObject.$StrServerPID -ne $PID) { $DataObject; Return }

		# 0.22: on the server nobody reads the returned object, so a failure here used to leave the client waiting for a reply for ever.
		# Nothing written yet: a reply with a short error takes the result's place (a progress message is only dropped, the request goes on).
		# Part of a message written, or no error reply possible: drop the connection so the client gets an error instead of a wait.
		$Private:Reason = [String]$DataObject.$StrError
		$Private:Closed = $false
		If ($Private:Written) { $Private:Closed = $true }
		ElseIf (-not $Private:IsProgress)
		{
			Try
			{
				$DataObject.$StrError = 'Send-Data: the reply could not be sent ({0}). The request ran, but its result could not be serialized.' -f ($Private:Reason -replace '[\r\n]+', ' ')
				$DataObject.$StrResult = $Null
				$DataObject.$StrLastRequest = $Null
				$DataObject.$StrLastParameters = $Null
				$DataObject.$StrLastData = $Null
				$DataObject.$StrProgressInfo = $Null
				$Private:Short = ConvertTo-Serial -Object $DataObject -ChunkSize 0 -Depth $PipeInfo.$StrDepth -Encoding Utf8
				If ($Private:Short -is [array]) { Throw 'the error reply is chunked' }
				$Private:Written = $true
				$PipeInfo.$StrWriter.WriteLine((ConvertTo-PipeFrame -Payload ([string]$Private:Short) -Direction $Private:FrameDir -Id $Private:FrameId -Key $PipeInfo.$StrFrameKey))
				$PipeInfo.$StrWriter.Flush()
			}
			Catch
			{
				Write-MyCatchAudit -Source 'Send-Data: the error reply could not be sent either - the connection is closed' -ErrorRecord $_
				$Private:Closed = $true
			}
		}
		If ($Private:Closed)
		{
			# SILENT-OK: the pipe may already be gone; the client sees the disconnect either way.
			Try { $PipeInfo.$StrPipe.Disconnect() } Catch { Try { $PipeInfo.$StrPipe.Dispose() } Catch { $null = $_ } }
		}
		$DataObject
	}
}
