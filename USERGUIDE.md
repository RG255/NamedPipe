# NamedPipe Module v0.22 - User Guide

For a short, practical guide to the session patterns and pitfalls when calling NamedPipe from your own scripts, see
[Docs/UsingFromScripts.md](Docs/UsingFromScripts.md). This guide is the full reference.

<!-- CONTRIBUTOR NOTE: Do NOT use em-dashes in this file. Use a regular hyphen (-) only.
     Em-dashes cause PowerShell parser errors in string literals and may be silently
     corrupted by some editors. -->

## Overview

The NamedPipe module provides Inter-Process Communication (IPC) between PowerShell processes using Windows Named Pipes. It allows a client process to send commands to a server process running in a separate window, optionally with elevated (Administrator) privileges.

**Key features:**
- Execute PowerShell commands on a separate process (including elevated/admin)
- **Session management** - `Start-PipeSession`, `Test-PipeSession`, `Stop-PipeSession` replace boilerplate
- Automatic chunking for large data transfers (default 32KB chunks)
- Configurable serialization depth for complex objects
- SHA-256 checksum verification for chunked data integrity
- **Authenticated integrity frame on every pipe line (0.17)** - id, length and payload covered by an HMAC keyed from the session nonce, verified at both ends; replays refused
- **Direction-marked frames, server-process check and nonce handover (0.18)** - a request frame is never accepted as a response; the client confirms the pipe is served by the process it started before sending the nonce; an elevated server takes the nonce over the pipe; a request policy can run in Audit mode first
- **Safer loading, identities and limits (0.19)** - an elevated server loads only from administrator-only folders, by full path; access identities are resolved by their full name; pipe lines and messages have a size limit
- **Server-side request policy, function-call requests and learn mode (0.20)** - the elevated server reads `RequestPolicy.psd1` from the consumer's administrator-only folder (a client can only tighten it); a built-in never-allow list; requests that carry only a function name and data; learn mode and a scanning tool to build the allowlist; refusals logged. See "Writing a request policy for your own module"
- **Review fixes and fail-closed option (0.22)** - provider-qualified variables and a trailing `&` refused in script text; longer never-allow list; the server no longer runs a consumer ScriptBlock from `RedactPattern`; `AllowUntrustedModulePath` needs a machine-wide registry value; co-consumers cannot shadow the primary; `RequirePolicyFile = $true` refuses everything when no policy file exists. See "What's New in v0.22" and "Security"
- **Co-consumer sessions (0.21)** - the consumer's `RequestPolicy.psd1` can name other modules (`CoConsumers`) that one elevated session also serves, each only under its own policy file; new events 4520-4521; `Get-PipeRequestStatus -Policy`. See "Co-consumers"
- Built-in debug output at multiple verbosity levels
- **FunctionExportTable** - internal functions are no longer exported by default
- **Consumer module tracking** - spawned server automatically imports consumer modules
- Cross-version support (PowerShell 5.1 and PowerShell 7+)

**Self-contained:** All required functions (ConvertTo-Serial, ConvertFrom-Serial, Get-MyError, Show-VerboseData, etc.) are included within the NamedPipe module itself - no external dependencies.

### What's New in v0.4

| Feature | Description |
|---------|-------------|
| `Start-PipeSession` | Replaces ~20 lines of boilerplate setup with a single call |
| `Test-PipeSession` | Non-disruptive pipe health check (returns `$true`/`$false`) |
| `Stop-PipeSession` | Sends ExitPipe + disposes Writer/Reader in one call |
| `FunctionExportTable` | Internal functions (Send-Data, Receive-Data, etc.) are no longer exported |
| `ModuleToLoad` | Spawned server imports consumer module via Options (replaces `$ML`/`$ModuleLoaded`) |
| AccessList default | Defaults to current user only (no Unbound) |
| `InfoDisplayBit*` constants | Named constants for InfoDisplay bitmask bits: `$InfoDisplayBitProgress` (1), `$InfoDisplayBitVerbose` (2), `$InfoDisplayBitDebug` (4) |
| ConvertTo-ParameterSet fix | Empty string parameter values now serialise as `''` instead of nothing, preventing ParseException in dynamically created scriptblocks |

### What's New in v0.5

| Feature | Description |
|---------|-------------|
| `RedactPattern` | Session-level option that scrubs sensitive data from `[Server] Executing:` echo-back before it reaches the client. Bitmask `Option` field: bit 1=built-in (any 40+ char Base64 run), bit 2=consumer regex `Pattern`, bit 4=consumer `Command` ScriptBlock. Bits are applied in order; each step receives the result of the previous. |
| InfoDisplay bitmask | `Get-SBResult` echo-back now gated on bit 1 of InfoDisplay (was `>= 1`). All internal checks use `-band` not `-ge`. |
| `Send-Request` Last* rotation | After each request completes, `Request`/`Parameters`/`Data` are copied to `LastRequest`/`LastParameters`/`LastData` for diagnostics. |

### What's New in v0.6

| Feature | Description |
|---------|-------------|
| Multi-version safety | `Get-Module -Name NamedPipe \| Sort-Object Version -Descending \| Select-Object -First 1` used in spawned server, ensuring the highest loaded version is used when multiple NamedPipe versions are simultaneously in memory (e.g. profile auto-imports 0.4, consumer module imports 0.5). |

### What's New in v0.7

| Feature | Description |
|---------|-------------|
| Health pipe channel | A dedicated `.Health` background pipe is started automatically by `Start-PipeServerOrClient` in the server process. It listens on `PipeName.Health` using `MaxAllowedServerInstances` so concurrent health checks can connect without disrupting the main data pipe. |
| `Test-PipeSession` rewrite | Now performs a two-phase check. Phase 1 (passive): verifies PipeInfo, `Pipe.IsConnected`, Reader, Writer, and `Writer.BaseStream` are all valid. Phase 2 (active): connects to the `.Health` pipe, sends `PING:<nonce>`, and verifies `PONG:<nonce>` is echoed back. A per-call GUID nonce prevents replay attacks. Returns `$false` immediately if Phase 1 fails. |
| Nonce-based liveness | Phase 2 uses `[guid]::NewGuid().ToString('N')` as a per-call challenge. A squatting process cannot pass the check without relaying the exact nonce value, confirming the original server process is alive. |
| `ModuleToLoad.Path` | `ModuleToLoad` now accepts an optional `Path` field containing the full path to the consumer module's `.psd1` file. When present, the spawned server imports by path rather than by name+version. This is required when the module lives on a network or synced-folder drive (`X:\`, etc.) that is not in `$PSModulePath` in the elevated spawned process. |
| Spawn path fix | `Start-PipeServerOrClient` now uses `Get-Module -Name NamedPipe \| Sort-Object Version -Descending \| Select-Object -First 1` to locate its own script file when building the spawned server command line. This replaces the previous `$MyInvocation`-based approach and is robust when multiple NamedPipe versions are simultaneously loaded in the session. |

### What's New in v0.10 (injection hardening)

The mechanism below has shipped in every version since 0.10. It is fully **opt-in per session**: unless you set
`RequestPolicy` yourself, behaviour is IDENTICAL to 0.9. The request policy works exactly as documented, but proving
that an `AllowedCommands` list is complete enough to trust is a much higher bar than it first appears, so adopt it
only where you can test that list thoroughly.

| Feature | Description |
|---------|-------------|
| `RequestPolicy` option (request allowlist) | Session-level option that constrains what the elevated server will execute. When set, every request must pass a **default-deny AST allowlist** BEFORE it runs: only calls to commands in `AllowedCommands`, with literal/variable/array/hashtable arguments, are permitted; everything else (Add-Type, `&`/`.` invocation, Invoke-Expression, `.NET` method/type expressions, in-request function defs, computed/interpolated arguments, and - by default-deny - any construct not on the allow list, e.g. a `LanguageMode` assignment) is rejected. On rejection the server does NOT execute and returns `Error = 'Request blocked by pipe request policy: <reason>'`. **Not set = no enforcement (unchanged from 0.9) unless the consumer ships a server-side `RequestPolicy.psd1` (0.20, see "Writing a request policy for your own module"): the server then runs whatever the authenticated client sends only when neither exists.** |

**Usage:**

```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrAdminRequired = $True
    # Only these commands may run over the pipe; anything else is refused before execution.
    RequestPolicy     = @{
        AllowedCommands        = @('Invoke-VHDAction')   # bare command names, case-insensitive
        AllowComputedArguments = $false                  # $true relaxes interpolated-string args only
    }
}
```

Notes:
- Argument VALUES stay free (paths, sizes, ...); only the command surface and argument *shape* are
  constrained. Values are still escaped by `ConvertTo-ParameterSet`.
- The "ship helper functions inside the scriptblock" pattern is refused under a policy - move that logic
  into a named server function (the dispatch shape, e.g. `Invoke-VHDAction`, which is exactly what passes).
- Strict by default: computed arguments (`$( )`, `-f`, command substitution, interpolated strings) are
  rejected. Set `AllowComputedArguments = $true` to permit interpolated strings only.

#### Auditing a request policy before enforcing it (v0.18+)

Putting `Mode = 'Audit'` in the policy hashtable evaluates the policy exactly as before but **blocks nothing**: a request the policy
would have rejected runs normally, and the server writes one Warning entry to the Application event log (source `NamedPipe`, event id
**4514**) saying that the request was allowed to run only because of Audit mode. The entry names the request id, the first command
and the reasons (for a command outside the list: `command not allowed: 'Name'`); it never contains the request text or any argument
value. A request the policy allows writes nothing.

```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrAdminRequired = $True
    RequestPolicy     = @{
        AllowedCommands = @('Invoke-VHDAction')
        Mode            = 'Audit'      # log what would be refused, refuse nothing
    }
}
```

Run the real workflows, read the 4514 entries, and use the command names in them to build and test the `AllowedCommands` list; then
remove `Mode` to enforce. Absent, or any value other than `Audit` (letter case is ignored), enforces as in every earlier version, so
setting the key can only ever relax a policy that already exists. Audit mode is a measuring tool, not protection: while it is on,
the elevated server runs whatever the client sends.

### What's New in v0.11 (transport hardening)

v0.11 adds a second, automatic layer of protection to the pipe itself. Unlike the `RequestPolicy` option
above, it needs **no configuration** - it is always on - and it does not change how you use the module.

| Feature | Description |
|---------|-------------|
| Pipe integrity label | The data pipe is tagged with a Windows "Medium integrity" label the moment it is created, so a **low-integrity** process (see below) cannot connect to it at all - the operating system refuses the connection before any request is even sent. Normal apps are unaffected. Applied automatically; if it cannot be applied for any reason the pipe still works (the label is a bonus layer, never a blocker). |
| No "Interactive" access widening | The pipe is granted only to your exact user account, never to the broad "any interactive user" identity. |
| Capability nonce | Each session gets a one-time secret. The genuine client presents it the instant it connects; the server admits only a connection that shows the right secret and quietly drops any that does not. Automatic - you never see or handle it. |

#### Understanding integrity levels (plain English)

Windows stamps **every running program with a trust tier**, called its *integrity level* (IL). Think of
it as a security clearance the program runs with:

| Integrity level | What runs there | Example |
|-----------------|-----------------|---------|
| **High** | Administrator / elevated programs (after a UAC prompt) | An elevated PowerShell window; an installer you approved |
| **Medium** | Normal programs you launch day to day | Your desktop apps, a normal PowerShell window, File Explorer |
| **Low** | Deliberately **sandboxed** code that is treated as untrusted, so that if it is hijacked the damage is contained | A web browser's page/tab process, a PDF viewer's "protected mode", Windows Store / AppContainer apps |

The important rule Windows enforces (called *Mandatory Integrity Control*): **a lower-integrity program
cannot tamper with something owned by a higher-integrity one - even when they are the same user account.**
That is exactly why a compromised web page (Low) cannot quietly reach into your documents or your normal
apps (Medium): the account is the same, but the integrity level is not.

#### Why the pipe needs this

The pipe already restricts access by **user account** (its access-control list). But "same user account"
is not the same as "trusted": a **Low-integrity** process running under your account - say, an exploited
browser tab - still carries your account, so the account check alone would let it connect. Because the
NamedPipe server can run privileged (elevated) work, we do not want any sandboxed/untrusted Low process
to reach it.

So the pipe is labelled **Medium**. Windows then refuses any process **below** Medium (i.e. Low) the
access that connecting requires, while Medium and above connect normally. In short:

- Your ordinary Medium programs (and elevated High ones) connect exactly as before - **no change**.
- A Low-integrity process (a sandbox/AppContainer app, a browser-renderer or PDF-sandbox escape) is
  **blocked by Windows itself**, before it can send a single request.

This is a defence-in-depth layer. It does **not** replace the `RequestPolicy` allowlist - that constrains
*what* a connected client may run; this constrains *who* (which trust tier) may connect at all. It also
does not stop another *Medium* program running as you (that is a separate concern addressed elsewhere in
the hardening plan). It specifically closes the "sandboxed/low-trust code escalating through the pipe"
door.

#### The capability nonce (plain English)

A pipe's **name is not a secret**: any program on the machine can list the open pipe names, so knowing the
name is not proof of being the right client. To close that gap, each session also mints a **nonce** - a
one-time random secret (like a cloakroom ticket). The server is told the nonce when it starts; the genuine
client is given the same nonce and **presents it as the very first thing it says** after connecting. The
server compares: right ticket -> you are in; wrong ticket, or no ticket at all -> you are shown the door
(disconnected) and the server keeps waiting for the real client.

Two things make this the right fit here:

