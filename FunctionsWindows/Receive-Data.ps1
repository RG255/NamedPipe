Function Receive-Data
{
	<#
		.SYNOPSIS
		Receives and deserializes data from the named pipe, with automatic chunk reassembly.

		.DESCRIPTION
		Reads serialized data from the pipe and converts it back into a DataObject.
		Automatically handles both single messages and chunked transfers.

		For chunked data:
		- Detects chunk objects by their IsChunked property
		- Accumulates chunks until transfer is complete
		- Verifies checksum for data integrity
		- Returns the reassembled DataObject

		.PARAMETER PipeInfo
		The pipe connection object containing Reader and Writer streams.

		.EXAMPLE
		$DataObject = Receive-Data -PipeInfo $PipeInfo
		Receives data (automatically handles chunked or non-chunked).

		.NOTES
		Version: 2.00 2026-02-03
		- Added automatic chunk detection and reassembly
		- Checksum verification for chunked transfers
		- Progress reporting for verbose mode

		.INPUTS
		PipeInfo - The pipe connection information

		.OUTPUTS
		Returns the deserialized DataObject.
	#>

	[CmdletBinding(PositionalBinding = $False)]
	Param (
		[Parameter(Mandatory, HelpMessage = 'Please supply the PipeInfo Object')]
		$PipeInfo
	)

	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
	# Local on purpose: an unassigned $DataObject would otherwise resolve to the CALLER's variable (the previous request).
	$DataObject = $null
	$transferId = $null

	Try
	{
		# Read first line
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{
			Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: About to ReadLine (blocking)..." -ForegroundColor Cyan
		}
		# 0.16: TIMED mode. Send-Request sets ReadTimeoutMs (inactivity, restarted by every message) and/or
		# DeadlineTicks (absolute, progress does not extend it) on PipeInfo for the duration of one call. With
		# neither set - the server, and every existing client - the read blocks until a line arrives.
		# When a timed read expires, the outstanding read stays with the reader (Read-PipeLine) and is marked in
		# PipeInfo.PendingRead, so the next call carries on with it: the server's eventual response (for example the
		# Cancelled one after a CANCEL) is read exactly once.
		# Every line is bounded by MaxMessageSize, so a peer cannot make this process buffer without limit.
		$Private:MaxSize = [int]$PipeInfo.$StrMaxMessageSize
		if ($Private:MaxSize -le 0) { $Private:MaxSize = $DefaultMaxMessageSize }
		$Private:LineLimit = [int][Math]::Min([long]2147000000, [long]$Private:MaxSize + $PipeFrameOverhead)
		$Private:IdleMs      = [int]$PipeInfo.$StrReadTimeoutMs
		$Private:DeadlineTks = [long]$PipeInfo.$StrDeadlineTicks
		$Private:Pending     = $PipeInfo.$StrPendingRead
		if ($Private:IdleMs -gt 0 -or $Private:DeadlineTks -gt 0 -or $null -ne $Private:Pending)
		{
			if ($null -ne $Private:Pending) { $PipeInfo.$StrPendingRead = $null }
			$Private:WaitMs = -1
			$Private:Why    = 'Inactivity'
			if ($Private:IdleMs -gt 0) { $Private:WaitMs = $Private:IdleMs }
			if ($Private:DeadlineTks -gt 0)
			{
				$Private:RemainingMs = [int][Math]::Max(0, [Math]::Min([double][int]::MaxValue, ($Private:DeadlineTks - [DateTime]::UtcNow.Ticks) / 10000))
				if ($Private:WaitMs -lt 0 -or $Private:RemainingMs -le $Private:WaitMs)
				{ $Private:WaitMs = $Private:RemainingMs; $Private:Why = 'MaxRuntime' }
			}
			$Private:Read = Read-PipeLine -Reader $PipeInfo.$StrReader -MaxLength $Private:LineLimit -TimeoutMs $Private:WaitMs
			if ($Private:Read.Completed)
			{ $line = $Private:Read.Line }
			else
			{
				$PipeInfo.$StrPendingRead = $Private:Read.Task
				$PipeInfo.$StrTimedOut    = $Private:Why
				return [Ordered]@{
					$StrError = ('Receive-Data: no response from the server ({0}, waited {1} ms).' -f $Private:Why, $Private:WaitMs)
					$StrType  = $null
				}
			}
		}
		else
		{ $line = (Read-PipeLine -Reader $PipeInfo.$StrReader -MaxLength $Private:LineLimit).Line }
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{
			Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: ReadLine returned, length=$($line.Length)" -ForegroundColor Cyan
		}
		# ReadLine returns $null when the peer closes the pipe cleanly (no bytes left).
		# Short-circuit here with a Disconnect marker so the server's re-listen branch
		# handles it. Without this, the catch block below would emit a stale $DataObject
		# from dynamic scope (the previous request), causing the server main loop to
		# treat it as a new ScriptBlock request and write to the broken pipe.
		if ($null -eq $line)
		{
			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{ Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: Peer closed pipe (ReadLine=`$null) - returning Disconnect marker" -ForegroundColor Yellow }
			return [Ordered]@{
				$StrError             = $Null
				$StrFromServerOrClient = $Null
				$StrClientPID         = $Null
				$StrClientUser        = $Null
				$StrServerPID         = $Null
				$StrServerUser        = $Null
				$StrType              = $StrDisconnect
				$StrResult            = $Null
				$StrRequest           = $Null
				$StrProgressInfo      = $Null
				$StrQuery             = $Null
				$StrParameters        = $Null
				$StrLastRequest       = $Null
				$StrLastParameters    = $Null
				$StrData              = $Null
				$StrLastData          = $Null
			}
		}
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{ Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: About to deserialize" -ForegroundColor Cyan }
		# 0.17 integrity frame: verify length + SHA-256 (ConvertFrom-PipeFrame throws, and this function's own Catch
		# turns that into the returned DataObject's Error). The frame id is remembered so the server can answer with it;
		# on a client, ExpectFrameId is the id of the request in flight, and a frame with any other id is a stale or
		# misattributed response (for example the abandoned request's late answer) and is rejected, not delivered.
		# The MAC covers id, length and payload and, when the session has a nonce, is keyed with PipeInfo.FrameKey, so a frame
		# that was altered or forged without the key is refused. The server (no ExpectFrameId) additionally requires the request
		# id to be higher than the last one accepted on this connection, so a replayed or duplicated request is refused.
		# A client (it has an id in flight) expects server frames; a server expects client frames.
		$Private:RecvDir = 'C'
		if ($null -ne $PipeInfo.$StrExpectFrameId) { $Private:RecvDir = 'S' }
		$Private:Frame = ConvertFrom-PipeFrame -Line $line -Direction $Private:RecvDir -Key $PipeInfo.$StrFrameKey
		if ($null -ne $PipeInfo.$StrExpectFrameId)
		{
			if ($Private:Frame.Id -ne [int]$PipeInfo.$StrExpectFrameId)
			{ throw ('Receive-Data: response carries frame id {0} but the request in flight is {1} - a stale or misattributed response was discarded.' -f $Private:Frame.Id, $PipeInfo.$StrExpectFrameId) }
		}
		elseif ($Private:Frame.Id -le [int]$PipeInfo.$StrFrameId)
		{ throw ('Receive-Data: request frame id {0} is not higher than the last accepted id {1} - a replayed or duplicated request was refused.' -f $Private:Frame.Id, $PipeInfo.$StrFrameId) }
		$PipeInfo.$StrFrameId = $Private:Frame.Id
		$line = $Private:Frame.Payload
		# A 'JCHUNK:' prefix means Send-Data wrote this chunk WRAPPER via the lightweight ConvertTo-Json
		# path (2026-09-15, see Send-Data's own comment) - decode it the matching cheap way. Anything
		# without that prefix is the original, non-chunked ConvertTo-Serial output (raw Base64 text, which
		# never legitimately starts with 'JCHUNK:') and still needs the full ConvertFrom-Serial path.
		If (-not $line.StartsWith('JCHUNK:') -and $line.Length -gt $Private:MaxSize)
		{ throw ('Receive-Data: message rejected: {0} characters is over the MaxMessageSize limit of {1}.' -f $line.Length, $Private:MaxSize) }
		$received = If ($line.StartsWith('JCHUNK:')) { $line.Substring(7) | ConvertFrom-Json }
		Else { ConvertFrom-Serial -Text $line }
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
		{
			Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: Deserialized OK" -ForegroundColor Green
		}

		# ConvertFrom-Serial's -Text path (unlike its -Chunk path) never legitimately returns
		# $null - a Base64/JSON payload that fails to deserialize is the only way $received
		# ends up $null here, and without this check that silently fell through to the
		# non-chunked "else" below (since $null.IsChunked -eq $true is $false), producing a
		# $DataObject of $null with no Error set - the one gap the checksum-mismatch path below
		# does NOT have (that one already throws and is caught by the outer Catch). Throwing
		# here routes it through the same established Catch -> $StrError convention.
		if ($null -eq $received)
		{ throw "Failed to deserialize received data." }

		# Check if this is a chunk object
		if ($received.IsChunked -eq $true)
		{
			# Chunked transfer - accumulate chunks
			$transferId = $received.TransferId
			$totalChunks = $received.TotalChunks
			$chunksReceived = 1
			# Checked before any chunk is buffered: the reassembly buffer is sized from the declared total.
			$Private:TotalLength = [long]$received.TotalLength
			$Private:DataLength = [long]([string]$received.Data).Length
			If ([long]$totalChunks -lt 1 -or [long]$totalChunks -gt $MaxPipeChunkCount)
			{ throw ('Receive-Data: message rejected: the transfer declares {0} chunks (limit {1}).' -f $totalChunks, $MaxPipeChunkCount) }
			If ($Private:TotalLength -lt 1 -or $Private:TotalLength -gt $Private:MaxSize)
			{ throw ('Receive-Data: message rejected: the transfer declares {0} characters (MaxMessageSize {1}).' -f $Private:TotalLength, $Private:MaxSize) }
			If ($Private:DataLength -gt $Private:TotalLength)
			{ throw 'Receive-Data: message rejected: the chunk data is longer than the transfer declared.' }

			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: Receiving chunked transfer: $transferId ($totalChunks chunks)" -ForegroundColor Cyan
			}

			# Process first chunk
			$DataObject = ConvertFrom-Serial -Chunk $received

			# Keep reading until we get the complete object. Bounded (unlike the FIRST read
			# above, which stays unbounded on purpose - see ChunkReadTimeout's own definition
			# in DefineVariablesPipe.ps1): once the sender has already started streaming a
			# chunked transfer, there is no legitimate reason for a large gap before the NEXT
			# chunk - it is already computed, just being written. A stall here means the sender
			# broke mid-transfer, not that some slow operation is still in progress. Falls back
			# to 30s when PipeInfo carries no ChunkReadTimeout (e.g. a PipeInfo built by hand,
			# as several tests do), matching Set-ObjectParameterSet' own default for this field.
			while ($null -eq $DataObject)
			{
				$Private:_chunkTimeoutMs = if ($null -ne $PipeInfo.$StrChunkReadTimeout)
				{ [int]$PipeInfo.$StrChunkReadTimeout } Else { 30000 }
				$Private:_chunkRead = Read-PipeLine -Reader $PipeInfo.$StrReader -MaxLength $Private:LineLimit -TimeoutMs $Private:_chunkTimeoutMs
				# Caught by this function's own outer Catch (below) and converted to $DataObject.$StrError
				# - never escapes to crash the process. The caller (Start-PipeServerOrClient's main loop,
				# or a client's own Send-Data) still gets a normal returned DataObject to inspect.
				If (-not $Private:_chunkRead.Completed)
				{ throw "Receive-Data: timed out after $Private:_chunkTimeoutMs ms waiting for the next chunk of transfer $transferId." }
				$line = $Private:_chunkRead.Line
				# 0.17: continuation chunks are framed too, with the same id as the first.
				if ($null -eq $line)
				{ throw "Receive-Data: the pipe closed in the middle of chunked transfer $transferId." }
				$Private:ChunkFrame = ConvertFrom-PipeFrame -Line $line -Direction $Private:RecvDir -Key $PipeInfo.$StrFrameKey
				if ($Private:ChunkFrame.Id -ne $Private:Frame.Id)
				{ throw ('Receive-Data: chunk frame id {0} differs from the transfer''s frame id {1} in transfer {2}.' -f $Private:ChunkFrame.Id, $Private:Frame.Id, $transferId) }
				$line = $Private:ChunkFrame.Payload
				# Same 'JCHUNK:' prefix check as the first read above - every line from here on is a
				# chunk continuation, so this always takes the lightweight branch in practice, but the
				# check stays symmetric with the first read rather than assuming it.
				$chunk = If ($line.StartsWith('JCHUNK:')) { $line.Substring(7) | ConvertFrom-Json }
				Else { ConvertFrom-Serial -Text $line }

				if ($chunk.IsChunked -and $chunk.TransferId -eq $transferId)
				{
					$chunksReceived++
					$Private:DataLength += ([string]$chunk.Data).Length
					# Also ends a transfer that repeats a chunk instead of completing.
					If ($chunksReceived -gt $totalChunks -or $Private:DataLength -gt $Private:TotalLength)
					{ throw ('Receive-Data: message rejected: transfer {0} sends more chunks or data than it declared.' -f $transferId) }
					$DataObject = ConvertFrom-Serial -Chunk $chunk

					if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
					{
						Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: Received chunk $chunksReceived of $totalChunks" -ForegroundColor Cyan
					}
				}
				else
				{
					# Unexpected data - could be an error or different transfer. Same as the timeout
					# throw above: caught by this function's own outer Catch, converted to
					# $DataObject.$StrError - does not crash the process or collapse the pipe.
					throw "Unexpected data received during chunked transfer $transferId"
				}
			}

			if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitDebug)
			{
				Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff') DEBUG Receive-Data: Chunked transfer complete: $transferId" -ForegroundColor Green
			}
		}
		else
		{
			# Single message (non-chunked) - already deserialized
			$DataObject = $received
		}

		# Set server user if this is the server receiving
		if (-not $DataObject.$StrServerUser -and $DataObject.$StrServerPID -eq $PID)
		{
			$DataObject.$StrServerUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
		}

		# InfoDisplay bitmask: 2 = Show-VerboseData
		if ($PipeInfo.$StrInfoDisplay -band $InfoDisplayBitVerbose)
		{
			Show-VerboseData -Object $DataObject -Display -Title 'Receive-Data: DataObject'
		}
	}
	Catch
	{
		# 0.17: an integrity-frame rejection (bad marker, length, SHA-256 or frame id) is an anomaly worth a central
		# record, not just an Error on the returned object that only this caller sees. Only the message is audited -
		# never the payload, which may hold sensitive request text. Write-MyCatchAudit handles its own persist failures.
		if ($_.Exception.Message -match '^(Pipe frame rejected|Receive-Data: (response carries frame id|request frame id|chunk frame id))')
		{ Write-MyCatchAudit -Source 'Receive-Data: pipe integrity frame rejected' -ErrorRecord $_ }
		$Private:OverLimit = $_.Exception.Message -match '^(Pipe line rejected|Receive-Data: message rejected)'
		if ($Private:OverLimit)
		{ Write-MyCatchAudit -Source 'Receive-Data: message over the size limit rejected, connection closed' -ErrorRecord $_ }
		# A chunked transfer that did not complete leaves its partial buffer behind: drop it.
		if ($transferId) { $null = ConvertFrom-Serial -ClearBuffer -TransferId ([string]$transferId) }
		# If deserialization failed, $DataObject may not exist
		# Create a minimal error object to return
		if (-not $DataObject)
		{
			$DataObject = @{
				$StrError = NamedPipe\Get-MyError -Return
			}
		}
		else
		{
			$null = Set-MyWindowState -ProcessId $DataObject.$StrServerPID -State Restore
			$DataObject.$StrError = NamedPipe\Get-MyError -Return
		}
		# The rest of an over-long message is still in the pipe, so the connection cannot be used again: a server
		# disconnects (and listens again), a client closes its end.
		if ($Private:OverLimit -and $PipeInfo.$StrPipe)
		{
			try
			{
				if ($PipeInfo.$StrPipe -is [System.IO.Pipes.NamedPipeServerStream]) { $PipeInfo.$StrPipe.Disconnect() }
				else { $PipeInfo.$StrPipe.Dispose() }
			}
			catch { Write-MyCatchAudit -Source 'Receive-Data: close the pipe after an over-limit message - it may already be gone' -ErrorRecord $_ -Teardown }
		}
	}

	$DataObject
}
