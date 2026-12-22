Function Compare-PipeSharedCommand
{
	<#
		.SYNOPSIS
		Decides whether a command a co-consumer exports may share its name with one that is already loaded in the session.

		.DESCRIPTION
		0.22. Allowed only when an owner module (the primary or an earlier co-consumer) exports a FUNCTION of that name and the definition
		text of the two is exactly the same (the vendored CommonScripts helpers). A different text, a non-function command (cmdlet, alias),
		or a name no loaded module exports (a command only named in a policy) is a clash. Both SHA-256 hashes are put in the reason.
		The helpers shared this way keep no module state of their own: they use $env: and $Global: variables and their parameters.

		.PARAMETER Name
		The command name.

		.PARAMETER Module
		The co-consumer's module object.

		.PARAMETER Owner
		Module objects that already own names in the session.

		.OUTPUTS
		String - $null when the sharing is allowed, else the reason it is refused (never throws).
	#>
	[CmdletBinding()]
	[OutputType([String])]
	Param (
		[Parameter(Mandatory)][String]$Name,
		[Parameter(Mandatory)]$Module,
		[AllowNull()][Object[]]$Owner = @()
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }
	Try
	{
		$Private:OwnerModule = @($Owner | Where-Object { $null -ne $_ -and $_.ExportedCommands.ContainsKey($Name) }) | Select-Object -First 1
		If ($null -eq $Private:OwnerModule) { Return ('command {0} clashes with a command that is not a function of a loaded module (a cmdlet, an alias or a name its policy allows)' -f $Name) }
		$Private:Mine = $Module.ExportedFunctions[$Name]
		$Private:Theirs = $Private:OwnerModule.ExportedFunctions[$Name]
		If ($null -eq $Private:Mine -or $null -eq $Private:Theirs) { Return ('command {0} clashes with {1} and one of the two is not a function' -f $Name, $Private:OwnerModule.Name) }
		$Private:TextA = [String]$Private:Theirs.ScriptBlock.Ast.Extent.Text
		$Private:TextB = [String]$Private:Mine.ScriptBlock.Ast.Extent.Text
		If ([String]::IsNullOrEmpty($Private:TextA) -or $Private:TextA -cne $Private:TextB)
		{
			$Private:Sha = [System.Security.Cryptography.SHA256]::Create()
			Try
			{
				$Private:HashA = [BitConverter]::ToString($Private:Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Private:TextA))).Replace('-', '')
				$Private:HashB = [BitConverter]::ToString($Private:Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Private:TextB))).Replace('-', '')
			}
			Finally { $Private:Sha.Dispose() }
			Return ('command {0} differs from the copy in {1} (SHA-256 {2} in {1}, {3} in {4}); both modules must carry the same CommonScripts version' -f $Name, $Private:OwnerModule.Name, $Private:HashA, $Private:HashB, $Module.Name)
		}
		$null
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Compare-PipeSharedCommand: the shared command could not be compared - treated as a clash' -ErrorRecord $_
		('command {0} could not be compared with the copy already loaded' -f $Name)
	}
}