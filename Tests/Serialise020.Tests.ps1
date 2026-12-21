#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
    .SYNOPSIS
    Pester tests for 0.20: a session stays small when it is serialised, and a failed send is recorded in the catch audit.

    .DESCRIPTION
    Imports the SOURCE tree. Nothing elevates and no server process is started: the pipe is an in-process pair.
    Write-MyCatchAudit is mocked so nothing reaches the real catch-audit folders.

    Run with: Invoke-Pester -Path .\Serialise020.Tests.ps1 -Output Detailed
#>

BeforeAll {
	$Script:ModulePath = Split-Path -Parent $PSScriptRoot
	Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
	Import-Module (Join-Path $Script:ModulePath 'NamedPipe.psd1') -Force
}

AfterAll {
	Remove-Module NamedPipe -Force -ErrorAction SilentlyContinue
}

Describe 'Read-PipeLine keeps its state out of the reader' {
	BeforeAll {
		Mock Write-MyCatchAudit { } -ModuleName NamedPipe
		$Script:Name = 'np020-' + [guid]::NewGuid().ToString('N')
		$Script:Server = [System.IO.Pipes.NamedPipeServerStream]::new($Script:Name, 'InOut', 1, 'Byte', 'Asynchronous', 65536, 65536)
		$Accept = $Script:Server.WaitForConnectionAsync()
		$Script:Client = [System.IO.Pipes.NamedPipeClientStream]::new('.', $Script:Name, 'InOut', 'Asynchronous')
		$Script:Client.Connect(5000)
		$null = $Accept.Wait(5000)
		$Script:Writer = [System.IO.StreamWriter]::new($Script:Server)
		$Script:Reader = [System.IO.StreamReader]::new($Script:Client)
		$Script:Writer.Write("first`nsecond`n")
		$Script:Writer.Flush()
	}
	AfterAll {
		foreach ($O in $Script:Reader, $Script:Writer, $Script:Client, $Script:Server) { try { $O.Dispose() } catch { $null = $_ } }
	}
	It 'still returns the lines in order, carrying the rest of a block over to the next call' {
		$A = & (Get-Module NamedPipe) { param($r) Read-PipeLine -Reader $r -MaxLength 100 -TimeoutMs 5000 } $Script:Reader
		$B = & (Get-Module NamedPipe) { param($r) Read-PipeLine -Reader $r -MaxLength 100 -TimeoutMs 5000 } $Script:Reader
		$A.Line | Should -Be 'first'
		$B.Line | Should -Be 'second'
	}
	It 'adds no property to the reader' {
		$Script:Reader.PSObject.Properties['PipeLineState'] | Should -BeNullOrEmpty
		@($Script:Reader.PSObject.Properties | Where-Object { $_ -is [System.Management.Automation.PSNoteProperty] }).Count | Should -Be 0
	}
	It 'leaves a session that holds the reader small enough to pass as one -SerialData string' {
		# Disposed first, as a session is when it is re-serialised for a reconnect (a live reader would block the serialiser).
		$Script:Reader.Dispose()
		$Session = [ordered]@{ PipeInfo = [ordered]@{ Name = 'x'; Reader = $Script:Reader } }
		$Text = ConvertTo-Serial -Object $Session
		$Text | Should -BeOfType [string]
		$Text.Length | Should -BeLessThan 32768
	}
}

Describe 'Send-Data records a failed send in the catch audit' {
	BeforeAll {
		function Invoke-BrokenSend {
			& (Get-Module NamedPipe) {
				$Pi = Set-ObjectParameterSet -Dataset $StrPipeInfo -MyParameters @{}
				$Dead = [System.IO.StreamWriter]::new([System.IO.MemoryStream]::new())
				$Dead.Dispose()
				$Pi.$StrWriter = $Dead
				$Pi.$StrFrameKey = [Convert]::ToBase64String([byte[]](1..32))
				$Pi.$StrChunkSize = 32768
				$Pi.$StrDepth = 2
				$Do = Set-ObjectParameterSet -Dataset $StrDataObject -MyParameters @{}
				$Do.$StrRequest = 'Get-Date'
				Send-Data -DataObject $Do -PipeInfo $Pi
			}
		}
	}
	Context 'with the audit function mocked' {
		BeforeAll { Mock Write-MyCatchAudit { } -ModuleName NamedPipe }
		It 'audits a write to a closed pipe writer and still returns the error in .Error' {
			$R = Invoke-BrokenSend
			$R.Error | Should -Not -BeNullOrEmpty
			Should -Invoke Write-MyCatchAudit -ModuleName NamedPipe -Times 1 -ParameterFilter { $Source -like 'Send-Data:*' }
		}
	}
	Context 'with the real audit function, into a throwaway ProgramData' {
		BeforeAll {
			$Script:SavedProgramData = $env:ProgramData
			$Script:AuditRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('np020a-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
			$null = New-Item -ItemType Directory -Path $Script:AuditRoot -Force
			$env:ProgramData = $Script:AuditRoot
		}
		AfterAll {
			$env:ProgramData = $Script:SavedProgramData
			Remove-Item -LiteralPath $Script:AuditRoot -Recurse -Force -ErrorAction SilentlyContinue
		}
		It 'writes the entry under the redirected folder and never under the real one' {
			$R = Invoke-BrokenSend
			$R.Error | Should -Not -BeNullOrEmpty
			$Found = @(Get-ChildItem -LiteralPath $Script:AuditRoot -Recurse -File -ErrorAction SilentlyContinue | Select-String -Pattern 'Send-Data: sending the request failed' -SimpleMatch)
			$Found.Count | Should -BeGreaterThan 0
			$env:ProgramData | Should -Be $Script:AuditRoot
		}
	}
}