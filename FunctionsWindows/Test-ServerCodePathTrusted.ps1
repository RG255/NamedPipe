Function Test-ServerCodePathTrusted
{
	<#
		.SYNOPSIS
		Reports why a folder an elevated server is about to load code from is not admin-only.

		.DESCRIPTION
		An elevated server imports NamedPipe and the consumer module from disk. If a standard user
		can modify those files (or replace the folder that holds them), that user can have their
		code run elevated. This function judges the folder, its immediate subfolders and every
		folder above it with the shared admin-only path check (the AdminOnlyModule policy), and returns
		one text line per problem found: a missing or relative path, a link (junction or symbolic link)
		anywhere on the path, an owner that is not an administrator/SYSTEM/TrustedInstaller, or an Allow
		rule that gives any other account a write, delete or permission-change right. An empty result
		means the path is admin-only.

		A path that is empty, does not exist or cannot be read is NOT trusted: it is reported as a problem.
		Read-only: it only reads ACLs and reparse tags.

		.PARAMETER Path
		Folder to check.

		.EXAMPLE
		Test-ServerCodePathTrusted -Path 'C:\Program Files\PowerShell\Modules\NamedPipe\0.18'

		.OUTPUTS
		System.String[] - one line per problem; empty when the path is admin-only.
	#>
	[CmdletBinding()]
	[OutputType([String[]])]
	Param(
		[Parameter(Mandatory)][AllowEmptyString()][String]$Path
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	If ([String]::IsNullOrWhiteSpace($Path))
	{ return @('no path was given, so it cannot be shown to be admin-only') }

	$Private:Findings = [System.Collections.Generic.List[String]]::new()
	Try
	{
		ForEach ($Private:Finding in @(Get-MyPathAclFinding -Path $Path -Policy (Get-MyAclPolicy -Name AdminOnlyModule) -PathType Container))
		{ $Private:Findings.Add(('{0}: {1}' -f $Private:Finding.Path, $Private:Finding.Detail)) }
	}
	Catch
	{ $Private:Findings.Add(('{0}: the path could not be checked ({1})' -f $Path, $_.Exception.Message)) }
	$Private:Findings.ToArray()
}
