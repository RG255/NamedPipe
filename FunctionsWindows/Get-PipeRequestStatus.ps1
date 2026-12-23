Function Get-PipeRequestStatus
{
	<#
		.SYNOPSIS
		Reports whether a pipe session's server is idle or busy, and for how long, without disturbing it.

		.DESCRIPTION
		0.16. Asks the server's health pipe (which runs in its own runspace, so it answers even while a request is
		wedged) for the state of the request currently running. Safe to call from another runspace or while a
		Send-Request is blocked in the same session.

		.PARAMETER PipeInfo
		The session's PipeInfo ($ServerClientParams.$StrPipeInfo).

.PARAMETER Policy
0.21. Also ask what request policy the server enforces and which co-consumer modules it loaded (the POLICY health command). The
result has a Policy property: Source, Mode, Functions, Commands, Learn, CoConsumers (Name, Mode, Functions), Skipped, ScriptMode (0.22.1; the script-text policy mode, empty when none), Raw.
A consistency check for the consumer, not a security boundary: a compromised client could lie, the server does not.

		.EXAMPLE
		Get-PipeRequestStatus -PipeInfo $Session.$StrServerClientParams.$StrPipeInfo

		.OUTPUTS
		PSCustomObject with State ('Idle', 'Busy', 'Refused' or 'Unreachable'), RequestId, ElapsedMs and Reply.
	#>
	[CmdletBinding()]
	Param(
		[Parameter(Mandatory)]
		[AllowNull()]
		[PSObject]$PipeInfo,

		[Switch]$Policy
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Reply = Invoke-PipeHealthCommand -PipeInfo $PipeInfo -Command STATUS
	$Private:State = 'Unreachable'
	$Private:Id = 0
	$Private:Elapsed = [long]0
	If ($Private:Reply -eq 'STATUS:idle') { $Private:State = 'Idle' }
	ElseIf ($Private:Reply -match '^STATUS:busy;id=(\d+);elapsedMs=(\d+)$')
	{
		$Private:State = 'Busy'
		$Private:Id = [int]$Matches[1]
		$Private:Elapsed = [long]$Matches[2]
	}
	ElseIf ($Private:Reply -eq 'DENIED') { $Private:State = 'Refused' }
	$Private:PolicyInfo = $null
	If ($Policy)
	{
		$Private:PolicyReply = Invoke-PipeHealthCommand -PipeInfo $PipeInfo -Command POLICY
		$Private:PolicyInfo = [PSCustomObject]@{ Raw = $Private:PolicyReply; Source = 'unknown'; Mode = 'unknown'; Functions = 0; Commands = 0; Learn = $false; CoConsumers = @(); Skipped = @(); ScriptMode = '' }
		If ($Private:PolicyReply -like 'POLICY:policy=*')
		{
			$Private:Fields = @{}
			ForEach ($Private:Pair in ($Private:PolicyReply.Substring(7) -split ';'))
			{
				$Private:Eq = $Private:Pair.IndexOf('=')
				If ($Private:Eq -gt 0) { $Private:Fields[$Private:Pair.Substring(0, $Private:Eq)] = $Private:Pair.Substring($Private:Eq + 1) }
			}
			$Private:PolicyInfo.Source = [String]$Private:Fields['policy']
			$Private:PolicyInfo.Mode = [String]$Private:Fields['mode']
			$Private:PolicyInfo.Functions = [int]$Private:Fields['functions']
			$Private:PolicyInfo.Commands = [int]$Private:Fields['commands']
			$Private:PolicyInfo.Learn = ([String]$Private:Fields['learn'] -eq 'yes')
			$Private:PolicyInfo.CoConsumers = @(([String]$Private:Fields['co']) -split ',' | Where-Object { $_ } | ForEach-Object { $Private:P = $_ -split ':'; [PSCustomObject]@{ Name = $Private:P[0]; Mode = $Private:P[1]; Functions = [int]$Private:P[2] } })
			$Private:PolicyInfo.ScriptMode = [String]$Private:Fields['script']
			$Private:PolicyInfo.Skipped = @(([String]$Private:Fields['skipped']) -split ',' | Where-Object { $_ })
		}
	}
	[PSCustomObject]@{
		State     = $Private:State
		RequestId = $Private:Id
		ElapsedMs = $Private:Elapsed
		Reply     = $Private:Reply
		Policy    = $Private:PolicyInfo
	}
}
