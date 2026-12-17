Function Test-AccessIdentifier
{
	<#
		.SYNOPSIS
		Validates that an access identifier string names an account Windows can resolve.

		.DESCRIPTION
		Parses access identifier strings in the format 'Identity:AllowOrDeny:AccessRight'
		and validates each component:
		- Identity must resolve to a SID, using the whole name: a local user or group, DOMAIN\User, BUILTIN\ and
		  well-known accounts (for example Everyone or NT AUTHORITY\SYSTEM). A name that cannot be resolved (unknown
		  account, unreachable domain) is rejected. The '.\User' form is not accepted.
		- Access mode must be 'Allow' or 'Deny'
		- Access right must be 'ReadWrite'

		If only 1 or 2 parts are provided, defaults are appended:
		- 1 part:  'Username' becomes 'Username:Allow:ReadWrite'
		- 2 parts: 'Username:Allow' becomes 'Username:Allow:ReadWrite'

		Used internally by Set-ObjectParameterSet to validate AccessIdentifier entries
		before they are passed to Set-PipeSecurity.

		All of this function's throws (below) happen during that same SERVER SETUP step, building
		ServerClientParams/Set-PipeSecurity's input before the pipe is created - not during a live
		request cycle. A throw here fails setup; it cannot collapse an already-established, actively-
		conversing pipe, since none exists yet at this point.

		.PARAMETER IDList
		Access identifier strings to validate. Accepts pipeline input.
		Format: 'Identity:AllowOrDeny:AccessRight'

		.EXAMPLE
		'alice:Allow:ReadWrite' | Test-AccessIdentifier
		Validates and returns the access identifier if the user 'alice' exists.

		.EXAMPLE
		@('DOMAIN\User:Allow:ReadWrite', 'Administrators:Allow:ReadWrite') | Test-AccessIdentifier
		Validates multiple access identifiers via pipeline.

		.INPUTS
		System.String[] - Access identifier strings.

		.OUTPUTS
		System.String - The validated (and potentially completed) access identifier string.
		Throws an error if the user/group does not exist or parameters are invalid.
	#>

	[CmdletBinding(PositionalBinding = $False)]
	Param (
		[Parameter(Mandatory,ValueFromPipeline,Dontshow = $True)]
		[String[]]$IDList
	)
	Begin
	{
		If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }
	}
	Process
	{
		# One entry per call (each pipeline item arrives alone; an array passed by parameter is handled entry by entry).
		If (@($IDList).Count -gt 1)
		{
			ForEach ($Private:Entry in $IDList) { Test-AccessIdentifier -IDList $Private:Entry }
			return
		}
		$Private:Text = [String]$IDList[0]
		$ID = $Private:Text -split ':'
		If ($ID.count -lt 1 -or $ID.count -gt 3)
		{
			throw "Invalid access identifier format: must have 1-3 parts separated by colons, got $($ID.count)"
		}
		If ($ID.count -eq 1)
		{$ID = @($ID[0], 'Allow', 'ReadWrite')}
		ElseIf ($ID.count -eq 2)
		{$ID = @($ID[0], $ID[1], 'ReadWrite')}
		$Private:Text | Write-Verbose
		$ID | Write-Verbose
		if ([string]::IsNullOrWhiteSpace(($ID[0] -split '\\' | Select-Object -Last 1)))
		{
			throw "Identity cannot be empty or whitespace"
		}

		$ID[0] | Write-Verbose
		# The FULL name is resolved to a SID, the same lookup Set-PipeSecurity makes, so what is checked is what gets the
		# access. Dropping the domain would accept a domain account on the strength of a local one of the same name.
		Try
		{$Null = [System.Security.Principal.NTAccount]::new($ID[0]).Translate([System.Security.Principal.SecurityIdentifier])}
		Catch
		{
			$Msg = 'Invalid user or group specified: [{0}]' -f $ID[0]
			Throw $Msg
		}
		If ($ID[2] -inotmatch '^ReadWrite$')
		{
			$Msg = 'Invalid access right specified (must be ReadWrite): [{0}]' -f $ID[2]
			Throw $Msg
		}
		If ($ID[1] -inotmatch '^Allow$|^Deny$')
		{
			$Msg = 'Invalid control specified (must be Allow or Deny): [{0}]' -f $ID[1]
			Throw $Msg
		}
		$ID -join ':'
	}
	end
	{}
}
