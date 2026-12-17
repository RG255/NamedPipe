Function Resolve-PipeServerModule
{
	<#
		.SYNOPSIS
		Turns a ModuleToLoad entry into the one full path a spawned server imports, and refuses an unsafe one.

		.DESCRIPTION
		Runs in the client, before the server process is started (so before any UAC prompt).

		NamedPipe itself is never imported twice: the server script loads the copy it is part of, so a NamedPipe entry
		comes back with no Path. An entry naming a different NamedPipe copy or version is refused.

		A consumer module is resolved to a full path: the Path given, else the loaded module of that name and version,
		else the first copy of that version on PSModulePath (for an elevated server, the first admin-only copy if there is
		one). A missing or relative Path is refused; there is no fallback to an import by name. A consumer whose manifest
		requires a NamedPipe version other than the running one is refused, because importing it would load a second copy.
		A module path containing [ or ] is refused: Import-Module reads it as a wildcard pattern and could load another file.

		For an elevated server both folders must be admin-only (Test-ServerCodePathTrusted); anything else, including a
		folder that cannot be checked, is refused unless -AllowUntrusted is given.

		.PARAMETER ModuleToLoad
		Name, Version and optional Path of the consumer module. $null means NamedPipe only.

		.PARAMETER RunningBase
		Folder of the running NamedPipe module.

		.PARAMETER Elevated
		The server will run elevated.

		.PARAMETER AllowUntrusted
		Development and synced-folder override: warn instead of refusing when a folder is not admin-only.

		.EXAMPLE
		Resolve-PipeServerModule -ModuleToLoad @{ Name = 'MyModule'; Version = '1.0' } -RunningBase $Base -Elevated

		.OUTPUTS
		System.Collections.Specialized.OrderedDictionary - Name, Version, Path ($null = nothing further to import).
	#>
	[CmdletBinding()]
	[OutputType([System.Collections.Specialized.OrderedDictionary])]
	Param (
		[Parameter(Mandatory)][AllowNull()]$ModuleToLoad,
		[Parameter(Mandatory)][String]$RunningBase,
		[Switch]$Elevated,
		[Switch]$AllowUntrusted
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		$Private:Name = 'NamedPipe'
		$Private:Version = ''
		$Private:Path = ''
		If ($null -ne $ModuleToLoad)
		{
			$Private:Name = [String]$ModuleToLoad.Name
			$Private:Version = [String]$ModuleToLoad.Version
			$Private:Path = [String]$ModuleToLoad.Path
		}
		If (-not $Private:Name) { Throw 'NamedPipe: ModuleToLoad has no Name.' }
		$Private:Base = [System.IO.Path]::GetFullPath($RunningBase).TrimEnd('\')

		$Private:Full = ''
		If ($Private:Path)
		{
			$Private:Candidate = $Private:Path.Replace('/', '\')
			If ($Private:Candidate -notmatch '^([A-Za-z]:\\|\\\\)') { Throw ('NamedPipe: ModuleToLoad.Path [{0}] is not a full path.' -f $Private:Path) }
			$Private:Full = [System.IO.Path]::GetFullPath($Private:Candidate)
			If (Test-Path -LiteralPath $Private:Full -PathType Container) { $Private:Full = Join-Path -Path $Private:Full -ChildPath ($Private:Name + '.psd1') }
			If (-not (Test-Path -LiteralPath $Private:Full -PathType Leaf)) { Throw ('NamedPipe: ModuleToLoad.Path [{0}] does not exist.' -f $Private:Path) }
		}

		$Private:IsSelf = $Private:Name -eq 'NamedPipe'
		If ($Private:IsSelf)
		{
			If ($Private:Version -and [Version]$Private:Version -ne [Version]$ModuleVersion)
			{ Throw ('NamedPipe: ModuleToLoad asks for NamedPipe {0} but this session runs {1}; the server always runs the same copy as the client.' -f $Private:Version, $ModuleVersion) }
			If ($Private:Full -and (Split-Path -Path $Private:Full -Parent).TrimEnd('\') -ne $Private:Base)
			{ Throw ('NamedPipe: ModuleToLoad.Path [{0}] is a different NamedPipe copy from the running one [{1}].' -f $Private:Full, $Private:Base) }
			$Private:Full = ''
			$Private:Version = [String]$ModuleVersion
		}
		ElseIf (-not $Private:Full)
		{
			$Private:Pattern = [System.Management.Automation.WildcardPattern]::Escape($Private:Name)
			$Private:Found = @(Get-Module -Name $Private:Pattern | Where-Object { -not $Private:Version -or $_.Version -eq [Version]$Private:Version } | Sort-Object -Property Version -Descending)
			If ($Private:Found.Count -eq 0)
			{
				If (-not $Private:Version) { Throw ('NamedPipe: ModuleToLoad [{0}] needs a Path or a Version, as no module of that name is loaded.' -f $Private:Name) }
				# PSModulePath order, the order an import by name would search.
				$Private:Found = @(Get-Module -ListAvailable -Name $Private:Pattern | Where-Object { $_.Version -eq [Version]$Private:Version })
				# A user's own copy often comes first on PSModulePath; an elevated server takes a deployed one if there is one.
				If ($Elevated -and -not $AllowUntrusted -and $Private:Found.Count -gt 1)
				{
					$Private:Safe = @($Private:Found | Where-Object { @(Test-ServerCodePathTrusted -Path $_.ModuleBase).Count -eq 0 } | Select-Object -First 1)
					If ($Private:Safe.Count) { $Private:Found = $Private:Safe }
				}
			}
			If ($Private:Found.Count -eq 0) { Throw ('NamedPipe: ModuleToLoad [{0}] version [{1}] cannot be found.' -f $Private:Name, $Private:Version) }
			$Private:Full = Join-Path -Path $Private:Found[0].ModuleBase -ChildPath ($Private:Name + '.psd1')
			If (-not (Test-Path -LiteralPath $Private:Full -PathType Leaf)) { $Private:Full = $Private:Found[0].Path }
		}

		ForEach ($Private:Used in $Private:Base, $Private:Full)
		{
			If ($Private:Used -match '[\[\]]')
			{ Throw ('NamedPipe: the module path [{0}] contains [ or ], which Import-Module reads as a wildcard pattern. Move the module to a folder without those characters.' -f $Private:Used) }
		}

		If ($Private:Full -like '*.psd1')
		{
			$Private:Manifest = $null
			# SILENT-OK: a manifest that is not plain data cannot be read here; the server's restricted module path still applies.
			Try { $Private:Manifest = Import-PowerShellDataFile -LiteralPath $Private:Full -ErrorAction Stop } Catch { $null = $_ }
			ForEach ($Private:Required in @($Private:Manifest.RequiredModules))
			{
				If ($Private:Required -isnot [System.Collections.IDictionary]) { Continue }
				If ([System.IO.Path]::GetFileNameWithoutExtension([String]$Private:Required.ModuleName) -ne 'NamedPipe') { Continue }
				$Private:Running = [Version]$ModuleVersion
				If (($Private:Required.RequiredVersion -and [Version]$Private:Required.RequiredVersion -ne $Private:Running) -or
					($Private:Required.ModuleVersion -and [Version]$Private:Required.ModuleVersion -gt $Private:Running) -or
					($Private:Required.MaximumVersion -and [Version]([String]$Private:Required.MaximumVersion).Replace('*', '999999') -lt $Private:Running))
				{ Throw ('NamedPipe: module [{0}] requires a NamedPipe version other than the running {1}; loading it would import a second copy. Use the NamedPipe version the module requires.' -f $Private:Name, $ModuleVersion) }
			}
		}

		If ($Elevated)
		{
			$Private:Folders = @($Private:Base)
			If ($Private:Full) { $Private:Folders += Split-Path -Path $Private:Full -Parent }
			$Private:Findings = @($Private:Folders | ForEach-Object { Test-ServerCodePathTrusted -Path $_ })
			If ($AllowUntrusted)
			{ Write-Warning ('NamedPipe: AllowUntrustedModulePath is set, so the elevated server loads code without requiring admin-only folders ({0} finding(s){1}). Development use only.' -f $Private:Findings.Count, $(If ($Private:Findings.Count) { '; first: ' + $Private:Findings[0] })) }
			ElseIf ($Private:Findings.Count -gt 0)
			{ Throw ('NamedPipe: refusing to start an elevated server: the code it would load is not admin-only or cannot be verified ({0} finding(s); first: {1}). Deploy the modules to an administrator-only folder such as Program Files; for development or a synced folder only, pass -Options @{{ AllowUntrustedModulePath = $true }}.' -f $Private:Findings.Count, $Private:Findings[0]) }
		}

		[Ordered]@{
			Name    = $Private:Name
			Version = $Private:Version
			Path    = $(If ($Private:Full) { $Private:Full } Else { $null })
		}
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeServerModule: the module for the server process was refused or could not be resolved - no server was started' -ErrorRecord $_
		# Raised before the server process and its pipe exist, so nothing running can be collapsed.
		Throw
	}
}
