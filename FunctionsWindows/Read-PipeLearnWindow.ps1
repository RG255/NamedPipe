Function Read-PipeLearnWindow
{
	<#
		.SYNOPSIS
		Reads the administrator's learn-mode switch, RequestPolicy.learn.psd1, from a consumer module folder.

		.DESCRIPTION
		0.20. Learn mode is on only while this file exists in the consumer's folder with an Until time (UTC, ISO 8601 text) that is in the
		future and no more than 14 days after the file was last written. The folder is the one the elevated server verified as admin-only,
		so only an administrator can create or change the file; the standard-user client has no way to turn learn mode on. The file is
		data only (Import-PowerShellDataFile). Never throws.

		.PARAMETER Folder
		The consumer module folder.

		.OUTPUTS
		PSCustomObject - Exists, Active, Until (UTC DateTime or $null), Message (why it is not active, or $null).
	#>
	[CmdletBinding()]
	[OutputType([PSCustomObject])]
	Param (
		[Parameter(Mandatory)][AllowEmptyString()][String]$Folder
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	$Private:Result = [PSCustomObject]@{ Exists = $false; Active = $false; Until = $null; Message = $null }
	Try
	{
		If ([String]::IsNullOrWhiteSpace($Folder)) { Return $Private:Result }
		$Private:Path = [System.IO.Path]::Combine($Folder, 'RequestPolicy.learn.psd1')
		If (-not [System.IO.File]::Exists($Private:Path)) { Return $Private:Result }
		$Private:Result.Exists = $true
		$Private:Info = [System.IO.FileInfo]::new($Private:Path)
		If (([int]$Private:Info.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0 -or $Private:Info.Length -gt 4096)
		{ $Private:Result.Message = 'the learn file is a link or is larger than 4 KiB'; Return $Private:Result }
		$Private:Data = Import-PowerShellDataFile -LiteralPath $Private:Path -ErrorAction Stop
		If ($Private:Data -isnot [System.Collections.IDictionary] -or $Private:Data.Keys.Count -ne 1 -or -not $Private:Data.Contains('Until') -or $Private:Data['Until'] -isnot [String])
		{ $Private:Result.Message = 'the learn file must hold exactly one key, Until, with a UTC time as text'; Return $Private:Result }
		$Private:Until = [DateTime]::MinValue
		If (-not [DateTime]::TryParse([String]$Private:Data['Until'], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]'AdjustToUniversal,AssumeUniversal', [ref]$Private:Until))
		{ $Private:Result.Message = 'Until is not a valid time'; Return $Private:Result }
		$Private:Result.Until = $Private:Until
		$Private:Now = [DateTime]::UtcNow
		$Private:Written = $Private:Info.LastWriteTimeUtc
		If ($Private:Written -gt $Private:Now.AddMinutes(5)) { $Private:Result.Message = 'the learn file is dated in the future'; Return $Private:Result }
		If ($Private:Until -le $Private:Now) { $Private:Result.Message = 'the learn window has already ended'; Return $Private:Result }
		If ($Private:Until -gt $Private:Written.AddDays(14)) { $Private:Result.Message = 'Until is more than 14 days after the file was written'; Return $Private:Result }
		$Private:Result.Active = $true
		Return $Private:Result
	}
	Catch
	{
		$Private:Result.Active = $false
		$Private:Result.Message = 'the learn file could not be read'
		Write-MyCatchAudit -Source 'Read-PipeLearnWindow: reading RequestPolicy.learn.psd1 failed - learn mode stays off' -ErrorRecord $_
		Return $Private:Result
	}
}