- **It is not tied to which program you are.** The check is "do you hold the secret", not "are you a
  specific process". That matters because some legitimate workflows hand the session from one window to
  another - e.g. a GUI starts the elevated server, then opens a separate terminal window that continues
  the same session. That terminal is a *different* program, but it can be given the same nonce, so it is
  admitted. A rule based on "must be the exact program that started the server" would have wrongly locked
  that terminal out.
- **A stranger who only knows the pipe name is refused.** Without the secret, enumerating the name buys an
  attacker nothing - the first line they send is not the nonce, so they are dropped before any request is
  processed.

This is automatic and invisible: you do not generate, pass, or see the nonce in normal use. (It is also a
defence-in-depth layer, not a wall: if an attacker can read the genuine client's memory it can read the
nonce too - an operating-system-integrity problem no pipe check can solve.)

### What's New in v0.13 (leak-proof session hand-off)

v0.11 admits a *different* process that presents the session nonce - which is what lets a GUI hand its
elevated session to a separate terminal window. But *how* does that terminal get the nonce? Passing it in an
environment variable or on the command line would leak it, because any process running as the same user can
read those. v0.13 closes that gap: the nonce is **never** passed to the new process out-of-band. Instead the
two ends do a short **PID-verified handshake** and the server delivers the nonce over the pipe itself, to the
one process whose identity it has just confirmed.

| Feature | Description |
|---------|-------------|
| PID hand-off (`HANDOFF` / `HANDIN`) | The authenticated client tells the server "the next connection will be process X"; the reconnecting process proves it really is X (Windows reports the connecting PID to the server - the client cannot forge it); only then does the server hand it the nonce. Nothing secret ever crosses a channel a bystander can read - only the pipe **name**, which is already public. |

See **Session Hand-off** below for the full flow. Everything else is unchanged from v0.11, and consumers that
do not use the hand-off are entirely unaffected.

### What's New in v0.14 (function renames - breaking)

v0.14 is a PSScriptAnalyzer cleanup. Plural-noun function names were renamed to singular with **no back-compat
aliases**, so any script that called the old names must be updated:

| Old name | New name |
|----------|----------|
| `ConvertTo-Parameters` | `ConvertTo-ParameterSet` |
| `Set-ObjectParams` | `Set-ObjectParameterSet` |
| `Get-MyErrors` | `Get-MyError` |

Internal-only renames (not exported): `Test-UserOrGroupExists` is now `Test-AccessIdentifier`, `Initialize-Folders` is now
`Initialize-Folder`, `Publish-Variables` is now `Publish-Variable`, and `Invoke-InitFunctions` is now `Invoke-InitFunction`.
The `Initialize-BPList` / `Set-Breakpoint` / `Remove-Breakpoint` facility was removed; use PowerShell's own
`Enter-PSHostProcess` / `Debug-Runspace` instead (see "Debugging the server side" below). See CHANGELOG.md for detail.

### What's New in v0.15 (RedactPotentialSecrets - what it actually is, and what it is not)

See **RedactPotentialSecrets** below (under Session Options) for the full explanation - this section
is the short version. Bit 1 of `RedactPattern` (built-in redaction) used to be an unconditional
regex that stripped any 40+ character run of base64/hex-alphabet characters. It has been replaced
with a real structural base64 check, gated behind a new option, `RedactPotentialSecrets` (default
`$true`). A matched value now shows as `<base64 encoded>` instead of `<redacted>`.

**Read the full section below before relying on this for anything security-relevant** - it explains
a real design mistake made and caught while building this (an earlier version fragmented text at
punctuation and flagged ordinary words like a 20-character parameter name), why the fix tests whole
quoted values instead of loose fragments, and - most importantly - why this can only ever detect "is
this shaped like base64," never "is this actually a secret."

### What's New in v0.16 (recovering a stuck request: timeouts, cancel, kill)

Before 0.16 a request that looped, or blocked on console input in a hidden (often elevated) server window, left the
caller waiting for ever, and a non-elevated client could not even `Stop-Process` the elevated server. 0.16 adds a way
out that works from the non-elevated client.

| Feature | Description |
|---------|-------------|
| `Send-Request -TimeoutSeconds N` | **Inactivity** timeout: the longest wait for the next message from the server. Every progress message (`Send-ProgressInfo`) restarts it, so a request that reports progress is never timed out by this alone. 0 (default) = unbounded, exactly as before. |
| `Send-Request -MaxRuntimeSeconds N` | **Absolute** cap on the whole request. Progress does NOT extend it - this is the one that stops a request that keeps reporting progress for ever. 0 (default) = none. |
| `-CancelGraceSeconds N` | After a timeout the client sends CANCEL and waits this long (default 5) for the server's answer before escalating. |
| `-NoKillOnTimeout` | Do not escalate to KILL. If the cancel is not honoured the request object comes back with `TimedOut = 'CancelNotHonoured'` and the server left running, so the caller can inspect it and call `Stop-PipeServer`. |
| `Get-PipeRequestStatus` | `Idle` / `Busy` (with request id and elapsed ms) / `Refused` / `Unreachable`. Safe to call while a `Send-Request` is blocked. |
| `Stop-PipeRequest` | CANCEL the running request; the session stays open. |
| `Stop-PipeServer` | KILL the server process at once. The session is lost. |
| `Stop-PipeSession -Force` | Terminate the server through the health pipe when the normal ExitPipe cannot be delivered. |
| Server runs `-NonInteractive` | `Read-Host` and `pause` inside a request now fail immediately with an ordinary error instead of wedging the server. |
| Bounded `Wait` | The `Wait` option no longer uses an unbounded `Pause`: the window stays open for `WaitSeconds` (default 300, 1..3600) or until a key is pressed. |
| Forgiving `PipeInfo` argument | `Test-PipeSession`, `Stop-PipeSession` and the three new commands accept the whole `ServerClientParams` as well as its `PipeInfo`; previously a wrong object gave a silent `$false` and a leaked server. |
| Windows PowerShell 5.1 fix | 0.15 and earlier could not start a server from a 5.1 client (`Start-Process -WhatIf` does not exist there). Fixed. |

**What happens on a timeout**

1. The client sends CANCEL on the server's health pipe (authenticated; see below).
2. If the request can be interrupted - a busy loop, `Start-Sleep`, a native program - the server stops it and answers
   normally with `Cancelled = $true` and an explanatory `Error`. **The session stays open**; you decide whether to
   reuse it, retry or call `Stop-PipeSession`.
3. If it cannot (code blocked in raw console input such as `[Console]::ReadKey`), no answer arrives within
   `CancelGraceSeconds` and the client escalates to KILL: the server process ends, `TimedOut = 'ServerKilled'`, and the
   session must be reopened. With `-NoKillOnTimeout` it stops at step 2's failure instead.

```powershell
$SendRequestParams.$StrType = $StrScriptBlock
$SendRequestParams.$StrDataObject = 'Invoke-LongThing' | Send-Request @SendRequestParams -TimeoutSeconds 60 -MaxRuntimeSeconds 1800
$r = $SendRequestParams.$StrDataObject
if ($r.$StrCancelled)  { 'Stopped by timeout; session still usable.' }
elseif ($r.TimedOut)   { "Abandoned ($($r.TimedOut)); open a new session." }
```

**Things you need to know**

- **A timeout abandons work, it does not roll it back.** A request killed or cancelled halfway leaves whatever it had
  done in place. Choose timeouts well above the slowest legitimate request, and make destructive operations safe to
  repeat.
- **The command channel has its own token.** STATUS/CANCEL/KILL are authenticated with a command token derived
  one-way from the session nonce (`PipeInfo.CommandToken`). It can cancel or kill the server but cannot connect to the
  data pipe and run code, so it is safe for it to appear in a verbose PipeInfo dump where the nonce must not.
- **Audit trail.** The server writes Application Event Log entries (source `NamedPipe`): 4511 CANCEL accepted, 4512 KILL
  accepted, 4513 a command refused for a wrong or missing token.
- **Requests run in a nested pipeline** inside the server (same session state and module scope), so a CANCEL has
  something to stop. Result shapes and error reporting were verified identical to the old inline execution.
- **Interruptible vs not.** Busy loops, sleeps and native programs: cancelled in about 10 ms. Raw console input
  (`[Console]::ReadKey`, native console readers): not interruptible, hence the KILL escalation.

### What's New in v0.17 (integrity frame: what you send is what arrives)

Every line written to the data pipe is now wrapped as `NPF2|<id>|<length>|<mac>|<payload>` (from v0.18: `NPF3`, with a direction
field - see "What's New in v0.18"). This is internal to
`Send-Data` and `Receive-Data` (helpers `ConvertTo-PipeFrame` / `ConvertFrom-PipeFrame`, `Get-PipeFrameMac`, `Get-PipeFrameKey`);
**no call you make changes**. The payload inside is exactly what 0.16 sent, so chunking and serialization are unchanged.

`<mac>` is an authentication code over the id, the length AND the payload. When the session has a capability nonce (every normal
session does) it is an HMAC-SHA256 keyed with a key both ends derive one-way from the nonce (`PipeInfo.FrameKey`), so only a holder of
the nonce can produce a valid frame. A session started without a nonce (an older caller) falls back to a plain, unkeyed SHA-256,
which detects accidental damage but not deliberate tampering.

| Check | What it catches | Error text (in the returned `.Error`) |
|---|---|---|
| Marker | a line that is not a frame. Three causes look identical: the other end runs a different build of the module (often a PowerShell window that loaded NamedPipe before it was updated), something other than NamedPipe wrote to the pipe, or the stream is corrupted | `Pipe frame rejected: the line is not an NPF3 frame. Either the other end runs a different build ... or something else wrote to the pipe, or the stream is corrupted ...` |
| Length | truncated or extended payload | `Pipe frame rejected: payload is N characters, the frame declares M ...` |
| Authentication code | any altered id, length or payload; a frame forged without the session key | `Pipe frame rejected: the authentication code does not match ...` |
| Response id | a response that belongs to a different request, e.g. the late answer of a request abandoned after a timeout | `Receive-Data: response carries frame id X but the request in flight is Y ...` |
| Request id | a replayed or duplicated request (the server requires each request id to be higher than the last one on that connection) | `Receive-Data: request frame id X is not higher than the last accepted id Y ...` |

- The client gives each request a new id and expects the response, and any progress messages, to carry it; the server answers
  with the id of the request it accepted. A mismatching response is discarded, never returned for the wrong request. A new
  connection (a re-listen, or a hand-off client) starts a new id sequence.
- **Both ends must be the same module version.** There is no fallback to unframed lines; the whole module is delivered in one
  piece, so this holds in normal use. A 'not an NPF3 frame' error (NPF2 in v0.17) cannot say which end is older, or whether the cause is a version mismatch at all. After an update the usual cause is a long-open PowerShell window that imported NamedPipe before the module was updated, talking to a freshly started server, so the first step is to close and reopen the client window and any server window it started. If it recurs from fresh sessions it is not a stale window: treat it as an anomaly (it is in the catch audit) and report it.
- **Every rejection is audited** (catch-audit, source `Receive-Data: pipe integrity frame rejected`): the message and caller only,
  never the payload. A rejection is an anomaly, not routine; if you see one, keep the audit record and report it.
- What this does and does not give you: with the key, an attacker who can write to the pipe but does not hold the nonce cannot
  alter, forge or replay a line undetected. Someone who holds the nonce can already connect and run code, so the pipe ACL, the
  medium-integrity label and the capability nonce (v0.10 / v0.12 above) remain the access control; the frame does not replace them.
  The key is held in `PipeInfo.FrameKey` and, like `CommandToken`, appears in a verbose PipeInfo dump: do not paste such dumps into
  logs you share.
- **`Send-Request` now refuses to send on a session whose earlier timed request is unresolved** (a timeout with
  `-NoKillOnTimeout` whose cancel was not honoured), returning an error that says to `Stop-PipeSession` and start a new one.
  Before, the next request would have received the earlier request's answer.
- A CANCEL that arrives just after a request has already completed no longer discards its real result.
- Tracing the framing: `Enable-MyFunctionTrace -Option 1` (or `3`) shows the `ConvertTo-PipeFrame` / `ConvertFrom-PipeFrame` calls;
  `-Option 2` (curated action detail) does not include them.

### What's New in v0.18 (session set-up: who talks to whom, and which way a frame travels)

Nothing you call changes. Three things happen inside a session, and two new options exist for the rare case you need to override them.

| Area | What 0.18 does |
|---|---|
| Frame direction | Frames are now `NPF3\|<direction>\|<id>\|<length>\|<mac>\|<payload>`: `C` for a client request, `S` for a server response or progress message. The authentication code covers the direction and the reading end checks it, so a request frame is never accepted as a response, or the reverse. The "not a frame" error therefore now says `NPF3`; a peer still running 0.17 produces exactly that error (see Troubleshooting). |
| Smaller messages | The serialized text inside every message and in the server start-up data (`-SerialData`) is now UTF-8 before Base64 instead of UTF-16, which makes it about half as long (a typical request: 2,932 to 1,468 characters on PowerShell 7). A receiver still reads the older UTF-16 form. |
| Server check by the client | Before the client sends its nonce, `Start-PipeSession` confirms that the pipe is served by the very process it started (the process id comes from the operating system, not from the pipe). If it is not, nothing is sent and the call fails with `refusing to use the pipe - it is served by process X, not the server process Y this session started`. The command token for the health pipe is guarded the same way. The client also connects with identification-level impersonation. |
| Nonce for an elevated server | When the server is started elevated, the nonce is not given to it as part of its start-up command. The server takes the nonce the client sends as its first line, and only from the process that started it; a connection from any other process is turned away and the server keeps waiting for the right one. A server that is not elevated keeps the earlier behaviour. |
| `RequestPolicy` Audit mode | See "Auditing a request policy before enforcing it" below. |

Options (set through `Start-PipeSession -Options`, like the others in the Configuration Reference):

