# In the following tables defining variables:
#
# Option can be one of the following: AllScope, Private, Constant, ReadOnly, None
# Scope  can be one of the following: Global, Local, Script , Using, Workflow
# See Microsoft documentation for full descriptions.
#
# To use the regular expressions below:
#
# Does the item your testing match the expresion:
#
# if (($RegexComment.Match($Item).Success)){'It is a comment'}else{'It is not a comment'}
#
# To get the item itself use the name defined in the expression:
#
# $Result = $RegexFile.Match($Item)
# $Length = $Result.Groups['file'].length - will return the length of the 'file' group
# $Entry = $Result.Groups['file'].value - will return the value of the 'file' group
#
# Alternativly you can use:
#
# If ($Item -match $RegexFile)
# {$matches['file']} # to display the item if a match is found
#
# Both ways return different attributes it depends how you want to use the results
#
# NOTE: To get the captured group information the name is case sensitive.
#'file' is OK but 'File' is not!
#
# Add variables that you can use later in the 'MyConstantVars' hash table
#
# Variables defined in the 'MyOtherVars' hashtable can make use of the variables defined above
# in the 'MyConstantVars' or 'MyReadOnlyVars' hashtable
#
# NOTE: If any variables are defined in 'MyConstantVars' you will not be able to force a
# reload of the module, you will have to start a new PowerShell session.
#
# The option on the constant Variables is read only to make testing easier
#
#$MyVars = [Ordered]@{
#}
#Publish-Variable -Variables $MyVars
#$MyVars = @{
#}
#Publish-Variable -Variables $MyVars
$MyVars = [Ordered]@{
	N03OtherVars = @{
		StrError              = @{
			Value  = 'Error'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrResult             = @{
			Value  = 'Result'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrType               = @{
			Value  = 'Type'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrRequest            = @{
			Value  = 'Request'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrLastRequest        = @{
			Value  = 'LastRequest'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrScriptBlock        = @{
			Value  = 'ScriptBlock'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrSecurity           = @{
			Value  = 'Security'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrExitPipe           = @{
			Value  = 'ExitPipe'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrDisconnect         = @{
			Value  = 'Disconnect'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module - client sends to disconnect cleanly while server re-listens'
		}
		StrHandoff            = @{
			Value  = 'Handoff'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.13 PID hand-off: request type the authenticated client sends to ARM the server with the next connection PID (PID in $StrRequest)'
		}
		StrFunctionCall       = @{
			Value  = 'FunctionCall'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.20: request type. The request text is the NAME of a function exported by the consumer module and Parameters is a hashtable of data; the server splats it into that function and parses nothing.'
		}
		StrHandinMarker       = @{
			Value  = 'HANDIN'
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.13 PID hand-off: first-line marker a reconnecting terminal sends (instead of the nonce) to claim a hand-off'
		}
		StrHandin             = @{
			Value  = 'Handin'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.13 PID hand-off: client option - do a HANDIN (send marker, receive the nonce) instead of presenting a nonce'
		}
		StrServer             = @{
			Value  = 'Server'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrServerUser         = @{
			Value  = 'ServerUser'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrServerPID          = @{
			Value  = 'ServerPID'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrClient             = @{
			Value  = 'Client'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrClientUser         = @{
			Value  = 'ClientUser'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrClientPID          = @{
			Value  = 'ClientPID'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrFromServerOrClient = @{
			Value  = 'FromServerOrClient'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrWait               = @{
			Value  = 'Wait'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrParameters         = @{
			Value  = 'Parameters'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrLastParameters     = @{
			Value  = 'LastParameters'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrData               = @{
			Value  = 'Data'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrLastData           = @{
			Value  = 'LastData'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrQuery              = @{
			Value  = 'Query'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'RESERVED - server->client needs-input/question payload; null in normal flow. See IMPLEMENTATION_GUIDE.md (Query field). No runtime behaviour yet.'
		}
		StrAction             = @{
			Value  = 'Action'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrInfoDisplay        = @{
			Value  = 'InfoDisplay'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		InfoDisplayBitProgress = @{
			Value  = [Int]1
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'InfoDisplay bitmask bit 1: [Server] Executing echo in Get-SBResult'
		}
		InfoDisplayBitVerbose  = @{
			Value  = [Int]2
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'InfoDisplay bitmask bit 2: Show-VerboseData dumps'
		}
		InfoDisplayBitDebug    = @{
			Value  = [Int]4
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'InfoDisplay bitmask bit 4: Debug Write-Host in Send-Data/Receive-Data'
		}
		InfoDisplayBitKeepLog  = @{
			Value  = [Int]8
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'InfoDisplay bitmask bit 8: keep the server diagnostics log on a CLEAN exit (failures log regardless). See Save-ServerLog.'
		}
		StrAdminRequired      = @{
			Value  = 'AdminRequired'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrNoExitOnError      = @{
			Value  = 'NoExitOnError'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrAccessIdentifier   = @{
			Value  = 'AccessIdentifier'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrWindowStyle        = @{
			Value  = 'WindowStyle'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrSpawned            = @{
			Value  = 'Spawned'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrMyOptions          = @{
			Value  = 'MyOptions'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module'
		}
		StrPipeParams         = @{
			Value  = 'PipeParams'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrPipeName           = @{
			Value  = 'PipeName'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrPipeInfo           = @{
			Value  = 'PipeInfo'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrPipe               = @{
			Value  = 'Pipe'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrName               = @{
			Value  = 'Name'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrVersion               = @{
			Value  = 'Version'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams and Start-ServerOrClient.ps1'
		}
		StrReader             = @{
			Value  = 'Reader'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrWriter             = @{
			Value  = 'Writer'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrDataObject         = @{
			Value  = 'DataObject'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrServerClientParams = @{
			Value  = 'ServerClientParams'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrSendRequestParams  = @{
			Value  = 'SendRequestParams'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in Set-objectParams'
		}
		StrChunkSize          = @{
			Value  = 'ChunkSize'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module for chunked transfers'
		}
		StrDepth              = @{
			Value  = 'Depth'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module for serialization depth'
		}
		StrServerWaitTimeout              = @{
			Value  = 'ServerWaitTimeout'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module for server wait timeout (seconds)'
		}
		StrClientConnectTimeout              = @{
			Value  = 'ClientConnectTimeout'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Used in NamedPipe module for client connect timeout (milliseconds)'
		}
		StrChunkReadTimeout                  = @{
			Value  = 'ChunkReadTimeout'
			Scope  = $VSScript
			Option = $VONone
			Use    = '2026-09-10: how long Receive-Data waits for the NEXT chunk of an ALREADY-STARTED chunked transfer (milliseconds) - NOT the first read, which stays unbounded (a slow server-side operation, or a server idling between requests, is not an anomaly). A stall between chunks IS one - the sender already started streaming, so a gap means it broke mid-transfer.'
		}
		StrModuleToLoad                      = @{
			Value  = 'ModuleToLoad'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Hashtable with Name/Version of module to import in spawned server'
		}
		StrAllowUntrustedModulePath          = @{
			Value  = 'AllowUntrustedModulePath'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.19: option, default $false. An elevated server otherwise refuses to load NamedPipe or the consumer module from a folder that is not admin-only. $true (development / synced folder only) warns instead.'
		}
		StrMaxMessageSize                    = @{
			Value  = 'MaxMessageSize'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.19: option and PipeInfo key: longest serialized message (characters) accepted or sent, whether in one line or in chunks.'
		}
		DefaultMaxMessageSize                = @{
			Value  = [Int]268435456
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.19: MaxMessageSize when none is given (256 M characters).'
		}
		MaxPipeChunkCount                    = @{
			Value  = [Int]262144
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.19: most chunks one transfer may declare.'
		}
		PipeFrameOverhead                    = @{
			Value  = [Int]4096
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.19: allowance on top of MaxMessageSize for the frame header and chunk wrapper of one line.'
		}
		PreAuthLineLimit                     = @{
			Value  = [Int]256
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.19: longest first line (nonce or hand-in marker) read before a connection is authenticated.'
		}
		HealthLineLimit                      = @{
			Value  = [Int]1024
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = '0.19: longest health-pipe command or reply line.'
		}
		StrRedactPattern                     = @{
			Value  = 'RedactPattern'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Hashtable with Option/Pattern/Command for [Server] Executing: display redaction'
		}
		StrRedactPotentialSecrets            = @{
			Value  = 'RedactPotentialSecrets'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.15: gates Get-SBResult''s built-in base64 structural check (console echo + trace log). Default $true when unset - see USERGUIDE.md for the full reasoning. Distinct from RedactPattern''s bit-2/bit-4 consumer-supplied pattern/command, which stay independently opt-in.'
		}
		StrRequestPolicy                     = @{
			Value  = 'RequestPolicy'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Hashtable AllowedCommands/AllowComputedArguments - server-side AST request allowlist (0.10)'
		}
		StrNonce                             = @{
			Value  = 'Nonce'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Capability nonce (0.11 hardening 4.2): client presents it as the first line; server admits only a matching connection. Survives the different-PID hand-off (PID is NOT used to gate).'
		}
		StrNonceViaPipe                      = @{
			Value  = 'NonceViaPipe'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.18: option. Unset = automatic: when the server is started ELEVATED the nonce is not placed on its command line; the server adopts it from the first connection whose kernel-reported PID is the PID of the process that started it. $true forces that for every server; $false keeps the nonce on the command line.'
		}
		StrVerifyServerPid                   = @{
			Value  = 'VerifyServerPid'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.18: option, default $true. The client checks, before sending the nonce or a command token, that the pipe is served by the process Start-PipeSession started, and refuses otherwise. $false only to diagnose a reported mismatch.'
		}
		StrExpectedServerPid                 = @{
			Value  = 'ExpectedServerPid'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.18: ServerClientParams key (client side): PID of the server process this session started; the client refuses to talk to a pipe served by another process.'
		}
		StrExpectedClientPid                 = @{
			Value  = 'ExpectedClientPid'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.18: spawn-time ServerClientParams key (server side): PID of the process that started the server; with NonceViaPipe the first connection is admitted only from this PID.'
		}
		StrVerifiedServerPid                 = @{
			Value  = 'VerifiedServerPid'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.18: PipeInfo key (client side): kernel-reported PID of the verified pipe server; the health-pipe command helper checks that the health pipe is served by the same process before sending a command token.'
		}
		StrReadTimeoutMs                     = @{
			Value  = 'ReadTimeoutMs'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: PipeInfo key, set by Send-Request for one call: inactivity timeout (ms) for the NEXT message from the server; every message (progress included) restarts it. 0/absent = unbounded (the historic behaviour).'
		}
		StrDeadlineTicks                     = @{
			Value  = 'DeadlineTicks'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: PipeInfo key, set by Send-Request for one call: absolute UTC deadline (DateTime ticks) for the whole request; progress does NOT extend it. 0/absent = none.'
		}
		StrTimedOut                          = @{
			Value  = 'TimedOut'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: on PipeInfo, set by Receive-Data when a timed read expired (Inactivity or MaxRuntime); on a DataObject, set by Send-Request when a request was abandoned (CancelNotHonoured or ServerKilled).'
		}
		StrPendingRead                       = @{
			Value  = 'PendingRead'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: PipeInfo key holding the ReadLineAsync task left outstanding when a timed read expired, so the response to the abandoned request is picked up by the next Receive-Data instead of being lost or read twice.'
		}
		StrFrameSeq                          = @{
			Value  = 'FrameSeq'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.17: PipeInfo key, client side: counter used to give each request a frame id (Send-Data).'
		}
		StrFrameId                           = @{
			Value  = 'FrameId'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.17: PipeInfo key: frame id of the last frame Receive-Data accepted. The server answers a request with this id (Send-Data).'
		}
		StrFrameKey                          = @{
			Value  = 'FrameKey'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.17: PipeInfo key: the frame MAC key (64 hex), derived one-way from the capability nonce by Get-PipeFrameKey on both ends. Absent when the session has no nonce (unkeyed SHA-256 framing).'
		}
		StrExpectFrameId                     = @{
			Value  = 'ExpectFrameId'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.17: PipeInfo key, client side: frame id the next response must carry. Receive-Data rejects a frame with any other id (a stale or misattributed response). Absent on the server, which does not check.'
		}
		StrWaitSeconds                       = @{
			Value  = 'WaitSeconds'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: with Wait set, seconds the server window stays open after the pipe exits or the server crashes (a keypress ends it early). Default 300, clamped to 1..3600. Replaces the unbounded Pause, which also made -NonInteractive impossible.'
		}
		StrCommandToken                      = @{
			Value  = 'CommandToken'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: PipeInfo key holding the health-pipe COMMAND token (STATUS/CANCEL/KILL), derived one-way from the capability nonce by Get-PipeCommandToken. Deliberately NOT the nonce itself: a leaked token can cancel or kill the server but cannot connect to the data pipe and run code.'
		}
		StrCancelled                         = @{
			Value  = 'Cancelled'
			Scope  = $VSScript
			Option = $VONone
			Use    = '0.16: DataObject key set to $true by the server when a request was stopped by a CANCEL command or client timeout; DataObject.Error then carries the explanation.'
		}
		StrLogRetentionDays                  = @{
			Value  = 'LogRetentionDays'
			Scope  = $VSScript
			Option = $VONone
			Use    = 'Server diagnostics-log retention in days (0.11 hardening 4.5): prune server-*.log older than this at server startup. 0 = keep forever; default 14. Pass via Start-PipeSession -Options.'
		}
		RedactBitBuiltIn                     = @{
			Value  = [Int]1
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'RedactPattern bitmask bit 1: built-in generic long Base64/hex redaction'
		}
		RedactBitPattern                     = @{
			Value  = [Int]2
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'RedactPattern bitmask bit 2: consumer-supplied regex Pattern'
		}
		RedactBitCommand                     = @{
			Value  = [Int]4
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'RedactPattern bitmask bit 4: consumer ScriptBlock Command (ignored since 0.22; the server never runs it)'
		}
	}
}
Publish-Variable -Variables $MyVars
$MyVars = @{
	N09Finalise = @{
		DefineVariablesPipe = @{
			Value  = $True
			Scope  = $VSScript
			Option = $VOReadOnly
			Use    = 'Set-Window'
		}
	}
}
Publish-Variable -Variables $MyVars
