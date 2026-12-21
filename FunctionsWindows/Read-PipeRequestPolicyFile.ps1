Function Read-PipeRequestPolicyFile
{
	<#
		.SYNOPSIS
		Reads and validates a RequestPolicy.psd1 file. It never runs anything from the file.

		.DESCRIPTION
		0.20. The file is a PowerShell data file (read with Import-PowerShellDataFile, so it cannot contain code). Allowed keys:

		  SchemaVersion           optional, 1
		  Mode                    'Audit' or 'Enforce'; missing = 'Enforce'
		  AllowedCommands         bare command names a script-text request may call
		  AllowedFunctions        names of consumer-module functions a function-call request may name
		  AllowComputedArguments  $true or $false (default $false)
		  RequireFunctionCalls    $true or $false (default $false): script-text requests are refused outright
CoConsumers             0.21. Names of other modules (plain names, at most 20) whose exported functions the same session may call, each
under ITS OWN RequestPolicy.psd1. Only read from the policy of the module named in ModuleToLoad.

		Anything else is invalid: an unknown key, a wrong type, a name that is not a plain command name (no wildcards, no paths), a
		file that is a link, over 1 MiB, or does not parse. An invalid file is reported as not valid; the caller then refuses every request.
		An entry on the built-in never-allow list (Get-PipeNeverAllowedCommand) is dropped from AllowedCommands and AllowedFunctions and
		reported in Ignored, the rest of the file stays valid. Never throws.

		.PARAMETER Path
		Full path of the file.

		.OUTPUTS
		PSCustomObject - Exists, Valid, Policy (hashtable, only when Valid), Ignored (text lines), Error (text, only when not Valid).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory)][AllowEmptyString()][String]$Path
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Result = [PSCustomObject]@{ Exists = $false; Valid = $false; Policy = $null; Ignored = @(); Error = $null }
	Try
	{
		If ([String]::IsNullOrWhiteSpace($Path) -or -not [System.IO.File]::Exists($Path)) { Return $Private:Result }
		$Private:Result.Exists = $true
		$Private:Info = [System.IO.FileInfo]::new($Path)
		If (([int]$Private:Info.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0)
		{ $Private:Result.Error = 'the policy file is a link (junction or symbolic link)'; Return $Private:Result }
		If ($Private:Info.Length -gt 1048576)
		{ $Private:Result.Error = 'the policy file is larger than 1 MiB'; Return $Private:Result }

		$Private:Data = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
		If ($Private:Data -isnot [System.Collections.IDictionary])
		{ $Private:Result.Error = 'the policy file does not hold a hashtable'; Return $Private:Result }

		$Private:Known = @('SchemaVersion', 'Mode', 'AllowedCommands', 'AllowedFunctions', 'AllowComputedArguments', 'RequireFunctionCalls', 'CoConsumers')
		ForEach ($Private:Key in $Private:Data.Keys)
		{
			If ($Private:Known -notcontains [String]$Private:Key)
			{ $Private:Result.Error = ('the policy file has an unknown key [{0}]' -f ([String]$Private:Key -replace '[^\w\-\.]', '?')); Return $Private:Result }
		}
		If ($Private:Data.Contains('SchemaVersion') -and $Private:Data['SchemaVersion'] -ne 1)
		{ $Private:Result.Error = 'SchemaVersion must be 1'; Return $Private:Result }

		$Private:Mode = 'Enforce'
		If ($Private:Data.Contains('Mode'))
		{
			If ($Private:Data['Mode'] -isnot [String] -or $Private:Data['Mode'] -notin 'Audit', 'Enforce')
			{ $Private:Result.Error = 'Mode must be the text Audit or Enforce'; Return $Private:Result }
			$Private:Mode = [String]$Private:Data['Mode']
			If ($Private:Mode -ieq 'Audit') { $Private:Mode = 'Audit' } Else { $Private:Mode = 'Enforce' }
		}
		ForEach ($Private:BoolKey in 'AllowComputedArguments', 'RequireFunctionCalls')
		{
			If ($Private:Data.Contains($Private:BoolKey) -and $Private:Data[$Private:BoolKey] -isnot [bool])
			{ $Private:Result.Error = ('{0} must be $true or $false' -f $Private:BoolKey); Return $Private:Result }
		}

		$Private:Never = @(Get-PipeNeverAllowedCommand)
		$Private:Ignored = [System.Collections.Generic.List[String]]::new()
		$Private:Lists = @{}
		ForEach ($Private:ListKey in 'AllowedCommands', 'AllowedFunctions')
		{
			$Private:Names = [System.Collections.Generic.List[String]]::new()
			If ($Private:Data.Contains($Private:ListKey) -and $null -ne $Private:Data[$Private:ListKey])
			{
				$Private:Items = @($Private:Data[$Private:ListKey])
				If ($Private:Items.Count -gt 500)
				{ $Private:Result.Error = ('{0} has more than 500 entries' -f $Private:ListKey); Return $Private:Result }
				ForEach ($Private:Item in $Private:Items)
				{
					If ($Private:Item -isnot [String] -or $Private:Item -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.\-]{0,127}$')
					{ $Private:Result.Error = ('{0} holds an entry that is not a plain command or function name (no wildcards, paths or spaces)' -f $Private:ListKey); Return $Private:Result }
					If ($Private:Never -contains $Private:Item.ToLowerInvariant())
					{ $Private:Ignored.Add(('{0}: ''{1}'' is on the built-in never-allow list and was ignored' -f $Private:ListKey, $Private:Item)); Continue }
					$Private:Names.Add($Private:Item)
				}
			}
			$Private:Lists[$Private:ListKey] = $Private:Names.ToArray()
		}

		# 0.21: names of other modules whose exported functions this session may also call, each under its own policy.
		$Private:Co = [System.Collections.Generic.List[String]]::new()
		If ($Private:Data.Contains('CoConsumers') -and $null -ne $Private:Data['CoConsumers'])
		{
			$Private:CoItems = @($Private:Data['CoConsumers'])
			If ($Private:CoItems.Count -gt 20)
			{ $Private:Result.Error = 'CoConsumers has more than 20 entries'; Return $Private:Result }
			ForEach ($Private:CoItem in $Private:CoItems)
			{
				If ($Private:CoItem -isnot [String] -or $Private:CoItem -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.\-]{0,127}$')
				{ $Private:Result.Error = 'CoConsumers holds an entry that is not a plain module name (no paths, versions, wildcards or spaces)'; Return $Private:Result }
				If ($Private:CoItem -ieq 'NamedPipe')
				{ $Private:Result.Error = 'CoConsumers may not name NamedPipe itself'; Return $Private:Result }
				If ($Private:Co -contains $Private:CoItem) { Continue }
				$Private:Co.Add($Private:CoItem)
			}
		}
		$Private:Policy = @{
			CoConsumers            = [String[]]$Private:Co.ToArray()
			Mode                   = $Private:Mode
			AllowedCommands        = [String[]]$Private:Lists['AllowedCommands']
			AllowedFunctions       = [String[]]$Private:Lists['AllowedFunctions']
			AllowComputedArguments = [bool]$Private:Data['AllowComputedArguments']
			RequireFunctionCalls   = [bool]$Private:Data['RequireFunctionCalls']
		}
		$Private:Result.Policy = $Private:Policy
		$Private:Result.Ignored = $Private:Ignored.ToArray()
		$Private:Result.Valid = $true
		Return $Private:Result
	}
	Catch
	{
		# Any failure to read or understand the file is "not valid": the caller refuses every request.
		$Private:Result.Valid = $false
		$Private:Result.Policy = $null
		$Private:Result.Error = ('the policy file could not be read ({0})' -f ($_.Exception.GetType().Name))
		Write-MyCatchAudit -Source 'Read-PipeRequestPolicyFile: reading or validating RequestPolicy.psd1 failed - the server refuses every request' -ErrorRecord $_
		Return $Private:Result
	}
}