- `NonceViaPipe` - unset (the default) means automatic: on for an elevated server, off otherwise. `$true` makes every server take the
  nonce over the pipe; `$false` always puts it on the start-up command.
- `VerifyServerPid` - default `$true`. Set `$false` only to find out whether a "refusing to use the pipe" report is a real mismatch;
  leave it on in normal use.

What is not checked automatically: a client that connects to an existing server by name (a hand-off, or a hand-built connection) does
not know which process to expect and skips the server check.

**0.22.1 (in place, no repin):** a session that still sets `RedactPattern` bit 4 gets a warning from `Start-PipeSession` and the server hides the whole request text in its display and trace lines (`<hidden: RedactPattern.Command is no longer supported>`); the server loads no co-consumer when it cannot work out the command names already in use (4516); `Start-PipeSession` warns when the server does not answer within 10 seconds and stops waiting when the server process has exited; the never-allow list adds `Invoke-Item`/`ii`, `Invoke-CimMethod`, `Invoke-WmiMethod` and `msiexec`; the POLICY status line and `Get-PipeRequestStatus -Policy` (`ScriptMode`) show the script-text policy mode.

### What's New in v0.22 (fixes from two external reviews of 0.21)

| Area | What 0.22 does |
|------|----------------|
| Script text | A provider-qualified variable (`${C:\file}`, `$env:NAME`, `$function:Name`) is refused: it reads a file or changes state without naming a command. A trailing `&` (background job, PowerShell 7) is refused. Avoid script text where you can; use function calls. |
| Never-allow list | Adds `Start-Process`, `New-Object`, `Set-Alias`, `New-Alias` (and their aliases), `wscript`, `cscript`, `mshta`, `rundll32` and `regsvr32`. |
| Fail closed | Client policy key `RequirePolicyFile = $true`: if the consumer module ships no `RequestPolicy.psd1`, the server refuses every request (4516) instead of running them. See "Security". |
| Start options | `RedactPattern` bit 4 (`Command`) is no longer run by the server. `AllowUntrustedModulePath` is honoured by an elevated server only when an administrator has set the machine-wide DWORD `AllowUntrustedModulePath = 1` under `HKLM\SOFTWARE\NamedPipe`; otherwise it is ignored with a warning. |
| Co-consumers | A co-consumer that exports a name the primary exports or allows, or that an earlier co-consumer exports, is refused (4516) and removed again, unless the shared name is a function with exactly the same definition text in both modules (vendored CommonScripts helpers); the copy already loaded then runs. Both modules must carry the same CommonScripts version. An Enforce co-consumer no longer changes how the primary's own function calls are judged; script text is judged by the stricter policy. |
| Health pipe | The server checks the listener it stops belongs to its own process before sending the token. |
| Start | `Start-PipeSession` waits briefly (best effort, at most 10 seconds) until the session answers. |
| Loader | The manifest is found beside the loader, so a copy extracted into a folder with another name imports. |

### What's New in v0.21 (co-consumer sessions)

| Area | What 0.21 does |
|------|----------------|
| Co-consumers | `CoConsumers = @('OtherModule')` in the primary module's administrator-only `RequestPolicy.psd1`. The server loads each named module only if it is installed in an administrator-only folder and has its own valid `RequestPolicy.psd1`; its functions run only under that policy. Not installed: skipped (4520). See "Co-consumers: one session for several modules". |
| Function calls | Looked up among the primary's and every co-consumer's exports; a name exported by more than one module is refused as ambiguous. |
| Logging | 4520 (co-consumer not installed) and 4521 (co-consumer loaded); the 4514-4519 entries name the co-consumer. |
| Status | `Get-PipeRequestStatus -Policy` reports the policy source, mode, counts, each co-consumer and any skipped name. |
| Security | New section "Security: enforcing a request policy is your responsibility": a consumer that ships no policy, or Audit, is not protected. |

### What's New in v0.20 (server-side request policy, function-call requests, learn mode)

| Area | What 0.20 does |
|------|----------------|
| Policy file | The elevated server reads `RequestPolicy.psd1` (keys `Mode`, `AllowedCommands`, `AllowedFunctions`, `RequireFunctionCalls`, `AllowComputedArguments`, and from 0.21 `CoConsumers`) from the consumer module's folder. A client `RequestPolicy` can only tighten it. No file: unchanged behaviour with a warning (4519). A file that is invalid or not administrator-only: everything refused (4516). |
| Never-allow list | `Invoke-Expression`, `Add-Type`, `Invoke-Command`, `Start-Job`, `Start-ThreadJob`, `Import-Module`, `powershell`, `pwsh`, `cmd` and any `-EncodedCommand` are refused before an allowlist is consulted, including through a path, a module-qualified name or an alias. A policy file cannot remove them. |
| Function-call requests | `Send-Request -Type FunctionCall`: the request is a function name; the parameters are data. The server resolves the name only among the verified consumer module's exported functions and splats the parameters. |
| Learn mode | `Enable-PipeRequestLearning` (administrator) lets the next elevated server record command and function NAMES into `RequestPolicy.learned.psd1` for a bounded time. It never blocks, never enforces and never edits `RequestPolicy.psd1`. |
| Scanning tool | `Get-PipeRequestCommand` lists the commands and functions a consumer's scripts send. |
| Logging | Enforce refusals (4515), policy load failures (4516), learn start/stop (4517), ignored entries (4518) and a missing policy (4519) go to the Application log (source `NamedPipe`), with command names and reasons but never arguments. |
| Message size | `Resolve-PipeMaxMessageSize` lets a consumer read `MaxMessageSize` from its options file safely. The default is unchanged. |

Full details and the consumer-author checklist: "Writing a request policy for your own module" below.

### What's New in v0.19 (what an elevated server may load, access identities, size limits)

| Area | What 0.19 does |
|---|---|
| Elevated code paths | An elevated server is refused, before any UAC prompt, when the NamedPipe folder or your module's folder is not administrator-only. See "Server code paths". |
| Loading | Your module is imported by the full path resolved in the client, never by name; NamedPipe is never imported twice. See "Consumer Module Import". |
| Server module path | An elevated server's `PSModulePath` keeps only administrator-only folders, so current-user modules are not found inside it. |
| Access identities | Resolved by their full name to a SID. See "Access Control". |
| Size limits | `MaxMessageSize` (see the Configuration Reference), plus fixed limits on the first line of a connection and on health-pipe lines. |

The request policy is unchanged and still opt-in: with no `RequestPolicy`, or one in `Mode = 'Audit'`, nothing is enforced and the
server runs whatever the authenticated client sends.

## Security: enforcing a request policy is your responsibility

NamedPipe gives a standard-user process a pipe into an elevated process. It cannot decide for you what that process may run: the
request policy is part of YOUR module, and only you can make it enforce.

| Your module ships | What the elevated server does |
|---|---|
| No `RequestPolicy.psd1` | **Nothing is restricted.** Whatever the authenticated client sends runs elevated. One Warning (4519) is logged. |
| A policy with `Mode = 'Audit'` | Nothing is blocked. Each request the policy would refuse is logged (4514). This is a measuring tool, not a protection. |
| A policy with `Mode = 'Enforce'` in an administrator-only folder | Requests outside the policy are refused and logged (4515); an invalid or writable policy file refuses everything (4516). |

What you must do: ship an administrator-only `RequestPolicy.psd1` with `Mode = 'Enforce'` (prefer `RequireFunctionCalls = $true` and a
short `AllowedFunctions` list), install the module in an administrator-only location, and move from Audit to Enforce once the
Application log (source `NamedPipe`) shows no 4514 in real use. NamedPipe itself cannot enforce a policy for a consumer that ships
none, or ships Audit. ConfigureDefender, for example, ships an Enforce policy.

Threat model: malware running as the current user that injects into, or connects to, an already running elevated session. A policy
limits what such a process can make the elevated side do. Theft of the administrator password is out of scope. See "Writing a request
policy for your own module" for the file format and the checklist.
**Requiring a policy file (0.22).** To make a missing policy a refusal instead of a warning, pass a client policy in the session options:

```powershell
$Options['RequestPolicy'] = @{ RequirePolicyFile = $true }
```

With no `RequestPolicy.psd1` in the consumer module folder the server then refuses everything (4516). With a file present the key changes nothing (an Audit file stays Audit). Consumers that ship a policy file should set it so a lost file cannot silently open the session.

**Script text.** Prefer `-Type FunctionCall`. If you send script text, the policy still cannot catch everything an allowed command can do; 0.22 closes the drive-qualified variable form (`${C:\file}`, `$env:X`, `$function:X`) and a trailing `&`, but treat script text as the weaker path.

## Architecture

The module uses a client-server architecture over Windows Named Pipes:

```
Your Script (Client)                    Server Process (Separate Window)
====================                    ================================

1. Start-PipeSession  ----------------> Spawns new PowerShell process
   (sets up everything)                 Imports NamedPipe module
                                        Imports module specified by ModuleToLoad
                                        Creates NamedPipeServerStream
                       <--------------> Connection established

2. Send-Request        ----------------> Receive-Data (receives request)
   (sends command via pipe)              Get-SBResult (executes command)
                        <--------------- Send-Data (sends result back)
   Result in DataObject.Result

3. Stop-PipeSession    ----------------> Server acknowledges and exits
   (ExitPipe + dispose)                  Resources cleaned up
```

### Data Flow

All configuration flows through data structures, not hardcoded parameters:

```
Script Parameters --> Start-PipeSession --> MyOptions --> ServerClientParams --> PipeInfo --> Send-Data/Receive-Data
```

The `$Str*` variables (e.g., `$StrInfoDisplay`, `$StrChunkSize`) are string constants defined in `DefineVariablesPipe.ps1` and used as dynamic property names throughout the module. This allows consistent property access like `$ServerClientParams.$StrInfoDisplay` instead of `$ServerClientParams.InfoDisplay`.

## Quick Start

### Minimal Working Example

```powershell
# Step 1: Import the module
Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
Import-Module -Name NamedPipe -Force -RequiredVersion 0.22

# Step 2: Capture bound parameters and start session
$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters
$ServerClientParams = $Session.$StrServerClientParams
$SendRequestParams  = $Session.$StrSendRequestParams

# Step 3: Send commands to the server
$SendRequestParams.$StrType = $StrScriptBlock
$SendRequestParams.$StrDataObject = 'Get-Process | Select-Object -First 5' | Send-Request @SendRequestParams

# The result is in:
$SendRequestParams.$StrDataObject.$StrResult

# Step 4: Clean up
Stop-PipeSession -SendRequestParams $SendRequestParams -PipeInfo $ServerClientParams.$StrPipeInfo
```

## Session Management (New in v0.4)

### Start-PipeSession

Replaces the ~20 lines of boilerplate that were previously required to set up a pipe session. It creates MyOptions, ServerClientParams, and SendRequestParams, starts the server process, connects the client, and returns both parameter objects ready for use.

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `MyParameters` | IDictionary | Yes | Caller's `$PSCmdlet.MyInvocation.BoundParameters` |
| `Options` | Hashtable | No | Overrides to apply (e.g., `@{ $StrAdminRequired = $True }`) |
| `AccessList` | String[] | No | Pipe security identifiers. Defaults to current user only |

**Basic usage:**
```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters
$ServerClientParams = $Session.$StrServerClientParams
$SendRequestParams  = $Session.$StrSendRequestParams
```

**With options:**
```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrAdminRequired = $True
    $StrNoExitOnError = $True
    $StrWindowStyle   = $StrMinimized
}
```

**With custom access list:**
```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -AccessList @(
    'DOMAIN\User:Allow:ReadWrite'
    'Administrators:Allow:ReadWrite'
)
```

### Test-PipeSession

Two-phase health check that confirms the pipe is connected and the server process is alive.

**Phase 1 (passive):** verifies PipeInfo object, `Pipe.IsConnected`, Reader, Writer, and
`Writer.BaseStream` are all valid. Returns `$false` immediately on any failure - no network I/O.

**Phase 2 (active):** connects to the dedicated `.Health` pipe started automatically by the server,
sends `PING:<nonce>`, and verifies `PONG:<nonce>` is echoed back. A per-call GUID nonce prevents
replay attacks. Default timeout is 2000 ms; it bounds the connect, the write and the wait for the reply
separately, so a peer that connects and stays silent makes the check return `$false` instead of hanging.

```powershell
if (Test-PipeSession -PipeInfo $ServerClientParams.$StrPipeInfo)
{
    # Pipe is healthy, safe to send commands
    $SendRequestParams.$StrDataObject = 'Get-Process' | Send-Request @SendRequestParams
}
else
{
    Write-Warning 'Pipe session is no longer connected'
}
```

### Stop-PipeSession

Sends an ExitPipe request (if the pipe is still connected) and disposes the Writer and Reader. The dispose is in a `finally` block so cleanup happens even if an error occurs.

```powershell
Stop-PipeSession -SendRequestParams $SendRequestParams -PipeInfo $ServerClientParams.$StrPipeInfo
```

## Sharing a Session Across Multiple Calls

By default, each function that calls `Start-PipeSession` opens its own server process, does its
work, and closes the session. This is correct and sufficient for most use cases - no setup needed.

When you want multiple calls to share one server process (one UAC prompt for the whole batch),
you pre-open a session before calling the functions. The functions detect it via a scope-walk
and reuse it automatically.

### How the Scope-Walk Works

Consumer modules that support shared sessions (such as VHDTools) implement `New-VHDPipeSession`
which walks the PowerShell call stack using `Get-Variable -Name 'Session' -Scope N` upward from
the immediate caller. If it finds a `$Session` variable containing a healthy pipe session at any
ancestor scope, it returns that session with `IsNew=$false` and the function does not open or
close the server. If no healthy session is found, a new server is opened with `IsNew=$true` and
the function closes it in its `Finally` block.

