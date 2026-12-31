Function Enable-PipeRequestLearning
{
	<#
		.SYNOPSIS
		Administrator: turns request-policy learn mode on for one consumer module for a limited time, or off again.

		.DESCRIPTION
		0.20. Writes RequestPolicy.learn.psd1 into the consumer module folder. The next elevated server started for that consumer then records
		the command names (and function names) its requests use, without arguments or output, into RequestPolicy.learned.psd1 in the same
		folder, and does not block anything. It never writes RequestPolicy.psd1, never switches Enforce on, and never records a command on the
		never-allow list. Learn mode is refused while an Enforce policy is in force.

		This is the only way to turn learn mode on, and it only works for an administrator: the function refuses when the session is not
		elevated and when the folder is not admin-only, and the elevated server reads the file only from a folder it has verified as
		admin-only. A standard-user client cannot create or change the file. Hours is limited to 336 (14 days); the server also ignores a
		file whose Until is more than 14 days after the file was written. -Stop removes the file.

		.PARAMETER ModuleFolder
		The folder of the consumer module version, for example 'C:\Program Files\PowerShell\Modules\MyModule\1.0'. A relative path is
		taken from the current folder. The folder must hold the module's manifest.

		.PARAMETER Hours
		How long learn mode stays on (1 to 336, default 24).

		.PARAMETER Stop
		Remove RequestPolicy.learn.psd1 (learn mode ends the next time a server starts, or when the window ends).

		.EXAMPLE
		Enable-PipeRequestLearning -ModuleFolder 'C:\Program Files\PowerShell\Modules\MyModule\1.0' -Hours 8
		Run from an elevated PowerShell.

		.OUTPUTS
		System.String - the path of the file written or removed. Nothing when -Stop finds learn mode already off (a warning says so).
	#>
	[CmdletBinding(SupportsShouldProcess)]
	[OutputType([String])]
	Param (
		[Parameter(Mandatory)][String]$ModuleFolder,
		[ValidateRange(1, 336)][Int]$Hours = 24,
		[Switch]$Stop
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		If (-not $Administrator) { Throw 'Enable-PipeRequestLearning must be run from an elevated PowerShell (administrator).' }
		# .NET resolves a relative path from the folder the window started in, so PowerShell resolves it first.
		$Private:Full = [System.IO.Path]::GetFullPath($PSCmdlet.GetUnresolvedProviderPathFromPSPath($ModuleFolder)).TrimEnd('\')
		If (-not [System.IO.Directory]::Exists($Private:Full)) { Throw ('The module folder [{0}] does not exist.' -f $Private:Full) }
		# <name>\<name>.psd1 or <name>\<version>\<name>.psd1
		$Private:Names = @([System.IO.Path]::GetFileName($Private:Full), [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($Private:Full)))
		If (-not @($Private:Names | Where-Object { $_ -and [System.IO.File]::Exists([System.IO.Path]::Combine($Private:Full, ($_ + '.psd1'))) }))
		{ Throw ('[{0}] is not a module folder (it has no module manifest <module name>.psd1). Give the folder of the module version.' -f $Private:Full) }
		$Private:Findings = @(Get-MyPathAclFinding -Path $Private:Full -Policy (Get-MyAclPolicy -Name AdminOnlyPath) -PathType Container)
		If ($Private:Findings.Count -gt 0)
		{ Throw ('The module folder is not admin-only, so learn mode would not be trusted ({0}).' -f $Private:Findings[0].Detail) }

		$Private:File = [System.IO.Path]::Combine($Private:Full, 'RequestPolicy.learn.psd1')
		If ($Stop)
		{
			If (-not [System.IO.File]::Exists($Private:File))
			{
				Write-Warning ('Enable-PipeRequestLearning: learn mode is not on in [{0}] (there is no RequestPolicy.learn.psd1), so nothing was removed.' -f $Private:Full)
				Return
			}
			If ($PSCmdlet.ShouldProcess($Private:File, 'Remove the learn-mode switch')) { [System.IO.File]::Delete($Private:File) }
			Return $Private:File
		}
		$Private:Until = [DateTime]::UtcNow.AddHours($Hours)
		$Private:Text = "@{{`r`n`tUntil = '{0}'`r`n}}`r`n" -f $Private:Until.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
		If ($PSCmdlet.ShouldProcess($Private:File, ('Turn learn mode on until {0:u}' -f $Private:Until)))
		{
			If ([System.IO.File]::Exists($Private:File) -and (([int][System.IO.FileInfo]::new($Private:File).Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0))
			{ Throw 'RequestPolicy.learn.psd1 is a link; it is not written.' }
			[System.IO.File]::WriteAllText($Private:File, $Private:Text, [System.Text.UTF8Encoding]::new($true))
			$null = Write-PipePolicyEvent -Kind Learn -Text ('NamedPipe learn mode switched on by an administrator for {0} until {1:u}.' -f ([System.IO.Path]::GetFileName($Private:Full.TrimEnd('\'))), $Private:Until)
		}
		$Private:File
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Enable-PipeRequestLearning: turning learn mode on or off failed' -ErrorRecord $_
		Throw
	}
}
