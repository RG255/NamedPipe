Function Add-PipeLearnedRequest
{
	<#
		.SYNOPSIS
		Learn mode: records the command names (or the function name) of one request and rewrites the candidate file RequestPolicy.learned.psd1.

		.DESCRIPTION
		0.20. Does nothing unless learn mode is on ($Script:PipeLearnState, set by Resolve-PipeRequestPolicy from the administrator's
		RequestPolicy.learn.psd1). It records NAMES only: every literal command name found in a script-text request, or the function name of a
		function-call request. Never arguments, parameter values or output. A name on the never-allow list is not recorded (one record in the
		log says it was seen). The candidate file is written next to the consumer module, as Mode = 'Audit', and is merged with the names of
		earlier learn sessions. RequestPolicy.psd1 is never opened for writing and Enforce is never written; the administrator reviews the
		candidate and renames it. When the window has ended, learn mode stops and one record says so. Never throws and never changes what runs.

		.PARAMETER Request
		The assembled script-text request.

		.PARAMETER FunctionName
		The function name of a function-call request.

		.OUTPUTS
		None.
	#>
	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Writes one candidate file by design; learn mode is an administrator-started recording mode.')]
	[CmdletBinding()]
	Param (
		[AllowEmptyString()][String]$Request = '',
		[String]$FunctionName = ''
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:State = $Script:PipeLearnState
		If ($null -eq $Private:State) { Return }
		If ([DateTime]::UtcNow -ge $Private:State.Until)
		{
			$Script:PipeLearnState = $null
			$null = Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}): ENDED, the learn window is over. Candidate: RequestPolicy.learned.psd1 in the consumer folder; review it and rename it to RequestPolicy.psd1.' -f $PID)
			Return
		}

		$Private:Changed = $false
		$Private:Never = @(Get-PipeNeverAllowedCommand)
		$Private:Found = [System.Collections.Generic.List[String]]::new()
		If ($FunctionName) { $Private:Found.Add($FunctionName) }
		If ($Request)
		{
			$Private:Parsed = [System.Management.Automation.Language.Parser]::ParseInput($Request, [ref]$null, [ref]$null)
			ForEach ($Private:Cmd in $Private:Parsed.FindAll({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true))
			{
				If ($Private:Cmd.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown) { Continue }
				$Private:Name = $Private:Cmd.GetCommandName()
				If ($Private:Name) { $Private:Found.Add($Private:Name) }
			}
		}
		ForEach ($Private:Name in $Private:Found)
		{
			If ($Private:Name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.\-]{0,127}$') { Continue }
			If ($Private:Never -contains $Private:Name.ToLowerInvariant())
			{
				If ($Private:State.Names.Add('!' + $Private:Name.ToLowerInvariant()))
				{ $null = Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}): a request used ''{1}'', which is on the never-allow list; it is not recorded and an Enforce policy will refuse it.' -f $PID, $Private:Name) }
				Continue
			}
			If ($FunctionName -and $Private:Name -eq $FunctionName) { If ($Private:State.Functions.Add($Private:Name)) { $Private:Changed = $true } }
			ElseIf ($Private:State.Names.Add($Private:Name)) { $Private:Changed = $true }
		}
		If (-not $Private:Changed) { Return }

		$Private:Lines = [System.Collections.Generic.List[String]]::new()
		$Private:Lines.Add('# Candidate request policy written by NamedPipe learn mode (names only: no arguments, no output).')
		$Private:Lines.Add('# Review every entry, remove what the module does not need, then rename this file to RequestPolicy.psd1.')
		$Private:Lines.Add('# Mode is Audit on purpose: run the real workflows, read the NamedPipe Event Log entries (id 4514), then change it to Enforce.')
		$Private:Lines.Add('@{')
		$Private:Lines.Add('	SchemaVersion = 1')
		$Private:Lines.Add('	Mode = ''Audit''')
		$Private:Lines.Add('	AllowedCommands = @(')
		ForEach ($Private:N in $Private:State.Names) { If (-not $Private:N.StartsWith('!')) { $Private:Lines.Add(('		''{0}''' -f $Private:N)) } }
		$Private:Lines.Add('	)')
		$Private:Lines.Add('	AllowedFunctions = @(')
		ForEach ($Private:N in $Private:State.Functions) { $Private:Lines.Add(('		''{0}''' -f $Private:N)) }
		$Private:Lines.Add('	)')
		$Private:Lines.Add('}')
		$Private:Text = ($Private:Lines -join "`r`n") + "`r`n"

		$Private:Target = [System.IO.Path]::Combine($Private:State.Folder, 'RequestPolicy.learned.psd1')
		$Private:Temp = $Private:Target + '.tmp'
		If ([System.IO.File]::Exists($Private:Target) -and (([int][System.IO.FileInfo]::new($Private:Target).Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0))
		{ Throw 'the candidate file is a link; it is not written' }
		If ([System.IO.File]::Exists($Private:Temp)) { [System.IO.File]::Delete($Private:Temp) }
		$Private:Stream = [System.IO.FileStream]::new($Private:Temp, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
		Try
		{
			$Private:Bytes = ([System.Text.UTF8Encoding]::new($true)).GetPreamble() + [System.Text.UTF8Encoding]::new($false).GetBytes($Private:Text)
			$Private:Stream.Write($Private:Bytes, 0, $Private:Bytes.Length)
		}
		Finally { $Private:Stream.Dispose() }
		If ([System.IO.File]::Exists($Private:Target))
		{
			# Replace needs a backup name on every PowerShell version; the backup is removed straight away.
			$Private:Backup = $Private:Target + '.bak'
			[System.IO.File]::Replace($Private:Temp, $Private:Target, $Private:Backup)
			If ([System.IO.File]::Exists($Private:Backup)) { [System.IO.File]::Delete($Private:Backup) }
		}
		Else { [System.IO.File]::Move($Private:Temp, $Private:Target) }
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Add-PipeLearnedRequest: recording a command name in learn mode failed - the request itself is not affected' -ErrorRecord $_
	}
}
