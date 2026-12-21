Function Format-PipePolicyReason
{
	<#
		.SYNOPSIS
		Reduces a Test-RequestPolicy reason to text that is safe to log: the first command name and the reason categories, never arguments.

		.DESCRIPTION
		0.20. Shared by the Audit record (4514) and the Enforce refusal record (4515). Reasons look like 'category: <snippet of the request>';
		only the category is kept, except for 'command not allowed' and 'command never allowed', where the command name is kept because it is
		what a person building an AllowedCommands list needs to see. Never throws.

		.PARAMETER Reason
		The Reason string returned by Test-RequestPolicy.

		.PARAMETER Request
		The assembled request text; only the first command name is taken from it.

		.OUTPUTS
		PSCustomObject - Command (first command name, '<none>' if there is none) and Reasons (categories joined by '; ').
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory)][AllowEmptyString()][String]$Reason,
		[Parameter(Mandatory)][AllowEmptyString()][String]$Request
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Safe = @(($Reason -split '; ') | ForEach-Object {
				If ($_ -match "^command (not|never) allowed: '[^']{1,128}'$") { $_ } ElseIf ($_ -match '^([^:]{1,80}):') { $Matches[1] } Else { 'other' }
			} | Select-Object -Unique)
		$Private:Cmd = '<none>'
		$Private:Parsed = [System.Management.Automation.Language.Parser]::ParseInput($Request, [ref]$null, [ref]$null)
		$Private:First = $Private:Parsed.Find({ param($Node) $Node -is [System.Management.Automation.Language.CommandAst] }, $true)
		If ($Private:First -and $Private:First.GetCommandName()) { $Private:Cmd = $Private:First.GetCommandName() }
		If ($Private:Cmd.Length -gt 128) { $Private:Cmd = $Private:Cmd.Substring(0, 128) }
		[PSCustomObject]@{ Command = $Private:Cmd; Reasons = ($Private:Safe -join '; ') }
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Format-PipePolicyReason: reducing a policy reason to log-safe text failed - a generic text is used' -ErrorRecord $_
		[PSCustomObject]@{ Command = '<unknown>'; Reasons = 'other' }
	}
}
