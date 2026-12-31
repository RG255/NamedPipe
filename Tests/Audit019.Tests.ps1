#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.19: what an elevated server may load, access identities resolved to a SID, and size limits.

    .DESCRIPTION
    Imports the SOURCE tree of this version. Nothing here elevates: the elevated-path tests only call the resolver (which
    starts nothing). Write-MyCatchAudit is mocked so nothing reaches the real catch-audit folders.
    The 'live' tests (tag Integration) start non-elevated servers and end them through the pipe.

    Run with: Invoke-Pester -Path .\Audit019.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	$Script:Manifest = Join-Path -Path $Script:ModulePath -ChildPath 'NamedPipe.psd1'
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module $Script:Manifest -Force
	Mock Write-MyCatchAudit { } -ModuleName NamedPipe

	# A throwaway module tree: <Root>\A and <Root>\B are PSModulePath entries.
	function New-TestModule {
		[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files or objects for one test.')]
		param($Folder, $Name, $Version, $Body = '', $Required = '')
		$Dir = Join-Path (Join-Path $Folder $Name) $Version
		$null = New-Item -ItemType Directory -Path $Dir -Force
		Set-Content -LiteralPath (Join-Path $Dir "$Name.psm1") -Value $Body
		$Req = ''
		if ($Required) { $Req = "RequiredModules = @($Required); " }
		Set-Content -LiteralPath (Join-Path $Dir "$Name.psd1") -Value "@{ ModuleVersion = '$Version'; RootModule = '$Name.psm1'; $Req FunctionsToExport = '*' }"
		Join-Path $Dir "$Name.psd1"
	}
	$Script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('np019-' + [guid]::NewGuid().ToString('N'))
	$Script:PathA = Join-Path $Script:Root 'A'
	$Script:PathB = Join-Path $Script:Root 'B'
	# Every audit entry this file provokes (a send on a pipe whose server has gone, in the re-imported forced copies) goes to a throwaway ProgramData, never to the real catch-audit log.
	$Script:SavedProgramData = $env:ProgramData
	$null = New-Item -ItemType Directory -Path (Join-Path $Script:Root 'ProgramData') -Force
	$env:ProgramData = Join-Path $Script:Root 'ProgramData'
	$Script:SavedModulePath = $env:PSModulePath
	. (Join-Path $PSScriptRoot 'TestFixtureTrust.ps1')
}

AfterAll {
	$env:PSModulePath = $Script:SavedModulePath
	$env:ProgramData = $Script:SavedProgramData
	Remove-Item -LiteralPath $Script:Root -Recurse -Force -ErrorAction SilentlyContinue
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
}

