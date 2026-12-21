Function Get-PipeRequestCommand
{
	<#
		.SYNOPSIS
		Lists, from a consumer module's source, the commands and function names it sends to its elevated pipe server: a starting point for RequestPolicy.psd1.

		.DESCRIPTION
		0.20. Reads the consumer's .ps1 and .psm1 files with the PowerShell parser (nothing is run) and collects the requests it sends:

		  - "<request text>" | Send-Request              (a quoted string, a here-string, or such a string followed by -f)
		  - <Wrapper> -Command "<request text>"          (wrappers named by -WrapperCommand)
		  - '<FunctionName>' | Send-Request ... -Type FunctionCall   (or Type = 'FunctionCall' in a splatted hashtable on the same line is NOT
		    followed: name such callers in -WrapperCommand or add the name to AllowedFunctions by hand)

		EVERY command of a script-text request is collected, including commands after a pipe or a semicolon and commands inside a script
		block, because the server's policy judges every command. Commands on the never-allow list are reported separately: they cannot be
		allowed and the request that uses them has to change.

		It lists NAMES only. It cannot see requests built at run time (text in a variable, computed command names); those are reported as
		Dynamic, and learn mode (Enable-PipeRequestLearning) or Audit mode completes the list. It does not check whether a request uses
		constructs the policy refuses (member calls, type casts, assignments).

		.PARAMETER ConsumerRoot
		Folder of the consumer module to scan.

		.PARAMETER WrapperCommand
		Names of functions that take the request text in a -Command parameter and send it on.

		.PARAMETER IncludeTests
		Also scan files under a Tests folder (left out by default).

		.EXAMPLE
		Get-PipeRequestCommand -ConsumerRoot 'C:\Source\MyModule\1.0'

		.OUTPUTS
		PSCustomObject - Commands, Functions, NeverAllowed, Dynamic, RequestCount, FileCount.
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory)][String]$ConsumerRoot,
		[String[]]$WrapperCommand = @(),
		[Switch]$IncludeTests
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		If (-not (Test-Path -LiteralPath $ConsumerRoot -PathType Container)) { Throw ('Folder not found: {0}' -f $ConsumerRoot) }
		$Private:Files = @(Get-ChildItem -LiteralPath $ConsumerRoot -Recurse -File -ErrorAction Stop | Where-Object { $_.Extension -in '.ps1', '.psm1' -and ($IncludeTests -or $_.FullName -notmatch '\\Tests\\') })
		If ($Private:Files.Count -eq 0) { Throw ('No .ps1 or .psm1 files found under: {0}' -f $ConsumerRoot) }

		$Private:Commands = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
		$Private:FunctionNames = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
		$Private:Dynamic = [System.Collections.Generic.List[String]]::new()
		$Private:Count = 0
		$Private:Never = @(Get-PipeNeverAllowedCommand)

		ForEach ($Private:File in $Private:Files)
		{
			$Private:Errors = $null
			$Private:Ast = [System.Management.Automation.Language.Parser]::ParseFile($Private:File.FullName, [ref]$null, [ref]$Private:Errors)
			$Private:Real = @($Private:Errors | Where-Object { $_.ErrorId -notin 'TypeNotFound', 'MemberAlreadyDefined', 'AmbiguousTypeReference' })
			If ($Private:Real.Count -gt 0) { Throw ('Parse error in {0}: {1}' -f $Private:File.FullName, $Private:Real[0].Message) }

			# The request expressions: what is piped into Send-Request, and what a wrapper gets as -Command.
			$Private:Payloads = [System.Collections.Generic.List[Object]]::new()
			$Private:FunctionPayloads = [System.Collections.Generic.List[Object]]::new()
			ForEach ($Private:Pipe in $Private:Ast.FindAll({ param($N) $N -is [System.Management.Automation.Language.PipelineAst] }, $true))
			{
				$Private:Elements = $Private:Pipe.PipelineElements
				If ($Private:Elements.Count -lt 2) { Continue }
				$Private:Last = $Private:Elements[$Private:Elements.Count - 1]
				If ($Private:Last -isnot [System.Management.Automation.Language.CommandAst] -or $Private:Last.GetCommandName() -ne 'Send-Request') { Continue }
				$IsFunctionCall = $false
				$Elems = $Private:Last.CommandElements
				For ($I = 0; $I -lt $Elems.Count - 1; $I++)
				{
					If ($Elems[$I] -is [System.Management.Automation.Language.CommandParameterAst] -and $Elems[$I].ParameterName -eq 'Type' -and $Elems[$I + 1] -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $Elems[$I + 1].Value -eq 'FunctionCall') { $IsFunctionCall = $true }
				}
				If ($IsFunctionCall) { $Private:FunctionPayloads.Add($Private:Elements[$Private:Elements.Count - 2]) }
				Else { $Private:Payloads.Add($Private:Elements[$Private:Elements.Count - 2]) }
			}
			ForEach ($Private:Cmd in $Private:Ast.FindAll({ param($N) $N -is [System.Management.Automation.Language.CommandAst] }, $true))
			{
				If ($WrapperCommand -notcontains $Private:Cmd.GetCommandName()) { Continue }
				$Private:Value = $null
				For ($I = 1; $I -lt $Private:Cmd.CommandElements.Count; $I++)
				{
					$El = $Private:Cmd.CommandElements[$I]
					If ($El -is [System.Management.Automation.Language.CommandParameterAst] -and $El.ParameterName -eq 'Command')
					{
						If ($El.Argument) { $Private:Value = $El.Argument }
						ElseIf ($I + 1 -lt $Private:Cmd.CommandElements.Count) { $Private:Value = $Private:Cmd.CommandElements[$I + 1] }
						Break
					}
				}
				If ($Private:Value) { $Private:Payloads.Add($Private:Value) } Else { $Private:Payloads.Add($Private:Cmd) }
			}

			ForEach ($Private:Payload in $Private:FunctionPayloads)
			{
				$Private:Count++
				$Private:Pure = $null
				If ($Private:Payload -is [System.Management.Automation.Language.CommandExpressionAst]) { $Private:Pure = $Private:Payload.Expression }
				If ($Private:Pure -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $null = $Private:FunctionNames.Add($Private:Pure.Value) }
				Else { $Private:Dynamic.Add(((($Private:Payload.Extent.Text -replace '\s+', ' ').Trim()) -replace '^(.{57}).+$', '$1...')) }
			}
			ForEach ($Private:Payload in $Private:Payloads)
			{
				$Private:Count++
				$Private:Text = $null
				If ($Private:Payload -isnot [System.Management.Automation.Language.CommandAst])
				{
					$E = $Private:Payload
					For ($D = 0; $D -lt 20 -and $null -ne $E; $D++)
					{
						If ($E -is [System.Management.Automation.Language.CommandExpressionAst]) { $E = $E.Expression; Continue }
						If ($E -is [System.Management.Automation.Language.ParenExpressionAst]) { $E = $E.Pipeline; Continue }
						If ($E -is [System.Management.Automation.Language.PipelineBaseAst]) { $E = $E.GetPureExpression(); Continue }
						If ($E -is [System.Management.Automation.Language.BinaryExpressionAst] -and $E.Operator -eq [System.Management.Automation.Language.TokenKind]::Format) { $E = $E.Left; Continue }
						Break
					}
					If ($E -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $Private:Text = $E.Value }
					ElseIf ($E -is [System.Management.Automation.Language.ExpandableStringExpressionAst])
					{
						# What is interpolated runs in the consumer, so each $var or $(...) is replaced by a plain variable before reading.
						$Source = $E.Extent.Text
						ForEach ($Nested in @($E.NestedExpressions | Sort-Object -Property { $_.Extent.StartOffset } -Descending))
						{
							$Start = $Nested.Extent.StartOffset - $E.Extent.StartOffset
							$Source = $Source.Substring(0, $Start) + '$interpolated' + $Source.Substring($Start + $Nested.Extent.Text.Length)
						}
						$Re = $null
						$Reparsed = [System.Management.Automation.Language.Parser]::ParseInput($Source, [ref]$null, [ref]$Re)
						$Str = $Reparsed.Find({ param($N) $N -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -or $N -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)
						If ($Re.Count -eq 0 -and $Str) { $Private:Text = $Str.Value } Else { $Private:Text = $E.Value }
					}
				}
				If ($null -eq $Private:Text)
				{ $Private:Dynamic.Add(((($Private:Payload.Extent.Text -replace '\s+', ' ').Trim()) -replace '^(.{57}).+$', '$1...')); Continue }
				$Private:ReqErrors = $null
				$Private:Req = [System.Management.Automation.Language.Parser]::ParseInput($Private:Text, [ref]$null, [ref]$Private:ReqErrors)
				If ($Private:ReqErrors.Count -gt 0 -or $Private:Text -match '^\s*\{\d+\}')
				{ $Private:Dynamic.Add(((($Private:Text -replace '\s+', ' ').Trim()) -replace '^(.{57}).+$', '$1...')) }
				Else
				{
					ForEach ($Private:C in $Private:Req.FindAll({ param($N) $N -is [System.Management.Automation.Language.CommandAst] }, $true))
					{
						$Private:Name = $Private:C.GetCommandName()
						If ($Private:Name -and $Private:C.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Unknown) { $null = $Private:Commands.Add($Private:Name) }
						Else { $Private:Dynamic.Add('computed command name') }
					}
				}
			}
		}

		$Private:Sorted = @($Private:Commands | Sort-Object)
		[PSCustomObject]@{
			Commands     = @($Private:Sorted | Where-Object { $Private:Never -notcontains $_.ToLowerInvariant() })
			Functions    = @($Private:FunctionNames | Sort-Object)
			NeverAllowed = @($Private:Sorted | Where-Object { $Private:Never -contains $_.ToLowerInvariant() })
			Dynamic      = @($Private:Dynamic | Select-Object -Unique)
			RequestCount = $Private:Count
			FileCount    = $Private:Files.Count
		}
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Get-PipeRequestCommand: scanning the consumer source for the commands it sends failed' -ErrorRecord $_
		Throw
	}
}
