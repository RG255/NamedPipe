[CmdletBinding(PositionalBinding = $False,DefaultParameterSetName = 'Default')]
Param (
	[Parameter(ParameterSetName = 'Spawned',DontShow = $True)]
	[Switch]$Spawned,
	[Parameter(ParameterSetName = 'Spawned',DontShow = $True)]
	[Switch]$AllowUntrustedModulePath,
	[Parameter(Mandatory,HelpMessage = 'Provide the Serial Data to use',ParameterSetName = 'Spawned',DontShow = $True)]
	[Parameter(DontShow = $True)]
	[String]$SerialData
)
If ($Spawned)
{
	# 2026-09-15: wrapped - this bootstrap runs BEFORE the NamedPipe module (and therefore
	# Write-MyFunctionTrace/Write-MyCatchAudit, both internal/not-exported) is available to this bare
	# top-level script scope, so neither can be called here even after Import-Module succeeds -
	# FunctionsToExport genuinely gates visibility, not just discoverability. Per the user's own stated
	# principle, a failure here must still be made trackable rather than just crashing the spawned
	# process silently (often with a hidden window, so nothing would ever be seen) - the Windows Event
	# Log is used directly (a plain .NET API, no module scope issue) since the 'NamedPipe' source is
	# already registered by Register-PipeEventSource/Deploy-Modules; degrades to Write-Error if even
	# that is unavailable (e.g. source never registered).
	Try
	{
		$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
		# An elevated server looks for modules only in the system folders until NamedPipe is loaded, so nothing a standard
		# user can write is picked up by name. Plain .NET calls: a cmdlet here could itself auto-load from the old path.
		$Private:Elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
		$Private:FullModulePath = [string]$env:PSModulePath
		$Private:ProgramModules = 'WindowsPowerShell\Modules'
		if ($PSVersionTable.PSVersion.Major -gt 5) { $Private:ProgramModules = 'PowerShell\Modules' }
		$Private:SystemModulePath = @(
			[IO.Path]::Combine($PSHOME, 'Modules')
			[IO.Path]::Combine([Environment]::GetFolderPath('ProgramFiles'), $Private:ProgramModules)
			[IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\Modules')
		)
		if ($Private:Elevated) { $env:PSModulePath = $Private:SystemModulePath -join ';' }
		# Judges a folder tree (and the folders above it) as admin-only. Only .NET calls: a function named like a cmdlet
		# (Get-Acl, Get-ChildItem) defined in this session cannot change the verdict. Returns one text line per problem.
		$Private:CheckFolder = {
			param([string]$Folder, [string[]]$ExtraTrusted = @())
			$Found = [System.Collections.Generic.List[string]]::new()
			$Limit = 20
			try
			{
				if ($Folder -notmatch '^[A-Za-z]:\\') { return @(('{0}: not an absolute path on a local drive' -f $Folder)) }
				$Root = [System.IO.DirectoryInfo]::new([System.IO.Path]::GetFullPath($Folder))
				if (-not $Root.Exists) { return @(('{0}: does not exist' -f $Folder)) }
				$Trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464', 'S-1-3-0') + $ExtraTrusted
				$SidType = [System.Security.Principal.SecurityIdentifier]
				# Rights that change an item or its permissions (generic write/all included); for a folder above, those that replace it.
				$Write = 0x10000000 -bor 0x40000000 -bor 2 -bor 4 -bor 16 -bor 64 -bor 256 -bor 65536 -bor 262144 -bor 524288
				$Replace = 0x10000000 -bor 64 -bor 65536 -bor 262144 -bor 524288
				$IsCore = $PSVersionTable.PSVersion.Major -gt 5
				$Passed = [System.Collections.Generic.HashSet[string]]::new()
				$Judge = {
					param($Item, [int]$Mask, [bool]$Cache)
					if ($IsCore) { $Acl = [System.IO.FileSystemAclExtensions]::GetAccessControl($Item) } else { $Acl = $Item.GetAccessControl() }
					$Key = $null
					if ($Cache)
					{
						# Most files share one security descriptor, so one that passed is not judged again.
						$Key = '{0}|{1}' -f $Mask, $Acl.GetSecurityDescriptorSddlForm([System.Security.AccessControl.AccessControlSections]'Access,Owner')
						if ($Passed.Contains($Key)) { return }
					}
					$Bad = [System.Collections.Generic.List[string]]::new()
					$Owner = $Acl.GetOwner($SidType)
					if ($null -eq $Owner -or $Trusted -notcontains $Owner.Value)
					{ $Bad.Add(('{0}: owned by {1}, not Administrators, SYSTEM or TrustedInstaller' -f $Item.FullName, $Owner)) }
					foreach ($Rule in $Acl.GetAccessRules($true, $true, $SidType))
					{
						if ($Rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
						$Who = [string]$Rule.IdentityReference.Value
						# OWNER RIGHTS entries only limit the owner, which is already required to be trusted.
						if ($Trusted -contains $Who -or $Who -eq 'S-1-3-4') { continue }
						if (([int]$Rule.PropagationFlags -band 2) -ne 0) { continue }
						$Bits = [int]$Rule.FileSystemRights -band $Mask
						if ($Bits -ne 0) { $Bad.Add(('{0}: {1} may write ({2})' -f $Item.FullName, $Who, [System.Security.AccessControl.FileSystemRights]$Bits)) }
					}
					if ($Bad.Count -eq 0) { if ($Key) { $null = $Passed.Add($Key) } }
					else { foreach ($Line in $Bad) { $Found.Add($Line) } }
				}
				if (([int]$Root.Attributes -band 0x400) -ne 0) { $Found.Add(('{0}: is a link (junction or symbolic link)' -f $Root.FullName)) }
				& $Judge $Root $Write $false
				$Stack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
				$Stack.Push($Root)
				while ($Stack.Count -gt 0 -and $Found.Count -lt $Limit)
				{
					$Dir = $Stack.Pop()
					foreach ($Child in $Dir.EnumerateFileSystemInfos())
					{
						if ($Found.Count -ge $Limit) { break }
						if (([int]$Child.Attributes -band 0x400) -ne 0) { $Found.Add(('{0}: is a link (junction or symbolic link)' -f $Child.FullName)); continue }
						& $Judge $Child $Write $true
						if ($Child -is [System.IO.DirectoryInfo]) { $Stack.Push($Child) }
					}
				}
				$Up = $Root.Parent
				while ($Up -and $Found.Count -lt $Limit)
				{
					if (([int]$Up.Attributes -band 0x400) -ne 0) { $Found.Add(('{0}: is a link (junction or symbolic link)' -f $Up.FullName)) }
					& $Judge $Up $Replace $false
					$Up = $Up.Parent
				}
			}
			catch { $Found.Add(('{0}: could not be checked ({1})' -f $Folder, $_.Exception.Message)) }
			return $Found.ToArray()
		}
		# NamedPipe's own folder is judged before any of its code is loaded. (This script is already running, so the check
		# protects what is loaded after it: the module code and the consumer.) The client passes the override as a switch
		# because the serialised parameters can only be read with the module.
		$Private:OwnFindings = @()
		# 0.22: an elevated server honours the override only when an administrator allowed it machine-wide (HKLM\SOFTWARE\NamedPipe,
		# DWORD AllowUntrustedModulePath = 1). The start options come from the standard-user side and cannot grant it themselves.
		$Private:MachineAllowsUntrusted = $true
		if ($Private:Elevated)
		{
			$Private:MachineAllowsUntrusted = ([Microsoft.Win32.Registry]::GetValue('HKEY_LOCAL_MACHINE\SOFTWARE\NamedPipe', 'AllowUntrustedModulePath', 0) -eq 1)
			if ($AllowUntrustedModulePath -and -not $Private:MachineAllowsUntrusted)
			{ Write-Warning -Message 'NamedPipe: AllowUntrustedModulePath was requested but no administrator allowed it on this machine (HKLM\SOFTWARE\NamedPipe, AllowUntrustedModulePath = 1), so it is ignored.' }
			$AllowUntrustedModulePath = [Switch]($AllowUntrustedModulePath -and $Private:MachineAllowsUntrusted)
		}
		if ($Private:Elevated) { $Private:OwnFindings = @(& $Private:CheckFolder ([IO.Path]::GetDirectoryName($PSScriptRoot))) }
		if ($Private:OwnFindings.Count -gt 0 -and -not $AllowUntrustedModulePath)
		{ throw ('NamedPipe: refusing to load the module, its own folder is not admin-only: {0}' -f $Private:OwnFindings[0]) }
		# Bootstrap: $PSScriptRoot resolves to this script's installed FunctionsWindows\ directory.
		# Import the owning NamedPipe manifest so ConvertFrom-Serial is available before we
		# deserialise ServerClientParams. Works independently of profile or PSModulePath state.
		Import-Module -Name (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'NamedPipe.psd1') -ErrorAction Stop
		$ServerClientParams = ConvertFrom-Serial -Text $SerialData
		# Restore the CLIENT's function-trace settings BEFORE the consumer module loads (2026-09-16) -
		# see Start-PipeSession.ps1's own comment on why $env: inheritance alone cannot be trusted
		# across a -Verb RunAs elevation boundary. Deliberately unconditional (no "if already set"
		# guard): a genuinely non-elevated spawn already inherited the right values, so overwriting
		# them with the SAME values here is a harmless no-op; only the elevated case, where
		# inheritance silently failed, actually needs this to do anything.
		if ($ServerClientParams.FunctionTraceEnabled)
		{ $env:MyFunctionTraceEnabled = $ServerClientParams.FunctionTraceEnabled }
		if ($ServerClientParams.FunctionTraceSessionId)
		{ $env:MyFunctionTraceSessionId = $ServerClientParams.FunctionTraceSessionId }
		if ($ServerClientParams.FunctionTraceFilter)
		{ $env:MyFunctionTraceFilter = $ServerClientParams.FunctionTraceFilter }
		# Call via NamedPipe module scope because the functions used here are internal (not exported).
		# Match by path: the NamedPipe module whose ModuleBase contains this script file, so a different version also
		# loaded (by a profile or a consumer) is never picked.
		$Private:module = Get-Module -Name NamedPipe | Where-Object { $PSScriptRoot -like "$($_.ModuleBase)\*" } | Select-Object -First 1
		if (-not $Private:module)
		{ throw 'NamedPipe: the module owning the server script is not loaded.' }
		$Private:AllowUntrusted = $ServerClientParams.AllowUntrustedModulePath -is [bool] -and $ServerClientParams.AllowUntrustedModulePath -and $Private:MachineAllowsUntrusted
		# The rest of the server reads the same option: keep it in step with the decision above.
		if ($ServerClientParams.AllowUntrustedModulePath -is [bool] -and -not $Private:AllowUntrusted) { $ServerClientParams.AllowUntrustedModulePath = $false }
		if ($Private:OwnFindings.Count -gt 0)
		{ Write-Warning -Message ('NamedPipe: AllowUntrustedModulePath is set; its own folder is not admin-only: {0}' -f $Private:OwnFindings[0]) }
		if ($Private:Elevated)
		{
			# The override keeps the module path as it was; otherwise only its admin-only entries come back.
			$Private:NewPath = $Private:FullModulePath
			if (-not $Private:AllowUntrusted)
			{
				$Private:Trusted = & $Private:module { param($p) Select-PipeTrustedModulePath -PSModulePath $p } $Private:FullModulePath
				$Private:NewPath = (@(([string]$Private:Trusted).Split(';')) + $Private:SystemModulePath | Where-Object { $_ } | Select-Object -Unique) -join ';'
			}
			$env:PSModulePath = $Private:NewPath
			# PowerShell 7 puts the user's module folder back whenever a runspace opens, so the server keeps removing it.
			if (-not $Private:AllowUntrusted) { & $Private:module { $Script:PipeFilterModulePath = $true } }
		}
		# Import the consumer module by the full path the client resolved (never by name). Path is $null when there is
		# nothing further to load: NamedPipe itself is already loaded above and is never imported twice.
		$Private:mtl = $ServerClientParams.ModuleToLoad
		if ($Private:mtl.Path)
		{
			if (-not [IO.File]::Exists([string]$Private:mtl.Path))
			{ throw ('NamedPipe: the module to load [{0}] does not exist.' -f $Private:mtl.Path) }
			# Checked again here, immediately before the import.
			if ($Private:Elevated -and -not $Private:AllowUntrusted)
			{
				# The .NET check runs first and does not depend on command names; the module check adds what a manifest names outside the folder.
				$Private:ConsumerFolder = [IO.Path]::GetDirectoryName([string]$Private:mtl.Path)
				$Private:Findings = @(& $Private:CheckFolder $Private:ConsumerFolder) + @(& $Private:module { param($p) Test-ServerCodePathTrusted -Path $p } $Private:ConsumerFolder)
				if ($Private:Findings.Count -gt 0)
				{ throw ('NamedPipe: refusing to load the module, its folder is not admin-only: {0}' -f $Private:Findings[0]) }
			}
			Import-Module -Name $Private:mtl.Path -ErrorAction Stop
		}
		elseif ($Private:mtl.Name -ne 'NamedPipe')
		{ throw ('NamedPipe: no resolved path for the module to load [{0}].' -f $Private:mtl.Name) }
		# InfoDisplay bitmask: 1=server/client progress, 2=Show-VerboseData, 4=debug output
		if ($ServerClientParams.$StrInfoDisplay -band 4)
		{
			Write-Host -Object ('DEBUG SPAWN: Server process started, PS version = {0}' -f $PSVersionTable.PSVersion) -ForegroundColor Yellow
			Write-Host -Object ('DEBUG SPAWN: Imported {0} v{1}' -f $ServerClientParams.ModuleToLoad.Name, $ServerClientParams.ModuleToLoad.version) -ForegroundColor Green
		}
		if ($ServerClientParams.$StrInfoDisplay -band 2)
		{
			Show-VerboseData -Object $ServerClientParams -Display -Title 'ServerClientParams'
			Show-VerboseData -Object $ServerClientParams.$StrModuleToLoad -Display -Title 'Module to load in Spawned process'
		}

		$ServerClientParams.$StrSpawned = $True
		$Private:module.Invoke({
				param($data)
				Start-PipeServerOrClient -SerialData $data
			}, (ConvertTo-Serial -Object $ServerClientParams -Encoding Utf8))
	}
	Catch
	{
		Try
		{
			$Private:EvLog = [System.Diagnostics.EventLog]::new('Application')
			$Private:EvLog.Source = 'NamedPipe'
			$Private:EvLog.WriteEntry(('NamedPipe spawned-server bootstrap failed (PID {0}): {1}' -f $PID, $_.Exception.Message), [System.Diagnostics.EventLogEntryType]::Error, 4504)
			$Private:EvLog.Dispose()
		}
		Catch { Write-Error -ErrorRecord $_ }
		# This whole bootstrap block runs BEFORE the actual pipe is created (module import, deserialize
		# ServerClientParams, resolve the consumer module) - there is no pipe yet for this re-throw to
		# collapse. It ends the spawned process outright, which is why the Event Log write above exists:
		# with no pipe yet, there is no $DataObject/$StrError channel to report through either.
		throw
	}
}
Function Start-PipeServerOrClient
{
	<#
			.SYNOPSIS
			Establishes and manages both the server and client ends of a named pipe connection.

			.DESCRIPTION
			This script/function has a dual role:

			1. As a FUNCTION (Start-PipeServerOrClient): Called from the user's script to set up
			either the server or client side of the pipe, based on the ServerClientParams
			data structure passed via serialized data.

			2. As a SCRIPT (.ps1 file): When spawning the server, this file is executed in a
			separate PowerShell process. The -Spawned parameter indicates the script is
			running as a detached server process. It imports the NamedPipe module,
			deserializes the configuration, and calls itself as a function.

			Server behaviour:
			- First call (not spawned): Launches a new PowerShell process running this script
			with the -Spawned flag. Returns the server process ID.
			- Second call (spawned): Creates the NamedPipeServerStream, waits for the client
			to connect, then enters a request/response loop processing ScriptBlock,
			Security, and ExitPipe requests.

			Client behaviour:
			- Creates a NamedPipeClientStream, connects to the server, sets up StreamReader
			and StreamWriter, and returns the PipeInfo object for use with Send-Request.

			Configuration (ChunkSize, Depth, InfoDisplay, timeouts) flows from
			ServerClientParams into PipeInfo so that Send-Data/Receive-Data can access it.

			.PARAMETER SerialData
			A serialized (Base64) string containing the ServerClientParams data structure.
			Created by: ConvertTo-Serial -Object $ServerClientParams

			.EXAMPLE
			# Start the server (returns server PID)
			$ServerPID = Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $ServerClientParams)

			.EXAMPLE
			# Start the client (returns PipeInfo with connection)
			$PipeInfo = Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $ServerClientParams)

			.INPUTS
			System.String - Serialized ServerClientParams data structure.

			.OUTPUTS
			Server (first call): Process ID of the spawned server process.
			Server (spawned): No output (runs request loop until ExitPipe received).
			Client: PipeInfo object containing Pipe, Reader, Writer, and connection metadata.
	#>


	[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal plumbing for the session; a preview must still get a working pipe.')]
	[CmdletBinding(PositionalBinding = $False)]
	Param (
		[Parameter(Mandatory,HelpMessage = 'Provide the Serial Data to use',DontShow = $True)]
		[String]$SerialData
	)

	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
	$ServerClientParams = ConvertFrom-Serial -Text $SerialData
	$DataObject = Set-ObjectParameterSet -Dataset 'DataObject' -MyParameters $Private:MyBoundParameters

	If ($ServerClientParams.$StrInfoDisplay -band 2)
	{
		Show-VerboseData -Object $ServerClientParams -Display -Title ('ServerClientParams on Entry Server:[{0}] Client: [{1}] Spawned: [{2}]' -f $ServerClientParams.Server, $ServerClientParams.Client, $ServerClientParams.Spawned)
		Show-VerboseData -Object $ServerClientParams.$StrPipeInfo -Display -Title ('PipeInfo on Entry Server:[{0}] Client: [{1}] Spawned: [{2}]' -f $ServerClientParams.Server, $ServerClientParams.Client, $ServerClientParams.Spawned)
		Show-VerboseData -Object $ServerClientParams.$StrPipeParams -Display -Title ('PipeParams on Entry Server:[{0}] Client: [{1}] Spawned: [{2}]' -f $ServerClientParams.Server, $ServerClientParams.Client, $ServerClientParams.Spawned)
	}

	if($ServerClientParams.Server)
	{
		If (-Not $ServerClientParams.Spawned)
		{
			If ($PSVersionTable.PSVersion.Major -gt [int]5)
			{$Executable = Join-Path -Path ('{0}' -f $PSHome) -ChildPath 'pwsh.exe'}
			else
			{$Executable = Join-Path -Path ('{0}' -f $PSHome) -ChildPath 'Powershell.exe'}
			$ProcessVerb = 'Open'
			If (-not $Administrator -and $ServerClientParams.AdminRequired)
			{$ProcessVerb = 'RunAs'}
			$ServerClientParams.$StrAdminRequired = $False
			# The server runs the script of THIS copy of the module, never another copy that happens to be loaded or installed.
			$Private:npBase = Split-Path -Path $PSScriptRoot -Parent
			$Private:ServerScript = Join-Path $PSScriptRoot 'Start-PipeServerOrClient.ps1'
			# Launch the server with -File and the script path DOUBLE-QUOTED inside a single argument
			# string, so a module path containing a space (e.g. under C:\Program Files\...) is passed
			# intact. Notes on why other forms fail here:
			#   * '-Command &{ <path> ... }' : the quotes are consumed when -Command's args are rejoined,
			#     leaving a bare spaced path -> the spawned process ran 'C:\Program' and died early.
			#   * an ARRAY -ArgumentList : Windows PowerShell 5.1 Start-Process -Verb (ShellExecute) does
			#     not quote array elements, it just space-joins them, so the path splits again.
			# With -File the path is a discrete parameter value, so the double quotes survive.
			# The spawn command line of a process is readable by other processes of the same user, so for an elevated server the
			# nonce is left off it, also when the client is already elevated and starts the server without a UAC prompt: the server adopts the one the client presents over the pipe (see the handshake in the server loop).
			$Private:NonceViaPipe = ($ProcessVerb -eq 'RunAs' -or $Administrator)
			If ($null -ne $ServerClientParams.$StrNonceViaPipe) { $Private:NonceViaPipe = [bool]$ServerClientParams.$StrNonceViaPipe }
			# Resolve what the server will load, and refuse it for an elevated server if a standard user could change it.
			# This runs before the spawn, so before any UAC prompt.
			$Private:AllowUntrusted = $ServerClientParams.$StrAllowUntrustedModulePath -is [bool] -and $ServerClientParams.$StrAllowUntrustedModulePath
			$Private:SpawnModule = Resolve-PipeServerModule -ModuleToLoad $ServerClientParams.$StrModuleToLoad -RunningBase $Private:npBase -Elevated:($ProcessVerb -eq 'RunAs' -or $Administrator) -AllowUntrusted:$Private:AllowUntrusted
			# The PowerShell that gets elevated (and its Modules folder) is held to the same rule as the modules.
			$Executable = Resolve-PipeServerExecutable -Path $Executable -Elevated:($ProcessVerb -eq 'RunAs' -or $Administrator) -AllowUntrusted:$Private:AllowUntrusted
			$Private:SpawnParams = [Ordered]@{}
			ForEach ($Private:Key in $ServerClientParams.Keys) { $Private:SpawnParams[$Private:Key] = $ServerClientParams[$Private:Key] }
			$Private:SpawnParams[$StrModuleToLoad] = $Private:SpawnModule
			If ($Private:NonceViaPipe -and $ServerClientParams.$StrNonce)
			{
				$Private:SpawnParams.Remove($StrNonce)
				$Private:SpawnParams[$StrNonceViaPipe] = $true
				$Private:SpawnParams[$StrExpectedClientPid] = [uint32]$PID
			}
			# The override also goes on the command line: the elevated bootstrap judges its own folder before it can read the serialised parameters.
			$Private:AllowSwitch = ''
			If ($Private:AllowUntrusted) { $Private:AllowSwitch = '-AllowUntrustedModulePath ' }
			$Private:ServerArgs = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Spawned {2}-SerialData {1}' -f $Private:ServerScript, (ConvertTo-Serial -Object $Private:SpawnParams -Encoding Utf8), $Private:AllowSwitch
			$ProcessInfo = @{
				FilePath     = $Executable
				Passthru     = $True
				WindowStyle  = $ServerClientParams.$StrWindowStyle
				wait         = $False
				Verb         = $ProcessVerb
				Argumentlist = $Private:ServerArgs
			}
			If ($ServerClientParams.$Strverbose)
			{Show-VerboseData -Object $ProcessInfo -Display -Title 'ProcessInfo Starting the Server'}
			# Start the Server
			Try
			{
				# -WhatIf:$false (2026-09-27 fix, found live). Start-Process honours ShouldProcess, so it
				# inherits $WhatIfPreference - which is set for the WHOLE SCOPE, including everything
				# downstream, the moment any caller runs a SupportsShouldProcess script with -WhatIf. A
				# consumer doing that (a script run with -WhatIf) got "What if: Performing
				# the operation Start-Process ..." instead of a server: the pipe session silently never
				# came up, so nothing the script wanted to PREVIEW could even be reached.
				#
				# Spawning the elevated helper process is INFRASTRUCTURE - the prerequisite for doing any
				# work at all - not the state change a caller is previewing. A -WhatIf run still needs a
				# working session to report what it WOULD do; refusing to start one turns a preview into
				# an outright failure. The caller's own ShouldProcess gates remain in force for the
				# operations that actually mutate something.
				# 0.16: was 'Start-Process @ProcessInfo -WhatIf:$false', which throws "A parameter cannot be found that matches
				# parameter name 'WhatIf'" on Windows PowerShell 5.1 (Start-Process is not ShouldProcess-aware there, only in
				# PS7) - so a 5.1 client could not spawn a server at all. A local $WhatIfPreference reaches the same
				# commands in both hosts and is harmless where Start-Process ignores it; it is local to this call.
				$WhatIfPreference = $false
				(Start-Process @ProcessInfo).Id
			}
			Catch
			{
				# This is the CLIENT spawning a new elevated/non-elevated server process - runs before
				# any pipe connection exists (the server process, once launched, creates its own pipe
				# separately). A throw here means the server never got launched at all; it cannot
				# collapse a pipe that was never created.
				throw ('Failed to start server process: {0}' -f $_.Exception.Message)
			}
		}
		Else
		{
			Try
			{
				#Server:
				if ($PSVersionTable.PSVersion.Major -gt 5)
				{
					$ServerClientParams.$StrPipeInfo.$StrPipe  = [IO.Pipes.NamedPipeServerStreamacl]::Create(
						$ServerClientParams.$StrPipeInfo.Name,
						$ServerClientParams.$StrPipeParams.Direction,
						$ServerClientParams.$StrPipeParams.Instances,
						$ServerClientParams.$StrPipeParams.Mode,
						$ServerClientParams.$StrPipeParams.Options,
						$ServerClientParams.$StrPipeParams.PipeBufferSizeR,
						$ServerClientParams.$StrPipeParams.PipeBufferSizeS,
						(Set-PipeSecurity -AccessIdentifier $ServerClientParams.$StrAccessIdentifier)
					)
				}
				Else
				{
					$ServerClientParams.$StrPipeInfo.$StrPipe  = [IO.Pipes.NamedPipeServerStream]::new(
						$ServerClientParams.$StrPipeInfo.Name,
						$ServerClientParams.$StrPipeParams.Direction,
						$ServerClientParams.$StrPipeParams.Instances,
						$ServerClientParams.$StrPipeParams.Mode,
						$ServerClientParams.$StrPipeParams.Options,
						$ServerClientParams.$StrPipeParams.PipeBufferSizeR,
						$ServerClientParams.$StrPipeParams.PipeBufferSizeS,
						(Set-PipeSecurity -AccessIdentifier $ServerClientParams.AccessIdentifier)
					)
				}
				# 0.11 hardening (4.1b): apply a Medium mandatory integrity label to the DATA pipe so a
				# LOW-integrity process cannot connect. Post-create, needs no privilege, graceful (never
				# fails creation - returns $false and the DACL-only pipe stands). See Set-PipeIntegrityLabel.
				$null = Set-PipeIntegrityLabel -Pipe $ServerClientParams.$StrPipeInfo.$StrPipe
				# 0.11 hardening (4.5 step 1a): server diagnostics log. Buffer milestones; flush on failure, discard a clean exit unless InfoDisplay bit 8.
				$Private:EverConnected    = $false
				$Script:ServerLogBuffer   = [System.Collections.Generic.List[string]]::new()
				$Script:ServerLogSaved    = $false
				# Separate from ServerLogSaved, which means "a log FILE has been written" and is what makes
				# Save-ServerLog idempotent. This one means "this exit has been ACCOUNTED FOR": a clean exit
				# that was deliberately DISCARDED (the common path, bit 8 off) is accounted for even though
				# no file exists. The Finally's unknown-exit fallback guards on THIS.
				#
				# The two used to be one flag, which worked only by accident - the discarded clean exit set
				# ServerLogSaved and so suppressed the Finally. When 0.13 stopped it claiming the flag (so a
				# crash AFTER a discarded clean exit could still log, which was the real defect), the Finally
				# began firing 'unknown-exit' on EVERY clean run; that outcome counts as a failure, so every
				# ordinary run wrote a log. Caught 2026-08-13 by Tests\Test-ServerLogE2E.ps1.
				$Script:ServerExitAccounted = $false
				$Script:NonceRejectCount  = 0
				Add-ServerLogEntry -Message ('data pipe created: {0}' -f $ServerClientParams.$StrPipeInfo.$StrName)
				$null = Remove-OldServerLog -RetentionDays $ServerClientParams.$StrLogRetentionDays
				# 0.11 hardening (4.5 step 1d): self-provision the Event Log source when THIS server is elevated, so a
				# git-cloned module (never run through Deploy-Modules) still gets the failure-pointer source. Idempotent;
				# needs admin to CREATE (hence the $Administrator gate) - writing to it later needs none.
				if ($Administrator) { $null = Register-PipeEventSource }
				# 0.20: the request policy is decided HERE, in the server, from the consumer's own RequestPolicy.psd1 (in the folder this
				# process verified before loading it). A RequestPolicy the client sent can only tighten it. The consumer module object is
				# kept so a function-call request can only name one of ITS exported functions.
				$Script:PipeConsumerModule = $null
				$Private:ConsumerPath = [String]$ServerClientParams.$StrModuleToLoad.Path
				If ($Private:ConsumerPath)
				{
					$Private:ConsumerFolder = [System.IO.Path]::GetDirectoryName($Private:ConsumerPath).TrimEnd('\')
					$Script:PipeConsumerModule = @(Get-Module | Where-Object { $_.Name -eq [String]$ServerClientParams.$StrModuleToLoad.Name -and ([String]$_.ModuleBase).TrimEnd('\') -ieq $Private:ConsumerFolder } | Select-Object -First 1)[0]
				}
				$Private:PolicyDecision = Resolve-PipeRequestPolicy -ModuleToLoad $ServerClientParams.$StrModuleToLoad -ClientPolicy $ServerClientParams.$StrRequestPolicy -Elevated:$Administrator -AllowUntrusted:([bool]($ServerClientParams.$StrAllowUntrustedModulePath -is [bool] -and $ServerClientParams.$StrAllowUntrustedModulePath))
				$ServerClientParams.$StrRequestPolicy = $Private:PolicyDecision.Policy
				$Script:PipeScriptPolicy = $null
				If ($null -ne $Private:PolicyDecision.Policy) { $Script:PipeScriptPolicy = @{} + $Private:PolicyDecision.Policy }
				Add-ServerLogEntry -Message ('request policy: source {0}, learn mode {1}' -f $Private:PolicyDecision.Source, $Private:PolicyDecision.LearnActive)
				# 0.21 co-consumers: other modules the PRIMARY module's own admin-only policy names (never the client). Each is loaded only with its own
				# valid policy and its functions run under that policy. The set is fixed here, once, for the life of this server.
				$Script:PipeCoConsumers = @()
				$Private:CoResult = $null
				If ($null -ne $Private:PolicyDecision.Policy -and $Private:PolicyDecision.Source -in 'file', 'file+client' -and @($Private:PolicyDecision.Policy['CoConsumers']).Count -gt 0)
				{
					# 0.22.1: if the reserved command names cannot be listed the clash check cannot run, so no co-consumer is loaded.
					$Private:Reserved = $null
					Try { $Private:Reserved = @(Get-PipeReservedCommandName -Policy $Private:PolicyDecision.Policy -Module $Script:PipeConsumerModule) }
					Catch { Write-MyCatchAudit -Source 'Start-PipeServerOrClient: the reserved command names could not be listed - no co-consumer is loaded' -ErrorRecord $_ }
					If ($null -eq $Private:Reserved)
					{
						$Private:CoResult = [PSCustomObject]@{ Loaded = @(); Skipped = @(@($Private:PolicyDecision.Policy['CoConsumers'])); Messages = @([String](Write-PipePolicyEvent -Kind LoadFailure -Text ('NamedPipe co-consumers (PID {0}): none is loaded - the command names that are already in use could not be worked out, so a name clash cannot be ruled out.' -f $PID))) }
					}
					Else
					{
						$Private:CoResult = Resolve-PipeCoConsumer -Names @($Private:PolicyDecision.Policy['CoConsumers']) -RunningBase ([String]$ExecutionContext.SessionState.Module.ModuleBase) -PrimaryName ([String]$ServerClientParams.$StrModuleToLoad.Name) -ReservedName $Private:Reserved -Elevated:$Administrator -AllowUntrusted:([bool]($ServerClientParams.$StrAllowUntrustedModulePath -is [bool] -and $ServerClientParams.$StrAllowUntrustedModulePath))
					}
					# Script text is judged by a SEPARATE copy of the primary policy where the stricter setting wins (Enforce over Audit, function calls only over
					# script text); the primary's own policy, used for its function calls, is left unchanged.
					ForEach ($Private:CoRecord in @($Script:PipeCoConsumers))
					{
						If ($Private:CoRecord.Mode -eq 'Enforce' -and [String]$Script:PipeScriptPolicy['Mode'] -ne 'Enforce') { $Script:PipeScriptPolicy['Mode'] = 'Enforce' }
						If ([bool]$Private:CoRecord.Policy['RequireFunctionCalls']) { $Script:PipeScriptPolicy['RequireFunctionCalls'] = $true }
					}
				}
				$Script:PipePolicyInfo = Format-PipePolicyInfo -Policy $ServerClientParams.$StrRequestPolicy -Source $Private:PolicyDecision.Source -LearnActive $Private:PolicyDecision.LearnActive -CoConsumer @($Script:PipeCoConsumers) -Skipped $(If ($Private:CoResult) { @($Private:CoResult.Skipped) } Else { @() }) -ScriptPolicy $Script:PipeScriptPolicy

				# 0.11 hardening (4.3): first-connect deadline budget (from pipe creation) + PowerShell.Exiting teardown.
				$Private:FirstConnectDeadlineMs = [int]$ServerClientParams.$StrClientConnectTimeout + 2000
				$Private:FirstConnectSw         = [System.Diagnostics.Stopwatch]::StartNew()
				# Belt-and-braces: dispose the pipe on an abnormal engine exit (the Finally covers normal exits and the OS
				# closes the handle on process exit; this is defence in depth). Closure captures the pipe reference: a plain
				# variable, because .GetNewClosure() does not copy a $Private: one.
				$PipeForExit = $ServerClientParams.$StrPipeInfo.$StrPipe
				$null = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action ({
						try { if ($PipeForExit) { $PipeForExit.Dispose() } } catch { Write-MyCatchAudit -Source 'Start-PipeServerOrClient: dispose the pipe on an abnormal engine exit (PowerShell.Exiting handler) - defence in depth, the pipe/handle may already be gone' -ErrorRecord $_ -Teardown }
					}.GetNewClosure())
				# 0.13 PID hand-off: the PID a Handoff request armed (a connecting client's real PID comes from Get-PipePeerProcessId).
				$Private:ExpectedHandinPid = [uint32]0
				# 0.18: no nonce on the spawn command line (NonceViaPipe): adopt the first one a client presents, but only from the
				# process that started this server (kernel-reported PID). No expected PID = nobody is admitted (fail closed).
				$Private:AwaitNonce = [bool]($ServerClientParams.$StrNonceViaPipe -and -not $ServerClientParams.$StrNonce)
				$Private:ExpectedClientPid = [uint32]0
				If ($Private:AwaitNonce -and $ServerClientParams.$StrExpectedClientPid)
				{ $Private:ExpectedClientPid = [uint32]$ServerClientParams.$StrExpectedClientPid }
				$Private:ExitRequested = $false
				While (-not $Private:ExitRequested)
				{
					If (-not $Private:EverConnected)
					{
						# First-connect phase (4.3): an OVERALL budget (~ClientConnectTimeout, measured from pipe creation) for a
						# FIRST nonce-validated client. A wrong-nonce squatter that reconnects does NOT reset it (stopwatch, not
						# per-wait), so an unclaimed elevated server dies in ~ClientConnectTimeout, not the 60s re-listen window.
						$Private:RemainingMs = $Private:FirstConnectDeadlineMs - $Private:FirstConnectSw.ElapsedMilliseconds
						If ($Private:RemainingMs -le 0)
						{
							Add-ServerLogEntry -Message ('no validated client within the {0}ms first-connect deadline - self-terminating' -f $Private:FirstConnectDeadlineMs)
							$null = Save-ServerLog -Outcome 'timed-out-unclaimed' -InfoDisplay $ServerClientParams.$StrInfoDisplay -PipeName $ServerClientParams.$StrPipeInfo.$StrName
							$Private:ExitRequested = $true
							break
						}
						$timeout = [timespan]::FromMilliseconds([double]$Private:RemainingMs)
					}
					Else
					{
						# Re-listen phase (after a validated session): wait the configurable re-listen window.
						$timeout = [timespan]::FromSeconds($ServerClientParams.$StrServerWaitTimeout)
					}
					$source = [Threading.CancellationTokenSource]::new($timeout)
					$conn = $ServerClientParams.$StrPipeInfo.$StrPipe.WaitForConnectionAsync($source.token)
					do
					{
						# some other stuff here while waiting for connection
						if ($conn.AsyncWaitHandle.WaitOne(100)) { $source.Dispose() }  # task handle: connection noticed as soon as it arrives
					}
					until ($conn.IsCompleted)
					If ($conn.IsCanceled -or $conn.IsFaulted -or -not $ServerClientParams.$StrPipeInfo.$StrPipe.IsConnected)
					{
						# Timed out or faulted - no new client arrived, stop re-listening
						Add-ServerLogEntry -Message ('no connection within {0}s wait' -f $ServerClientParams.$StrServerWaitTimeout)
						$null = Save-ServerLog -Outcome $(If ($Private:EverConnected) { 'relisten-timeout' } Else { 'timed-out-unclaimed' }) -InfoDisplay $ServerClientParams.$StrInfoDisplay -PipeName $ServerClientParams.$StrPipeInfo.$StrName
						$Private:ExitRequested = $true
						break
					}
					# leaveOpen=$true prevents Dispose() from closing the underlying NamedPipeServerStream
					# so Disconnect()+WaitForConnectionAsync() remain usable for re-listen cycles
					$ServerClientParams.$StrPipeInfo.$StrReader = [IO.StreamReader]::new(
						$ServerClientParams.$StrPipeInfo.$StrPipe,
						([System.Text.UTF8Encoding]::new($false)),
						$false,
						1024,
						$true
					)
					$ServerClientParams.$StrPipeInfo.$StrWriter = [IO.StreamWriter]::new(
						$ServerClientParams.$StrPipeInfo.$StrPipe,
						([System.Text.UTF8Encoding]::new($false)),
						1024,
						$true
					)
					$ServerClientParams.$StrPipeInfo.$StrWriter.AutoFlush = $True
					# Copy InfoDisplay, ChunkSize, Depth, ChunkReadTimeout to PipeInfo so Send-Data/Receive-Data can access them
					$ServerClientParams.$StrPipeInfo.$StrInfoDisplay = $ServerClientParams.$StrInfoDisplay
					$ServerClientParams.$StrPipeInfo.$StrChunkSize = $ServerClientParams.$StrChunkSize
					$ServerClientParams.$StrPipeInfo.$StrDepth = $ServerClientParams.$StrDepth
					$ServerClientParams.$StrPipeInfo.$StrChunkReadTimeout = $ServerClientParams.$StrChunkReadTimeout
					$ServerClientParams.$StrPipeInfo.$StrMaxMessageSize = $ServerClientParams.$StrMaxMessageSize
					# === 0.11 hardening (4.2): capability-nonce handshake ===
					# The client's FIRST line on a fresh connection must equal the nonce handed to this
					# server at spawn. This gates admission WITHOUT pinning to a PID, so the VHDTools
					# GUI->terminal hand-off (a DIFFERENT process presenting the same nonce) still works.
					# Wrong or absent first line -> reject and re-listen (same teardown as a Disconnect).
					# No nonce configured (older caller) -> skip the check for backward compatibility.
					If ($ServerClientParams.$StrNonce -or $Private:AwaitNonce)
					{
						$Private:PresentedNonce = $null
						Try
						{
							# Read before authentication, so held to a few hundred characters.
							$Private:NonceRead = Read-PipeLine -Reader $ServerClientParams.$StrPipeInfo.$StrReader -MaxLength $PreAuthLineLimit -TimeoutMs ([int]$ServerClientParams.$StrClientConnectTimeout)
							If ($Private:NonceRead.Completed) {$Private:PresentedNonce = $Private:NonceRead.Line}
						}
						# SILENT-OK: an over-long or broken first line rejects the connection below, which is logged.
						Catch
						{$Private:PresentedNonce = $null}
						$Private:_admit = $false
						If ($Private:PresentedNonce -eq $StrHandinMarker)
						{
							# 0.13 PID hand-off: a reconnecting terminal claims a hand-off. Admit ONLY if the authenticated client
							# armed an expected PID (via a Handoff request) and the kernel-reported connecting PID matches; then hand
							# it the nonce over this PID-verified channel so it becomes a normal client.
							If ($Private:ExpectedHandinPid -ne 0)
							{
								$Private:_connPid = Get-PipePeerProcessId -Pipe $ServerClientParams.$StrPipeInfo.$StrPipe -Peer Client
								If ($Private:_connPid -ne 0 -and $Private:_connPid -eq $Private:ExpectedHandinPid)
								{
									$ServerClientParams.$StrPipeInfo.$StrWriter.WriteLine($ServerClientParams.$StrNonce)
									$Private:ExpectedHandinPid = [uint32]0
									$Private:_admit = $true
									Add-ServerLogEntry -Message ('hand-in accepted from PID {0}' -f $Private:_connPid)
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host ('DEBUG SERVER: hand-in accepted from PID {0}' -f $Private:_connPid) -ForegroundColor Green}
								}
							}
						}
						ElseIf ($Private:AwaitNonce)
						{
							# 0.18: the first nonce is accepted only from the process that started this server, as reported by the kernel.
							# Anything else (a squatter, a wrong process, a malformed value) is rejected and the server keeps listening.
							$Private:_connPid = Get-PipePeerProcessId -Pipe $ServerClientParams.$StrPipeInfo.$StrPipe -Peer Client
							If ($Private:_connPid -ne 0 -and $Private:_connPid -eq $Private:ExpectedClientPid -and [string]$Private:PresentedNonce -cmatch '^[0-9A-Za-z\-]{16,128}$')
							{
								$ServerClientParams.$StrNonce = [string]$Private:PresentedNonce
								$Private:AwaitNonce = $false
								$Private:_admit = $true
								Add-ServerLogEntry -Message ('nonce adopted over the pipe from PID {0}' -f $Private:_connPid)
								If ($ServerClientParams.$StrInfoDisplay -band 4)
								{Write-Host ('DEBUG SERVER: nonce adopted over the pipe from PID {0}' -f $Private:_connPid) -ForegroundColor Green}
							}
						}
						ElseIf (Test-ConstantTimeEqual -Left ([string]$Private:PresentedNonce) -Right ([string]$ServerClientParams.$StrNonce))
						{
							$Private:_admit = $true
							If ($ServerClientParams.$StrInfoDisplay -band 4)
							{Write-Host 'DEBUG SERVER: nonce accepted' -ForegroundColor Green}
						}
						If (-not $Private:_admit)
						{
							If ($ServerClientParams.$StrInfoDisplay -band 4)
							{Write-Host 'DEBUG SERVER: connection rejected (bad nonce / hand-in) - re-listening' -ForegroundColor Red}
							try { $ServerClientParams.$StrPipeInfo.$StrReader.Dispose() } catch { $null = $_ }
							try { $ServerClientParams.$StrPipeInfo.$StrWriter.Dispose() } catch { $null = $_ }
							$ServerClientParams.$StrPipeInfo.$StrReader = $null
							$ServerClientParams.$StrPipeInfo.$StrWriter = $null
							try { $ServerClientParams.$StrPipeInfo.$StrPipe.Disconnect() } catch { $null = $_ }
							$Script:NonceRejectCount++
							Add-ServerLogEntry -Message 'connection rejected: wrong nonce or failed hand-in'
							Continue
						}
					}
					# === End capability-nonce handshake ===
					# 0.17: a new connection starts a new request-id sequence (a hand-off client is a different process with its own
					# counter), and the frame MAC key is derived from the nonce this connection just proved it holds.
					$ServerClientParams.$StrPipeInfo.$StrFrameId = 0
					$ServerClientParams.$StrPipeInfo.$StrFrameKey = Get-PipeFrameKey -Nonce ([string]$ServerClientParams.$StrNonce)
					$Private:EverConnected = $true
					Add-ServerLogEntry -Message 'client connected and validated'
					Function Stop-HealthPipe
					{
						[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Teardown of the listener this session created; must never prompt.')]
						[CmdletBinding(PositionalBinding = $False)]
						Param (
							[Parameter(Mandatory,HelpMessage = 'Provide the HealthPipeName')]
							[String]$HealthPipeName,
							[Parameter(Mandatory,HelpMessage = 'Provide the HealthRunspace')]
							$HealthRunSpace,
							[Parameter(Mandatory,HelpMessage = 'Provide the HealthPS')]
							$HealthPS,
							[Parameter(Mandatory,HelpMessage = 'Provide the HealthCts')]
							$HealthCts
						)
						If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

						# Send STOP poison pill to unblock WaitForConnection in the health runspace.
						# The health pipe ACL includes the server identity so this works even when elevated.
						try
						{
							$StopClient = [System.IO.Pipes.NamedPipeClientStream]::new('.', $HealthPipeName, [System.IO.Pipes.PipeDirection]::InOut)
							$StopClient.Connect(1000)
							# The token goes only to this process's own listener (the listener runs in this process, so its PID is $PID).
							If ((Get-PipePeerProcessId -Pipe $StopClient -Peer Server) -ne [uint32]$PID)
							{ throw 'the health pipe is not served by this process' }
							$StopWriter = [System.IO.StreamWriter]::new($StopClient)
							$StopWriter.AutoFlush = $true
							# The listener only honours a STOP that carries the session's command token.
							$StopWriter.WriteLine('STOP:' + [string](Get-PipeCommandToken -Nonce ([string]$ServerClientParams.$StrNonce)))
							$StopClient.Dispose()
						}
						catch
						{
							if ($ServerClientParams.$StrInfoDisplay -band $InfoDisplayBitDebug)
							{ Write-Host "DEBUG Stop-HealthPipe: Failed to send STOP: $($_.Exception.Message)" -ForegroundColor DarkYellow }
							# Expected outcome: the listener is already gone (connect times out / pipe closed). Anything else is recorded.
							if ($_.Exception.Message -notmatch 'timed out|All pipe instances|pipe (is )?(broken|closed)|no process is on the other end')
							{ Write-MyCatchAudit -Source 'Stop-HealthPipe: send the STOP signal to the health listener - unexpected failure' -ErrorRecord $_ -Teardown }
						}
						Start-Sleep -Milliseconds 200
						if ($HealthCts)
						{
							try { $HealthCts.Cancel() } catch
							{
								if ($ServerClientParams.$StrInfoDisplay -band $InfoDisplayBitDebug)
								{ Write-Host "DEBUG Stop-HealthPipe: Failed to cancel CTS: $($_.Exception.Message)" -ForegroundColor DarkYellow }
							}
							try { $HealthCts.Dispose() } catch { Write-MyCatchAudit -Source 'Stop-HealthPipe: dispose the health-pipe CancellationTokenSource during teardown - the token/handle may already be gone' -ErrorRecord $_ -Teardown }
						}
						if ($HealthPS)
						{
							try { $HealthPS.Dispose() } catch
							{
								if ($ServerClientParams.$StrInfoDisplay -band $InfoDisplayBitDebug)
								{ Write-Host "DEBUG Stop-HealthPipe: Failed to dispose PowerShell: $($_.Exception.Message)" -ForegroundColor DarkYellow }
							}
						}
						if ($HealthRunspace)
						{
							try { $HealthRunspace.Close() } catch { $null = $_ }
							try { $HealthRunspace.Dispose() } catch { $null = $_ }
						}
					}

					# === Health pipe listener ===
					# Start a background runspace that listens on PipeName.Health for PING/PONG
					# health checks. Pipe security is built inside the runspace from the
					# AccessIdentifier string array to avoid cross-runspace PipeSecurity object issues.
					# The loop exits when a client connects and sends the literal string 'STOP'
					# (the "poison pill"). The Finally block sends this signal before disposing
					# the runspace. WaitForConnection() is synchronous and cannot be interrupted
					# by CancellationToken in .NET Framework, so the poison pill is the only
					# reliable way to unblock it.
					# 0.16: request state shared between the main runspace (Get-SBResult sets Ps/Id/StartTicks around each
					# request) and the health runspace (STATUS/CANCEL read it). Synchronized hashtable: both sides touch it.
					# Created once per server process; the re-listen loop reuses it. The command token is derived from the
					# session nonce; no nonce means commands are disabled (every command answers DENIED).
					If (-not $Script:PipeRequestState)
					{
						$Script:PipeRequestState = [hashtable]::Synchronized(@{
								Ps              = $null
								Id              = 0
								Sequence        = 0
								StartTicks      = [long]0
								CancelRequested = $false
								DeniedCount     = 0
								PipeInfo        = $ServerClientParams.$StrPipeInfo
								PolicyInfo      = [String]$Script:PipePolicyInfo
							})
					}
					$Private:CommandToken = Get-PipeCommandToken -Nonce ([string]$ServerClientParams.$StrNonce)
					$HealthPipeName = $ServerClientParams.$StrPipeInfo.$StrName + '.Health'
					# Include server identity so Stop-HealthPipe can connect back even when elevated
					$Private:HealthAccess = @($ServerClientParams.$StrAccessIdentifier) + @('{0}:Allow:ReadWrite' -f [Security.Principal.WindowsIdentity]::GetCurrent().Name)
					# 2026-09-11: resolved HERE, in the main runspace, since neither Write-HealthPipeCatchRecord's
					# own file nor Get-MyCatchAuditPersistPath is callable from inside the bare health-pipe
					# runspace below - only plain argument VALUES cross that boundary via .AddArgument(), not
					# function definitions. See Write-HealthPipeCatchRecord.ps1's own .DESCRIPTION.
					$Private:HealthCatchHelperPath = Join-Path -Path $PSScriptRoot -ChildPath 'Write-HealthPipeCatchRecord.ps1'
					$Private:HealthPersistPath = Get-MyCatchAuditPersistPath
					# Spill helpers for a denied persisted write, loaded into the runspace the same way.
					$Private:HealthSpillHelperPaths = @('Get-MyCatchAuditSpillPath.ps1', 'Write-MyCatchAuditSpill.ps1' | ForEach-Object { Join-Path -Path (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Functions\vendored') -ChildPath $_ })
					$Private:HealthReaderPath = Join-Path -Path $PSScriptRoot -ChildPath 'Read-PipeLine.ps1'
					# Elevated server only: the module path to hold on to. PowerShell 7 puts the user's module folder at the front
					# again when a runspace opens, so it is set back after the Open below and around every request.
					$Private:ServerModulePath = $null
					If ($Script:PipeFilterModulePath) { $Private:ServerModulePath = Select-PipeTrustedModulePath -PSModulePath $env:PSModulePath }
					$HealthRunspace = [RunspaceFactory]::CreateRunspace()
					$HealthCts = [System.Threading.CancellationTokenSource]::new()
					$HealthRunspace.Open()
					If ($null -ne $Private:ServerModulePath) { $env:PSModulePath = $Private:ServerModulePath }
					$HealthPS = [PowerShell]::Create()
					$HealthPS.Runspace = $HealthRunspace
					$null = $HealthPS.AddScript({
							param($hpn, $acc, $psVer, $Cts, $CatchHelperPath, $PersistPath, $State, $CmdToken, $SpillHelperPaths, $ReaderPath, $LineLimit)
							# The bounded line reader; without it no command can be read, so a load failure ends the listener.
							. $ReaderPath
							# 0.16: audit trail for the destructive commands. Plain .NET Event Log write (no module
							# functions exist in this bare runspace); the 'NamedPipe' source is registered by the
							# elevated server / Deploy-Modules, and a missing source must never break the listener.
							# never traced: isolated runspace, Write-MyFunctionTrace does not exist here.
							function Write-HealthEvent([int]$EventId, [string]$Text)
							{
								# SILENT-OK: audit write is best-effort; there is no other channel in this bare runspace
								# and the command being audited must still be honoured.
								try
								{
									$ev = [System.Diagnostics.EventLog]::new('Application')
									$ev.Source = 'NamedPipe'
									$ev.WriteEntry($Text, [System.Diagnostics.EventLogEntryType]::Warning, $EventId)
									$ev.Dispose()
								}
								catch { $null = $_ }
							}
							# 2026-09-11: dot-source the cross-runspace-safe catch-audit helper into THIS
							# runspace - Write-MyCatchAudit itself is not loaded here and could not capture
							# anywhere useful even if it were (see Write-HealthPipeCatchRecord.ps1's own
							# .DESCRIPTION). Defensive: if this ever fails (e.g. a bad deploy), the loop must
							# still run with the pre-2026-09-11 silent fallback rather than THIS failure being
							# what breaks the health pipe.
							$CatchAuditAvailable = $false
							# SILENT-OK: if the helper genuinely cannot be loaded (e.g. a bad deploy), the health
							# pipe must still run with the pre-2026-09-11 silent fallback below - there is nothing
							# else in this bare runspace that could report THIS specific failure.
							try { . $CatchHelperPath; $CatchAuditAvailable = $true } catch { $null = $_ }
							# SILENT-OK: the spill helpers are optional; without them a denied persisted write is
							# reported by Write-HealthPipeCatchRecord's own once-only warning.
							foreach ($SpillHelper in @($SpillHelperPaths)) { try { . $SpillHelper } catch { $null = $_ } }
							# Build pipe security inside the runspace from the AccessIdentifier string
							# array. Building here avoids cross-runspace PipeSecurity object issues.
							# 0.10 (hardening 4.1a): the empty-$acc fallback grants the CURRENT USER's own
							# SID, NEVER the Interactive SID (S-1-5-4 = ANY interactive user). The launching
							# user (same user as the client) can still health-check the elevated server; no
							# other interactive user can. In practice $acc is never empty - HealthAccess
							# always appends the current identity - so this is a defence-in-depth tighten.
							$sec = $null
							try
							{
								$sec = [System.IO.Pipes.PipeSecurity]::new()
								if ($acc -and @($acc).Count -gt 0)
								{
									foreach ($entry in $acc)
									{
										$parts   = $entry.Split(':')
										$id      = $parts[0]
										$access  = if ($parts.Count -gt 2) {$parts[2]} else {'ReadWrite'}
										$control = if ($parts.Count -gt 1) {$parts[1]} else {'Allow'}
										$sec.AddAccessRule([System.IO.Pipes.PipeAccessRule]::new($id, $access, $control))
									}
								}
								else
								{
									$ownSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
									$sec.AddAccessRule([System.IO.Pipes.PipeAccessRule]::new($ownSid, 'ReadWrite', 'Allow'))
								}
							}
							catch { $sec = $null }
							$failCount = 0
							while ($true)
							{
								$pipe = $null
								try
								{
									if ($psVer -gt 5)
									{
										if ($sec)
										{
											$pipe = [System.IO.Pipes.NamedPipeServerStreamAcl]::Create(
												$hpn,
												[System.IO.Pipes.PipeDirection]::InOut,
												[System.IO.Pipes.NamedPipeServerStream]::MaxAllowedServerInstances,
												[System.IO.Pipes.PipeTransmissionMode]::Byte,
												[System.IO.Pipes.PipeOptions]::Asynchronous,
												0, 0, $sec
											)
										}
										else
										{
											$pipe = [System.IO.Pipes.NamedPipeServerStream]::new(
												$hpn,
												[System.IO.Pipes.PipeDirection]::InOut,
												[System.IO.Pipes.NamedPipeServerStream]::MaxAllowedServerInstances,
												[System.IO.Pipes.PipeTransmissionMode]::Byte,
												[System.IO.Pipes.PipeOptions]::Asynchronous
											)
										}
									}
									else
									{
										if ($sec)
										{
											$pipe = [System.IO.Pipes.NamedPipeServerStream]::new(
												$hpn,
												[System.IO.Pipes.PipeDirection]::InOut,
												[System.IO.Pipes.NamedPipeServerStream]::MaxAllowedServerInstances,
												[System.IO.Pipes.PipeTransmissionMode]::Byte,
												[System.IO.Pipes.PipeOptions]::Asynchronous,
												0, 0, $sec
											)
										}
										else
										{
											$pipe = [System.IO.Pipes.NamedPipeServerStream]::new(
												$hpn,
												[System.IO.Pipes.PipeDirection]::InOut,
												[System.IO.Pipes.NamedPipeServerStream]::MaxAllowedServerInstances,
												[System.IO.Pipes.PipeTransmissionMode]::Byte,
												[System.IO.Pipes.PipeOptions]::Asynchronous
											)
										}
									}
									$pipe.WaitForConnection()
									$hReader = [System.IO.StreamReader]::new($pipe)
									$hWriter = [System.IO.StreamWriter]::new($pipe)
									$hWriter.AutoFlush = $true
									$failCount = 0
									# A peer that connects and sends nothing must not hold the listener: the read is bounded and
									# the connection is dropped (msg stays $null, so nothing below acts on it).
									# Bounded in length too: an over-long line throws to the catch below and the connection is dropped.
									$msg = $null
									$read = Read-PipeLine -Reader $hReader -MaxLength $LineLimit -TimeoutMs 3000
									if ($read.Completed) { $msg = $read.Line }
									if ($msg -and ($msg -eq 'STOP' -or $msg.StartsWith('STOP:')))
									{
										# Poison pill - exit the health loop cleanly. It must carry the command token (STOP:<token>);
										# only a session with no token at all (no nonce) accepts a bare STOP.
										$stopTok = if ($msg.Length -gt 5) { $msg.Substring(5) } else { '' }
										$stopOk = (-not $CmdToken)
										if ($CmdToken -and $stopTok.Length -eq $CmdToken.Length)
										{
											$sdiff = 0
											for ($si = 0; $si -lt $CmdToken.Length; $si++)
											{ $sdiff = $sdiff -bor ([int]$stopTok[$si] -bxor [int]$CmdToken[$si]) }
											$stopOk = ($sdiff -eq 0)
										}
										if (-not $stopOk)
										{
											$State.DeniedCount = [int]$State.DeniedCount + 1
											Write-HealthEvent 4513 ('NamedPipe health pipe (PID {0}): STOP REFUSED - wrong or missing command token (refusal #{1}).' -f $PID, $State.DeniedCount)
											$hWriter.WriteLine('DENIED')
											continue
										}
										break
									}
									if ($msg -and $msg.StartsWith('PING:'))
									{
										$hWriter.WriteLine('PONG:' + $msg.Substring(5))
									}
									elseif ($msg -and $State -and $msg -match '^(STATUS|CANCEL|KILL|POLICY):')
									{
										# 0.16 command channel. Wire form: <CMD>:<64-hex command token>[:<request id>].
										# Runs here, in the health runspace, so it still answers while the main runspace is
										# wedged inside a request. Every command is authenticated with the command token
										# (derived from the session nonce); a wrong or absent token is refused and counted.
										$cmdParts = $msg.Split(':')
										$cmdName  = $cmdParts[0]
										$cmdTok   = if ($cmdParts.Count -gt 1) { [string]$cmdParts[1] } else { '' }
										$cmdArg   = if ($cmdParts.Count -gt 2) { [string]$cmdParts[2] } else { '' }
										$tokOk = $false
										if ($CmdToken -and $cmdTok.Length -eq $CmdToken.Length)
										{
											# Constant-time compare: no early exit on the first differing character.
											$diff = 0
											for ($ci = 0; $ci -lt $CmdToken.Length; $ci++)
											{ $diff = $diff -bor ([int]$cmdTok[$ci] -bxor [int]$CmdToken[$ci]) }
											$tokOk = ($diff -eq 0)
										}
										if (-not $tokOk)
										{
											$State.DeniedCount = [int]$State.DeniedCount + 1
											Write-HealthEvent 4513 ('NamedPipe health pipe (PID {0}): {1} command REFUSED - wrong or missing command token (refusal #{2}).' -f $PID, $cmdName, $State.DeniedCount)
											$hWriter.WriteLine('DENIED')
										}
										elseif ($cmdName -eq 'STATUS')
										{
											if ($State.Ps)
											{
												$elapsed = [long](([DateTime]::UtcNow.Ticks - [long]$State.StartTicks) / 10000)
												$hWriter.WriteLine(('STATUS:busy;id={0};elapsedMs={1}' -f $State.Id, $elapsed))
											}
											else { $hWriter.WriteLine('STATUS:idle') }
										}
										elseif ($cmdName -eq 'POLICY')
										{
											$hWriter.WriteLine('POLICY:' + [string]$State.PolicyInfo)
										}
										elseif ($cmdName -eq 'CANCEL')
										{
											$wantId = 0
											if ($cmdArg) { [void][int]::TryParse($cmdArg, [ref]$wantId) }
											$cancelPs = $State.Ps
											if (-not $cancelPs -or ($wantId -ne 0 -and $wantId -ne [int]$State.Id))
											{ $hWriter.WriteLine('CANCEL:none') }
											else
											{
												$State.CancelRequested = $true
												Write-HealthEvent 4511 ('NamedPipe health pipe (PID {0}): CANCEL accepted for request {1}.' -f $PID, $State.Id)
												$cancelReply = 'CANCEL:pending'
												try
												{
													# BeginStop, never the synchronous Stop(): on a request blocked in console
													# input the synchronous call would hang THIS runspace and take the whole
													# command channel down with it.
													$stopAr = $cancelPs.BeginStop($null, $null)
													if ($stopAr.AsyncWaitHandle.WaitOne(3000)) { $cancelReply = 'CANCEL:stopped' }
												}
												catch { $cancelReply = 'CANCEL:none' }
												$hWriter.WriteLine($cancelReply)
											}
										}
										elseif ($cmdName -eq 'KILL')
										{
											Write-HealthEvent 4512 ('NamedPipe health pipe (PID {0}): KILL accepted - terminating this server process.' -f $PID)
											try { $hWriter.WriteLine('KILL:ok') }
											# The writer is AutoFlush, so WriteLine has already flushed. The kill below is in a Finally so it happens even
											# if the acknowledgement cannot be written (client already gone): an authenticated KILL must never be lost.
											finally { [System.Diagnostics.Process]::GetCurrentProcess().Kill() }
										}
									}
								}
								catch
								{
									# Back-off: a pipe that keeps failing must not spin the CPU or append a record per pass.
									$failCount++
									if ($CatchAuditAvailable -and ($failCount -le 3 -or ($failCount % 100) -eq 0))
									{ Write-HealthPipeCatchRecord -PersistPath $PersistPath -Source 'Health pipe listener: WaitForConnection/read/respond cycle' -ErrorRecord $_ }
									Start-Sleep -Milliseconds ([int][Math]::Min(5000, 50 * [Math]::Pow(2, [Math]::Min($failCount, 7))))
								}
								finally
								{
									if ($pipe)
									{
										try { $pipe.Dispose() }
										catch
										{
											if ($CatchAuditAvailable)
											{ Write-HealthPipeCatchRecord -PersistPath $PersistPath -Source 'Health pipe listener: dispose pipe instance during loop teardown' -ErrorRecord $_ -Teardown }
										}
									}
								}
							}
						}).AddArgument($HealthPipeName).AddArgument($Private:HealthAccess).AddArgument($PSVersionTable.PSVersion.Major).AddArgument($HealthCts).AddArgument($Private:HealthCatchHelperPath).AddArgument($Private:HealthPersistPath).AddArgument($Script:PipeRequestState).AddArgument($Private:CommandToken).AddArgument($Private:HealthSpillHelperPaths).AddArgument($Private:HealthReaderPath).AddArgument($HealthLineLimit)
					$null = $HealthPS.BeginInvoke()
					# === End health pipe listener ===

					If ($ServerClientParams.$StrInfoDisplay -band 4)
					{
						Write-Host 'DEBUG SERVER: StreamReader and StreamWriter created' -ForegroundColor Magenta
						Write-Host "DEBUG SERVER: Pipe IsConnected = $($ServerClientParams.$StrPipeInfo.$StrPipe.IsConnected)" -ForegroundColor Magenta
					}
					If ($ServerClientParams.$StrInfoDisplay -band 2)
					{Show-VerboseData -Object $ServerClientParams.$StrPipeInfo -Display -Title 'PipeInfo after connection made'}
					Do
					{
						try
						{
							If ($ServerClientParams.$StrInfoDisplay -band 4)
							{Write-Host 'DEBUG SERVER: Entering main loop, calling Receive-Data...' -ForegroundColor Magenta}
							$DataObject = Receive-Data -PipeInfo $ServerClientParams.$StrPipeInfo
							# Stamp ServerPID on the received request so Send-Data's branch
							# selector (ServerPID -eq $PID) correctly routes the response
							# through the server path (write and return). Normally the client
							# sets ServerPID via Start-PipeSession, but env-var hand-off clients
							# (e.g. VHDTools terminal reconnect) do not know the server PID.
							$DataObject.$StrServerPID = $PID
							If ($ServerClientParams.$StrInfoDisplay -band 4)
							{Write-Host "DEBUG SERVER: Receive-Data returned, Type = $($DataObject.$StrType)" -ForegroundColor Green}
							Switch ($DataObject.$StrType)
							{
								{ $_ -eq $StrScriptBlock -or $_ -eq $StrFunctionCall }
								{
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: Processing ScriptBlock request' -ForegroundColor Magenta}
									If ($ServerClientParams.$StrInfoDisplay -band 2)
									{
										Show-VerboseData -Object $DataObject -Display -Title ('DataObject.{0}' -f $StrRequest)
										If ($DataObject.$StrParameters)
										{Show-VerboseData -Object $DataObject.$StrParameters -Display -Title ('DataObject.{0}' -f $StrParameters)}
										If ($null -ne $DataObject.$StrData)
										{Show-VerboseData -Object $DataObject.$StrData -Display -Title ('DataObject.{0}' -f $StrData)}
									}
									# An earlier request may have opened a runspace or a job, which adds the user's module folder again.
									If ($null -ne $Private:ServerModulePath) { $env:PSModulePath = $Private:ServerModulePath }
									$DataObject = Get-SBResult -DataObject $DataObject
									If ($null -ne $Private:ServerModulePath) { $env:PSModulePath = $Private:ServerModulePath }
									If ($ServerClientParams.$StrInfoDisplay -band 2)
									{
										Show-VerboseData -Object ('Scriptblock Error: {0}' -f $DataObject.$StrError) -Display -Title 'ScriptBlock Error State'
										Show-VerboseData -Object $DataObject.$StrResult -Display -Title ('DataObject.{0} {1}' -f $StrRequest, $StrResult)
									}
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: ScriptBlock processing done' -ForegroundColor Green}
								}
								$StrSecurity
								{
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: Processing Security request' -ForegroundColor Magenta}
									Try
									{
										$DataObject.$StrRequest = $DataObject.$StrType
										if ($PSVersionTable.PSVersion.Major -gt 5)
										{$DataObject.$StrResult =	[IO.Pipes.PipesAclExtensions]::GetAccessControl($ServerClientParams.$StrPipeInfo.$StrPipe)}
										Else
										{$DataObject.$StrResult = $ServerClientParams.$StrPipeInfo.$StrPipe.GetAccessControl().access}
										If ($ServerClientParams.$StrInfoDisplay -band 4)
										{Write-Host 'DEBUG SERVER: Security GetAccessControl done' -ForegroundColor Green}
									}
									catch
									{
										Write-Host "DEBUG SERVER: Security request FAILED: $_" -ForegroundColor Red
										$DataObject.$StrResult = 'An error Occured getting the Pipe Security information'
										$DataObject.$StrError = NamedPipe\Get-MyError -Return
									}
								}
								$StrExitPipe
								{
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: Processing ExitPipe request' -ForegroundColor Magenta}
									try
									{
										$DataObject.$StrRequest = $DataObject.$StrType
										$DataObject.$StrResult = ('Server is Exiting')
										If ($ServerClientParams.$StrInfoDisplay -band 4)
										{Write-Host 'DEBUG SERVER: ExitPipe processing done' -ForegroundColor Green}
									}
									catch
									{$DataObject.$StrError = NamedPipe\Get-MyError -Return}
								}
								$StrDisconnect
								{
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: Processing Disconnect request - will re-listen' -ForegroundColor Magenta}
									$DataObject.$StrRequest = $DataObject.$StrType
									$DataObject.$StrResult  = 'Server will re-listen'
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host 'DEBUG SERVER: Disconnect acknowledged' -ForegroundColor Green}
								}
								$StrHandoff
								{
									# 0.13 PID hand-off: the authenticated client ARMs the server with the PID that will present the next
									# hand-in (PID in $StrRequest). Only reachable on an already-authenticated connection.
									$Private:_hp = [uint32]0
									If ([uint32]::TryParse([string]$DataObject.$StrRequest, [ref]$Private:_hp)) { $Private:ExpectedHandinPid = $Private:_hp }
									$DataObject.$StrRequest = $DataObject.$StrType
									$DataObject.$StrResult = ('Armed hand-off for PID {0}' -f $Private:ExpectedHandinPid)
									Add-ServerLogEntry -Message ('hand-off armed for PID {0}' -f $Private:ExpectedHandinPid)
									If ($ServerClientParams.$StrInfoDisplay -band 4)
									{Write-Host ('DEBUG SERVER: armed hand-off for PID {0}' -f $Private:ExpectedHandinPid) -ForegroundColor Magenta}
								}
							}
						}
						catch
						{
							Write-Host "DEBUG SERVER: Exception in main loop: $_" -ForegroundColor Red
							If ($DataObject) { $DataObject.$StrError = NamedPipe\Get-MyError -Return }
						}
						If ($ServerClientParams.$StrInfoDisplay -band 4)
						{Write-Host 'DEBUG SERVER: About to Send-Data response back to client' -ForegroundColor Magenta}
						try
						{
							Send-Data -DataObject $DataObject -PipeInfo $ServerClientParams.$StrPipeInfo -ErrorAction Stop
						}
						catch
						{
							# Client disconnected before we could respond - IsConnected check below exits the loop
							$null = $_
						}
						If ($ServerClientParams.$StrInfoDisplay -band 4)
						{Write-Host 'DEBUG SERVER: Send-Data completed, looping back' -ForegroundColor Green}
					}
					while ($ServerClientParams.$StrPipeInfo.$StrPipe.IsConnected -and
						$DataObject.$StrType -inotmatch $StrExitPipe -and
						$DataObject.$StrType -inotmatch $StrDisconnect)
					If ($DataObject.$StrType -imatch $StrExitPipe)
					{
						# Client sent ExitPipe - server truly exits
						$Private:ExitRequested = $true
					}
					Else
					{
						# Client sent Disconnect or closed unexpectedly - stop health pipe first
						# so the next iteration starts with only one health runspace (not two).
						Stop-HealthPipe -HealthPipeName $HealthPipeName -HealthRunSpace $HealthRunSpace -HealthPS $HealthPS -healthCts $HealthCts
						$HealthRunspace = $null
						$HealthPS       = $null
						$HealthCts      = $null
						# Clean up streams and put the server pipe back to listening state
						try { $ServerClientParams.$StrPipeInfo.$StrReader.Dispose() } catch { $null = $_ }
						try { $ServerClientParams.$StrPipeInfo.$StrWriter.Dispose() } catch { $null = $_ }
						$ServerClientParams.$StrPipeInfo.$StrReader = $null
						$ServerClientParams.$StrPipeInfo.$StrWriter = $null
						try { $ServerClientParams.$StrPipeInfo.$StrPipe.Disconnect() } catch { $null = $_ }
					}
				} # End re-listen While
				# Clean exit. Mark it accounted for whether or not a file was actually written, so the
				# Finally below does not then report the same exit as 'unknown-exit'.
				if (-not $Script:ServerLogSaved) { $null = Save-ServerLog -Outcome 'exit-pipe' -InfoDisplay $ServerClientParams.$StrInfoDisplay -PipeName $ServerClientParams.$StrPipeInfo.$StrName }
				$Script:ServerExitAccounted = $true
				If ($ServerClientParams.Wait)
				{
					$null = Set-MyWindowState -ProcessId $DataObject.$StrServerPID -State Restore
					Wait-PipeServerExit -Seconds $ServerClientParams.$StrWaitSeconds
				}
			}
			Catch
			{
				If ($DataObject.$StrServerPID) { $null = Set-MyWindowState -ProcessId $DataObject.$StrServerPID -State Restore }
				$Private:ErrorMsg = $_.Exception.Message
				$Private:StackTrace = $_.ScriptStackTrace
				$Private:FullError = NamedPipe\Get-MyError -Return

				# Redact any drive-qualified (C:\...) or UNC (\\server\share\...) path, on whatever drive it is. Each match ends at
				# ': line <n>', a quote or the end of the line, so the line numbers and the callers below stay readable.
				$Private:RedactPathPattern = '(?:[A-Za-z]:\\|\\\\)[^"\r\n]*?(?=: line \d+|["\r\n]|$)'
				$Private:RedactedTrace = $Private:StackTrace -replace $Private:RedactPathPattern, '<path-redacted>'
				$Private:RedactedError = $Private:FullError -replace $Private:RedactPathPattern, '<path-redacted>'

				$Private:CatchMsg = "Pipe Server Exception`nMessage: $Private:ErrorMsg`nStack: $Private:RedactedTrace`nDetails: $Private:RedactedError"

				Add-ServerLogEntry -Message $Private:CatchMsg
				$Private:LogFile = Save-ServerLog -Outcome 'crashed' -InfoDisplay $ServerClientParams.$StrInfoDisplay -PipeName $ServerClientParams.$StrPipeInfo.$StrName
				if ($Private:LogFile) { Write-Host "Server error logged to: $Private:LogFile" -ForegroundColor Yellow }

				Write-Host "Pipe Server crashed: $Private:ErrorMsg" -ForegroundColor Red
				Write-Host "(Use path-redacted stack trace - check logs for details)" -ForegroundColor DarkGray
				If ($ServerClientParams.Wait) { Wait-PipeServerExit -Seconds $ServerClientParams.$StrWaitSeconds }
			}
			Finally
			{
				# Last-resort fallback: only for an exit NOTHING else accounted for. Guarding on
				# ServerExitAccounted (not ServerLogSaved) is what keeps a discarded clean exit from
				# being reported here as 'unknown-exit' - a failure outcome, which would write a log
				# on every ordinary run. The crash path sets ServerLogSaved, so it is covered too.
				if (-not $Script:ServerLogSaved -and -not $Script:ServerExitAccounted)
				{ $null = Save-ServerLog -Outcome 'unknown-exit' -InfoDisplay $ServerClientParams.$StrInfoDisplay -PipeName $ServerClientParams.$StrPipeInfo.$StrName }
				# Only stop if not already stopped in the re-listen Else branch
				If ($HealthRunspace)
				{
					Stop-HealthPipe -HealthPipeName $HealthPipeName -HealthRunSpace $HealthRunSpace -HealthPS $HealthPS -healthCts $HealthCts
				}
				# Ensure proper cleanup of resources
				if ($ServerClientParams.$StrPipeInfo.$StrReader)
				{
					try
					{$ServerClientParams.$StrPipeInfo.$StrReader.Dispose()}
					catch
					{}
				}
				if ($ServerClientParams.$StrPipeInfo.$StrWriter)
				{
					try
					{$ServerClientParams.$StrPipeInfo.$StrWriter.Dispose()}
					catch
					{}
				}
				if ($ServerClientParams.$StrPipeInfo.$StrPipe)
				{
					try
					{$ServerClientParams.$StrPipeInfo.$StrPipe.Dispose()}
					catch
					{}
				}
			}
		}
	}
	Elseif($ServerClientParams.$StrClient)
	{
		try
		{
			$ServerClientParams.$StrPipeInfo.$StrPipe = [IO.Pipes.NamedPipeClientStream]::new(
				$ServerClientParams.$StrPipeParams.PipeServer,
				$ServerClientParams.$StrPipeName,$ServerClientParams.$StrPipeParams.Direction,
				[IO.Pipes.PipeOptions]::None,
				[Security.Principal.TokenImpersonationLevel]::Identification
			)
			$DataObject.$StrClientPID = $Pid
			$DataObject.$StrClientUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name

			If ($ServerClientParams.$StrInfoDisplay -band 4)
			{Write-Host 'DEBUG CLIENT: About to connect to pipe...' -ForegroundColor Cyan}
			$ServerClientParams.$StrPipeInfo.$StrPipe.Connect($ServerClientParams.$StrClientConnectTimeout)
			if ($ServerClientParams.$StrPipeInfo.$StrPipe.IsConnected)
			{
				If ($ServerClientParams.$StrInfoDisplay -band 4)
				{Write-Host 'DEBUG CLIENT: Connected, creating StreamReader/Writer' -ForegroundColor Cyan}
				# 0.18: before anything secret is sent, check that the process serving this pipe is the one this session started.
				# The PID is reported by the kernel, so another process that created the pipe name first cannot pass for it.
				$Private:WantServerPid = [uint32]$ServerClientParams.$StrExpectedServerPid
				If ($ServerClientParams.$StrVerifyServerPid -ne $false -and $Private:WantServerPid -ne 0)
				{
					$Private:GotServerPid = Get-PipePeerProcessId -Pipe $ServerClientParams.$StrPipeInfo.$StrPipe -Peer Server
					If ($Private:GotServerPid -ne $Private:WantServerPid)
					{
						$ServerClientParams.$StrPipeInfo.$StrPipe.Dispose()
						throw ('Start-PipeServerOrClient: refusing to use the pipe - it is served by process {0}, not the server process {1} this session started. Nothing was sent.' -f $Private:GotServerPid, $Private:WantServerPid)
					}
					$ServerClientParams.$StrPipeInfo.$StrVerifiedServerPid = $Private:GotServerPid
				}
				$ServerClientParams.$StrPipeInfo.$StrReader = [IO.StreamReader]::new($ServerClientParams.$StrPipeInfo.$StrPipe)
				$ServerClientParams.$StrPipeInfo.$StrWriter = [IO.StreamWriter]::new($ServerClientParams.$StrPipeInfo.$StrPipe)
				$ServerClientParams.$StrPipeInfo.$StrWriter.AutoFlush = $True
				# Copy InfoDisplay, ChunkSize, Depth, ChunkReadTimeout to PipeInfo so Send-Data/Receive-Data can access them
				$ServerClientParams.$StrPipeInfo.$StrInfoDisplay = $ServerClientParams.$StrInfoDisplay
				$ServerClientParams.$StrPipeInfo.$StrChunkSize = $ServerClientParams.$StrChunkSize
				$ServerClientParams.$StrPipeInfo.$StrDepth = $ServerClientParams.$StrDepth
				$ServerClientParams.$StrPipeInfo.$StrChunkReadTimeout = $ServerClientParams.$StrChunkReadTimeout
				$ServerClientParams.$StrPipeInfo.$StrMaxMessageSize = $ServerClientParams.$StrMaxMessageSize
				# 0.11 hardening (4.2): present the capability nonce as the FIRST line so the server admits us.
				# A hand-off client (different PID) presenting the same nonce is admitted too.
				If ($ServerClientParams.$StrHandin)
				{
					# 0.13 PID hand-off: send the HANDIN marker, then READ the nonce the server returns after verifying our
					# PID, and store it so this client is normal for any later reconnect.
					$ServerClientParams.$StrPipeInfo.$StrWriter.WriteLine($StrHandinMarker)
					Try
					{
						$Private:_hnRead = Read-PipeLine -Reader $ServerClientParams.$StrPipeInfo.$StrReader -MaxLength $PreAuthLineLimit -TimeoutMs ([int]$ServerClientParams.$StrClientConnectTimeout)
						If ($Private:_hnRead.Completed)
						{ $ServerClientParams.$StrNonce = [string]$Private:_hnRead.Line }
					}
					Catch { Write-MyCatchAudit -Source 'Start-PipeServerOrClient: no usable nonce was received for the hand-in - the connection is reported as failed' -ErrorRecord $_ }
					If (-not $ServerClientParams.$StrNonce) { $ServerClientParams.$StrPipeInfo.$StrError = $True }
				}
				ElseIf ($ServerClientParams.$StrNonce)
				{$ServerClientParams.$StrPipeInfo.$StrWriter.WriteLine($ServerClientParams.$StrNonce)}
				# 0.16: derive the health-pipe command token (STATUS/CANCEL/KILL) for this session. One-way from the
				# nonce, so PipeInfo can carry it without exposing the nonce itself (see Get-PipeCommandToken).
				$ServerClientParams.$StrPipeInfo.$StrCommandToken = Get-PipeCommandToken -Nonce ([string]$ServerClientParams.$StrNonce)
				# 0.17: the frame MAC key, derived the same way on both ends (a different label from the command token).
				$ServerClientParams.$StrPipeInfo.$StrFrameKey = Get-PipeFrameKey -Nonce ([string]$ServerClientParams.$StrNonce)
				If ($ServerClientParams.$StrInfoDisplay -band 4)
				{Write-Host 'DEBUG CLIENT: StreamReader/Writer created successfully' -ForegroundColor Green}
			}
			else
			{Write-Host 'DEBUG CLIENT: IsConnected = False!' -ForegroundColor Red}
		}
		catch
		{
			Write-Host "DEBUG CLIENT: Exception during connection: $_" -ForegroundColor Red
			If ($_.Exception.Message -like 'Start-PipeServerOrClient: refusing to use the pipe*')
			{ Write-MyCatchAudit -Source 'Start-PipeServerOrClient: the pipe is served by a process other than the one this session started - connection refused before any secret was sent' -ErrorRecord $_ }
			$ServerClientParams.$StrPipeInfo.$StrError = $True
			NamedPipe\Get-MyError -Return
		}
		$ServerClientParams.$StrPipeInfo
	}
}
