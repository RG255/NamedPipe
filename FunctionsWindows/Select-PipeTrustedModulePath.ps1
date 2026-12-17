Function Select-PipeTrustedModulePath
{
	<#
		.SYNOPSIS
		Returns a PSModulePath with every entry that is not admin-only removed.

		.DESCRIPTION
		Used by an elevated server so that module auto-loading, and any import by name, cannot pick up a module a standard
		user was able to write. An entry is kept only when the folder and every folder above it pass the admin-only path
		check; a missing, relative or unreadable entry is removed. Order is preserved.

		An entry other than the four standard module folders must also pass Test-ServerCodePathTrusted, so that no module
		inside it can be changed. The standard folders ($PSHOME\Modules, both Program Files module folders and the Windows
		one) are judged as folders only: they are large, and only an administrator can have opened something inside them.

		.PARAMETER PSModulePath
		The semicolon-separated list to filter.

		.EXAMPLE
		$env:PSModulePath = Select-PipeTrustedModulePath -PSModulePath $env:PSModulePath

		.OUTPUTS
		System.String
	#>
	[CmdletBinding()]
	[OutputType([String])]
	Param (
		[Parameter(Mandatory)][AllowEmptyString()][String]$PSModulePath
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Kept = [System.Collections.Generic.List[String]]::new()
	$Private:ProgramFiles = [Environment]::GetFolderPath('ProgramFiles')
	$Private:Standard = @(
		[System.IO.Path]::Combine($PSHOME, 'Modules')
		[System.IO.Path]::Combine($Private:ProgramFiles, 'PowerShell\Modules')
		[System.IO.Path]::Combine($Private:ProgramFiles, 'WindowsPowerShell\Modules')
		[System.IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\Modules')
	)
	ForEach ($Private:Entry in $PSModulePath.Split(';'))
	{
		If ([String]::IsNullOrWhiteSpace($Private:Entry)) { Continue }
		Try
		{
			If (@(Get-MyPathAclFinding -Path $Private:Entry -Policy (Get-MyAclPolicy -Name AdminOnlyPath) -PathType Container).Count -eq 0)
			{
				If ($Private:Standard -contains $Private:Entry.TrimEnd('\') -or @(Test-ServerCodePathTrusted -Path $Private:Entry).Count -eq 0)
				{ $Private:Kept.Add($Private:Entry) }
			}
		}
		Catch
		{ Write-MyCatchAudit -Source 'Select-PipeTrustedModulePath: a module path entry could not be checked, so it is removed' -ErrorRecord $_ }
	}
	$Private:Kept -join ';'
}
