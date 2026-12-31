Function Resolve-PipeFunctionCall
{
	<#
		.SYNOPSIS
		Server side of a function-call request: finds the one function the request may call and the parameters to splat into it.

		.DESCRIPTION
		0.20. A function-call request (Send-Request -Type FunctionCall) carries a function NAME and a parameter hashtable as data, never
		script text. This function decides whether it may run:

		  - the name must be a plain name (letters, digits, - _ .), and not on the never-allow list;
		  - it is looked up ONLY in the functions exported by the consumer module the server loaded from its verified folder
		    ($Script:PipeConsumerModule): not the session scope, not another module, not an alias, not a path, not a cmdlet;
		  - when a request policy is in force the name must be in AllowedFunctions (Enforce refuses, Audit lets it run and says so);
		  - parameter names must be plain names that the function really declares; values are passed as data and never parsed.

		It returns the CommandInfo object of the function: the caller invokes THAT object with the hashtable splatted, so no name is looked
		up again and no value is ever treated as code. Never throws.

		.PARAMETER Name
		The function name from the request.

		.PARAMETER Parameters
		The parameter data: a hashtable, an ordered dictionary, a PSCustomObject or $null.

		.PARAMETER Data
		The out-of-band DataObject.Data value, or $null. It is bound to a parameter named Data.

		.PARAMETER Policy
		The effective request policy hashtable, or $null.

		.OUTPUTS
		PSCustomObject - Allowed, Refused ($true when a policy refused it), AuditOnly ($true when Audit let it through), Reason, Command (FunctionInfo), Splat (hashtable).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[AllowEmptyString()][String]$Name = '',
		[AllowNull()]$Parameters = $null,
		[AllowNull()]$Data = $null,
		[AllowNull()][Hashtable]$Policy = $null
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Result = [PSCustomObject]@{ Allowed = $false; Refused = $false; AuditOnly = $false; Reason = ''; Command = $null; Splat = @{}; ModuleName = '' }
	Try
	{
		If ($Name -notmatch '^[A-Za-z_][A-Za-z0-9_\-\.]{0,127}$')
		{ $Private:Result.Reason = 'function name is not a plain name'; Return $Private:Result }
		If (@(Get-PipeNeverAllowedCommand) -contains $Name.ToLowerInvariant())
		{ $Private:Result.Reason = ('function ''{0}'' is on the never-allow list' -f $Name); Return $Private:Result }
		# Candidates: the primary consumer module and every co-consumer the server loaded at start. A name found in more than one is refused.
		$Private:Candidates = [System.Collections.Generic.List[Object]]::new()
		If ($null -ne $Script:PipeConsumerModule -and $Script:PipeConsumerModule.ExportedFunctions.ContainsKey($Name))
		{ $Private:Candidates.Add([PSCustomObject]@{ Module = $Script:PipeConsumerModule; ModuleName = [String]$Script:PipeConsumerModule.Name; Policy = $Policy; CoConsumer = $false }) }
		ForEach ($Private:Co in @($Script:PipeCoConsumers))
		{
			If ($null -ne $Private:Co -and $null -ne $Private:Co.Module -and $Private:Co.Module.ExportedFunctions.ContainsKey($Name))
			{ $Private:Candidates.Add([PSCustomObject]@{ Module = $Private:Co.Module; ModuleName = [String]$Private:Co.Name; Policy = $Private:Co.Policy; CoConsumer = $true }) }
		}
		If ($null -eq $Script:PipeConsumerModule -and $Private:Candidates.Count -eq 0)
		{ $Private:Result.Reason = 'no consumer module is loaded in this server, so there is no function to call'; Return $Private:Result }
		If ($Private:Candidates.Count -gt 1)
		{
			$Private:Result.Refused = $true
			$Private:Result.Reason = ('function ''{0}'' is exported by more than one loaded module ({1}), so the call is ambiguous and refused' -f $Name, ((@($Private:Candidates | ForEach-Object { $_.ModuleName }) | Sort-Object) -join ', '))
			Return $Private:Result
		}
		If ($Private:Candidates.Count -eq 0)
		{ $Private:Result.Reason = ('function ''{0}'' is not exported by the consumer module' -f $Name); Return $Private:Result }
		$Private:Module = $Private:Candidates[0].Module
		$Policy = $Private:Candidates[0].Policy
		$Private:Tag = ''
		If ($Private:Candidates[0].CoConsumer) { $Private:Tag = (' [co-consumer {0}]' -f ($Private:Candidates[0].ModuleName -replace '[^\w\.\-]', '?')) }
		$Private:Result.ModuleName = $Private:Candidates[0].ModuleName
		$Private:Cmd = $Private:Module.ExportedFunctions[$Name]
		$Private:ExportedName = [String]$Private:Cmd.Name

		If ($null -ne $Policy)
		{
			$Private:Listed = @($Policy['AllowedFunctions'] | Where-Object { $_ -ieq $Private:ExportedName }).Count -gt 0
			If (-not $Private:Listed)
			{
				$Private:Reason = ('function ''{0}'' is not in AllowedFunctions{1}' -f $Private:ExportedName, $Private:Tag)
				If ([String]$Policy['Mode'] -eq 'Audit') { $Private:Result.AuditOnly = $true; $Private:Result.Reason = $Private:Reason }
				Else { $Private:Result.Refused = $true; $Private:Result.Reason = $Private:Reason; Return $Private:Result }
			}
		}

		$Private:Splat = @{}
		$Private:Source = @{}
		If ($null -ne $Parameters)
		{
			If ($Parameters -is [System.Collections.IDictionary]) { ForEach ($Private:K in $Parameters.Keys) { $Private:Source[[String]$Private:K] = $Parameters[$Private:K] } }
			ElseIf (@($Parameters.PSObject.TypeNames) -contains 'System.Management.Automation.PSCustomObject' -or @($Parameters.PSObject.TypeNames) -contains 'Deserialized.System.Management.Automation.PSCustomObject')
			{ ForEach ($Private:P in $Parameters.PSObject.Properties) { If ($Private:P.MemberType -eq 'NoteProperty') { $Private:Source[$Private:P.Name] = $Private:P.Value } } }
			Else { $Private:Result.Reason = 'Parameters of a function-call request must be a hashtable, an ordered dictionary or a PSCustomObject'; $Private:Result.AuditOnly = $false; Return $Private:Result }
		}
		# The function's own parameters (and aliases), without the common ones PowerShell adds: a declared -Info or -Out is not a common-parameter abbreviation.
		$Private:OwnNames = @($Private:Cmd.Parameters.Values | Where-Object { $_.Name -notin [System.Management.Automation.PSCmdlet]::CommonParameters -and $_.Name -notin [System.Management.Automation.PSCmdlet]::OptionalCommonParameters } | ForEach-Object { $_.Name; $_.Aliases })
		ForEach ($Private:Key in $Private:Source.Keys)
		{
			If ($Private:Key -notmatch '^[A-Za-z][A-Za-z0-9_]{0,63}$')
			{ $Private:Result.Reason = 'a parameter name is not a plain name'; $Private:Result.AuditOnly = $false; Return $Private:Result }
			# 0.22: a common parameter is accepted only as -Verbose or -ErrorAction Stop; the rest (SilentlyContinue, *Variable, Debug, ...) change what
			# the function reports and are refused whatever the policy Mode (same as a parameter the function does not have).
			$Private:CommonName = Resolve-PipeCommonParameter -Name $Private:Key -OwnName $Private:OwnNames
			If ($Private:CommonName -and -not (Test-PipeCommonParameterValue -Name $Private:CommonName -Value $Private:Source[$Private:Key]))
			{ $Private:Result.Reason = ('common parameter ''{0}'' is not accepted in a function-call request (only Verbose and ErrorAction = Stop){1}' -f $Private:Key, $Private:Tag); $Private:Result.AuditOnly = $false; Return $Private:Result }
			If (-not $Private:Cmd.Parameters.ContainsKey($Private:Key))
			{ $Private:Result.Reason = ('function ''{0}'' has no parameter ''{1}''{2}' -f $Private:ExportedName, $Private:Key, $Private:Tag); $Private:Result.AuditOnly = $false; Return $Private:Result }
			$Private:Splat[$Private:Key] = $Private:Source[$Private:Key]
		}
		If ($null -ne $Data)
		{
			If (-not $Private:Cmd.Parameters.ContainsKey('Data'))
			{ $Private:Result.Reason = ('function ''{0}'' has no Data parameter{1}' -f $Private:ExportedName, $Private:Tag); $Private:Result.AuditOnly = $false; Return $Private:Result }
			$Private:Splat['Data'] = $Data
		}

		$Private:Result.Allowed = $true
		$Private:Result.Command = $Private:Cmd
		$Private:Result.Splat = $Private:Splat
		Return $Private:Result
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeFunctionCall: resolving a function-call request failed - the request is refused' -ErrorRecord $_
		$Private:Result.Allowed = $false
		$Private:Result.Command = $null
		$Private:Result.Reason = 'the function-call request could not be resolved'
		Return $Private:Result
	}
}
