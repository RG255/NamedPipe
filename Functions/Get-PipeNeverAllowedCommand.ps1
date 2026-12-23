Function Get-PipeNeverAllowedCommand
{
	<#
		.SYNOPSIS
		Returns the command names a pipe request policy never lets through, whatever a policy file or a session policy lists.

		.DESCRIPTION
		0.20. The list is part of NamedPipe and cannot be changed by a policy: Test-RequestPolicy refuses these commands before it looks at
		AllowedCommands, and the policy loader drops them from a policy file with a logged warning. They are the commands that turn a string
		or a file into code, or start other code, so listing one in an allowlist would make the whole list meaningless:
		Invoke-Expression (iex), Add-Type, Invoke-Command (icm), Start-Job (sajb), Start-ThreadJob, Import-Module (ipmo), Start-Process (saps, start), Invoke-Item (ii), Invoke-CimMethod, Invoke-WmiMethod, msiexec, New-Object, Set-Alias / New-Alias (sal, nal), the script hosts wscript, cscript, mshta, rundll32 and regsvr32, and the
		shell hosts powershell, pwsh and cmd (with or without .exe), which can run a string or an encoded command.
		A request that uses -EncodedCommand (or an abbreviation of it) is refused separately by Test-RequestPolicy. Member calls on types
		([scriptblock]::Create, [System.Diagnostics.Process]::Start, $ExecutionContext.InvokeCommand) are not commands: the request policy
		refuses every member and type expression outright, see Test-RequestPolicy.

		.OUTPUTS
		System.String[] - lower-case command names, aliases included.
	#>
	[CmdletBinding()]
	[OutputType([String[]])]
	Param ()
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	Try
	{
		Return [String[]]@(
			'invoke-expression', 'iex',
			'add-type',
			'invoke-command', 'icm',
			'start-job', 'sajb',
			'start-threadjob',
			'import-module', 'ipmo',
			'invoke-item', 'ii', 'invoke-cimmethod', 'invoke-wmimethod', 'msiexec', 'msiexec.exe',
			'start-process', 'saps', 'start', 'new-object', 'set-alias', 'sal', 'new-alias', 'nal',
			'wscript', 'wscript.exe', 'cscript', 'cscript.exe', 'mshta', 'mshta.exe', 'rundll32', 'rundll32.exe', 'regsvr32', 'regsvr32.exe',
			'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'cmd', 'cmd.exe'
		)
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Get-PipeNeverAllowedCommand: building the never-allow list failed - callers treat an empty list as a failure to check' -ErrorRecord $_
		Return [String[]]@()
	}
}