Describe 'Resolve-PipeServerModule' {
	BeforeAll {
		$Script:FirstCopy = New-TestModule $Script:PathA 'NPCons' '1.0'
		$Script:SecondCopy = New-TestModule $Script:PathB 'NPCons' '1.0'
		$Script:Match = New-TestModule $Script:PathA 'NPReqOk' '1.0' -Required "@{ ModuleName = 'NamedPipe'; RequiredVersion = '0.22' }"
		$Script:Mismatch = New-TestModule $Script:PathA 'NPReqOld' '1.0' -Required ("@{{ ModuleName = 'NamedPipe'; RequiredVersion = '{0}' }}" -f '9.9')
		$Script:OtherNP = New-TestModule (Join-Path $Script:Root 'C') 'NamedPipe' '0.22'
		$env:PSModulePath = $Script:PathA + ';' + $Script:PathB + ';' + $Script:SavedModulePath
		$Script:Resolve = {
			param($Mtl, [switch]$Elevated, [switch]$Allow)
			Resolve-PipeServerModule -ModuleToLoad $Mtl -RunningBase $script:ModuleBaseForTest -Elevated:$Elevated -AllowUntrusted:$Allow
		}
		& (Get-Module NamedPipe) { param($b) $script:ModuleBaseForTest = $b } $Script:ModulePath
		function Resolve-It { param($Mtl, [switch]$Elevated, [switch]$Allow) & (Get-Module NamedPipe) $Script:Resolve $Mtl -Elevated:$Elevated -Allow:$Allow }
	}
	AfterAll { $env:PSModulePath = $Script:SavedModulePath }

	It 'imports nothing further for no ModuleToLoad' {
		$R = Resolve-It $null
		$R.Name | Should -Be 'NamedPipe'
		$R.Path | Should -BeNullOrEmpty
	}
	It 'imports nothing further for NamedPipe by name and version (no second import)' {
		(Resolve-It @{ Name = 'NamedPipe'; Version = '0.22' }).Path | Should -BeNullOrEmpty
	}
	It 'imports nothing further for NamedPipe by the path of this copy' {
		(Resolve-It @{ Name = 'NamedPipe'; Version = '0.22'; Path = $Script:Manifest }).Path | Should -BeNullOrEmpty
	}
	It 'refuses a different NamedPipe version or copy' {
		{ Resolve-It @{ Name = 'NamedPipe'; Version = '9.9' } } | Should -Throw '*this session runs 0.22*'
		{ Resolve-It @{ Name = 'NamedPipe'; Version = '0.22'; Path = $Script:OtherNP } } | Should -Throw '*different NamedPipe copy*'
	}
	It 'resolves a name and version to the first full path on PSModulePath' {
		(Resolve-It @{ Name = 'NPCons'; Version = '1.0' }).Path | Should -Be $Script:FirstCopy
	}
	It 'keeps a given path even when another copy is earlier on PSModulePath' {
		(Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = $Script:SecondCopy }).Path | Should -Be $Script:SecondCopy
	}
	It 'takes a module folder as Path' {
		(Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = (Split-Path $Script:SecondCopy -Parent) }).Path | Should -Be $Script:SecondCopy
	}
	It 'refuses a missing path and does not fall back to the name' {
		{ Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = (Join-Path $Script:Root 'gone\NPCons.psd1') } } | Should -Throw '*does not exist*'
	}
	It 'refuses a relative path' {
		{ Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = '.\NPCons.psd1' } } | Should -Throw '*not a full path*'
	}
	It 'refuses a name that cannot be resolved' {
		{ Resolve-It @{ Name = 'NPNoSuchModule'; Version = '1.0' } } | Should -Throw '*cannot be found*'
		{ Resolve-It @{ Name = 'NPNoSuchModule' } } | Should -Throw '*needs a Path or a Version*'
	}
	It 'refuses a consumer that requires another NamedPipe version, and accepts the running one' {
		{ Resolve-It @{ Name = 'NPReqOld'; Version = '1.0'; Path = $Script:Mismatch } } | Should -Throw '*second copy*'
		(Resolve-It @{ Name = 'NPReqOk'; Version = '1.0'; Path = $Script:Match }).Path | Should -Be $Script:Match
	}
	It 'refuses a consumer folder that is not admin-only for an elevated server' {
		Mock Test-ServerCodePathTrusted { if ($Path -like '*NPCons*') { "${Path}: S-1-5-32-545 may write (Modify)" } } -ModuleName NamedPipe
		{ Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = $Script:FirstCopy } -Elevated } | Should -Throw '*not admin-only or cannot be verified*NPCons*'
	}
	It 'refuses when the NamedPipe folder is not admin-only' {
		Mock Test-ServerCodePathTrusted { "${Path}: S-1-5-32-545 may write (Modify)" } -ModuleName NamedPipe
		{ Resolve-It $null -Elevated } | Should -Throw '*not admin-only*'
	}
	It 'refuses a real user-writable folder (no mock)' {
		{ Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = $Script:FirstCopy } -Elevated } | Should -Throw '*not admin-only*'
	}
	It 'warns instead with the override' {
		Mock Test-ServerCodePathTrusted { "${Path}: S-1-5-32-545 may write (Modify)" } -ModuleName NamedPipe
		Mock Write-Warning { } -ModuleName NamedPipe
		(Resolve-It @{ Name = 'NPCons'; Version = '1.0'; Path = $Script:FirstCopy } -Elevated -Allow).Path | Should -Be $Script:FirstCopy
		Should -Invoke Write-Warning -ModuleName NamedPipe -Times 1 -Exactly -Scope It -ParameterFilter { $Message -like '*AllowUntrustedModulePath is set*' }
	}
}

Describe 'Select-PipeTrustedModulePath' {
	It 'keeps only the entries with no findings, in order' {
		Mock Get-MyPathAclFinding { if ($Path -like '*user*') { 'finding' } } -ModuleName NamedPipe
		$R = & (Get-Module NamedPipe) { Select-PipeTrustedModulePath -PSModulePath 'C:\user\one;C:\admin\two;;C:\user\three;C:\admin\four' }
		$R | Should -Be 'C:\admin\two;C:\admin\four'
	}
	It 'drops a real user-writable folder and keeps the system one' {
		$null = New-Item -ItemType Directory -Path $Script:PathA -Force
		# PowerShell may have been started through a link such as 'current'; the module works with the real folder.
		$RealHome = $(if ((Get-Item -LiteralPath $PSHOME).Target) { [String]@((Get-Item -LiteralPath $PSHOME).Target)[0] } else { $PSHOME })
		$R = & (Get-Module NamedPipe) { param($p) Select-PipeTrustedModulePath -PSModulePath $p } ($Script:PathA + ';' + (Join-Path $RealHome 'Modules'))
		$R | Should -Be (Join-Path $RealHome 'Modules')
	}
}

