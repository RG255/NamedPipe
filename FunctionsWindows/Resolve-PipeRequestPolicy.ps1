Function Resolve-PipeRequestPolicy
{
	<#
		.SYNOPSIS
		Works out, inside the server process, which request policy applies: the consumer's RequestPolicy.psd1, tightened by anything the client sent.

		.DESCRIPTION
		0.20. Called once when the server starts. The policy comes from RequestPolicy.psd1 in the folder of the consumer module the server
		loaded (the folder the elevated server has already verified as admin-only; for an elevated server the file itself is judged again
		here unless the untrusted-path override is on). What the client sent as RequestPolicy can only TIGHTEN that policy:

		  Mode                    Enforce wins over Audit
		  AllowedCommands         the intersection of both lists (a list the client leaves out changes nothing)
		  AllowedFunctions        the intersection of both lists
		  AllowComputedArguments  true only when both allow it
		  RequireFunctionCalls    true when either requires it

		No file: the client's policy is used as it was in 0.19 (a warning is recorded); with no client policy either, no policy is in force
		(a warning is recorded). A file that exists but cannot be used (link, unknown key, wrong type, parse error, not admin-only on an
		elevated server) makes the server refuse EVERY script-text and function-call request: an Enforce policy that fails to load never
		runs unchecked. Entries on the never-allow list are dropped with a warning.

		Learn mode (RequestPolicy.learn.psd1) is read here as well; see Read-PipeLearnWindow. Learn mode is refused when an Enforce policy is
		in force, and when an elevated server runs with the untrusted-path override. When it is on, the state is kept in $Script:PipeLearnState.

		Never throws; on an unexpected error it returns the refuse-everything policy.

		.PARAMETER ModuleToLoad
		The resolved consumer module (Name, Version, Path) the server loaded; Path may be empty.

		.PARAMETER ClientPolicy
		The RequestPolicy hashtable the client put in the session parameters, or $null.

		.PARAMETER Elevated
		The server is elevated.

		.PARAMETER AllowUntrusted
		The AllowUntrustedModulePath override is on.

		.OUTPUTS
		PSCustomObject - Policy (hashtable or $null), Source (file, file+client, client, none, failed), LearnActive ([bool]), Messages (text lines recorded).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[AllowNull()]$ModuleToLoad,
		[AllowNull()]$ClientPolicy,
		[Switch]$Elevated,
		[Switch]$AllowUntrusted
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Messages = [System.Collections.Generic.List[String]]::new()
	$Private:ModuleName = 'NamedPipe'
	Try
	{
		$Script:PipeLearnState = $null
		$Script:PipeConsumerFolder = $null
		$Private:Folder = $null
		If ($null -ne $ModuleToLoad -and $ModuleToLoad.Name) { $Private:ModuleName = ([String]$ModuleToLoad.Name -replace '[^\w\.\-]', '?') }
		If ($null -ne $ModuleToLoad -and $ModuleToLoad.Path) { $Private:Folder = [System.IO.Path]::GetDirectoryName([String]$ModuleToLoad.Path) }
		$Script:PipeConsumerFolder = $Private:Folder

		# The client's policy as a plain hashtable (null when there is none).
		$Private:Client = $null
		If ($null -ne $ClientPolicy -and $ClientPolicy -is [System.Collections.IDictionary])
		{
			$Private:Client = @{}
			ForEach ($Private:Key in $ClientPolicy.Keys) { $Private:Client[[String]$Private:Key] = $ClientPolicy[$Private:Key] }
		}

		# 0.22: RequirePolicyFile in the client's policy asks for fail-closed: with no RequestPolicy.psd1 every request is refused. It can only tighten,
		# and is not a policy of its own (a policy holding only this key leaves the file's policy unchanged).
		$Private:RequireFile = $false
		If ($null -ne $Private:Client -and $Private:Client.ContainsKey('RequirePolicyFile'))
		{
			$Private:RequireFile = [bool]$Private:Client['RequirePolicyFile']
			$Private:Client.Remove('RequirePolicyFile')
			If ($Private:Client.Count -eq 0) { $Private:Client = $null }
		}

		$Private:Policy = $null
		$Private:Source = 'none'
		$Private:File = $null
		If ($Private:Folder) { $Private:File = [System.IO.Path]::Combine($Private:Folder, 'RequestPolicy.psd1') }
		$Private:Read = $null
		If ($Private:File) { $Private:Read = Read-PipeRequestPolicyFile -Path $Private:File }

		If ($null -ne $Private:Read -and $Private:Read.Exists)
		{
			$Private:Problem = $null
			If (-not $Private:Read.Valid) { $Private:Problem = [String]$Private:Read.Error }
			ElseIf ($Elevated -and -not $AllowUntrusted)
			{
				# The folder walk at start-up already judged every file; this judges the file itself once more at the moment it is read.
				$Private:Findings = @(Get-MyPathAclFinding -Path $Private:File -Policy (Get-MyAclPolicy -Name AdminOnlyPath) -PathType Leaf)
				If ($Private:Findings.Count -gt 0) { $Private:Problem = ('the policy file is not admin-only ({0})' -f $Private:Findings[0].Detail) }
			}
			If ($Private:Problem)
			{
				$Private:Text = 'NamedPipe request policy (PID {0}, consumer {1}): RequestPolicy.psd1 cannot be used - {2}. EVERY script-text and function-call request is refused until it is fixed.' -f $PID, $Private:ModuleName, $Private:Problem
				$Private:Messages.Add([String](Write-PipePolicyEvent -Kind LoadFailure -Text $Private:Text))
				$Private:Failed = @{ Mode = 'Enforce'; AllowedCommands = [String[]]@(); AllowedFunctions = [String[]]@(); AllowComputedArguments = $false; RequireFunctionCalls = $true; LoadFailure = $true }
				Return [PSCustomObject]@{ Policy = $Private:Failed; Source = 'failed'; LearnActive = $false; Messages = $Private:Messages.ToArray() }
			}
			$Private:Policy = $Private:Read.Policy
			$Private:Source = 'file'
			ForEach ($Private:Line in $Private:Read.Ignored)
			{ $Private:Messages.Add([String](Write-PipePolicyEvent -Kind EntryIgnored -Text ('NamedPipe request policy (PID {0}, consumer {1}): {2}.' -f $PID, $Private:ModuleName, $Private:Line))) }

			If ($null -ne $Private:Client)
			{
				$Private:Source = 'file+client'
				# Mode: a client policy without Mode enforces, exactly as in 0.19.
				If ([String]$Private:Client['Mode'] -ne 'Audit') { $Private:Policy['Mode'] = 'Enforce' }
				ForEach ($Private:ListKey in 'AllowedCommands', 'AllowedFunctions')
				{
					If ($Private:Client.ContainsKey($Private:ListKey) -and $null -ne $Private:Client[$Private:ListKey])
					{
						$Private:ClientSet = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
						ForEach ($Private:Item in @($Private:Client[$Private:ListKey])) { $null = $Private:ClientSet.Add([String]$Private:Item) }
						$Private:Policy[$Private:ListKey] = [String[]]@($Private:Policy[$Private:ListKey] | Where-Object { $Private:ClientSet.Contains([String]$_) })
					}
				}
				If ($Private:Client.ContainsKey('AllowComputedArguments') -and -not [bool]$Private:Client['AllowComputedArguments']) { $Private:Policy['AllowComputedArguments'] = $false }
				If ([bool]$Private:Client['RequireFunctionCalls']) { $Private:Policy['RequireFunctionCalls'] = $true }
			}
		}
		ElseIf ($Private:RequireFile)
		{
			$Private:Text = 'NamedPipe request policy (PID {0}, consumer {1}): this session requires a RequestPolicy.psd1 and there is none in the consumer module folder. EVERY script-text and function-call request is refused until it is installed.' -f $PID, $Private:ModuleName
			$Private:Messages.Add([String](Write-PipePolicyEvent -Kind LoadFailure -Text $Private:Text))
			$Private:Failed = @{ Mode = 'Enforce'; AllowedCommands = [String[]]@(); AllowedFunctions = [String[]]@(); AllowComputedArguments = $false; RequireFunctionCalls = $true; LoadFailure = $true }
			Return [PSCustomObject]@{ Policy = $Private:Failed; Source = 'failed'; LearnActive = $false; Messages = $Private:Messages.ToArray() }
		}
		ElseIf ($null -ne $Private:Client)
		{
			$Private:Policy = @{
				Mode                   = $(If ([String]$Private:Client['Mode'] -eq 'Audit') { 'Audit' } Else { 'Enforce' })
				AllowedCommands        = [String[]]@($Private:Client['AllowedCommands'] | Where-Object { $_ })
				AllowedFunctions       = [String[]]@($Private:Client['AllowedFunctions'] | Where-Object { $_ })
				AllowComputedArguments = [bool]$Private:Client['AllowComputedArguments']
				RequireFunctionCalls   = [bool]$Private:Client['RequireFunctionCalls']
			}
			$Private:Source = 'client'
			$Private:Messages.Add([String](Write-PipePolicyEvent -Kind NoPolicy -Text ('NamedPipe request policy (PID {0}, consumer {1}): there is no RequestPolicy.psd1 for this consumer, so only the policy the client sent is used. A policy sent by the client is not a boundary: ship a RequestPolicy.psd1 in the consumer module folder.' -f $PID, $Private:ModuleName)))
		}
		Else
		{
			$Private:Messages.Add([String](Write-PipePolicyEvent -Kind NoPolicy -Text ('NamedPipe request policy (PID {0}, consumer {1}): there is no RequestPolicy.psd1 for this consumer and the client sent none, so NO request policy is in force: every request this client sends runs.' -f $PID, $Private:ModuleName)))
		}

		# Learn mode. It records command names and never changes what runs, so it is only allowed where nothing is being enforced.
		$Private:LearnActive = $false
		If ($Private:Folder)
		{
			$Private:Learn = Read-PipeLearnWindow -Folder $Private:Folder
			If ($Private:Learn.Exists)
			{
				If (-not $Private:Learn.Active)
				{ $Private:Messages.Add([String](Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}, consumer {1}): not started - {2}.' -f $PID, $Private:ModuleName, $Private:Learn.Message))) }
				ElseIf ($Elevated -and $AllowUntrusted)
				{ $Private:Messages.Add([String](Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}, consumer {1}): not started - the untrusted-path override is on, so the learn file cannot be trusted.' -f $PID, $Private:ModuleName))) }
				ElseIf ($null -ne $Private:Policy -and $Private:Policy['Mode'] -eq 'Enforce')
				{ $Private:Messages.Add([String](Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}, consumer {1}): not started - an Enforce policy is in force and learn mode never loosens it.' -f $PID, $Private:ModuleName))) }
				Else
				{
					$Script:PipeLearnState = @{
						Until     = $Private:Learn.Until
						Folder    = $Private:Folder
						Names     = (New-Object 'System.Collections.Generic.SortedSet[String]' ([StringComparer]::OrdinalIgnoreCase))
						Functions = (New-Object 'System.Collections.Generic.SortedSet[String]' ([StringComparer]::OrdinalIgnoreCase))
						Started   = [DateTime]::UtcNow
					}
					# Names from an earlier learn session are kept, so several sessions add up to one candidate.
					$Private:Earlier = Read-PipeRequestPolicyFile -Path ([System.IO.Path]::Combine($Private:Folder, 'RequestPolicy.learned.psd1'))
					If ($Private:Earlier.Valid)
					{
						ForEach ($Private:Old in @($Private:Earlier.Policy['AllowedCommands'])) { $null = $Script:PipeLearnState.Names.Add([String]$Private:Old) }
						ForEach ($Private:Old in @($Private:Earlier.Policy['AllowedFunctions'])) { $null = $Script:PipeLearnState.Functions.Add([String]$Private:Old) }
					}
					$Private:LearnActive = $true
					$Private:Messages.Add([String](Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode (PID {0}, consumer {1}): STARTED until {2:u}. Command names (no arguments, no output) are written to RequestPolicy.learned.psd1; requests are not blocked.' -f $PID, $Private:ModuleName, $Private:Learn.Until)))
				}
			}
		}

		Return [PSCustomObject]@{ Policy = $Private:Policy; Source = $Private:Source; LearnActive = $Private:LearnActive; Messages = $Private:Messages.ToArray() }
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeRequestPolicy: working out the request policy failed - the server refuses every request' -ErrorRecord $_
		$Script:PipeLearnState = $null
		$Private:Failed = @{ Mode = 'Enforce'; AllowedCommands = [String[]]@(); AllowedFunctions = [String[]]@(); AllowComputedArguments = $false; RequireFunctionCalls = $true; LoadFailure = $true }
		[PSCustomObject]@{ Policy = $Private:Failed; Source = 'failed'; LearnActive = $false; Messages = @('the request policy could not be worked out') }
	}
}
