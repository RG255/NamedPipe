Function Resolve-PipeCommonParameter
{
	<#
		.SYNOPSIS
		Works out which PowerShell common parameter a written parameter name means, if any.

		.DESCRIPTION
		0.22. PowerShell binds an exact name or alias first, then a unique abbreviation of the command's own parameters plus the common ones.
		Returns the common parameter's full name (Verbose, ErrorAction, ...) when the written name is one of them, an alias of one (ea, wa, ev,
		...), or an abbreviation that can only mean common parameters. An abbreviation that fits several common parameters returns 'Ambiguous'.
		A name that is exactly one of the command's own parameters (or aliases) is never a common parameter. WhatIf and Confirm are not
		common parameters in this sense (a function only has them when it declares ShouldProcess).

		.PARAMETER Name
		The parameter name as written (without the dash or colon).

		.PARAMETER OwnName
		The called command's own parameter names and aliases, when known.

		.OUTPUTS
		String - the common parameter name, 'Ambiguous', or $null when the name is not a common parameter.
	#>
	[CmdletBinding()]
	[OutputType([String])]
	Param (
		[Parameter(Mandatory)][AllowEmptyString()][String]$Name,
		[AllowNull()][String[]]$OwnName = @()
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }
	Try
	{
		If ([String]::IsNullOrEmpty($Name)) { Return $null }
		If (@($OwnName) -contains $Name) { Return $null }
		# ProgressAction exists from PowerShell 7.4 (it is not in the 5.1 list); it is always treated as a common parameter.
		$Private:Common = @([System.Management.Automation.PSCmdlet]::CommonParameters) + @('ProgressAction') | Select-Object -Unique
		$Private:Alias = @{ ea = 'ErrorAction'; wa = 'WarningAction'; ev = 'ErrorVariable'; wv = 'WarningVariable'; ov = 'OutVariable'; ob = 'OutBuffer'; iv = 'InformationVariable'; ia = 'InformationAction'; pv = 'PipelineVariable'; db = 'Debug'; vb = 'Verbose'; proga = 'ProgressAction' }
		$Private:Exact = @($Private:Common | Where-Object { $_ -ieq $Name })
		If ($Private:Exact.Count -gt 0) { Return [String]$Private:Exact[0] }
		If ($Private:Alias.ContainsKey($Name)) { Return [String]$Private:Alias[$Name] }
		# An abbreviation: the command's own parameters take part in the match too, and a clash with one of them is a binding error in PowerShell.
		$Private:Hits = [System.Collections.Generic.HashSet[String]]::new([System.StringComparer]::OrdinalIgnoreCase)
		ForEach ($Private:C in $Private:Common) { If ($Private:C.StartsWith($Name, [System.StringComparison]::OrdinalIgnoreCase)) { $null = $Private:Hits.Add($Private:C) } }
		ForEach ($Private:K in $Private:Alias.Keys) { If ($Private:K.StartsWith($Name, [System.StringComparison]::OrdinalIgnoreCase)) { $null = $Private:Hits.Add([String]$Private:Alias[$Private:K]) } }
		If ($Private:Hits.Count -eq 0) { Return $null }
		If ($Private:Hits.Count -gt 1) { Return 'Ambiguous' }
		Return [String]@($Private:Hits)[0]
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeCommonParameter: classifying a parameter name failed - it is treated as a common parameter' -ErrorRecord $_
		'Ambiguous'
	}
}