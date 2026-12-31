Function Test-RequestPolicy
{
	<#
		.SYNOPSIS
		Decides whether a pipe request string is allowed to run, using a default-deny AST allowlist.

		.DESCRIPTION
		The elevated pipe server executes request strings via [ScriptBlock]::Create(...).Invoke().
		By itself that runs arbitrary code, which is a local privilege-escalation surface (see
		PIPE-INJECTION-HARDENING-PLAN.md). This function is the gate: called by Get-SBResult BEFORE
		execution when a request policy is configured, it parses the request into an Abstract Syntax
		Tree and permits it ONLY if every node is of an allowed shape:

		- a call to a command whose bare name is in Policy.AllowedCommands (no '&' / '.' invocation
		  operator, no dynamic/computed command name), and
		- the surrounding pipeline/structure and simple literal/variable/array/hashtable argument
		  values, and NOTHING else.

		The design is DEFAULT-DENY on node types: any AST node whose type is not on the allow list is
		rejected. This is deliberately stricter than blocklisting known-bad constructs, because a
		blocklist always has holes - e.g. `$ExecutionContext.SessionState.LanguageMode = 'FullLanguage'`
		is a plain assignment that slips past "no Add-Type / no method calls / no type literals" but is
		rejected here simply because AssignmentStatementAst is not on the allow list. Unknown attacks
		fail closed.

		This does NOT run the request and has no side effects. It is pure (string + policy in, verdict
		out) and self-contained (only .NET AST types), so it can be unit-tested in isolation.

		.PARAMETER Request
		The assembled command string that WOULD be executed (command + its escaped parameters), i.e.
		the exact text Get-SBResult passes to [ScriptBlock]::Create. Validating the assembled text (not
		just the bare command) means injected parameter values are seen too.

		.PARAMETER Policy
		Hashtable describing what is permitted:
		- AllowedCommands  [string[]] : bare command names that may be called (default: none = deny all
		  command calls). Case-insensitive.
		- AllowComputedArguments [bool] : when $true, permit expandable ("double quoted") strings that
		  interpolate variables (for example "prefix $name"). Default $false (strict): argument values must be
		  literals or plain variables. Sub-expressions $(...), arithmetic and format arguments remain
		  blocked either way; the flag only relaxes variable interpolation inside double-quoted strings.

		A Mode key ('Audit' or 'Enforce') may also be present; it is read by Get-SBResult, not here, and does not change this function's verdict.

		Before AllowedCommands is consulted, every command is checked against the built-in never-allow list (Get-PipeNeverAllowedCommand:
		Invoke-Expression, Add-Type, Invoke-Command, Start-Job, Start-ThreadJob, Import-Module, the shell hosts and their aliases). The
		leaf of a path or module-qualified name and the target of a session alias count, and -EncodedCommand (and its abbreviations) on any
		command is refused. A policy cannot remove an entry. Member and type expressions are refused by node type, which covers
		[type]::Method(), $x.Method(), $ExecutionContext.InvokeCommand and [scriptblock]::Create; there is no safe list.

		.OUTPUTS
		PSCustomObject with:
		- Allowed [bool]
		- Reason  [string]  - human-readable explanation (the blocking reasons, or why it passed)

		.EXAMPLE
		Test-RequestPolicy -Request "Invoke-VHDAction -MountDisk 'True' -VHDLocation 'X:\x.vhdx'" `
			-Policy @{ AllowedCommands = @('Invoke-VHDAction') }
		Allowed = $true.

		.EXAMPLE
		Test-RequestPolicy -Request "Add-Type -TypeDefinition `$c; [Evil]::Run()" `
			-Policy @{ AllowedCommands = @('Invoke-VHDAction') }
		Allowed = $false (command not allowed + type/member expression).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory, HelpMessage = 'The assembled request/command string to validate')]
		[AllowEmptyString()]
		[String]$Request,

		[Parameter(Mandatory, HelpMessage = 'Policy hashtable: AllowedCommands, AllowComputedArguments')]
		[Hashtable]$Policy
	)

	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	# Nested: short single-line snippet of an AST node's source, for rejection messages, so a reason
	# never dumps a whole multi-line request back to the caller.
	# Traced with -Option 5, 6 or 7 only: runs once per rejected node.
	Function Get-RequestExtentSnippet
	{
		Param ($Node)

		If ((4 -band ($env:MyFunctionTraceEnabled -as [Int])) -and (Get-Command -Name Write-MyFunctionTrace -ErrorAction SilentlyContinue)) { Write-MyFunctionTrace }

		$Private:Text = [String]$Node.Extent.Text -replace '\s+', ' '
		If ($Private:Text.Length -gt 60) { $Private:Text.Substring(0, 57) + '...' } Else { $Private:Text }
	}

	# The built-in never-allow list; the same names are held in Get-PipeNeverAllowedCommand. A copy is kept here so this function
	# still works when it is dot-sourced on its own (the unit tests do that).
	$NeverSet = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
	$Private:NeverNames = @()
	If (Get-Command -Name Get-PipeNeverAllowedCommand -ErrorAction SilentlyContinue) { $Private:NeverNames = @(Get-PipeNeverAllowedCommand) }
	If ($Private:NeverNames.Count -eq 0)
	{ $Private:NeverNames = @('invoke-expression', 'iex', 'add-type', 'invoke-command', 'icm', 'start-job', 'sajb', 'start-threadjob', 'import-module', 'ipmo', 'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'cmd', 'cmd.exe', 'invoke-item', 'ii', 'invoke-cimmethod', 'invoke-wmimethod', 'msiexec', 'msiexec.exe', 'start-process', 'saps', 'start', 'new-object', 'set-alias', 'sal', 'new-alias', 'nal', 'wscript', 'wscript.exe', 'cscript', 'cscript.exe', 'mshta', 'mshta.exe', 'rundll32', 'rundll32.exe', 'regsvr32', 'regsvr32.exe') }
	ForEach ($Private:N in $Private:NeverNames) { $null = $NeverSet.Add([String]$Private:N) }

	# Nested: true when a command name, its leaf (path or module qualifier removed) or an alias target is on the never-allow list.
	# Traced with -Option 5, 6 or 7 only: runs once per command.
	Function Test-NeverAllowedName
	{
		Param ([String]$Name)

		If ((4 -band ($env:MyFunctionTraceEnabled -as [Int])) -and (Get-Command -Name Write-MyFunctionTrace -ErrorAction SilentlyContinue)) { Write-MyFunctionTrace }

		Try
		{
			$Private:Cur = $Name
			For ($Private:Hop = 0; $Private:Hop -lt 6; $Private:Hop++)
			{
				$Private:Leaf = $Private:Cur
				If ($Private:Leaf -match '[\\/]') { $Private:Leaf = [System.IO.Path]::GetFileName($Private:Leaf.Replace('/', '\')) }
				If ($NeverSet.Contains($Private:Leaf)) { Return $true }
				# A session alias may point at a listed command; only aliases are looked at, so nothing is auto-loaded.
				$Private:Alias = $ExecutionContext.SessionState.InvokeCommand.GetCommand($Private:Leaf, [System.Management.Automation.CommandTypes]::Alias)
				If (-not $Private:Alias -or -not $Private:Alias.Definition) { Return $false }
				$Private:Cur = [String]$Private:Alias.Definition
			}
			# An alias chain this long is treated as hostile.
			Return $true
		}
		Catch
		{
			# Fail closed: a name that cannot be judged is refused.
			Return $true
		}
	}

	# --- resolve policy (default-deny defaults) ---
	$Private:Allowed = @()
	If ($Policy.ContainsKey('AllowedCommands') -and $Policy['AllowedCommands'])
	{ $Private:Allowed = @($Policy['AllowedCommands']) }
	$Private:AllowComputed = [Bool]$Policy['AllowComputedArguments']

	# Command-name comparison is case-insensitive.
	$Private:AllowedSet = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
	ForEach ($Private:C in $Private:Allowed) { $null = $Private:AllowedSet.Add([String]$Private:C) }

	# --- parse ---
	$Private:ParseErrors = $null
	$Private:Ast = [System.Management.Automation.Language.Parser]::ParseInput($Request, [ref]$null, [ref]$Private:ParseErrors)
	If ($Private:ParseErrors -and $Private:ParseErrors.Count -gt 0)
	{
		Return [PSCustomObject]@{
			Allowed = $false
			Reason  = ('parse error: {0}' -f $Private:ParseErrors[0].Message)
		}
	}

	# --- the permitted AST node types (default-deny: anything else is rejected) ---
	# Structure + command call + simple literal/variable/array/hashtable argument values only.
	# Deliberately EXCLUDED (so they fail closed): AssignmentStatementAst (language-mode flip),
	# MemberExpressionAst / InvokeMemberExpressionAst (.NET calls), TypeExpressionAst ([type]),
	# ScriptBlockExpressionAst, SubExpressionAst ($(...)), BinaryExpressionAst / UnaryExpressionAst
	# (computed), ConvertExpressionAst (casts), FunctionDefinitionAst, If/ForEach/While/Trap/etc.
	$Private:AllowedNodeTypes = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::Ordinal)
	ForEach ($Private:T in @(
			'ScriptBlockAst', 'NamedBlockAst', 'StatementBlockAst', 'PipelineAst',
			'CommandExpressionAst', 'CommandAst', 'CommandParameterAst',
			'StringConstantExpressionAst', 'ExpandableStringExpressionAst', 'ConstantExpressionAst',
			'VariableExpressionAst', 'ArrayLiteralAst', 'ArrayExpressionAst', 'HashtableAst',
			'ParenExpressionAst'
		)) { $null = $Private:AllowedNodeTypes.Add($Private:T) }

	$Private:Reasons = New-Object System.Collections.Generic.List[String]

	# Walk EVERY node.
	$Private:AllNodes = $Private:Ast.FindAll({ $true }, $true)
	ForEach ($Private:Node in $Private:AllNodes)
	{
		$Private:TypeName = $Private:Node.GetType().Name

		If (-not $Private:AllowedNodeTypes.Contains($Private:TypeName))
		{
			$Private:Reasons.Add(('disallowed construct ({0}): {1}' -f $Private:TypeName, (Get-RequestExtentSnippet $Private:Node)))
			Continue
		}

		Switch ($Private:TypeName)
		{
			'CommandAst'
			{
				# '&' / '.' invocation of a variable/scriptblock -> GetCommandName() is null; reject.
				If ($Private:Node.InvocationOperator -ne [System.Management.Automation.Language.TokenKind]::Unknown)
				{
					$Private:Reasons.Add(('invocation operator ''{0}'' (e.g. & or .): {1}' -f $Private:Node.InvocationOperator, (Get-RequestExtentSnippet $Private:Node)))
					Break
				}
				$Private:CmdName = $Private:Node.GetCommandName()
				If ([String]::IsNullOrEmpty($Private:CmdName))
				{
					$Private:Reasons.Add(('dynamic/computed command name: {0}' -f (Get-RequestExtentSnippet $Private:Node)))
					Break
				}
				# The never-allow list comes first and does not depend on AllowedCommands: the leaf of a path or module-qualified name
				# is judged, and so is what a session alias resolves to.
				If (Test-NeverAllowedName $Private:CmdName)
				{
					$Private:Reasons.Add(('command never allowed: ''{0}''' -f $Private:CmdName))
					Break
				}
				If (-not $Private:AllowedSet.Contains($Private:CmdName))
				{
					$Private:Reasons.Add(('command not allowed: ''{0}''' -f $Private:CmdName))
				}
				# 0.22: common parameters (and their aliases and abbreviations) are accepted only as -Verbose or -ErrorAction Stop, in both
				# the '-ea Stop' and the '-ea:Stop' form. A name that is one of the called command's own parameters is not a common parameter.
				$Private:OwnNames = @()
				# Only an allowed name is looked up (a lookup can auto-load a module).
				$Private:CmdInfo = $null
				If ($Private:AllowedSet.Contains($Private:CmdName)) { $Private:CmdInfo = Get-Command -Name $Private:CmdName -ErrorAction SilentlyContinue | Select-Object -First 1 }
				If ($null -ne $Private:CmdInfo -and $null -ne $Private:CmdInfo.Parameters)
				{ $Private:OwnNames = @($Private:CmdInfo.Parameters.Values | Where-Object { $_.Name -notin [System.Management.Automation.PSCmdlet]::CommonParameters -and $_.Name -notin [System.Management.Automation.PSCmdlet]::OptionalCommonParameters } | ForEach-Object { $_.Name; $_.Aliases }) }
				$Private:Elems = @($Private:Node.CommandElements)
				For ($Private:Ix = 0; $Private:Ix -lt $Private:Elems.Count; $Private:Ix++)
				{
					$Private:El = $Private:Elems[$Private:Ix]
					If ($Private:El -isnot [System.Management.Automation.Language.CommandParameterAst]) { Continue }
					$Private:CommonName = Resolve-PipeCommonParameter -Name ([String]$Private:El.ParameterName) -OwnName $Private:OwnNames
					If (-not $Private:CommonName) { Continue }
					$Private:ValueText = $null
					$Private:ValueAst = $Private:El.Argument
					If ($null -eq $Private:ValueAst -and $Private:Ix + 1 -lt $Private:Elems.Count -and $Private:Elems[$Private:Ix + 1] -isnot [System.Management.Automation.Language.CommandParameterAst]) { $Private:ValueAst = $Private:Elems[$Private:Ix + 1] }
					If ($Private:ValueAst -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $Private:ValueText = [String]$Private:ValueAst.Value }
					If ($Private:CommonName -eq 'Verbose') { Continue }
					If ($Private:CommonName -eq 'ErrorAction' -and $Private:ValueText -ieq 'Stop') { Continue }
					$Private:Reasons.Add(('common parameter ''-{0}'' is not allowed (only -Verbose and -ErrorAction Stop): {1}' -f $Private:El.ParameterName, (Get-RequestExtentSnippet $Private:Node)))
				}
			}
			'VariableExpressionAst'
			{
				# A splatted variable (@name) could carry any parameter, common ones included, past the checks above.
				If ($Private:Node.Splatted) { $Private:Reasons.Add(('splatted variable is not allowed: {0}' -f (Get-RequestExtentSnippet $Private:Node))) }
				# ${C:\file}, $env:X and $function:X read through a provider, not a variable.
				If ($Private:Node.VariablePath.IsDriveQualified)
				{ $Private:Reasons.Add(('provider-qualified variable: {0}' -f (Get-RequestExtentSnippet $Private:Node))) }
			}
			'PipelineAst'
			{
				# A trailing & starts a background job in PowerShell 7 (the property does not exist in 5.1).
				If ($null -ne $Private:Node.PSObject.Properties['Background'] -and [bool]$Private:Node.Background)
				{ $Private:Reasons.Add(('background operator (trailing &): {0}' -f (Get-RequestExtentSnippet $Private:Node))) }
			}
			'CommandParameterAst'
			{
				# -EncodedCommand and its abbreviations hand a shell a hidden script, whatever command carries them.
				$Private:ParamName = ([String]$Private:Node.ParameterName).ToLowerInvariant()
				If ($Private:ParamName -eq 'ec' -or ($Private:ParamName.Length -ge 2 -and 'encodedcommand'.StartsWith($Private:ParamName)))
				{ $Private:Reasons.Add(('encoded command parameter ''-{0}'' is never allowed' -f $Private:Node.ParameterName)) }
			}
			'ExpandableStringExpressionAst'
			{
				# Double-quoted string with embedded $(...) = computed. Blocked unless explicitly allowed.
				If ((-not $Private:AllowComputed) -and $Private:Node.NestedExpressions -and $Private:Node.NestedExpressions.Count -gt 0)
				{
					$Private:Reasons.Add(('computed (interpolated) string argument: {0}' -f (Get-RequestExtentSnippet $Private:Node)))
				}
			}
		}
	}

	If ($Private:Reasons.Count -gt 0)
	{
		# De-duplicate; keep order.
		$Private:Unique = $Private:Reasons | Select-Object -Unique
		Return [PSCustomObject]@{
			Allowed = $false
			Reason  = ($Private:Unique -join '; ')
		}
	}

	Return [PSCustomObject]@{
		Allowed = $true
		Reason  = 'all commands allowlisted; only literal/variable/array/hashtable arguments; no disallowed constructs'
	}
}
