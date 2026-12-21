# Test helper (dot-sourced by the tests that build throwaway folder trees; not a test itself).
#
# The admin-only checks rightly report any non-administrator account that can write a folder. A test that builds a
# "clean" tree under the user's temp folder therefore needs the accounts that legitimately hold rights on that folder and
# its parents to count as trusted for that test only, whoever they are on this machine (the signed-in user, another
# account that runs the tests, a profile owned by a different SID). Broad groups are never added, so a rule for Everyone
# on a file inside the tree is still reported. Production trust rules are not touched: tests pass the result in through
# the ExtraTrusted parameter or the Get-MyTrustedSid mock.

function Get-FixtureTrustedSid
{
	[CmdletBinding()]
	[OutputType([String[]])]
	param([Parameter(Mandatory)][String]$Path)

	# Everyone, Authenticated Users, Users, Interactive, Network, Guests: never trusted by a test.
	$Broad = @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545', 'S-1-5-4', 'S-1-5-2', 'S-1-5-32-546', 'S-1-2-0')
	$Sids = [System.Collections.Generic.HashSet[String]]::new([System.StringComparer]::OrdinalIgnoreCase)
	$null = $Sids.Add([System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
	$Dir = $Path
	# Start at the nearest folder that exists (the fixture root is created later by the test).
	while ($Dir -and -not (Test-Path -LiteralPath $Dir -PathType Container)) { $Dir = Split-Path -Path $Dir -Parent }
	while ($Dir)
	{
		try
		{
			$Acl = Get-Acl -LiteralPath $Dir -ErrorAction Stop
			foreach ($Rule in $Acl.Access)
			{
				if ($Rule.AccessControlType -ne 'Allow') { continue }
				try { $null = $Sids.Add($Rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value) } catch { $null = $_ }
			}
			if ($Acl.Owner) { try { $null = $Sids.Add((New-Object System.Security.Principal.NTAccount($Acl.Owner)).Translate([System.Security.Principal.SecurityIdentifier]).Value) } catch { $null = $_ } }
		}
		catch { $null = $_ }
		$Dir = Split-Path -Path $Dir -Parent
	}
	@($Sids | Where-Object { $_ -notin $Broad })
}