Describe 'Spawned server bootstrap' {
	BeforeAll {
		$File = Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1'
		$Ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$null)
		$Top = $Ast.EndBlock.Statements[0]
		$Script:Imports = @($Top.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Import-Module' }, $true) | ForEach-Object { $_.Extent.Text })
		$Script:BootText = $Top.Extent.Text
		$Script:Top = $Top
	}
	It 'imports only NamedPipe by its own folder and the consumer by the resolved path' {
		$Script:Imports.Count | Should -Be 2
		$Script:Imports[0] | Should -Match 'PSScriptRoot'
		$Script:Imports[1] | Should -Match '\$Private:mtl\.Path'
		($Script:Imports -join ' ') | Should -Not -Match 'RequiredVersion'
	}
	It 'restricts PSModulePath before the first import when elevated' {
		$Script:BootText.IndexOf('$env:PSModulePath = $Private:SystemModulePath') | Should -BeGreaterThan 0
		$Script:BootText.IndexOf('$env:PSModulePath = $Private:SystemModulePath') | Should -BeLessThan $Script:BootText.IndexOf('Import-Module -Name')
	}
	It 'judges its own folder (.NET only) before the first import and refuses unless the override switch is given' {
		$Script:BootText.IndexOf('$Private:CheckFolder') | Should -BeGreaterThan 0
		$Script:BootText.IndexOf('$Private:OwnFindings = @(& $Private:CheckFolder') | Should -BeLessThan $Script:BootText.IndexOf('Import-Module -Name')
		$Script:BootText | Should -Match 'OwnFindings\.Count -gt 0 -and -not \$AllowUntrustedModulePath'
	}
	It 'uses no cmdlet or function name inside the folder check' {
		$Assign = $Script:Top.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Private:CheckFolder' }, $true)[0]
		$Names = @($Assign.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
		$Names | Should -BeNullOrEmpty
	}
	It 'checks the consumer folder again before importing it' {
		$Script:BootText.IndexOf('Test-ServerCodePathTrusted') | Should -BeGreaterThan 0
		$Script:BootText.IndexOf('Test-ServerCodePathTrusted') | Should -BeLessThan $Script:BootText.IndexOf('Import-Module -Name $Private:mtl.Path')
	}
}

Describe 'Elevated bootstrap: own-folder check (.NET only)' {
	BeforeAll {
		$File = Join-Path $Script:ModulePath 'FunctionsWindows\Start-PipeServerOrClient.ps1'
		$Ast = [System.Management.Automation.Language.Parser]::ParseFile($File, [ref]$null, [ref]$null)
		$Assign = $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$Private:CheckFolder' }, $true)[0]
		$Script:Check = $Assign.Right.Expression.ScriptBlock.GetScriptBlock()
		$Script:Me = @(Get-FixtureTrustedSid -Path $Script:Root)
		# A throwaway tree the current user owns; passing it needs the user trusted, which stands in for an admin-only folder.
		$Script:Tree = Join-Path $Script:Root 'own-check'
		$null = New-Item -ItemType Directory -Path (Join-Path $Script:Tree 'sub') -Force
		Set-Content -LiteralPath (Join-Path $Script:Tree 'a.txt') -Value 'a'
		Set-Content -LiteralPath (Join-Path $Script:Tree 'sub\b.txt') -Value 'b'
	}
	It 'refuses a source-tree folder (a standard user can write it)' {
		@(& $Script:Check $Script:ModulePath).Count | Should -BeGreaterThan 0
	}
	It 'refuses a user-writable temp tree and names what is wrong' {
		$R = @(& $Script:Check $Script:Tree)
		$R.Count | Should -BeGreaterThan 0
		($R -join "`n") | Should -Match 'may write|owned by'
	}
	It 'accepts a tree whose only extra principal is trusted (stand-in for an admin-only folder)' {
		@(& $Script:Check $Script:Tree $Script:Me).Count | Should -Be 0
	}
	It 'names a file that Everyone can modify, even inside a trusted tree' {
		$Bad = Join-Path $Script:Tree 'sub\everyone.txt'
		Set-Content -LiteralPath $Bad -Value 'x'
		$null = & icacls.exe $Bad /grant '*S-1-1-0:(M)'
		$R = @(& $Script:Check $Script:Tree $Script:Me)
		($R -join "`n") | Should -Match 'everyone\.txt.*S-1-1-0'
		Remove-Item -LiteralPath $Bad -Force
	}
	It 'refuses a link inside the tree' {
		$Link = Join-Path $Script:Tree 'sub\junction'
		$null = New-Item -ItemType Junction -Path $Link -Target $Script:Root
		try { ((@(& $Script:Check $Script:Tree $Script:Me)) -join "`n") | Should -Match 'junction.*is a link' }
		finally { [System.IO.Directory]::Delete($Link) }
	}
	It 'refuses a missing and a relative path' {
		(@(& $Script:Check (Join-Path $Script:Root 'no-such-folder')) -join "`n") | Should -Match 'does not exist'
		(@(& $Script:Check '.\relative') -join "`n") | Should -Match 'not an absolute path'
	}
	It 'is not changed by session functions that shadow Get-Acl, Get-ChildItem, Get-Item and Test-Path' {
		$Plain = @(& $Script:Check $Script:Tree)
		$PlainOk = @(& $Script:Check $Script:Tree $Script:Me)
		function Get-Acl { $null }
		function Get-ChildItem { }
		function Get-Item { $null }
		function Test-Path { $true }
		function Join-Path { $null }
		function Where-Object { }
		function Select-Object { }
		(Get-Acl -Path $Script:Tree) | Should -BeNullOrEmpty
		$Shadowed = @(& $Script:Check $Script:Tree)
		$ShadowedOk = @(& $Script:Check $Script:Tree $Script:Me)
		$Plain.Count | Should -BeGreaterThan 0
		($Shadowed -join "`n") | Should -BeExactly ($Plain -join "`n")
		$PlainOk.Count | Should -Be 0
		$ShadowedOk.Count | Should -Be 0
	}
}

Describe 'Test-AccessIdentifier checks the full name' {
	It 'accepts <_>' -ForEach @('BUILTIN\Users', 'Administrators', 'NT AUTHORITY\SYSTEM', 'Everyone', 'Authenticated Users') {
		$R = & (Get-Module NamedPipe) { param($i) Test-AccessIdentifier -IDList $i } $_
		$R | Should -Be "${_}:Allow:ReadWrite"
	}
	It 'accepts the current user, with and without the computer name' {
		$Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
		foreach ($Name in $Me, ($Me -split '\\')[-1])
		{ & (Get-Module NamedPipe) { param($i) Test-AccessIdentifier -IDList $i } $Name | Should -Be "${Name}:Allow:ReadWrite" }
	}
	It 'rejects an unknown domain even when the account name exists locally' {
		$Short = ([System.Security.Principal.WindowsIdentity]::GetCurrent().Name -split '\\')[-1]
		foreach ($Name in "NPNoSuchDomain\$Short", 'NPNoSuchDomain\Administrators')
		{ { & (Get-Module NamedPipe) { param($i) Test-AccessIdentifier -IDList $i } $Name } | Should -Throw '*Invalid user or group*' }
	}
	It 'rejects an unknown name' {
		{ & (Get-Module NamedPipe) { Test-AccessIdentifier -IDList 'NPNoSuchAccount' } } | Should -Throw '*Invalid user or group*'
	}
	It 'rejects an empty account part' {
		{ & (Get-Module NamedPipe) { Test-AccessIdentifier -IDList 'BUILTIN\' } } | Should -Throw '*empty or whitespace*'
	}
}

Describe 'Read-PipeLine' {
	BeforeAll {
		function Read-It { param($Reader, $Max, $Timeout = -1) & (Get-Module NamedPipe) { param($r, $m, $t) Read-PipeLine -Reader $r -MaxLength $m -TimeoutMs $t } $Reader $Max $Timeout }
		function New-Reader { [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that only creates throwaway files or objects for one test.')] param([string]$Text) [System.IO.StreamReader]::new([System.IO.MemoryStream]::new([System.Text.UTF8Encoding]::new($false).GetBytes($Text))) }
	}
	It 'returns lines in turn, stripping CR and a byte order mark, then $null' {
		$R = New-Reader ([string][char]0xFEFF + "one`r`ntwo`n`r`nlast")
		(Read-It $R 100).Line | Should -BeExactly 'one'
		(Read-It $R 100).Line | Should -BeExactly 'two'
		(Read-It $R 100).Line | Should -BeExactly ''
		(Read-It $R 100).Line | Should -BeExactly 'last'
		(Read-It $R 100).Line | Should -BeNullOrEmpty
	}
	It 'accepts a line of exactly the limit and refuses one more' {
		(Read-It (New-Reader (('a' * 50) + "`r`n")) 50).Line.Length | Should -Be 50
		{ Read-It (New-Reader (('a' * 51) + "`n")) 50 } | Should -Throw '*Pipe line rejected*'
	}
	It 'refuses an endless line without waiting for its end' {
		{ Read-It (New-Reader ('a' * 1000000)) 256 } | Should -Throw '*Pipe line rejected*'
	}
	It 'keeps a long multi-byte line intact across blocks' {
		$Text = ([string][char]0x20AC + 'x') * 100000
		(Read-It (New-Reader ($Text + "`nnext`n")) 300000).Line | Should -BeExactly $Text
	}
	It 'works on a TextReader without a stream' {
		(Read-It ([System.IO.StringReader]::new("a`nb")) 10).Line | Should -BeExactly 'a'
	}
	It 'times out on a silent peer and carries on with the same read' {
		$Name = 'np019-read-' + [guid]::NewGuid().ToString('N')
		$Server = [System.IO.Pipes.NamedPipeServerStream]::new($Name, 'InOut', 1, 'Byte', 'Asynchronous', 4096, 4096)
		$Client = [System.IO.Pipes.NamedPipeClientStream]::new('.', $Name, 'InOut', 'Asynchronous')
		try
		{
			$Client.Connect(3000)
			$Server.WaitForConnection()
			$Reader = [System.IO.StreamReader]::new($Client)
			$Writer = [System.IO.StreamWriter]::new($Server)
			$Writer.AutoFlush = $true
			$Writer.Write('par')
			$First = Read-It $Reader 100 300
			$First.Completed | Should -BeFalse
			$First.Task | Should -Not -BeNullOrEmpty
			$Writer.Write("tial`nrest`n")
			(Read-It $Reader 100 3000).Line | Should -BeExactly 'partial'
			(Read-It $Reader 100 3000).Line | Should -BeExactly 'rest'
		}
		finally { $Client.Dispose(); $Server.Dispose() }
	}
}

Describe 'Receive-Data size limits' {
	BeforeAll {
		# Frames the given payloads as the client would, and reads them with the given limit.
		function Receive-Line {
			param([string[]]$Payloads, [int]$Max)
			& (Get-Module NamedPipe) {
				param($Payloads, $Max)
				$null = ConvertFrom-Serial -ClearBuffer
				$Text = ($Payloads | ForEach-Object { ConvertTo-PipeFrame -Payload $_ -Direction C -Id 1 -Key $null }) -join [Environment]::NewLine
				$Pi = [ordered]@{ Reader = [System.IO.StringReader]::new($Text + [Environment]::NewLine); InfoDisplay = 0; FrameId = 0; ChunkReadTimeout = 5000; MaxMessageSize = $Max }
				# Later chunks carry the same frame id; the first-line replay check does not apply to them.
				# Error holds a report of everything in $Error, wrapped to the console width: start clean, unwrap after.
				$global:Error.Clear()
				$R = Receive-Data -PipeInfo $Pi
				if ($R.Error) { $R.Error = [string]$R.Error -replace '\s+', ' ' }
				$R
			} $Payloads $Max
		}
		function Get-Chunk { & (Get-Module NamedPipe) { ConvertTo-Serial -Object ('Z' * 5000) -ChunkSize 1000 } }
		function ConvertTo-ChunkLine { param($Chunk) 'JCHUNK:' + ($Chunk | ConvertTo-Json -Compress) }
	}
	It 'accepts a chunked message under the limit' {
		$Lines = @(Get-Chunk | ForEach-Object { ConvertTo-ChunkLine $_ })
		$R = Receive-Line $Lines 100000
		$R.Length | Should -Be 5000
	}
	It 'refuses a single line over the limit' {
		(Receive-Line @(('A' * 3000)) 2000).Error | Should -Match 'message rejected'
		(Receive-Line @(('A' * 20000)) 2000).Error | Should -Match 'Pipe line rejected'
	}
	It 'refuses a declared total over the limit' {
		(Receive-Line @(ConvertTo-ChunkLine (Get-Chunk)[0]) 2000).Error | Should -Match 'message rejected: the transfer declares'
	}
	It 'refuses a declared chunk count over the cap' {
		$Chunk = (Get-Chunk)[0]
		$Chunk.TotalChunks = 100000000
		(Receive-Line @(ConvertTo-ChunkLine $Chunk) 100000).Error | Should -Match 'declares 100000000 chunks'
	}
	It 'refuses a transfer that sends more data than it declared' {
		$Chunks = @(Get-Chunk)
		$Chunks[0].TotalLength = 1500
		$Chunks[1].TotalLength = 1500
		(Receive-Line @((ConvertTo-ChunkLine $Chunks[0]), (ConvertTo-ChunkLine $Chunks[1])) 100000).Error | Should -Match 'more chunks or data than it declared'
	}
}

Describe 'MaxMessageSize option' {
	It 'defaults to 256 M characters and is carried to both ends' {
		$R = InModuleScope NamedPipe {
			$S = Set-ObjectParameterSet -Server -Dataset 'ServerClientParams' -MyParameters ([pscustomobject]@{})
			$C = Set-ObjectParameterSet -Client -Dataset 'ServerClientParams' -MyParameters $S
			$T = Set-ObjectParameterSet -Server -Dataset 'ServerClientParams' -MyParameters ([pscustomobject]@{ MaxMessageSize = 5000 })
			@($S.MaxMessageSize, $C.MaxMessageSize, $T.MaxMessageSize)
		}
		$R[0] | Should -Be 268435456
		$R[1] | Should -Be 268435456
		$R[2] | Should -Be 5000
	}
}

Describe 'Live server: planted module copy and size limits' -Tag 'Integration' {
	BeforeAll {
		$Plant = Join-Path $Script:Root 'plant'
		$Script:Marker = Join-Path $Script:Root 'planted-ran.txt'
		$null = New-TestModule $Plant 'NamedPipe' '0.22' -Body "Set-Content -LiteralPath '$($Script:Marker)' -Value 'ran'"
		$null = New-TestModule $Plant 'NPLive' '1.0' -Body 'function Get-NPLiveAnswer { 42 }' -Required "@{ ModuleName = 'NamedPipe'; RequiredVersion = '0.22' }"
		$env:PSModulePath = $Plant + ';' + $Script:SavedModulePath
		$Script:Live = $false
		try
		{
			$Session = Start-PipeSession -MyParameters ([ordered]@{}) -Options @{ WindowStyle = 'Minimized'; MaxMessageSize = 200000; ModuleToLoad = @{ Name = 'NPLive'; Version = '1.0' } }
			$Script:Srp = $Session.SendRequestParams
			$Script:Live = $true
		}
		catch { Write-Warning ('live server not started: {0}' -f $_.Exception.Message) }
		function Invoke-Live { param([string]$Command) $Script:Srp.DataObject = $Command | Send-Request @Script:Srp; $Script:Srp.DataObject }
	}
	AfterAll {
		$env:PSModulePath = $Script:SavedModulePath
		if ($Script:Live)
		{
			try { $Script:Srp.Type = 'ExitPipe'; $null = $null | Send-Request @Script:Srp }
			catch { Write-Warning ('live server exit request failed: {0}' -f $_.Exception.Message) }
		}
	}
	It 'loads the consumer by path and never the planted NamedPipe copy' {
		$Script:Live | Should -BeTrue
		(Invoke-Live 'Get-NPLiveAnswer').Result | Should -Be 42
		$Loaded = (Invoke-Live '(Get-Module NamedPipe | ForEach-Object ModuleBase) -join ";"').Result
		$Loaded | Should -Be $Script:ModulePath
		Test-Path -LiteralPath $Script:Marker | Should -BeFalse
	}
	It 'still passes a large chunked result under the limit' {
		$R = Invoke-Live '"y" * 60000'
		$R.Error | Should -BeNullOrEmpty
		([string]$R.Result).Length | Should -Be 60000
	}
	It 'answers with an error instead of a result over the limit, and stays usable' {
		(Invoke-Live '"y" * 400000').Error | Should -Match 'over the MaxMessageSize limit'
		(Invoke-Live 'Get-NPLiveAnswer').Result | Should -Be 42
	}
	It 'does not send a request over the limit, and stays usable' {
		(Invoke-Live ('#' + ('z' * 400000))).Error | Should -Match 'over the MaxMessageSize limit'
		(Invoke-Live 'Get-NPLiveAnswer').Result | Should -Be 42
	}
}

Describe 'Live server: over-long first line' -Tag 'Integration' {
	It 'drops a client whose first line is too long, then admits the real one' {
		$Scp = InModuleScope NamedPipe {
			$Me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
			$S = Set-ObjectParameterSet -Server -Dataset 'ServerClientParams' -MyParameters ([pscustomobject]@{ WindowStyle = 'Minimized'; AccessIdentifier = @("${Me}:Allow:ReadWrite") })
			$S.ExpectedServerPid = [uint32](Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $S -Encoding Utf8))
			$S
		}
		$ServerProcess = Get-Process -Id $Scp.ExpectedServerPid
		try
		{
			$Bad = [System.IO.Pipes.NamedPipeClientStream]::new('.', $Scp.PipeName, 'InOut', 'Asynchronous')
			try
			{
				$Bad.Connect(30000)
				$Writer = [System.IO.StreamWriter]::new($Bad)
				try { $null = $Writer.WriteLineAsync('n' * 100000).Wait(5000); $null = $Writer.FlushAsync().Wait(5000) }
				catch { $null = $_ }
				# The server disconnects, so the read ends with nothing.
				$Read = [System.IO.StreamReader]::new($Bad).ReadLineAsync()
				try { $Read.Wait(10000) | Should -BeTrue; $Read.Result | Should -BeNullOrEmpty }
				catch [System.AggregateException] { $null = $_ }
			}
			finally { $Bad.Dispose() }
			$PipeInfo = InModuleScope NamedPipe -Parameters @{ S = $Scp } {
				$C = Set-ObjectParameterSet -Client -Dataset 'ServerClientParams' -MyParameters $S
				Start-PipeServerOrClient -SerialData (ConvertTo-Serial -Object $C -Encoding Utf8)
			}
			$PipeInfo.Error | Should -BeNullOrEmpty
			$PipeInfo.Pipe.IsConnected | Should -BeTrue
			$PipeInfo.Pipe.Dispose()
		}
		finally
		{
			if (-not $ServerProcess.WaitForExit(15000)) { Stop-Process -Id $ServerProcess.Id -Force -ErrorAction SilentlyContinue }
		}
	}
}

# The elevated branch of the bootstrap cannot run without elevation, so a copy of the module has that one test forced on.
# Must stay last: it replaces the loaded module.
Describe 'Live server: elevated branch of the bootstrap (forced in a copy)' -Tag 'Integration' {
	BeforeAll {
		$Copy = Join-Path $Script:Root 'forced\NamedPipe\0.22'
		$null = New-Item -ItemType Directory -Path $Copy -Force
		Get-ChildItem -LiteralPath $Script:ModulePath -Exclude '.git', 'Tests', 'Examples' | Copy-Item -Destination $Copy -Recurse -Force
		$Script:ServerFile = Join-Path $Copy 'FunctionsWindows\Start-PipeServerOrClient.ps1'
		$Text = [System.IO.File]::ReadAllText($Script:ServerFile)
		$Forced = $Text -replace '(?m)^(\s*)\$Private:Elevated = \(\[Security.*$', '$1$$Private:Elevated = $$true'
		$Script:Patched = $Forced -cne $Text
		# The copy sits in a user-writable temp folder, which the own-folder check would (rightly) refuse; its own tests are below.
		$Forced = $Forced.Replace('@(& $Private:CheckFolder ([IO.Path]::GetDirectoryName($PSScriptRoot)))', '@()')
		# The machine-wide registry switch is read from HKLM, which a test cannot set: the copy treats it as set (the real read is covered by a source check in Review022.Tests.ps1).
		$Forced = $Forced.Replace('([Microsoft.Win32.Registry]::GetValue(''HKEY_LOCAL_MACHINE\SOFTWARE\NamedPipe'', ''AllowUntrustedModulePath'', 0) -eq 1)', '$true')
		[System.IO.File]::WriteAllText($Script:ServerFile, $Forced, [System.Text.UTF8Encoding]::new($true))
		Remove-Module -Name NamedPipe -Force
		Import-Module (Join-Path $Copy 'NamedPipe.psd1') -Force
		$Script:UserPath = Join-Path $Script:Root 'forced-userpath'
		$null = New-Item -ItemType Directory -Path $Script:UserPath -Force
		$Script:Consumer = New-TestModule (Join-Path $Script:Root 'forced-consumer') 'NPForced' '1.0' -Body ("Set-Content -LiteralPath '$($Script:Root)\forced-imported.txt' -Value 'yes'`nfunction Get-NPForced { 7 }")
		function Start-Forced {
			[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that starts or ends its own throwaway session.')]
			param([hashtable]$Extra = @{})
			$Opts = @{ WindowStyle = 'Minimized'; ClientConnectTimeout = 20000 }
			foreach ($Key in $Extra.Keys) { $Opts[$Key] = $Extra[$Key] }
			Start-PipeSession -MyParameters ([ordered]@{}) -Options $Opts
		}
		function Invoke-Forced {
			param($Session, [string]$Command)
			$Srp = $Session.SendRequestParams
			$Srp.DataObject = $Command | Send-Request @Srp
			$Srp.DataObject.Result
		}
		function Stop-Forced { [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper that starts or ends its own throwaway session.')] param($Session) $Srp = $Session.SendRequestParams; $Srp.Type = 'ExitPipe'; $null = $null | Send-Request @Srp }
	}
	AfterAll {
		$env:PSModulePath = $Script:SavedModulePath
		Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
		Import-Module $Script:Manifest -Force
	}
	It 'keeps only admin-only PSModulePath entries in the server' {
		$Script:Patched | Should -BeTrue
		$env:PSModulePath = $Script:UserPath + ';' + $Script:SavedModulePath
		$Session = Start-Forced
		try
		{
			$Inside = [string](Invoke-Forced $Session '$env:PSModulePath')
			$Inside | Should -Not -BeLike '*forced-userpath*'
			$Inside | Should -BeLike ('*' + (Join-Path $env:ProgramFiles '') + '*')
			Invoke-Forced $Session '(Get-Command Get-ChildItem).ModuleName' | Should -Be 'Microsoft.PowerShell.Management'
		}
		finally { Stop-Forced $Session }
	}
	It 'keeps the CurrentUser module path out of every request, also after one that opened a runspace' {
		$UserModules = [Environment]::GetFolderPath('MyDocuments')
		$env:PSModulePath = $Script:SavedModulePath
		$Session = Start-Forced
		try
		{
			$Count = "@(`$env:PSModulePath -split ';' | Where-Object { `$_ -like '$UserModules*' }).Count"
			Invoke-Forced $Session $Count | Should -Be 0
			$null = Invoke-Forced $Session '$r = [RunspaceFactory]::CreateRunspace(); $r.Open(); $r.Dispose(); 1'
			Invoke-Forced $Session $Count | Should -Be 0
		}
		finally { Stop-Forced $Session }
	}
	It 'keeps the PSModulePath and loads the consumer with the override' {
		$env:PSModulePath = $Script:UserPath + ';' + $Script:SavedModulePath
		$Session = Start-Forced @{ AllowUntrustedModulePath = $true; ModuleToLoad = @{ Name = 'NPForced'; Version = '1.0'; Path = $Script:Consumer } }
		try
		{
			[string](Invoke-Forced $Session '$env:PSModulePath') | Should -BeLike '*forced-userpath*'
			Invoke-Forced $Session 'Get-NPForced' | Should -Be 7
		}
		finally { Stop-Forced $Session }
	}
	It 'does not import a consumer from a user-writable folder (second check, in the server)' {
		$env:PSModulePath = $Script:SavedModulePath
		$Marker = Join-Path $Script:Root 'forced-imported.txt'
		# Written by the override case above; the same start without the override must not run the module.
		Remove-Item -LiteralPath $Marker -Force -ErrorAction SilentlyContinue
		{ Start-Forced @{ ClientConnectTimeout = 6000; ModuleToLoad = @{ Name = 'NPForced'; Version = '1.0'; Path = $Script:Consumer } } } | Should -Throw
		Test-Path -LiteralPath $Marker | Should -BeFalse
	}
}

# Same forced copy, but with the own-folder check left in: the copy is in a user-writable folder, so the server must refuse it
# unless the override switch is given. Must stay last: it replaces the loaded module.
Describe 'Live server: own-folder check in the elevated bootstrap (forced in a copy)' -Tag 'Integration' {
	BeforeAll {
		$Copy = Join-Path $Script:Root 'forced-own\NamedPipe\0.22'
		$null = New-Item -ItemType Directory -Path $Copy -Force
		Get-ChildItem -LiteralPath $Script:ModulePath -Exclude '.git', 'Tests', 'Examples' | Copy-Item -Destination $Copy -Recurse -Force
		$ServerFile = Join-Path $Copy 'FunctionsWindows\Start-PipeServerOrClient.ps1'
		$Text = [System.IO.File]::ReadAllText($ServerFile)
		$Forced = $Text -replace '(?m)^(\s*)\$Private:Elevated = \(\[Security.*$', '$1$$Private:Elevated = $$true'
		$Script:PatchedOwn = $Forced -cne $Text
		# The machine-wide registry switch is read from HKLM, which a test cannot set: the copy treats it as set (the real read is covered by a source check in Review022.Tests.ps1).
		$Forced = $Forced.Replace('([Microsoft.Win32.Registry]::GetValue(''HKEY_LOCAL_MACHINE\SOFTWARE\NamedPipe'', ''AllowUntrustedModulePath'', 0) -eq 1)', '$true')
		[System.IO.File]::WriteAllText($ServerFile, $Forced, [System.Text.UTF8Encoding]::new($true))
		Remove-Module -Name NamedPipe -Force
		Import-Module (Join-Path $Copy 'NamedPipe.psd1') -Force
	}
	AfterAll {
		$env:PSModulePath = $Script:SavedModulePath
		Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
		Import-Module $Script:Manifest -Force
	}
	It 'refuses to start the server from a user-writable NamedPipe folder' {
		$Script:PatchedOwn | Should -BeTrue
		{ Start-PipeSession -MyParameters ([ordered]@{}) -Options @{ WindowStyle = 'Minimized'; ClientConnectTimeout = 6000 } } | Should -Throw
	}
	It 'starts it with the override switch' {
		$Session = Start-PipeSession -MyParameters ([ordered]@{}) -Options @{ WindowStyle = 'Minimized'; ClientConnectTimeout = 20000; AllowUntrustedModulePath = $true }
		try { $Srp = $Session.SendRequestParams; $Srp.DataObject = '1 + 1' | Send-Request @Srp; $Srp.DataObject.Result | Should -Be 2 }
		finally { $Srp = $Session.SendRequestParams; $Srp.Type = 'ExitPipe'; $null = $null | Send-Request @Srp }
	}
}
