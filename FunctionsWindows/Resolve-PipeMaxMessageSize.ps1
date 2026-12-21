Function Resolve-PipeMaxMessageSize
{
	<#
		.SYNOPSIS
		For a consumer: turns a MaxMessageSize value read from its pipe-options file into a value that is safe to pass to Start-PipeSession, or $null.

		.DESCRIPTION
		0.20. A consumer that keeps session options in a file (a .psd1 read with Import-PowerShellDataFile) calls this for the MaxMessageSize
		entry, the same way it reads AllowUntrustedModulePath:

		    $Max = Resolve-PipeMaxMessageSize -Value $Stored.MaxMessageSize -OptionsPath $OptionsPath
		    If ($Max) { $Options['MaxMessageSize'] = $Max }

		The value is honoured only when it is a real positive integer (an Int32 or Int64 number, not text, not a decimal, not $true) of at
		most 2147483647, AND the options file is in an admin-only location (owned by an administrator, SYSTEM or TrustedInstaller, with no
		write right for anyone else, every folder above it likewise), so a standard user cannot raise the limit by editing a file. Anything
		else is ignored with a warning and the caller keeps the default. A $null value (the key is not in the file) returns $null silently.
		Never throws.

		.PARAMETER Value
		The value read from the options file.

		.PARAMETER OptionsPath
		Full path of the options file the value came from.

		.EXAMPLE
		Resolve-PipeMaxMessageSize -Value 4194304 -OptionsPath 'C:\ProgramData\MyModule\PipeOptions.psd1'

		.OUTPUTS
		System.Int32 or $null.
	#>
	[CmdletBinding()]
	[OutputType([Int])]
	Param (
		[AllowNull()]$Value,
		[Parameter(Mandatory)][AllowEmptyString()][String]$OptionsPath
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		If ($null -eq $Value) { Return $null }
		$Private:IsInteger = ($Value -is [Int32] -or $Value -is [Int64])
		If (-not $Private:IsInteger -or [Int64]$Value -le 0 -or [Int64]$Value -gt [Int32]::MaxValue)
		{
			Write-Warning ('NamedPipe: MaxMessageSize in the options file is ignored: it must be a whole number from 1 to {0}.' -f [Int32]::MaxValue)
			Return $null
		}
		If ([String]::IsNullOrWhiteSpace($OptionsPath) -or -not (Test-MyAdminOnlyPath -Path $OptionsPath))
		{
			Write-Warning 'NamedPipe: MaxMessageSize in the options file is ignored: the file is not in an admin-only location, so a standard user could have changed it. The default limit applies.'
			Return $null
		}
		Return [Int32]$Value
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Resolve-PipeMaxMessageSize: checking the MaxMessageSize option failed - the option is ignored and the default applies' -ErrorRecord $_
		Return $null
	}
}
