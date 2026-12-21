Function Test-ServerCodePathTrusted
{
	<#
		.SYNOPSIS
		Reports why a folder an elevated server is about to load code from is not admin-only.

		.DESCRIPTION
		An elevated server imports NamedPipe and the consumer module from disk. If a standard user can modify those files
		(or replace a folder that holds them), that user can have their code run elevated. This function judges the folder,
		every file and folder below it and every folder above it with the shared admin-only path check, and returns one text
		line per problem found: a missing or relative path, a link (junction or symbolic link), an owner that is not an
		administrator/SYSTEM/TrustedInstaller, or an Allow rule that gives any other account a write, delete or
		permission-change right. An empty result means everything checked is admin-only.

		The module manifests in the folder are read (not run), and what they name outside the folder is checked the same way:
		for a script or module file its whole folder, for any other file the file and the folder that holds it.

		A path that is empty, does not exist or cannot be read is NOT trusted: it is reported as a problem.
		Read-only: it only reads ACLs, reparse tags and manifests. It stops after 20 problems.

		.PARAMETER Path
		Folder to check.

		.EXAMPLE
		Test-ServerCodePathTrusted -Path 'C:\Program Files\PowerShell\Modules\NamedPipe\0.21'

		.OUTPUTS
		System.String[] - one line per problem; empty when the path is admin-only.
	#>
	[CmdletBinding()]
	[OutputType([String[]])]
	Param(
		[Parameter(Mandatory)][AllowEmptyString()][String]$Path
	)
	If (1 -band ($env:MyFunctionTraceEnabled -as [Int])) { Write-MyFunctionTrace }

	If ([String]::IsNullOrWhiteSpace($Path))
	{ return @('no path was given, so it cannot be shown to be admin-only') }

	$Private:Findings = [System.Collections.Generic.List[String]]::new()
	$Private:Limit = 20
	Try
	{
		$Private:Policy = Get-MyAclPolicy -Name AdminOnlyPath
		$Private:Rule = @{ Mask = $Private:Policy['Mask']; Scope = $Private:Policy['Scope']; OwnerPolicy = $Private:Policy['OwnerPolicy'] }
		$Private:Trusted = @(Get-MyTrustedSid)
		$Private:Folders = [System.Collections.Generic.Queue[String]]::new()
		$Private:Manifests = [System.Collections.Generic.Queue[String]]::new()
		$Private:Seen = [System.Collections.Generic.HashSet[String]]::new([System.StringComparer]::OrdinalIgnoreCase)
		$Private:Walked = [System.Collections.Generic.List[String]]::new()
		# Most files in a tree carry the same security descriptor, so one that passed is not judged again.
		$Private:Passed = [System.Collections.Generic.HashSet[String]]::new()
		$Private:Folders.Enqueue($Path)

		While (($Private:Folders.Count -gt 0 -or $Private:Manifests.Count -gt 0) -and $Private:Findings.Count -lt $Private:Limit)
		{
			If ($Private:Folders.Count -gt 0)
			{
				$Private:Folder = $Private:Folders.Dequeue()
				If (-not $Private:Seen.Add($Private:Folder)) { Continue }
				# The folder itself and everything above it.
				ForEach ($Private:Finding in @(Get-MyPathAclFinding -Path $Private:Folder -Policy $Private:Policy -PathType Container))
				{ $Private:Findings.Add(('{0}: {1}' -f $Private:Finding.Path, $Private:Finding.Detail)) }
				If (-not (Test-Path -LiteralPath $Private:Folder -PathType Container)) { Continue }
				$Private:Walked.Add($Private:Folder.TrimEnd('\') + '\')

				$Private:Stack = [System.Collections.Generic.Stack[String]]::new()
				$Private:Stack.Push($Private:Folder)
				While ($Private:Stack.Count -gt 0 -and $Private:Findings.Count -lt $Private:Limit)
				{
					ForEach ($Private:Child in @(Get-ChildItem -LiteralPath $Private:Stack.Pop() -Force -ErrorAction Stop))
					{
						If ($Private:Findings.Count -ge $Private:Limit) { Break }
						$Private:Bad = @()
						If ($Private:Child.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
						{
							# A link is a finding; a cloud placeholder is judged like any other item (the shared check tells them apart).
							$Private:Bad = @(Get-MyPathAclFinding -Path $Private:Child.FullName -Policy $Private:Policy)
						}
						Else
						{
							$Private:Acl = Get-Acl -LiteralPath $Private:Child.FullName -ErrorAction Stop
							$Private:Sddl = [String]$Private:Acl.Sddl
							If (-not ($Private:Sddl -and $Private:Passed.Contains($Private:Sddl)))
							{
								$Private:Bad = @(Get-MyAclFinding -Acl $Private:Acl @Private:Rule -Trusted $Private:Trusted -Label $Private:Child.FullName)
								If ($Private:Bad.Count -eq 0 -and $Private:Sddl) { $null = $Private:Passed.Add($Private:Sddl) }
							}
						}
						ForEach ($Private:Finding in $Private:Bad) { $Private:Findings.Add(('{0}: {1}' -f $Private:Finding.Path, $Private:Finding.Detail)) }
						$Private:IsLink = @($Private:Bad | Where-Object { $_.Kind -eq 'Link' }).Count -gt 0
						If ($Private:Child.PSIsContainer -and -not $Private:IsLink) { $Private:Stack.Push($Private:Child.FullName) }
					}
				}
				# The manifests at the top of the folder say what else gets loaded.
				ForEach ($Private:Child in @(Get-ChildItem -LiteralPath $Private:Folder -Filter '*.psd1' -File -Force -ErrorAction Stop))
				{ $Private:Manifests.Enqueue($Private:Child.FullName) }
				Continue
			}

			$Private:Manifest = $Private:Manifests.Dequeue()
			If (-not $Private:Seen.Add($Private:Manifest)) { Continue }
			ForEach ($Private:Reference in @(Get-PipeManifestReference -Path $Private:Manifest))
			{
				If ($Private:Reference.Problem) { $Private:Findings.Add($Private:Reference.Problem); Continue }
				$Private:Target = $Private:Reference.Path
				$Private:Inside = @($Private:Walked | Where-Object { $Private:Target.StartsWith($_, [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0
				If (Test-Path -LiteralPath $Private:Target -PathType Container)
				{
					If (-not $Private:Inside) { $Private:Folders.Enqueue($Private:Target) }
					Continue
				}
				If ($Private:Target -like '*.psd1') { $Private:Manifests.Enqueue($Private:Target) }
				If ($Private:Inside) { Continue }
				$Private:Parent = Split-Path -Path $Private:Target -Parent
				# A script or module file can dot-source its neighbours, so its whole folder counts.
				If ([System.IO.Path]::GetExtension($Private:Target) -in '.ps1', '.psm1', '.psd1') { $Private:Folders.Enqueue($Private:Parent); $Private:Checks = @() }
				Else { $Private:Checks = @(Get-MyPathAclFinding -Path $Private:Parent -Policy $Private:Policy -PathType Container) }
				$Private:Checks += @(Get-MyPathAclFinding -Path $Private:Target -Policy $Private:Policy -PathType Leaf)
				ForEach ($Private:Finding in $Private:Checks) { $Private:Findings.Add(('{0}: {1}' -f $Private:Finding.Path, $Private:Finding.Detail)) }
			}
		}
	}
	Catch
	{
		Write-MyCatchAudit -Source 'Test-ServerCodePathTrusted: a path could not be checked, so it is reported as a finding' -ErrorRecord $_
		$Private:Findings.Add(('{0}: the path could not be checked ({1})' -f $Path, $_.Exception.Message))
	}
	@($Private:Findings | Select-Object -Unique)
}
