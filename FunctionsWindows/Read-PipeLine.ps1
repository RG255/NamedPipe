Function Read-PipeLine
{
	<#
		.SYNOPSIS
		Reads one line from a pipe reader, refusing a line longer than a given limit.

		.DESCRIPTION
		The bounded replacement for StreamReader.ReadLine(). It reads the reader's underlying stream in blocks, so a peer
		cannot make the process buffer an endless line: as soon as the limit is passed it throws.

		What has been read but not yet returned (the rest of a block, a partial line, a read still outstanding after a
		timeout) is kept beside the reader (in a weak table, never on the reader itself, so serialising a session stays small), so the next call carries on where this one stopped. All reads of one
		reader must therefore go through this function; reading the same reader directly would skip that data.

		It depends on nothing else in the module: the health-pipe listener loads it into its own bare runspace.

		.PARAMETER Reader
		A StreamReader (its BaseStream is read, as UTF-8) or any other TextReader.

		.PARAMETER MaxLength
		Longest line accepted, in characters, not counting the line ending.

		.PARAMETER TimeoutMs
		Milliseconds to wait for the whole line; -1 (default) waits for ever. A TextReader without a stream cannot time out.

		.EXAMPLE
		$Read = Read-PipeLine -Reader $Reader -MaxLength 1024 -TimeoutMs 3000
		If ($Read.Completed) { $Read.Line }

		.OUTPUTS
		[PSCustomObject] Completed ($false = timed out, call again to continue), Line ($null = the peer closed the pipe),
		Task (the read still outstanding after a timeout).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory)]$Reader,
		[Parameter(Mandatory)][ValidateRange(1, 2147000000)][Int]$MaxLength,
		[Int]$TimeoutMs = -1
	)
	# never traced: per-line hot path, and it also runs in the isolated health runspace where Write-MyFunctionTrace does not exist.

	Try
	{
		# The state is kept beside the reader, not on it: a property on the reader is serialised with the session
		# (ConvertTo-Serial) and made it megabytes long.
		If ($null -eq $Script:PipeLineStates) { $Script:PipeLineStates = [System.Runtime.CompilerServices.ConditionalWeakTable[Object, Object]]::new() }
		$Private:Key = $Reader.PSObject.BaseObject
		$Private:State = $null
		If (-not $Script:PipeLineStates.TryGetValue($Private:Key, [ref]$Private:State))
		{
			$Private:Stream = $null
			If ($Reader -is [System.IO.StreamReader]) { $Private:Stream = $Reader.BaseStream }
			$Private:State = @{
				Stream    = $Private:Stream
				Bytes     = [byte[]]::new(65536)
				Chars     = [char[]]::new(65537)
				Decoder   = [System.Text.UTF8Encoding]::new($false).GetDecoder()
				Line      = [System.Text.StringBuilder]::new()
				Offset    = 0
				Available = 0
				Task      = $null
			}
			$Script:PipeLineStates.Add($Private:Key, $Private:State)
		}

		$Private:Watch = [System.Diagnostics.Stopwatch]::StartNew()
		While ($true)
		{
			If ($Private:State.Available -gt 0)
			{
				$Private:NewLine = [System.Array]::IndexOf($Private:State.Chars, [char]10, [int]$Private:State.Offset, [int]$Private:State.Available)
				$Private:Take = $Private:State.Available
				If ($Private:NewLine -ge 0) { $Private:Take = $Private:NewLine - $Private:State.Offset }
				# + 2 leaves room for the CR of a CRLF and a byte order mark, both removed below.
				If (([long]$Private:State.Line.Length + $Private:Take) -gt ([long]$MaxLength + 2))
				{ Throw ('Pipe line rejected: it is longer than the {0} character limit.' -f $MaxLength) }
				$null = $Private:State.Line.Append($Private:State.Chars, [int]$Private:State.Offset, [int]$Private:Take)
				If ($Private:NewLine -ge 0)
				{
					$Private:State.Offset += $Private:Take + 1
					$Private:State.Available -= $Private:Take + 1
					Break
				}
				$Private:State.Available = 0
			}

			# More data is needed.
			$Private:State.Offset = 0
			If ($Private:State.Stream)
			{
				If ($null -eq $Private:State.Task)
				{ $Private:State.Task = $Private:State.Stream.ReadAsync($Private:State.Bytes, 0, $Private:State.Bytes.Length) }
				$Private:Wait = -1
				If ($TimeoutMs -ge 0) { $Private:Wait = [int][Math]::Max(0, $TimeoutMs - $Private:Watch.ElapsedMilliseconds) }
				If (-not $Private:State.Task.IsCompleted) { $null = ([System.IAsyncResult]$Private:State.Task).AsyncWaitHandle.WaitOne($Private:Wait) }
				If (-not $Private:State.Task.IsCompleted)
				{ Return [PSCustomObject]@{ Completed = $false; Line = $null; Task = $Private:State.Task } }
				$Private:Task = $Private:State.Task
				$Private:State.Task = $null
				# GetResult throws the read's own exception, not an AggregateException wrapping it.
				$Private:Got = $Private:Task.GetAwaiter().GetResult()
				If ($Private:Got -gt 0)
				{ $Private:State.Available = $Private:State.Decoder.GetChars($Private:State.Bytes, 0, $Private:Got, $Private:State.Chars, 0) }
			}
			Else
			{
				$Private:Got = $Reader.Read($Private:State.Chars, 0, 65536)
				$Private:State.Available = $Private:Got
			}
			If ($Private:Got -le 0)
			{
				# The peer closed the pipe: hand back an unterminated last line, else $null.
				If ($Private:State.Line.Length -eq 0) { Return [PSCustomObject]@{ Completed = $true; Line = $null; Task = $null } }
				Break
			}
		}

		$Private:Text = $Private:State.Line.ToString()
		$null = $Private:State.Line.Clear()
		$Private:Text = $Private:Text.TrimStart([char]0xFEFF).TrimEnd([char]13)
		If ($Private:Text.Length -gt $MaxLength) { Throw ('Pipe line rejected: it is longer than the {0} character limit.' -f $MaxLength) }
		[PSCustomObject]@{ Completed = $true; Line = $Private:Text; Task = $null }
	}
	Catch
	{
		# Re-thrown unchanged: every caller handles and records it (the health runspace has no audit function here).
		Throw
	}
}