### The `$Script:Session` Requirement

For the scope-walk to find the pre-opened session reliably, the variable **must be declared at
script scope** using `$Script:Session`, not as a plain local variable `$Session`.

**Why:** `Get-Variable -Scope N` counts scopes numerically from the calling function upward.
When crossing the boundary from a module function (e.g. `New-VHDDisk` in VHDTools) back into
a calling `.ps1` script, scope numbering can skip or misalign depending on call depth. A plain
`$Session` at the script's top level may be in a local scope that the walk misses. `$Script:`
pins the variable to the script's persistent scope, which is always reachable regardless of
call depth.

```powershell
# CORRECT - scope-walk will find this from inside module functions
$Script:Session = New-VHDPipeSession

New-VHDDisk @Params1    # scope-walk finds $Script:Session - IsNew=$false, no UAC
New-VHDDisk @Params2    # same
New-VHDDisk @Params3    # same

Close-VHDPipeSession    # scope-walk finds $Script:Session, closes and nulls it


# ALSO CORRECT - no shared session, each call opens and closes its own server
New-VHDDisk @Params1    # opens server, IsNew=$true, closes when done (one UAC)
New-VHDDisk @Params2    # opens another server (another UAC)
```

### Rules

| Caller type | Variable to use | Reason |
|---|---|---|
| User `.ps1` script pre-opening a shared session | `$Script:Session` | Must be at script scope for cross-module scope-walk to find it |
| Module function (`New-VHDDisk`, etc.) | `$Session` (plain) | `$Script:` inside a module function refers to the module's own script scope - wrong place |
| Self-contained helper that opens and closes its own session | `$Session` (plain) | Never needs to be found by scope-walk |

**Note:** `PSUseDeclaredVarsMoreThanAssignments` will warn on `$Script:Session` in test scripts
because PSScriptAnalyzer cannot see the scope-walk usage. Suppress it with:

```powershell
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', 'Session',
    Justification = '$Session is set for scope-walk reuse by called functions')]
```

## Session Hand-off (transferring a live session to another process)

"Sharing a Session Across Multiple Calls" above keeps one server for many calls **inside a single process**.
A **hand-off** goes one step further: it transfers a live, already-elevated session to a **different
process** - most often a GUI that spawns a separate terminal window and wants that window to keep using the
same elevated server, with **no second UAC prompt** and **no secret leaking** between the two.

### The problem it solves

Three facts collide:

1. The server admits a connection only if it presents the session **nonce** (the capability secret, see
   "What's New in v0.11").
2. The data pipe is **single-instance** - exactly one client may be connected at a time (this is required by
   the Medium-integrity label). So the GUI and the terminal can never be connected at the same instant; one
   must release the pipe before the other connects.
3. The nonce **must not be handed to the new process out-of-band.** Environment variables and command-line
   arguments are readable by any process running as the same user, so putting the nonce there would leak it to
   exactly the same-user attacker the nonce exists to stop.

### The protocol (v0.13)

A short, PID-verified handshake. Only the pipe **name** (public - pipe names are enumerable) ever crosses
out-of-band; the nonce is delivered over the PID-verified pipe.

1. **The owner learns the new process's PID.** The GUI spawns the terminal with `-PassThru`, so it holds the
   child's process object (its PID **X**) and a live handle that keeps X from being reused while the child lives.
2. **The owner ARMS the server** - over its own authenticated connection it sends a `HANDOFF X` request. The
   server records "the next hand-in must be process X". Only an already-authenticated client can arm a hand-off.
3. **The owner releases the pipe** - it sends a `Disconnect` (the server re-listens) and disposes its client
   handle, freeing the single instance. It keeps its nonce.
4. **The new process claims the hand-off.** It connects and, as its very first line, sends the `HANDIN` marker
   (instead of a nonce it does not have).
5. **The server verifies identity and delivers the nonce.** It asks the kernel for the connecting client's PID
   (`GetNamedPipeClientProcessId` - set by Windows, not by the client, so it cannot be spoofed). If it equals
   the armed **X**, the server writes the **nonce** back over this now-verified channel; the new process stores
   it and behaves as a normal client from then on. Any other PID, or a `HANDIN` with nothing armed, is refused
   exactly like a wrong nonce.

The new process learns it is in hand-off mode from a non-secret signal the consumer chooses (VHDTools uses the
`$env:VHD_PIPE_NAME` environment variable, which carries only the public pipe name). It then does a `HANDIN`
instead of the normal nonce handshake.

### Reclaiming the session (hand-back)

Because the nonce is a durable, reusable credential, the **original owner still holds it** after step 3. Once
the borrowed process releases the pipe (its own `Disconnect`, e.g. when its work finishes), the owner simply
reconnects and presents the nonce again - admitted on the normal path, no UAC. That is how a GUI keeps
"owning" its elevated server across repeated hand-offs to short-lived terminal windows.

Single-instance still applies: only one of them is connected at any instant. Whoever needs the server
reconnects when it is free; the other waits (bounded by `ClientConnectTimeout`). A handy way to sequence this
without stealing the pipe is to *poll* the instance's free/busy state with `WaitNamedPipe` (which reports
availability **without** connecting) and only reconnect once it is free.

### Owned vs borrowed sessions (a consumer responsibility)

The server does not care who "owns" it - it admits whoever holds the nonce or wins a PID hand-off. But a
**consumer** must decide, per session, whether *closing* it should **tear the server down** or merely
**disconnect**:

- The **owner** (the process that spawned the server) closes with `ExitPipe` when truly finished - the server
  process exits.
- A **borrowed** session (a process that received a hand-off) must close with `Disconnect`, never `ExitPipe` -
  otherwise it kills the server out from under the owner. `Disconnect` leaves it alive and re-listening.

A consumer typically tracks this with a "borrowed" flag on the session and routes teardown accordingly.

### API summary

| Step | Who | How |
|------|-----|-----|
| Arm the hand-off | authenticated owner | `Send-Request` with request type `Handoff` and the target PID as the payload |
| Signal hand-off mode to the child | owner | a non-secret carrier of the **pipe name** only (e.g. an environment variable) - never the nonce |
| Claim the hand-off | new (borrowed) process | connect with the client `Handin` option set - it sends the `HANDIN` marker and reads the nonce the server returns |
| Reclaim after hand-back | owner | reconnect presenting the retained nonce (normal client path) |

The markers `HANDOFF` (request type) and `HANDIN` (connect first-line) are shaped so they can never collide
with a real nonce (a nonce is 32 lowercase hex characters). The whole exchange is line-based and happens
before the normal request loop, so it never disturbs request framing. Nothing here changes how non-hand-off
consumers work - they never send `HANDOFF`/`HANDIN`, so their normal nonce path is untouched.

## Setting Up Your Script

### Script Parameters

Your script can accept parameters that flow into the pipe configuration. Here is a recommended parameter block:

```powershell
#!/usr/bin/env powershell
#requires -Version 5.0
[CmdletBinding()]
Param (
    [String]$PipeName = $Null,
    [String[]]$AccessIdentifier = @(),
    [Switch]$AdminRequired,
    [Switch]$Wait,
    [Parameter(HelpMessage = 'Bitmask: 0=silent, 1=server/client progress, 2=Show-VerboseData, 4=debug output, 8=keep clean-run log (combine: 3=1+2, 15=all)')]
    [ValidateRange(0, 15)]
    [int]$InfoDisplay = 0,
    [Switch]$NoExitOnError,
    [Parameter(HelpMessage = 'Serialization depth (default 2, avoid >10 for ACL objects)')]
    [ValidateRange(1, 100)]
    [int]$Depth = 2,
    [ValidateRange(1024, 65535)]
    [int]$ChunkSize = 32768,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ServerWaitTimeout = 60,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ClientConnectTimeout = 10000,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ChunkReadTimeout = 30000
)
```

### Initialisation Sequence

```powershell
# 1. Import the module
Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
Import-Module -Name NamedPipe -Force -RequiredVersion 0.22

# 2. Capture bound parameters
$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters

# 3. Start the session (replaces all boilerplate)
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters
$ServerClientParams = $Session.$StrServerClientParams
$SendRequestParams  = $Session.$StrSendRequestParams

# 4. Send commands...

# 5. Clean up
Stop-PipeSession -SendRequestParams $SendRequestParams -PipeInfo $ServerClientParams.$StrPipeInfo
```

### Setting Options via Script Parameters

When your script has matching parameter names, they flow through automatically:

```powershell
# Run your script with parameters
.\MyScript.ps1 -InfoDisplay 7 -Depth 5 -AdminRequired -Wait
```

### Setting Options via the Options Parameter

You can pass a hashtable of overrides to `Start-PipeSession`:

```powershell
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrInfoDisplay        = 7  # Bitmask: 1=progress, 2=verbose data, 4=debug, 8=keep clean-run log (15=all)
    $StrAdminRequired      = $True
    $StrWait               = $True
    $StrWindowStyle        = $StrMinimized
    $StrChunkSize          = 65536
    $StrDepth              = 5
    $StrServerWaitTimeout  = 120
    $StrClientConnectTimeout = 30000
}
```

## Sending Requests

All requests use `Send-Request` with splatted `$SendRequestParams`. The command is piped in.

### ScriptBlock Requests

Execute any PowerShell command on the server:

```powershell
$SendRequestParams.$StrType = $StrScriptBlock

# Simple command
$SendRequestParams.$StrDataObject = 'Get-Process | Select-Object -First 5' |
Send-Request @SendRequestParams

# Access the result
$SendRequestParams.$StrDataObject.$StrResult

# Command with string parameters
$SendRequestParams.$StrDataObject.$StrParameters = '-Passthru'
$SendRequestParams.$StrDataObject = 'Set-Window -ProcessId {0} -State {1} -Set' -f $SendRequestParams.$StrDataObject.$StrServerPID, $StrRestore |
Send-Request @SendRequestParams

# Write-Host executes on the server window
$SendRequestParams.$StrDataObject = 'Write-Host -Object "{0}" -ForegroundColor Green' -f 'Hello World' |
Send-Request @SendRequestParams
```

### Security Requests

Query the pipe's access control list:

```powershell
$SendRequestParams.$StrType = $StrSecurity
$SendRequestParams.$StrDataObject = '' | Send-Request @SendRequestParams

# Display security information
$SendRequestParams.$StrDataObject.$StrResult
```

### Using Test-PipeSession Before Requests

For long-running scripts with multiple Send-Request calls, verify the pipe is still alive:

```powershell
if (Test-PipeSession -PipeInfo $ServerClientParams.$StrPipeInfo)
{
    $SendRequestParams.$StrDataObject = 'Get-Service' | Send-Request @SendRequestParams
}
```

## Configuration Reference

### MyOptions Parameters

