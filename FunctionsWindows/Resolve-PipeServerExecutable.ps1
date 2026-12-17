Function Resolve-PipeServerExecutable
{
	<#
		.SYNOPSIS
		Returns the PowerShell executable to start a server with, and refuses an unsafe one for an elevated server.

		.DESCRIPTION
		Runs in the client, before the server process is started (so before any UAC prompt). For an elevated server any
		junction or symbolic link in the path is followed first, so that the file which is checked is the file which is
		started even if the link is changed afterwards. The executable, its folder with everything below it (so the Modules
		folder too) and every folder above must be admin-only; anything else is refused unless -AllowUntrusted is given.
		Without -Elevated the path is returned unchanged.

		.PARAMETER Path
		Full path of pwsh.exe or powershell.exe.

		.PARAMETER Elevated
		The server will run elevated.

		.PARAMETER AllowUntrusted
		Development override: warn instead of refusing.

		.EXAMPLE
		Resolve-PipeServerExecutable -Path (Join-Path $PSHOME 'pwsh.exe') -Elevated

		.OUTPUTS
		System.String
	#>
	[CmdletBinding()]
	[OutputType([String])]
	Param(
		[Parameter(Mandatory)][String]$Path,
		[Switch]$Elevated,
		[Switch]$AllowUntrusted
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	If (-not $Elevated) { Return $Path }
	Try
	{
		$Private:Real = [System.IO.Path]::GetFullPath($Path)
		# Each pass replaces the first link found on the way down; a longer chain than this is left for the check to refuse.
		ForEach ($Private:Pass in 1..16)
		{
			$Private:Parts = @($Private:Real.Substring([System.IO.Path]::GetPathRoot($Private:Real).Length).Split('\'))
			$Private:Current = [System.IO.Path]::GetPathRoot($Private:Real)
			$Private:Followed = $false
			For ($Private:i = 0; $Private:i -lt $Private:Parts.Count; $Private:i++)
			{
				$Private:Current = Join-Path -Path $Private:Current -ChildPath $Private:Parts[$Private:i]
				$Private:Item = Get-Item -LiteralPath $Private:Current -Force -ErrorAction Ignore
				If ($Private:Item -and $Private:Item.LinkType -in 'Junction', 'SymbolicLink')
				{
					$Private:To = [String]@($Private:Item.Target)[0]
					If (-not [System.IO.Path]::IsPathRooted($Private:To)) { $Private:To = Join-Path -Path (Split-Path -Path $Private:Current -Parent) -ChildPath $Private:To }
					For ($Private:j = $Private:i + 1; $Private:j -lt $Private:Parts.Count; $Private:j++) { $Private:To = Join-Path -Path $Private:To -ChildPath $Private:Parts[$Private:j] }
					$Private:Real = [System.IO.Path]::GetFullPath($Private:To)
					$Private:Followed = $true
					Break
				}
			}
			If (-not $Private:Followed) { Break }
		}

		$Private:Findings = @(Get-MyPathAclFinding -Path $Private:Real -Policy (Get-MyAclPolicy -Name AdminOnlyPath) -PathType Leaf | ForEach-Object { '{0}: {1}' -f $_.Path, $_.Detail })
		$Private:Findings += @(Test-ServerCodePathTrusted -Path (Split-Path -Path $Private:Real -Parent))
		If ($Private:Findings.Count -gt 0)
		{
			If (-not $AllowUntrusted)
			{ Throw ('NamedPipe: refusing to start an elevated server: the PowerShell installation [{0}] is not admin-only or cannot be verified ({1} finding(s); first: {2}). Install PowerShell for all users (under Program Files); for development only, pass -Options @{{ AllowUntrustedModulePath = $true }}.' -f $Private:Real, $Private:Findings.Count, $Private:Findings[0]) }
			Write-Warning ('NamedPipe: AllowUntrustedModulePath is set, so the elevated server starts a PowerShell that is not admin-only ({0} finding(s); first: {1}). Development use only.' -f $Private:Findings.Count, $Private:Findings[0])
		}
		$Private:Real
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeServerExecutable: the PowerShell executable for the elevated server was refused or could not be checked - no server was started' -ErrorRecord $_
		# Raised before the server process and its pipe exist, so nothing running can be collapsed.
		Throw
	}
}
