Function Resolve-PipeCoConsumer
{
	<#
		.SYNOPSIS
		Server start: loads the co-consumer modules the primary module's policy names, each only with its own valid RequestPolicy.psd1.

		.DESCRIPTION
		0.21. One session can serve several consumer modules. The primary module (ModuleToLoad) names the others in the CoConsumers key of
		its own administrator-only RequestPolicy.psd1; nothing a client sends can add one, and the list is read once, here, at server start.

		For each name this function:
		  1. finds the module among the copies the server can see (an elevated server sees only administrator-only module folders);
		     the version in the module's LiveVersion.psd1 is preferred, else the newest;
		  2. resolves it with Resolve-PipeServerModule, which applies the same checks as for the primary: full path, no wildcard characters,
		     no second NamedPipe copy, and for an elevated server an administrator-only folder (refused otherwise);
		  3. reads ITS OWN RequestPolicy.psd1 from its folder. A module with no file, or an unusable or not administrator-only file, is NOT
		     imported and none of its functions can be called (event 4516);
		  4. only then imports it, and records its module object, policy and mode in $Script:PipeCoConsumers.

		A name that is not installed is logged (event 4520) and skipped: the session carries on. A co-consumer's functions run only under its
		own AllowedFunctions and its own Mode. Never throws; a failure skips that co-consumer.

		.PARAMETER Names
		The CoConsumers list from the primary module's policy.

		.PARAMETER RunningBase
		Folder of the running NamedPipe module.

		.PARAMETER PrimaryName
		Name of the primary consumer module (never loaded twice).

		.PARAMETER ReservedName
		0.22. Command names a co-consumer must not export (the primary's exports and the commands its policy allows).

		.PARAMETER Elevated
		The server is elevated.

		.PARAMETER AllowUntrusted
		The AllowUntrustedModulePath override is on.

		.OUTPUTS
		PSCustomObject - Loaded (records: Name, Version, Module, Policy, Mode, Folder), Skipped (names), Messages (text lines recorded).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[AllowNull()][String[]]$Names,
		[Parameter(Mandatory)][String]$RunningBase,
		[AllowEmptyString()][String]$PrimaryName = '',
		[AllowNull()][String[]]$ReservedName = @(),
		[Switch]$Elevated,
		[Switch]$AllowUntrusted
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Script:PipeCoConsumers = @()
	$Private:Loaded = [System.Collections.Generic.List[Object]]::new()
	$Private:Skipped = [System.Collections.Generic.List[String]]::new()
	$Private:Messages = [System.Collections.Generic.List[String]]::new()
	Try
	{
		$Private:Seen = [System.Collections.Generic.HashSet[String]]::new([System.StringComparer]::OrdinalIgnoreCase)
		ForEach ($Private:Name in @($Names | Where-Object { $_ }))
		{
			# One name at a time: a failure here skips only this co-consumer.
			Try
			{
				If ($Private:Name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.\-]{0,127}$' -or $Private:Name -ieq 'NamedPipe' -or $Private:Name -ieq $PrimaryName -or -not $Private:Seen.Add($Private:Name)) { Continue }

				# 1. The copies this server can see; the live version first, then the newest.
				$Private:Pattern = [System.Management.Automation.WildcardPattern]::Escape($Private:Name)
				$Private:Found = @(Get-Module -ListAvailable -Name $Private:Pattern | Where-Object { $_.Name -ieq $Private:Name })
				If ($Private:Found.Count -eq 0)
				{
					$Private:Skipped.Add($Private:Name)
					$Private:Messages.Add([String](Write-PipePolicyEvent -Kind CoSkipped -Text ('NamedPipe co-consumer (PID {0}, primary {1}): module {2} is not installed here, so it is skipped. The session carries on without it.' -f $PID, ($PrimaryName -replace '[^\w\.\-]', '?'), ($Private:Name -replace '[^\w\.\-]', '?'))))
					Continue
				}
				$Private:LiveVersion = $null
				$Private:RootFolder = Split-Path -Path ([String]$Private:Found[0].ModuleBase).TrimEnd('\') -Parent
				$Private:LiveFile = Join-Path -Path $Private:RootFolder -ChildPath 'LiveVersion.psd1'
				If (Test-Path -LiteralPath $Private:LiveFile -PathType Leaf)
				{
					# SILENT-OK: an unreadable LiveVersion.psd1 only means the newest version is used instead.
					Try { $Private:LiveText = [String](Import-PowerShellDataFile -LiteralPath $Private:LiveFile -ErrorAction Stop).LiveVersion; If ($Private:LiveText -match '^\d+(\.\d+)+$') { $Private:LiveVersion = [Version]$Private:LiveText } } Catch { $null = $_ }
				}
				$LiveVer = $Private:LiveVersion; $Private:Ordered = @($Private:Found | Sort-Object -Property @{ Expression = { If ($null -ne $LiveVer -and $_.Version -eq $LiveVer) { 1 } Else { 0 } }; Descending = $true }, @{ Expression = { $_.Version }; Descending = $true })
				$Private:Pick = $Private:Ordered[0]
				If ($Elevated -and -not $AllowUntrusted)
				{
					$Private:Safe = @($Private:Ordered | Where-Object { @(Test-ServerCodePathTrusted -Path $_.ModuleBase).Count -eq 0 } | Select-Object -First 1)
					If ($Private:Safe.Count) { $Private:Pick = $Private:Safe[0] }
				}
				$Private:Folder = ([String]$Private:Pick.ModuleBase).TrimEnd('\')
				$Private:Manifest = Join-Path -Path $Private:Folder -ChildPath ($Private:Name + '.psd1')
				If (-not (Test-Path -LiteralPath $Private:Manifest -PathType Leaf)) { $Private:Manifest = [String]$Private:Pick.Path }

				# 2. The same checks as for the primary (throws when the folder is not administrator-only for an elevated server).
				$null = Resolve-PipeServerModule -ModuleToLoad @{ Name = $Private:Name; Version = [String]$Private:Pick.Version; Path = $Private:Manifest } -RunningBase $RunningBase -Elevated:$Elevated -AllowUntrusted:$AllowUntrusted

				# 3. Its own policy, required.
				$Private:Read = Read-PipeRequestPolicyFile -Path ([System.IO.Path]::Combine($Private:Folder, 'RequestPolicy.psd1'))
				$Private:Problem = $null
				If (-not $Private:Read.Exists) { $Private:Problem = 'it has no RequestPolicy.psd1' }
				ElseIf (-not $Private:Read.Valid) { $Private:Problem = [String]$Private:Read.Error }
				ElseIf ($Elevated -and -not $AllowUntrusted)
				{
					$Private:Findings = @(Get-MyPathAclFinding -Path ([System.IO.Path]::Combine($Private:Folder, 'RequestPolicy.psd1')) -Policy (Get-MyAclPolicy -Name AdminOnlyPath) -PathType Leaf)
					If ($Private:Findings.Count -gt 0) { $Private:Problem = ('its policy file is not admin-only ({0})' -f $Private:Findings[0].Detail) }
				}
				If ($Private:Problem)
				{
					$Private:Skipped.Add($Private:Name)
					$Private:Messages.Add([String](Write-PipePolicyEvent -Kind LoadFailure -Text ('NamedPipe co-consumer (PID {0}, primary {1}): module {2} is NOT loaded - {3}. None of its functions can be called in this session.' -f $PID, ($PrimaryName -replace '[^\w\.\-]', '?'), ($Private:Name -replace '[^\w\.\-]', '?'), $Private:Problem)))
					Continue
				}
				ForEach ($Private:Line in $Private:Read.Ignored)
				{ $Private:Messages.Add([String](Write-PipePolicyEvent -Kind EntryIgnored -Text ('NamedPipe request policy (PID {0}, co-consumer {1}): {2}.' -f $PID, ($Private:Name -replace '[^\w\.\-]', '?'), $Private:Line))) }

				# 4. Import it (the server does, not the module), then keep its module object, policy and mode.
				# 0.22: a command name the primary, its policy or an earlier co-consumer already owns may be shared only as a byte-identical
				# function (the vendored CommonScripts helpers): the definition text must match exactly. Anything else (a different text, a
				# cmdlet, an alias, a command only named in a policy) refuses the co-consumer. -NoClobber keeps the copy that is already
				# loaded (primary first, then earlier co-consumers) as the one that runs; the co-consumer's own copy stays inside its module.
				$Taken = New-Object 'System.Collections.Generic.HashSet[String]' ([StringComparer]::OrdinalIgnoreCase)
				ForEach ($Private:R in @($ReservedName)) { If ($Private:R) { $null = $Taken.Add([String]$Private:R) } }
				$Private:Owners = [System.Collections.Generic.List[Object]]::new()
				$Private:PrimaryModule = If ($PrimaryName) { Get-Module -Name $PrimaryName | Select-Object -First 1 }
				If ($null -ne $Private:PrimaryModule) { $Private:Owners.Add($Private:PrimaryModule) }
				ForEach ($Private:Prev in $Private:Loaded) { $Private:Owners.Add($Private:Prev.Module); ForEach ($Private:K in $Private:Prev.Module.ExportedCommands.Keys) { $null = $Taken.Add([String]$Private:K) } }
				$Private:Module = Import-Module -Name $Private:Manifest -Global -NoClobber -PassThru -ErrorAction Stop
				$Private:Refusal = $null
				If ($null -eq $Private:Module -or ([String]$Private:Module.ModuleBase).TrimEnd('\') -ine $Private:Folder) { $Private:Refusal = 'the imported module is not the one that was checked' }
				Else
				{
					ForEach ($Private:Key in @($Private:Module.ExportedCommands.Keys | Where-Object { $Taken.Contains([String]$_) }))
					{
						$Private:Why = Compare-PipeSharedCommand -Name ([String]$Private:Key) -Module $Private:Module -Owner @($Private:Owners)
						If ($Private:Why) { $Private:Refusal = $Private:Why; Break }
					}
				}
				If ($Private:Refusal)
				{
					# Do not leave a module that failed its check loaded.
					If ($null -ne $Private:Module) { Remove-Module -ModuleInfo $Private:Module -Force -ErrorAction SilentlyContinue }
					Throw $Private:Refusal
				}
				$Private:Record = [PSCustomObject]@{
					Name    = [String]$Private:Name
					Version = [String]$Private:Pick.Version
					Module  = $Private:Module
					Policy  = $Private:Read.Policy
					Mode    = [String]$Private:Read.Policy['Mode']
					Folder  = $Private:Folder
				}
				$Private:Loaded.Add($Private:Record)
				$Private:Messages.Add([String](Write-PipePolicyEvent -Kind CoLoaded -Text ('NamedPipe co-consumer (PID {0}, primary {1}): module {2} {3} loaded. Its functions run under its own policy: mode {4}, {5} function(s) allowed.' -f $PID, ($PrimaryName -replace '[^\w\.\-]', '?'), ($Private:Name -replace '[^\w\.\-]', '?'), $Private:Record.Version, $Private:Record.Mode, @($Private:Record.Policy['AllowedFunctions']).Count)))
			}
			Catch
			{
				$Private:Skipped.Add($Private:Name)
				Write-MyCatchAudit -Source 'Resolve-PipeCoConsumer: a co-consumer was refused or could not be loaded - it is skipped, the session carries on' -ErrorRecord $_
				$Private:Messages.Add([String](Write-PipePolicyEvent -Kind LoadFailure -Text ('NamedPipe co-consumer (PID {0}, primary {1}): module {2} is NOT loaded - {3}. None of its functions can be called in this session.' -f $PID, ($PrimaryName -replace '[^\w\.\-]', '?'), ($Private:Name -replace '[^\w\.\-]', '?'), ([String]$_.Exception.Message -replace '[\r\n]+', ' '))))
			}
		}
		$Script:PipeCoConsumers = @($Private:Loaded.ToArray())
		[PSCustomObject]@{ Loaded = @($Private:Loaded.ToArray()); Skipped = @($Private:Skipped.ToArray()); Messages = @($Private:Messages.ToArray()) }
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeCoConsumer: working out the co-consumers failed - none are loaded' -ErrorRecord $_
		$Script:PipeCoConsumers = @()
		[PSCustomObject]@{ Loaded = @(); Skipped = @($Names); Messages = @('the co-consumers could not be worked out') }
	}
}