These are set via script parameters or the `Options` hashtable in `Start-PipeSession`:

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `InfoDisplay` | Int | 0 | Bitmask: 1=server/client progress, 2=Show-VerboseData, 4=debug output, 8=keep server diagnostics log on a clean run (combine values, e.g. 15=all) |
| `AdminRequired` | Bool | $False | Run server process with elevated (Administrator) privileges |
| `Wait` | Bool | $False | Keep server window open after the pipe closes - for `WaitSeconds` (v0.16+), then it closes by itself |
| `WindowStyle` | String | Minimized | Server window style: Normal, Minimized, Maximized, Hidden |
| `ChunkSize` | Int | 32768 | Chunk size in characters for large data transfers; `0` disables chunking |
| `Depth` | Int | 2 | Serialization depth for nested objects |
| `NoExitOnError` | Bool | $False | Also echo a server-side error's text to the console when the response arrives (it never closes the connection either way - see "Error Handling") |
| `Verbose` | Bool | $False | Enable verbose output |
| `ServerWaitTimeout` | Int | 60 | Seconds the server waits for a client connection |
| `ClientConnectTimeout` | Int | 10000 | Milliseconds the client waits to connect to the server |
| `ChunkReadTimeout` (v0.13+) | Int | 30000 | Milliseconds Receive-Data waits for the NEXT chunk of an already-started chunked transfer. Does NOT apply to the first read of a message (waiting for a server-side operation to complete, or for the server's next request, has no timeout - both are normal, not stalls) - only to a gap AFTER a transfer has already begun, which means the sender broke mid-stream. A caller can bound the first read per call with `Send-Request -TimeoutSeconds` / `-MaxRuntimeSeconds` (v0.16+). |
| `RedactPotentialSecrets` (v0.15+) | Bool | $True | Gates the built-in structural base64 check described below. See that section before changing this. |
| `NonceViaPipe` (v0.18+) | Bool | unset (automatic) | `$true`: every server takes the session nonce over the pipe instead of from its start-up command; `$false`: always on the start-up command. Unset: over the pipe when the server is started elevated. |
| `VerifyServerPid` (v0.18+) | Bool | $True | The client refuses to send its nonce to a pipe served by a process other than the server it started. Switch off only to diagnose a "refusing to use the pipe" report. |
| `MaxMessageSize` (v0.19+) | Int | 268435456 | Longest serialized message, in characters (Base64 of the whole data object, so larger than the data itself), sent or accepted by either end. A larger request is not sent (`.Error` says so, session stays open); a larger result is replaced by that error. About 1,048,576 is a sensible limit for most consumers; a consumer can read it from an administrator-only options file with `Resolve-PipeMaxMessageSize` (0.20). |
| `AllowUntrustedModulePath` (v0.19+) | Bool | $False | Development or synced folder only: start an elevated server from folders that are not administrator-only, with a warning. Anything a standard user can change there then runs elevated. |
| `WaitSeconds` (v0.16+) | Int | 300 | With `Wait` set: seconds the server window stays open after the pipe exits or the server crashes (1..3600; a keypress ends it early). Replaces the unbounded `Pause`. |

### RedactPattern (v0.5+)

A session-level option that scrubs sensitive values from `[Server] Executing:` echo messages
before they reach the client. Set it in the Options hashtable as a nested hashtable:

```powershell
$PipeOptions['RedactPattern'] = @{ Option = 1 }   # built-in scrubbing only (recommended default)
```

| `Option` bit | Behaviour |
|---|---|
| 1 | Built-in: tests each QUOTED VALUE in the request text as a whole for structural base64 validity, gated by `RedactPotentialSecrets` - see the dedicated section below. Prior to v0.15 this was a blind regex ("any 40+ character run of `[A-Za-z0-9+/=]`"); that version is gone. |
| 2 | Consumer regex: redacts matches of `Pattern` (a regex string) |
| 4 | No longer run (0.22): a start option never causes code to run in the elevated server; the bit is ignored |

Bits combine additively (e.g. `3` = built-in + regex). Each step receives the output of the
previous step. The VHD module defaults to `@{ Option = 1 }`.

### RedactPotentialSecrets (v0.15+) - what this actually does, and what it does not

**Read this whole section before relying on it for anything.** The name is deliberate:
`RedactPotentialSecrets` says *potential*, not *confirmed* - and that distinction is the single most
important thing to understand about this feature.

#### What problem this solves

Every request `Get-SBResult` executes gets built into literal PowerShell source text, and that text
can appear in three places: the console echo (`InfoDisplay` bit 1), the persistent function-trace log
(`Write-MyFunctionTrace -Detail`, tracing bit 2), and a raw `Show-VerboseData` dump (`InfoDisplay` bit
2). NamedPipe's `DataObject.Data` out-of-band channel (see above) is the STRUCTURAL fix for secrets a
consumer deliberately routes through it - those values are closure-injected and never become literal
text at all, so there is nothing in any of the three paths above for this feature to even need to
catch. `RedactPotentialSecrets` exists for everything else: a value that ends up in `-Parameters` (or
directly in the request text) instead of `.Data`, whether by design, by a consumer that hasn't
migrated yet, or by a future mistake in code that has.

#### What it actually checks

A request like:
```
Invoke-VHDAction -DestinationPath:'X:\vhd\Sample\tvhd-p.psd1' -Data:'aGVsbG8gd29ybGQ='
```
gets scanned for every QUOTED STRING VALUE (`'...'` or `"..."`) and each one's content is tested, as
a WHOLE, for structural base64 validity (`Test-Base64String`: length must be a multiple of 4, then a
real `[Convert]::FromBase64String` decode). A value that passes gets replaced with
`<base64 encoded>`. Everything else - the path, parameter names, `$True`/`$False`, a bare `$Data`
reference - is left completely unchanged, because none of it is ever tested in isolation: only the
full content between a matching pair of quotes is a candidate at all.

#### A real mistake made building this, kept here deliberately as a warning

The first version of this feature did NOT test whole quoted values - it matched maximal RUNS of
base64-alphabet characters anywhere in the text, splitting automatically at any character outside
that alphabet. This looked reasonable but was wrong, and it was caught by a real Pester test failure,
not by review: a completely ordinary, non-secret path like `'X:\vhd\Sample\tvhd-p.psd1'` contains no
base64-invalid characters within some of its own pieces once you fragment it at `\`, `:`, `-`, and
`.` - so `tvhd`, `psd1`, and `vhdx` each got tested ALONE, and each one happens to be 4 characters of
pure base64-alphabet content, which decodes without error every time (any 4-character string drawn
from the base64 alphabet decodes to 3 bytes - the decode step adds essentially no filtering beyond
the length/charset check for a candidate with no `=` padding). One realistic command line lost SIX
separate words to this, including a 20-character parameter name (`CheckGroupMembership`) and this
module's OWN `-Data:$Data` out-of-band marker text (`Data` is 4 letters). The fix - testing whole
quoted values instead of fragments - closes this because a real secret in this codebase's request
text is always an entire quoted string value (`ConvertTo-ParameterSet` quotes every string
parameter); nothing legitimate ever needs to be pulled apart to find something hidden inside it.

#### What it does NOT do, and never can

This is a **structural** test, nothing more. It answers exactly one question - "is this a valid
base64 string?" - and that question is not the same question as "is this actually sensitive?" Two
consequences follow directly, and neither is a bug:

- **It will mask non-secret data.** Any legitimately base64-encoded value that is quoted as a whole
  (a config blob, a hash, a certificate thumbprint stored as base64) gets masked exactly like a real
  password would. This is fine, and arguably a feature in its own right: a long base64 blob is
  visually noisy and unhelpful to read in a console echo or a persistent trace log whether or not it
  turns out to be sensitive, so masking it keeps the log readable either way. Do not read a
  `<base64 encoded>` marker as proof that something sensitive was found - it only proves something
  base64-shaped was found.
- **It will miss real secrets that are not base64-encoded.** A short, human-typed passphrase, PIN, or
  API key that is plain text (not base64) is invisible to this check entirely, no matter how
  sensitive it is. See `03-Redaction-CustomPattern.ps1` for the actual fix for that case: a
  consumer-supplied `RedactPattern.Pattern` matching your own parameter name (bit 2, above) - there is
  no generic way to catch this, since NamedPipe has no way to know which of a consumer's own
  parameter names carry secrets.

**The real, structural protection for a value you know is sensitive remains `DataObject.Data`** (see
above) - route it through there and it never becomes text in the first place, which is strictly
better than any amount of pattern-matching after the fact. `RedactPotentialSecrets` is a backstop and
a readability aid, not a substitute for using `.Data` correctly.

#### Turning it off

```powershell
$PipeOptions['RedactPotentialSecrets'] = $false
```

This is an explicit, deliberate choice to see full, undisguised request text - e.g. to copy a masked
value out and decode it elsewhere, or to confirm a masked value was never actually sensitive. **The
consequence is concrete and immediate**: if a real secret is currently living in `-Parameters` (or
directly in the request text) instead of being routed through `.Data`, turning this off means that
secret WILL appear in plaintext, in both the console echo and the persistent, on-disk function-trace
log, for as long as the option stays off. There is no partial or scoped version of turning it off -
it is all-or-nothing for every request this session sends while it is set. Turn it back on (or restart
the session) once you are done looking.

See `Examples\06-RedactPotentialSecrets-QuotedValues.ps1` for a runnable demonstration of everything
in this section: the false-positive bug and its fix, the "potential not confirmed" distinction in
practice, and turning the option off to see a real value.

### Access Control

By default, `Start-PipeSession` grants ReadWrite access to the current user only. To specify custom access:

```powershell
# Via -AccessList parameter
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -AccessList @(
    'DOMAIN\User:Allow:ReadWrite'
    'Administrators:Allow:ReadWrite'
)

# Via script parameter
.\MyScript.ps1 -AccessIdentifier 'DOMAIN\User:Allow:ReadWrite','Administrators:Allow:ReadWrite'
```

**Access identifier formats:**
```powershell
'DOMAIN\User:Allow:ReadWrite'    # Full format
'Username'                        # Shorthand - becomes 'Username:Allow:ReadWrite'
'Username:Allow'                  # Shorthand - becomes 'Username:Allow:ReadWrite'
```

Access identifiers are validated by `Test-AccessIdentifier` before the pipe is created: the whole name must resolve to a SID, which
is the same lookup that grants the access. Local users and groups, `DOMAIN\User` (the domain must be reachable), `BUILTIN\` and
well-known accounts (`Everyone`, `NT AUTHORITY\SYSTEM`) work; an unknown domain or name is rejected, as is the `.\User` form.
The short forms work: `'Users'` means `'Users:Allow:ReadWrite'` and `'Users:Deny'` means `'Users:Deny:ReadWrite'`.

## Data Structures

The module uses several interconnected data structures:

### MyOptions
Created first by `Start-PipeSession`. Holds configuration values from your script parameters and any overrides from the Options hashtable.

### ServerClientParams
Created from MyOptions. Contains all server/client connection parameters including PipeInfo, PipeParams, access control, timeouts, and display settings. Created twice internally - once for server mode, once for client mode.

### SendRequestParams
Created from ServerClientParams. Contains the splatting parameters for `Send-Request`: Type, PipeInfo, DataObject, and NoExitOnError.

### DataObject
The communication payload. Contains:
- `Type` - Request type (ScriptBlock, FunctionCall (0.20), Security, ExitPipe)
- `Request` - The command to execute
- `Parameters` - Optional parameters for the command: a string, a hashtable, an ordered dictionary or a PSCustomObject
  (values are escaped for you). Any other type fails the request with "Unsupported Parameters type".
- `Data` - Optional out-of-band value(s) the request needs but that should never appear as a literal
  in `Request`/`Parameters`' own text - credentials/keys, or simply a large value (a whole config
  file) that would otherwise be dumped verbatim as one unreadable line in a console echo, the trace
  log's `Detail:` line, or a raw scriptblock dump. `Get-SBResult` closure-injects it, so it never
  inspects, decodes, or has any opinion about what `Data` holds, or about whether `Request` is a
  single command or a whole multi-statement script. How you reference it depends on which shape you
  use:
  - **With `Parameters` set** (a named command + parameter list): `Get-SBResult` appends
    `-Data:$Data` to the generated argument list automatically, so the invoked function just declares
    an ordinary `-Data` parameter and reads out whatever you put there.
  - **With `Parameters` NOT set** (raw `Request` text of any shape): nothing is appended - your own
    text can and should reference `$Data`/`$Data.<Key>` directly wherever it needs to, since the
    closure already makes it resolvable there. This is what makes a genuine multi-statement script
    body safe to use with `.Data` - appending text to the end of one would corrupt whatever line
    happens to be last. Neither shape is preferred by this module; a single-command dispatch and a
    multi-statement scriptblock are equally well supported.
- `Result` - The server's response
- `Error` - Any error information
- `ServerPID` / `ClientPID` - Process identifiers
- `ServerUser` / `ClientUser` - User identities
- `Cancelled` (v0.16+) - `$true` when the server stopped the request on a CANCEL command or a client timeout; `Error` then explains it and the session is still open
- `TimedOut` (v0.16+) - set by `Send-Request` when it abandoned a request: `CancelNotHonoured` (server still running it) or `ServerKilled` (server terminated)

### PipeInfo
The pipe connection details:
- `Name` - The unique pipe name
- `Pipe` - The NamedPipeServerStream or NamedPipeClientStream object
- `Reader` - StreamReader for the pipe
- `Writer` - StreamWriter for the pipe
- `InfoDisplay` / `ChunkSize` / `Depth` / `ChunkReadTimeout` (v0.13+) - Copied from ServerClientParams
- `CommandToken` (v0.16+) - Authenticates STATUS / CANCEL / KILL on the health pipe. Derived one-way from the session nonce, so it can cancel or kill the server but cannot open the data pipe.
- `ReadTimeoutMs` / `DeadlineTicks` / `TimedOut` / `PendingRead` (v0.16+) - Set by `Send-Request` for the duration of one call to implement `-TimeoutSeconds` / `-MaxRuntimeSeconds`; cleared afterwards. Not for callers to set.

## InfoDisplay Bitmask

Control debug output with the InfoDisplay parameter using a bitmask (combine values by adding them):

| Bit | Value | Named Constant | Output |
|-----|-------|----------------|--------|
| - | 0 | - | **Silent** - no debug output (production use) |
| 1 | 1 | `$InfoDisplayBitProgress` | **Server/client progress** - `[Server] Executing:` messages via Send-ProgressInfo |
| 2 | 2 | `$InfoDisplayBitVerbose` | **Show-VerboseData** - displays data structure contents in formatted tables |
| 4 | 4 | `$InfoDisplayBitDebug` | **Debug output** - DEBUG Write-Host statements showing pipe operations, serialization, chunk transfers |
| 8 | 8 | `$InfoDisplayBitKeepLog` | **Keep server diagnostics log** - persist the per-session server log even on a CLEAN exit. Failures (crash / unclaimed timeout) are logged regardless of this bit; this only affects whether a *successful* run's log is kept. See "Server diagnostics log" below. |

Common combinations: `1` = progress only, `3` = progress + verbose data, `7` = all console output, `15` = everything including a kept log

```powershell
# Example: Enable server/client progress messages only
.\MyScript.ps1 -InfoDisplay 1
# Example: Enable all console debug output
.\MyScript.ps1 -InfoDisplay 7
# Example: silent, but keep the server diagnostics log for a successful run too
.\MyScript.ps1 -InfoDisplay 8
```

### InfoDisplay Named Constants

The module exports four named constants for use in code that checks InfoDisplay bits.
These are defined in `DefineVariablesPipe.ps1` and exported to global scope when the module
is imported:

```powershell
$InfoDisplayBitProgress = 1   # server/client progress messages
$InfoDisplayBitVerbose  = 2   # Show-VerboseData calls
$InfoDisplayBitDebug    = 4   # debug Write-Host output
$InfoDisplayBitKeepLog  = 8   # keep the server diagnostics log on a clean exit

# Use with -band instead of comparing literal numbers:
if ($ServerClientParams.$StrInfoDisplay -band $InfoDisplayBitProgress)
{
    Send-ProgressInfo -Type Console -String ('[Server] Executing: {0}' -f $command)
}
```

Using the named constants makes code easier to read and means a single change to the constant
definition updates all uses automatically.

## Function tracing (the shared trace log)

NamedPipe vendors a small, generic function-trace facility (`Enable-MyFunctionTrace`,
`Disable-MyFunctionTrace`, `Clear-MyFunctionTraceLog`, `Clear-MyFunctionTraceArchive`; the writer
`Write-MyFunctionTrace` stays internal). It writes to a log file, never to the console.

```powershell
Enable-MyFunctionTrace -Option 2      # -Option is mandatory: 1, 2, 3, 5, 6 or 7
# ... run the operation ...
Disable-MyFunctionTrace
```

`-Option` is a bitmask: **1** = ordinary per-function call tracing (the full call flow); **2** = curated
action detail (the meaningful steps only, none of the plumbing); **3** = both. Adding **4** (**5**, **6**,
**7**) also traces the helper functions: per-item helpers, converters, formatters and screen-refresh
handlers. These can write a very large log and slow the operation. `Enable-MyFunctionTrace` prints one
line saying what was enabled and which file it is writing to. Call it BEFORE `Start-PipeSession`: the
settings are carried to the elevated server when the session starts, so a client and its own server write
to the same file.

**Filtering by name.** `-Filter` limits the log to matching function names; wildcards are allowed:

```powershell
Enable-MyFunctionTrace -Option 5 -Filter '*Pipe*', 'Get-SBResult'
```

A later `Enable-MyFunctionTrace` without `-Filter` keeps the filter (the confirmation line names it);
`Disable-MyFunctionTrace` clears it.

**Bit 2 detail.** A caller that wants a step recorded passes a short `Detail:[...]` text to
`Write-MyFunctionTrace -Detail`, guarded by its own bit-2 check. NamedPipe's `Get-SBResult` does this for
every request it runs (the request text, already redacted), and a consumer module can do the same for its
own steps. `Write-MyFunctionTrace` does no redaction and no caller checking of its own - the caller owns
what it passes. (Earlier builds restricted `-Detail` to a hardcoded caller list; that was removed so the
shared function names no module.) A wrapper that only forwards a message can pass `-SkipFrames 1` so the
log line names the wrapper's caller rather than the wrapper.

**One file per window.** Enabling tracing creates a short session id (`$env:MyFunctionTraceSessionId`) and
the log file is `C:\ProgramData\FunctionTrace\FunctionTrace-Session-<Id>.log`, so two PowerShell windows
tracing at once do not interleave. `Enable-MyFunctionTrace -NewSession` starts a fresh file in the same
window. `Clear-MyFunctionTraceLog` archives the current window's file (the session id stays in the archive
name), and `Clear-MyFunctionTraceArchive` prunes old archives and session files by age.

**Security caveat - lock the trace folder down on a shared machine.** The module creates the folder with
whatever default permissions `C:\ProgramData` gives, and those let every local user READ every log in it.
Traced text can include paths, program names, timing and refusal reasons such as a required group name, so
on a machine used by more than one account, lock it down once from an elevated prompt:

```powershell
Protect-MyFunctionTraceFolder            # apply (elevated); add -WhatIf to preview
Protect-MyFunctionTraceFolder -Check     # report only - works without elevation
```

That gives SYSTEM and Administrators full control, lets ordinary users list the folder and add a file but
not read anyone else's, and lets each user keep writing to (and archiving) their own logs; existing logs are
reset so they inherit the new ACL. An elevated pipe server running as an administrator can still write to the
log its non-elevated client created, so the shared client/server log keeps working. Other users can still see
the log file NAMES (session ids and times), not their contents.

`Enable-MyFunctionTrace` prints one warning when it finds the folder is not locked down, naming this command;
it never blocks tracing. Set `$env:MyFunctionTraceNoAclWarning = '1'` to silence it (for example on a
single-user machine). Whatever the permissions, treat anything traced with the same sensitivity as console
output, not as a private record.

## Server diagnostics log

Because the elevated pipe server runs in its own (usually hidden) window, v0.11 captures what happens on the
server side to a file instead of relying on you watching that window.

**What is written, and when.** During a session the server records timestamped milestones (pipe created,
client connected, connection rejected, outcome). On exit it decides what to keep:

- **Failures are always kept** - a crash, or an unclaimed-connection timeout, writes a log regardless of
  `InfoDisplay`. This is the safety net.
- **A clean run is discarded by default** - a successful session writes nothing, so busy consumers do not
  accumulate throwaway files. To keep a successful run's log too, set `InfoDisplay` **bit 8** (see the
  InfoDisplay Bitmask section).

**Where.** One file per session at `%APPDATA%\NamedPipe-Logs\server-<yyyyMMdd-HHmmss>-<pipename>.log`. The
server elevates as **the same user**, so the log lands in your own profile - you can read it **without admin
rights**.

**It is deliberately secrets-free.** Because a program running as you can read your own `%APPDATA%`, the log
never contains the session nonce, request arguments, or full paths (drive-letter paths are redacted). Treat
it as a diagnostic breadcrumb, not a confidential audit trail.

**Reading it.** Two helper functions find and show logs so you never need the path:

```powershell
Show-PipeServerLog                                   # print the most recent server log
Get-PipeServerLog -Newest 1 | Get-Content            # same, as a file you can process
Get-PipeServerLog -PipeName $Session.ServerClientParams.PipeInfo.Name   # logs for one session
```

**Retention.** Old logs are pruned at server startup. The window is the `LogRetentionDays` option (default
`14`; `0` = keep forever), passed like any other option:

```powershell
$Session = Start-PipeSession -MyParameters $bp -Options @{ LogRetentionDays = 30 }
```

## Chunking

Large data transfers are automatically chunked to prevent pipe buffer overflow.

### How It Works

1. Data is serialized: Object -> PSSerializer XML -> compress -> JSON -> Base64
2. If the Base64 string exceeds ChunkSize, it is split into chunks
3. Each chunk includes: TransferId, ChunkIndex, TotalChunks, and data
4. The final chunk includes a SHA-256 checksum
5. The receiver accumulates chunks and verifies the checksum before reassembling

### Configuration

```powershell
# Via script parameter
.\MyScript.ps1 -ChunkSize 65536

# Via Options hashtable
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrChunkSize = 65536  # 64KB chunks
}
```

## Serialization Depth

### The Problem
When sending data through the pipe, objects are serialized using `PSSerializer`. Complex objects like ACLs (Access Control Lists) contain deeply nested structures that can cause:
- Massive memory consumption
- OutOfMemoryException
- Process hangs

### The Solution
The default serialization depth is 2, which is safe for most objects including ACLs.

### Adjusting Depth
If your data appears truncated, increase the depth:
```powershell
# Via script parameter
.\MyScript.ps1 -Depth 5

