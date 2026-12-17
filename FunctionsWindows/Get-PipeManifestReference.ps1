Function Get-PipeManifestReference
{
	<#
		.SYNOPSIS
		Lists the files and folders a module manifest names as something to load.

		.DESCRIPTION
		Reads the manifest as data (nothing in it is run) and returns one object per loadable entry that is a path or a file
		beside the manifest: RootModule, ModuleToProcess, NestedModules, RequiredModules, ScriptsToProcess, TypesToProcess,
		FormatsToProcess and RequiredAssemblies. A bare module or assembly name is not a path and is not returned. An entry
		that does not exist, and a manifest that cannot be read as data, come back with a Problem instead.

		.PARAMETER Path
		Full path of a .psd1 file. A data file that is not a module manifest returns nothing.

		.EXAMPLE
		Get-PipeManifestReference -Path 'C:\Program Files\PowerShell\Modules\MyModule\1.0\MyModule.psd1'

		.OUTPUTS
		PSCustomObject with Path (full path, or $null) and Problem (text, or $null).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param(
		[Parameter(Mandatory)][String]$Path
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Data = $null
		Try { $Private:Data = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop }
		Catch
		{
			# Only a file that looks like a manifest matters: other .psd1 files hold plain or localised data.
			If ([System.IO.File]::ReadAllText($Path) -match '(?im)(^|[;{])\s*(ModuleVersion|RootModule|NestedModules)\s*=')
			{
				Write-MyCatchAudit -Source 'Get-PipeManifestReference: a module manifest cannot be read as data, so it is reported as a finding' -ErrorRecord $_
				[PSCustomObject]@{ Path = $null; Problem = ('{0}: the manifest cannot be read as data, so what it loads cannot be checked' -f $Path) }
			}
			Return
		}
		$Private:Folder = Split-Path -Path $Path -Parent
		ForEach ($Private:Key in 'RootModule', 'ModuleToProcess', 'NestedModules', 'RequiredModules', 'ScriptsToProcess', 'TypesToProcess', 'FormatsToProcess', 'RequiredAssemblies')
		{
			ForEach ($Private:Item in @($Private:Data[$Private:Key]))
			{
				$Private:Text = If ($Private:Item -is [System.Collections.IDictionary]) { [String]$Private:Item['ModuleName'] } Else { [String]$Private:Item }
				If ([String]::IsNullOrWhiteSpace($Private:Text)) { Continue }
				$Private:Text = $Private:Text.Replace('/', '\')
				$Private:IsPath = $Private:Text.Contains('\') -or $Private:Text -eq '.' -or $Private:Text -eq '..'
				If ($Private:Text -match '^[A-Za-z]:\\|^\\\\') { $Private:Full = $Private:Text }
				ElseIf ($Private:Text.StartsWith('\')) { $Private:Full = [System.IO.Path]::GetPathRoot($Private:Folder).TrimEnd('\') + $Private:Text }
				Else { $Private:Full = Join-Path -Path $Private:Folder -ChildPath $Private:Text }
				$Private:Full = [System.IO.Path]::GetFullPath($Private:Full)
				$Private:Hit = @('', '.psd1', '.psm1', '.dll' | ForEach-Object { $Private:Full + $_ } | Where-Object { Test-Path -LiteralPath $_ })
				If ($Private:Hit.Count -gt 0) { ForEach ($Private:One in $Private:Hit) { [PSCustomObject]@{ Path = $Private:One; Problem = $null } } }
				ElseIf ($Private:IsPath)
				{ [PSCustomObject]@{ Path = $null; Problem = ('{0}: {1} names {2}, which does not exist' -f $Path, $Private:Key, $Private:Text) } }
			}
		}
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Get-PipeManifestReference: a module manifest could not be checked, so it is reported as a finding' -ErrorRecord $_
		[PSCustomObject]@{ Path = $null; Problem = ('{0}: the manifest could not be checked ({1})' -f $Path, $_.Exception.Message) }
	}
}