# Via Options hashtable
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrDepth = 5
}
```

**WARNING**: Never use Depth > 10 when working with objects containing ACLs (like Security request results). The ACL object graph is deeply recursive and will cause OutOfMemoryException.

### Truncation Warning
A warning is displayed if serialized data is suspiciously small:
```
WARNING: Send-Data: Serialized data is very small (50 chars). Consider increasing Depth if data appears truncated.
```

## Error Handling

Errors from server-side execution are returned in the DataObject:

```powershell
$SendRequestParams.$StrDataObject = 'Some-Command' | Send-Request @SendRequestParams

if ($SendRequestParams.$StrDataObject.$StrError)
{
    # An error occurred on the server
    Write-Error "Command failed: $($SendRequestParams.$StrDataObject.$StrError)"
}
else
{
    # Success - result is available
    $SendRequestParams.$StrDataObject.$StrResult
}
```

### NoExitOnError

A server-side error never closes the connection: `Send-Request` always returns the DataObject with its `Error` property
set, and the caller decides what to do. `NoExitOnError` only controls whether `Send-Request` ALSO writes the error text to
the information stream (the console) as the response arrives. Leave it off when your own code reports the error, or the
same text is shown twice. The text itself is `Get-MyError`'s report of the records that request added (the failing one at
least, at most the 10 newest), not the server's whole error history.

```powershell
# Via Options hashtable
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrNoExitOnError = $True
}

# Or set the NoExitOnError script parameter
.\MyScript.ps1 -NoExitOnError
```

## Consumer Module Import

When your module depends on NamedPipe (via `RequiredModules` in your psd1), the spawned server process needs to load your module too. Version 0.4 uses the `ModuleToLoad` pattern for this.

### How It Works

1. `Start-PipeSession` stores a `ModuleToLoad` hashtable (Name, Version, optional Path) into `$ServerClientParams.$StrModuleToLoad`
2. By default, `ModuleToLoad` is NamedPipe itself, which the server already has: nothing further is imported
3. Consumer modules override this via the Options parameter
4. Before starting the server, the client turns the entry into one full `.psd1` path: the `Path` given, else the loaded module of
   that name and version, else the first copy of that version on `PSModulePath` (for an elevated server, the first
   administrator-only copy). The server imports exactly that file. A consumer's
   `RequiredModules` entry for NamedPipe is satisfied by the copy already loaded, so it must name (or allow) the running version

### Example: VHD module using NamedPipe

```powershell
# VHD.psd1
@{
    RequiredModules = @(
        @{ ModuleName = 'NamedPipe'; RequiredVersion = '0.22' }
    )
}
```

```powershell
# In VHD's Start-VHDSession.ps1 - use literal string keys (NOT $Str* variables).
# In PowerShell 7, NamedPipe exported variables like $StrModuleToLoad are NULL in
# consumer module scope - $PipeOptions[$null] silently sets a null-keyed entry.
# Always use the literal string 'ModuleToLoad' in consumer code.
$PipeOptions = Get-VHDPipeOptions -VHDConfig $ConfigLocation
$PipeOptions['ModuleToLoad'] = @{ Name = 'VHD'; Version = $ModuleVersion }
$Session = Start-PipeSession -MyParameters $MyBoundParameters -Options $PipeOptions
```

The client resolves VHD 0.x to its full path and the spawned server imports that file. All VHD functions are then available on the
server side.

### ModuleToLoad.Path (v0.7+) - which copy the server loads

Give `Path` (the module's `.psd1`, or its folder) when the copy to load is not the one a `PSModulePath` search finds: a module on a
mapped or synced-folder drive, or a second copy of the same version. Passing the path of the module that is calling is always safe.

```powershell
$Private:mod = Get-Module -Name 'MyModule' | Where-Object { $_.Version -eq $ModuleVersion } | Select-Object -First 1
$PipeOptions['ModuleToLoad'] = @{
    Name    = 'MyModule'
    Version = $ModuleVersion
    Path    = if ($Private:mod) { Join-Path $Private:mod.ModuleBase 'MyModule.psd1' } else { $null }
}
```

- `$null` or no `Path`: the client resolves the name and version to a full path itself.
- A `Path` that is relative or does not exist is an error. There is no fallback to an import by name (changed in 0.19).
- For an elevated server the folder must also be administrator-only (see "Server code paths").
## Complete Example Script

```powershell
#!/usr/bin/env powershell
#requires -Version 5.0
[CmdletBinding()]
Param (
    [String]$PipeName = $Null,
    [String[]]$AccessIdentifier = @(),
    [Switch]$AdminRequired,
    [Switch]$Wait,
    [ValidateRange(0, 15)]
    [int]$InfoDisplay = 0,
    [Switch]$NoExitOnError,
    [ValidateRange(1, 100)]
    [int]$Depth = 2,
    [ValidateRange(1024, 65535)]
    [int]$ChunkSize = 32768,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ServerWaitTimeout = 60,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ClientConnectTimeout = 10000,
    [ValidateRange(1, [Int32]::MaxValue)]
    $ChunkReadTimeout = 30000
)

# Import the module
Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
Import-Module -Name NamedPipe -Force -RequiredVersion 0.22

# Define your actions to execute on the server
function Invoke-MyActions
{
    # Query pipe security
    $SendRequestParams.$StrType = $StrSecurity
    $SendRequestParams.$StrDataObject = '' | Send-Request @SendRequestParams

    If ($ServerClientParams.$StrInfoDisplay)
    {
        'Client user is: [{0}]' -f $SendRequestParams.$StrDataObject.$StrClientUser
        'Server user is: [{0}]' -f $SendRequestParams.$StrDataObject.$StrServerUser
    }

    # Execute commands on the server
    $SendRequestParams.$StrType = $StrScriptBlock

    $SendRequestParams.$StrDataObject = 'Get-Process | Select-Object -First 5' |
    Send-Request @SendRequestParams
    'Top 5 processes:'
    $SendRequestParams.$StrDataObject.$StrResult | Format-Table

    $SendRequestParams.$StrDataObject = 'Get-Service | Where-Object Status -eq Running | Measure-Object' |
    Send-Request @SendRequestParams
    'Running services: {0}' -f $SendRequestParams.$StrDataObject.$StrResult.Count
}

#############################
# Main Script
#############################
$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
$Global:Error.Clear()

# Start the session
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters
$ServerClientParams = $Session.$StrServerClientParams
$SendRequestParams  = $Session.$StrSendRequestParams

# Run actions
Invoke-MyActions

# Clean up
Stop-PipeSession -SendRequestParams $SendRequestParams -PipeInfo $ServerClientParams.$StrPipeInfo
```

Run with: `.\MyScript.ps1 -InfoDisplay 1 -Wait`

## Running as Administrator

An elevated session runs whatever your request policy allows: see "Security: enforcing a request policy is your responsibility".

To run the server process with elevated privileges:

```powershell
# Via script parameter
.\MyScript.ps1 -AdminRequired

# Via Options hashtable
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrAdminRequired = $True
}
```

This triggers a UAC elevation prompt when spawning the server process.

## FunctionExportTable

The `FunctionExportTable` in `DefineVariables.ps1` controls which functions are exported (public) and which are internal (private).

### Public Functions
These are exported and available to consumers:

| Function | Description |
|----------|-------------|
| `Start-PipeSession` | Sets up a complete pipe session in a single call |
| `Test-PipeSession` | Non-disruptive pipe health check |
| `Get-PipeRequestStatus` | 0.16: Idle / Busy (id, elapsed ms) / Refused / Unreachable, via the health pipe |
| `Stop-PipeRequest` | 0.16: CANCEL the running request; the session stays open |
| `Stop-PipeServer` | 0.16: KILL the server process; the session is lost |
| `Stop-PipeSession` | Clean shutdown with ExitPipe + dispose |
| `Send-Request` | Sends a request from client to server |
| `Set-ObjectParameterSet` | Creates and initialises data structures |
| `ConvertTo-Serial` | Serializes objects to Base64 with optional chunking |
| `ConvertFrom-Serial` | Deserializes Base64 data back to objects |
| `ConvertTo-ParameterSet` | Converts hashtables to parameter strings |
| `Format-MyTextLine` | Text formatting utility |
| `Show-VerboseData` | Displays formatted debug output |
| `Get-MyError` | Formats error information for diagnostics |
| `Write-MyLog` | Logging utility |
| `Exit-Pipe` | Gracefully closes pipe on error conditions |
| `Assert-File` | File assertion utility |
| `Enable-PipeRequestLearning` | 0.20: administrator turns request-policy learn mode on or off for a consumer folder (`-ModuleFolder`, `-Hours` 1-336, `-Stop`) |
| `Get-PipeRequestCommand` | 0.20: scan a consumer's scripts for the commands and functions they send (`-ConsumerRoot`, `-WrapperCommand`, `-IncludeTests`) |
| `Resolve-PipeMaxMessageSize` | 0.20: validate a `MaxMessageSize` value read from a consumer's options file (`-Value`, `-OptionsPath`) |
| `Assert-Folder` | Folder assertion utility |
| `Send-ProgressInfo` | Sends progress messages from server to client |
| `Get-ChunkBufferStatus` | Returns the status of pending chunk transfers |
| `Test-Base64String` | Tests whether a string is structurally valid base64 (used by the `RedactPotentialSecrets` check) |
| `Get-PipeServerLog` / `Show-PipeServerLog` | Find / print the server diagnostics log (see "Server diagnostics log") |
| `Register-PipeEventSource` | Registers the 'NamedPipe' Windows Event Log source (requires administrator) |
| `Enable-MyFunctionTrace` / `Disable-MyFunctionTrace` | Turn function-call tracing on / off (see "Function tracing") |
| `Clear-MyFunctionTraceLog` / `Clear-MyFunctionTraceArchive` | Archive the function-trace log and start a fresh one / prune old archives |
| `Protect-MyFunctionTraceFolder` | Lock down the function-trace log folder; `-Check` reports whether it is locked down |
| `Enable-MyCatchAudit` / `Disable-MyCatchAudit` | Turn the live console echo of caught errors on / off (capture is always on) |
| `Get-MyCatchAuditLog` / `Show-MyCatchAuditSummary` | Read / summarise caught errors, for this process or the persisted log; an elevated run first imports spilled entries (Origin=Spill), and a non-elevated `Show-MyCatchAuditSummary` reports them as 'pending import'; a non-elevated server's health-pipe catch records are spilled the same way. Add `-ImportSpill` to either one, from a non-elevated interactive console, to be asked once (`[y/N]`, default No) whether to import the pending spilled entries now through an elevated step; nothing prompts or elevates without that switch. The offer refuses when the module is not installed in an admin-only location (the Program Files copy), and in a non-interactive run it prints one line and does nothing |
| `Invoke-MyCatchAuditTriage` | Interactively review the persisted catch-audit log (elevated, it first imports spilled entries) and remove only the entries you resolve |
| `Clear-MyCatchAuditLog` / `Clear-MyCatchAuditArchive` | Archive the persisted catch-audit log and start a fresh one / prune old archives |

### Server code paths: an elevated server loads only from administrator-only folders

An elevated server process loads NamedPipe and your module from disk. If a standard user could change those files, they could get
their code run elevated. So, before the server is started (before any UAC prompt), NamedPipe checks its own folder and your
module's folder and the PowerShell it is about to start, and the server checks your module's folder again immediately before
importing it:

- A folder passes only when it, every file and folder in it and every folder above it are owned by SYSTEM, Administrators or
  TrustedInstaller, are not links (junction or symbolic link, judged by reparse tag), and give no other account a write, delete,
  change-permissions or take-ownership right.
- Anything missing, relative, empty, a link, or whose permissions cannot be read does not pass.
- Your module's manifest is read (not run). What it names outside the module folder (`RootModule`, `NestedModules`,
  `RequiredModules` by path, `ScriptsToProcess`, `TypesToProcess`, `FormatsToProcess`, `RequiredAssemblies`) is checked too: for
  a script or module file its whole folder, for any other file the file and its folder. A named path that does not exist, and a
  manifest that is not plain data, are refused.
- The PowerShell executable and its whole installation folder, including `$PSHOME\Modules`, pass the same rule. A junction or
  symbolic link in the path is followed first and the real file is started. PowerShell installed for one user or unzipped into a
  user folder is refused; a Microsoft Store installation may be refused because its folders cannot be read.
- A module path containing `[` or `]` is refused (`Import-Module` would read it as a wildcard pattern).
- The deployed copies under the AllUsers Program Files module paths pass. A module in a user profile, a synced folder or a source
  tree does not.
- **0.19: a folder that does not pass is refused** ("NamedPipe: refusing to start an elevated server ..."); 0.18 warned and
  started. The override for development or a synced folder is `-Options @{ AllowUntrustedModulePath = $true }`, which warns.
  Do not use it for anything that runs unattended or on a shared machine.
- The elevated process also checks NamedPipe's own folder before it loads any NamedPipe code (the same rule, applied with plain
  .NET calls, so a function in the session named like `Get-Acl` cannot change the result), and refuses with "its own folder is
  not admin-only" unless the override is set. The script that does this is already running when it checks, so the check covers
  what is loaded after it.
- The elevated server also drops every entry of its `PSModulePath` that does not pass this rule, so a module installed for the
  current user is not found there: install what your requests need for all users. The four standard module folders are judged as
  folders only; any other entry must pass with everything in it.
- PowerShell 7 puts the current user's module folder back whenever a runspace is opened. The server removes it again after opening
  its own and before and after every request (so a request's own change to `PSModulePath` does not last). Inside one request, a
  job, `Start-ThreadJob`, `ForEach-Object -Parallel` or new runspace still has that folder, and so does the rest of that request:
  there, load modules by full path or set `$env:PSModulePath` again first.
- Code is not analysed: what a module dot-sources or starts by a path built at run time is not followed.
- The checks run once, when the server starts, and add about a second to it.
### Internal Functions (Not Exported)
These are used internally by the module and are not available to consumers:

| Function | Description |
|----------|-------------|
| `Start-PipeServerOrClient` | Establishes server or client pipe (use `Start-PipeSession` instead) |
| `Send-Data` | Serializes and sends data through the pipe |
| `Receive-Data` | Receives and deserializes data from the pipe |
| `Get-SBResult` | Executes scriptblock requests on the server |
| `Set-PipeSecurity` | Creates pipe access control rules |
| `Test-AccessIdentifier` | Validates access identifier strings |
| `Get-NewPipeName` | Generates unique pipe names |
| `Set-Window` / `Set-MyWindowState` | Window position, size and state helpers (vendored; used on the server side) |
| `Publish-SetWindowCode` | Compiles Win32 P/Invoke code |
| `Test-RequestPolicy` | Decides whether a request may run, using the default-deny allowlist and the never-allow list |
| `Resolve-PipeRequestPolicy` / `Read-PipeRequestPolicyFile` | 0.20: the elevated server's policy file loading and merge with a client policy |
| `Resolve-PipeFunctionCall` | 0.20: resolves a function-call request among the consumer module's exported functions |
| `Add-PipeLearnedRequest` / `Read-PipeLearnWindow` | 0.20: learn-mode recording and its time window |
| `Write-PipePolicyEvent` | 0.20: Application log entries 4514-4519; 0.21 adds 4520-4521 |

### Exporting All Functions for Testing

Set `$env:NAMEDPIPE_EXPORT_ALL = '1'` before importing the module to bypass the FunctionExportTable and export all functions:

```powershell
$env:NAMEDPIPE_EXPORT_ALL = '1'
Import-Module -Name NamedPipe -Force -RequiredVersion 0.22   # all functions now available
$env:NAMEDPIPE_EXPORT_ALL = $null                           # clear before importing normally
```

## Debugging the server side

The server runs as a separate, often elevated, process, which used to make it hard to inspect while
a request was in flight. An earlier version of this module carried a custom dynamic breakpoint-list
facility (`Initialize-BPList`/`Set-Breakpoint`/`Remove-Breakpoint`) built to work around that. It was
removed (nothing had called it in a long time) in favour of PowerShell's own built-in remote
debugging, which needs no code in this module at all:

```powershell
# From a session on the SAME machine as the server process:
Enter-PSHostProcess -Id $ServerPID     # $ServerPID is already on DataObject/ServerClientParams
Debug-Runspace -Id 1                   # lists to 1 if there's only one runspace; Get-Runspace to check

# Once attached, use normal debugging commands against the live server process:
Set-PSBreakpoint -Command Get-SBResult
# or plant `Wait-Debugger` at a specific point in a server-side function and it will break
# as soon as a debugger is attached via Enter-PSHostProcess/Debug-Runspace.

Exit-PSHostProcess   # when done
```

This supports full interactive debugging (step, inspect variables, call stack) against the actual
running server process, rather than a pre-planted, more limited breakpoint list - and requires
nothing to be added to a request to enable it.

## Writing a request policy for your own module (0.20+; co-consumers 0.21+)

Read "Security: enforcing a request policy is your responsibility" first: without an Enforce policy shipped by your module, nothing is restricted.

NamedPipe is a library: the elevated server runs what the connected client sends. A request policy narrows that to the few things
your module needs. From 0.20 the policy lives in a file inside **your module's own folder**, read by the **elevated server**, so the
standard-user client cannot supply, loosen or switch it off.

### The file

Create `RequestPolicy.psd1` next to your module manifest, in the folder you install for all users (Program Files). It is a data file
(no code runs when it is read):

```powershell
@{
    SchemaVersion         = 1
    Mode                  = 'Audit'                 # 'Audit' logs what would be refused; 'Enforce' refuses it
    AllowedFunctions      = @('Get-MyThing', 'Set-MyThing')   # functions your module exports (function-call requests)
    AllowedCommands       = @()                     # commands for script-text requests; leave empty if you have none
    RequireFunctionCalls  = $true                   # refuse every script-text request
    AllowComputedArguments = $false                 # $true only permits interpolated strings in arguments
    CoConsumers           = @()                     # 0.21: other modules this session may also serve (see Co-consumers)
}
```

- Names are plain: letters, digits, `_`, `-`, `.`. No wildcards, paths or spaces. At most 500 entries; the file must be under 1 MiB.
- `Mode` missing means `Enforce`. Any key not listed above makes the file invalid.
- Commands on the built-in never-allow list (below) are dropped from the file with a log entry; a file cannot allow them.

### What the server does with it

| Situation | Result |
|---|---|
| No file, and the client set no policy | Today's behaviour (runs whatever the client sends). One Warning, event 4519, so it is visible. |
| No file, but the client set a policy | The client's policy is used as sent, with one Warning (4519): a client policy is not a boundary, because the client can change or drop it. |
| File valid, `Mode = 'Audit'` | Nothing is blocked; each request the policy would refuse writes event 4514. |
| File valid, `Mode = 'Enforce'` | Requests outside the policy are refused before they run; event 4515. |
| File present but invalid, unreadable, or in a folder a standard user can write | **Everything is refused**, event 4516. A broken Enforce policy never falls back to "allow". |
| The client also passes `RequestPolicy` in its options | May only tighten: Enforce wins, lists are intersected, `RequireFunctionCalls` is true if either says so. It can never loosen the file. |

The file is read once, when the elevated server starts; the start-up check already requires your module folder (every file in it, and
every folder above it) to be administrator-only, so the policy file is covered by that check. Edit it, reinstall, and start a new
session to apply a change.

### Never-allow list

These are refused before any allowlist is consulted and cannot be allowed by any policy: `Invoke-Expression` / `iex`, `Add-Type`,
`Invoke-Command` / `icm`, `Start-Job` / `sajb`, `Start-ThreadJob`, `Import-Module` / `ipmo`, `powershell`, `pwsh`, `cmd` (with or
without `.exe`), and any `-EncodedCommand` parameter (or an abbreviation such as `-ec`). Since 0.22 the list also holds `Start-Process`, `New-Object`, `Set-Alias`/`New-Alias`, `wscript`, `cscript`, `mshta`, `rundll32`, `regsvr32` and (0.22.1) `Invoke-Item`, `Invoke-CimMethod`, `Invoke-WmiMethod` and `msiexec`. The check looks at the leaf of a path
(`C:\x\iex.exe`), a module-qualified name, and follows aliases. Dynamic scriptblock creation, member and type expressions,
sub-expressions, `&` and `.` invocation, assignments and redirections are refused by the policy's default-deny syntax check whether
or not they name a command.

### Function-call requests (recommended)

The safest policy removes script text altogether. The client sends only a function **name** and a hashtable of parameters as data:

```powershell
$SendRequestParams.DataObject.Parameters = @{ Name = 'Sample'; Count = 3 }
$SendRequestParams.Type = 'FunctionCall'
$SendRequestParams.DataObject = 'Get-MyThing' | Send-Request @SendRequestParams
```

The elevated server looks the name up **only** among the functions exported by the verified, administrator-only consumer module (not
the session scope, other modules, aliases or paths), checks it against `AllowedFunctions`, checks that every parameter key is a
declared parameter of that function, and calls it by splatting. Nothing the client sends is parsed as PowerShell. A parameter named
`Data` receives the request's data object. Set `RequireFunctionCalls = $true` and no script-text request is accepted at all; the
script-text path remains available for third parties that do not use it.

**The limit of this model.** A listed function is trusted code that runs elevated with whatever the client puts in its parameters.
The policy cannot make a function safe. Consumer-author checklist, for every function you list:

1. Treat every parameter as hostile. Validate it: `[ValidateSet()]`, `[ValidatePattern()]`, `[ValidateRange()]`, typed parameters
   (`[int]`, `[guid]`), and for paths resolve them and check they stay inside the folder you expect.
2. Never pass a parameter value to `Invoke-Expression`, `[scriptblock]::Create()`, `Add-Type`, `Start-Process`, `& $value`, `cmd /c`
   or `powershell -Command`, or build a command string from it.
3. Do not accept a scriptblock, a command name, or a file to run as a parameter.
4. Keep the list short; a function that does a lot (a general "run this action by name" function) is a back door.
5. Return data, not secrets you do not need to return; do not echo parameter values into logs.
6. Install the module in an administrator-only location; the elevated server refuses a module in any other folder.

### Generating a starting list

- **Learn mode (administrator-started, time-bounded).** From an elevated prompt run `Enable-PipeRequestLearning -ModuleFolder
  '<your module folder>' -Hours 24`. A relative `-ModuleFolder` is taken from the current folder. It writes `RequestPolicy.learn.psd1` (one key, `Until`, at most 14 days ahead) into your
  administrator-only module folder. The next elevated server started from that folder records only the **names** of commands and
  functions it is sent (never arguments, never never-allow names) into `RequestPolicy.learned.psd1`, merging with earlier sessions
  and never blocking anything. It writes nothing outside the window. `-Stop` removes the switch. Review the learned file, copy what
  you accept into `RequestPolicy.psd1`, and test. Learn mode never overwrites `RequestPolicy.psd1`, never turns on Enforce, and is
  refused while an Enforce policy is in force. A standard-user client cannot turn it on: only a file in the administrator-only
  folder does.
- **Static scan.** `Get-PipeRequestCommand -ConsumerRoot '<your source folder>'` reads your scripts (no code runs) and lists the
  command names and function names they send, plus anything it could not read statically (`Dynamic`) and anything on the never-allow
  list (`NeverAllowed`).

### Co-consumers: one session for several modules (0.21+)

**Trust.** A co-consumer is trusted with the primary session's elevated process: anything it exports and lists in its own `AllowedFunctions` runs elevated. List only modules you trust and ship. The stricter-Mode rule applies to script text, but each function is judged by its own module's policy, so the weakest listed policy is the weakest link for its functions.

A session loads one module (`ModuleToLoad`). If a workflow needs functions from a second module too (for example a module that
unlocks something and a module that uses it), name the second module in your policy file instead of opening a second elevated
session:

```powershell
@{
    Mode             = 'Enforce'
    AllowedFunctions = @('Get-MyThing')
    CoConsumers      = @('OtherModule')     # module names only: no paths, versions or wildcards (at most 20)
}
```

- The list is read **only from the administrator-only policy file of the module the client named**. A client cannot add a
  co-consumer through the session options, and a co-consumer's own `CoConsumers` list is not followed (no chaining).
- At server start each name is resolved like the primary module (installed copies the server can see, the version in the module's
  `LiveVersion.psd1` first, else the newest), must sit in an administrator-only folder, and must have **its own valid
  `RequestPolicy.psd1`**. Only then is it imported (event 4521). A module with no usable policy is not imported and none of its
  functions can be called (event 4516); the rest of the session carries on.
- A name that is not installed is logged (event 4520) and skipped. Both modules stay optional: neither needs the other to be present.
- A function-call request is looked up among the exports of the primary module and every loaded co-consumer. A name exported by more
  than one is **refused as ambiguous**. A co-consumer's function runs only if its **own** `AllowedFunctions` lists it, judged by its
  **own** `Mode`. The never-allow list applies to all.
- Common parameters (0.22): a function-call request or script text may carry only `-Verbose` and `-ErrorAction Stop` (the text Stop in any case, the enum value or its number 1 (Inquire, 3, is refused); a function's own parameter named like an abbreviation of a common one is not mistaken for it). Every other common parameter (`-ErrorAction SilentlyContinue`, `-Debug`, `-WarningAction`, `-OutVariable`, `-PipelineVariable`, ...) is refused, including aliases and abbreviations in script text; a function-call request that carries one is refused in Audit mode too. A splatted variable (`@name`) is refused in script text. `WhatIf` and `Confirm` are not affected.
- Shared helper names (0.22): a co-consumer may export a name another loaded module already exports only if it is a function whose definition text is exactly the same (the vendored CommonScripts helpers such as `Enable-MyCatchAudit` that VHDTools and VaultTools both carry). Any difference, or a cmdlet, alias or policy-allowed name, refuses the co-consumer (4516, naming the command and both SHA-256 hashes). Both modules must carry the same CommonScripts version (the deploy's Sync keeps them in step). The copy already loaded runs in script text; function calls to a shared name are still refused as ambiguous.
- Script-text requests are judged by the primary's `AllowedCommands`. When the session holds several modules the stricter setting
  wins: `Enforce` if any of them enforces, and `RequireFunctionCalls` if any of them requires it.
- The set is fixed when the elevated server starts. To change it, edit the policy file and start a new session.
- `Get-PipeRequestStatus -PipeInfo $PipeInfo -Policy` reports the policy source, mode, counts, each co-consumer with its mode, and
  any skipped name. It is a consistency check for your script, not a security boundary.

### Logs

Application log, source `NamedPipe`. Entries name the command and the reason, never an argument value.

| Id | Level | Meaning |
|---|---|---|
| 4514 | Warning | Audit: allowed to run only because of Audit mode |
| 4515 | Warning | Enforce: request refused (first command or function and reason) |
| 4516 | Error | Policy file invalid, unreadable or not administrator-only: everything refused |
| 4517 | Information | Learn mode started, stopped, or refused to start |
| 4518 | Warning | A policy entry was ignored (for example a never-allow name) |
| 4519 | Warning | No policy file: either no policy is in force at all, or only the (unprotected) client policy is |
| 4520 | Warning | A co-consumer named in the policy is not installed, so it is skipped |
| 4521 | Information | A co-consumer module was loaded under its own policy |

### Limits to be aware of

- Audit is a measuring tool, not a boundary. Move to Enforce once the log is quiet.
- The policy is chosen when the elevated server starts, from the consumer module the session names. A hostile process that starts
  its own elevated session still needs the user to accept a UAC prompt, and it cannot change the policy of a session that is already
  open.
- Without a policy file (and without a client policy) there is no restriction; the 4519 warning is the only sign. A client policy alone is not a boundary either.

### Message size

`MaxMessageSize` (characters of one serialized message) defaults to 268,435,456. Most modules never send anything near that: a value
of about 1,048,576 is a sensible limit unless you move large data. To let your own options file set it, call
`Resolve-PipeMaxMessageSize -Value $Stored.MaxMessageSize -OptionsPath $OptionsPath` and put a non-null result into the session
options. It honours only a real whole number from 1 to 2147483647, and only when the options file is administrator-only; otherwise
it warns and returns `$null`, so the default stays.

## Troubleshooting

### Pipe hangs on Security request
**Cause**: High serialization depth on ACL objects.
**Solution**: Ensure Depth is 2 (default). Never use Depth > 10 with ACL objects.

### Data appears truncated
**Cause**: Serialization depth too low for the object being sent.
**Solution**: Increase depth with `-Depth` parameter. Watch for the truncation warning message.

### Server window closes immediately
**Cause**: Error during startup or connection.
**Solution**: Run with `-Wait` to keep the server window open so you can see error messages.

### Connection timeout
**Cause**: Server not ready when client tries to connect, or pipe name mismatch.
**Solution**: Increase `ServerWaitTimeout` (seconds) and/or `ClientConnectTimeout` (milliseconds).

### "timed out ... waiting for the next chunk of transfer ..." (v0.13+)
**Cause**: A chunked transfer started (the first chunk arrived) but the sender stopped sending
before finishing it - a crash, a dropped connection, or a hung process on the sending side. This
is NOT the same as a slow server-side operation - the initial wait for a request/response has no
timeout at all, precisely so a genuinely long-running operation is never mistaken for a stall.
**Solution**: This is a real failure on the sending side, not a false positive to tune away in the
normal case. If a specific environment's link is unusually slow BETWEEN chunks of a single large
transfer (not the initial wait), increase `ChunkReadTimeout` (milliseconds, default 30000).

### "Module not found" in server process
**Cause**: The `ModuleToLoad` entry cannot be resolved, or a request needs a module the server cannot find. An elevated server only
searches administrator-only folders.
**Solution**: Install the module for all users, or give its `.psd1` in `ModuleToLoad.Path`.

### "NamedPipe: refusing to start an elevated server ..." (v0.19+)
**Cause**: The NamedPipe folder, your module's folder (or something its manifest names) or the PowerShell installation is not
administrator-only; the message names the first finding.
**Solution**: Install the modules and PowerShell for all users, under Program Files. For development or a synced folder only, pass
`AllowUntrustedModulePath = $true`.

### "... over the MaxMessageSize limit ..." or "Pipe line rejected ..." (v0.19+)
**Cause**: A request or result is larger than `MaxMessageSize`, or a peer sent an over-long line.
**Solution**: Return less (select the properties you need), lower `Depth`, or raise `MaxMessageSize` when you start the session.

### OutOfMemoryException
**Cause**: Serialization depth too high for complex/recursive objects.
**Solution**: Reduce Depth (default 2 is safe). This commonly occurs with ACL objects at Depth > 10.

### Debug output appearing when not expected
**Cause**: InfoDisplay bitmask has bits set that enable unwanted output.
**Solution**: Set InfoDisplay to 0 for silent operation. Use 1 for progress only, 2 for verbose data, 4 for debug, 8 to keep the server diagnostics log on a clean run, or combine (e.g. 15=all).

### "Function not found" errors
**Cause**: Attempting to call an internal function that is no longer exported in v0.4.
**Solution**: Use `Start-PipeSession` instead of calling `Start-PipeServerOrClient` directly. See the FunctionExportTable section for which functions are public.

### Multiple UAC prompts when a shared session is expected
**Cause**: The pre-opened `$Session` variable is not being found by the scope-walk, so each
function call opens a new server instead of reusing the existing one.
**Solution**: Change `$Session = New-VHDPipeSession` to `$Script:Session = New-VHDPipeSession`
in the calling script. See the "Sharing a Session Across Multiple Calls" section.

### Module on a mapped drive is not found by the elevated server
**Cause**: A drive mapped for your account is not mapped in the elevated process.
**Solution**: Install the module under Program Files. For development only, use a UNC path in `ModuleToLoad.Path` together with
`AllowUntrustedModulePath`.

### "Pipe frame rejected ..." or "Receive-Data: ... frame id ..." (v0.17+)
**Cause**: A line on the data pipe failed the integrity check (see "What's New in v0.17"). Most often the client window
loaded NamedPipe before it was updated and is talking to a freshly started server of a different build.
**Solution**: Close the client PowerShell window and any server window it started, open a fresh window and retry. If it
recurs from a fresh session, keep the catch-audit record (`Get-MyCatchAuditLog`) and report it; do not just retry.

### "Send-Request: an earlier timed request on this session is still unresolved ..." (v0.17+)
**Cause**: An earlier `Send-Request -NoKillOnTimeout` timed out and the server did not honour the cancel, so its answer is
still pending on the pipe. `Send-Request` refuses to send another request rather than hand you the earlier request's answer.
**Solution**: `Stop-PipeSession` (add `-Force` if it does not close) and start a new session. The message is returned in `.Error`.

### "Start-PipeServerOrClient: refusing to use the pipe - it is served by process X, not the server process Y this session started" (v0.18+)
**Cause**: The pipe name was answered by a process other than the server `Start-PipeSession` had just started, so the client sent
nothing (no nonce, no request). Usual causes are another program using the same pipe name, or a leftover server from an earlier session
that has not yet exited. The refusal is also recorded in the catch audit.
**Solution**: Close the leftover window or wait for it to exit and start again. If it recurs with nothing else running and you need to
see whether the check itself is wrong, start the session once with `VerifyServerPid = $false` and report what you saw; do not leave
it off.

### "Pipe frame rejected: ... direction ..." (v0.18+)
**Cause**: A frame arrived marked for the other direction (a request where a response was expected, or the reverse). Both ends of a
session are the same module version, so this is an anomaly rather than a version mix-up.
**Solution**: Treat it like the other frame rejections above: keep the catch-audit record, restart the session and report it if it recurs.

### "Request blocked by pipe request policy: ..." or "Function call refused: ..." (v0.20+)
**Cause**: The server's request policy (`RequestPolicy.psd1` in the consumer module folder, or the session's `RequestPolicy`) refused the
request. Reasons name a command or function (`command not allowed`, `command never allowed`, `function '<name>' is not in
AllowedFunctions`, `function '<name>' is not exported by the consumer module`, `script-text request refused: this policy requires
function-call requests`). Under Enforce each refusal is also an Application log entry (source `NamedPipe`, event id 4515); if the policy file
itself could not be used, every request is refused and the entry is 4516.
**Solution**: Read the log entry, then either fix the request (use a function-call request, correct the name) or add the command or
function to `RequestPolicy.psd1` in the administrator-only module folder and start a new session. A name on the never-allow list
cannot be added.

### Migrating from v0.2
**Problem**: Scripts written for v0.2 call `Start-PipeServerOrClient` directly.
**Solution**: Replace the boilerplate with `Start-PipeSession`/`Stop-PipeSession`. See the Quick Start section.
