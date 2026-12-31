# Using NamedPipe from a script

A practical guide for script authors. Use NamedPipe when a non-elevated script needs to run something elevated without
relaunching itself: `Start-PipeSession` spawns a separate (optionally administrator) PowerShell process and gives you a
duplex pipe to send scriptblocks to. For architecture, every option and the full API, see [USERGUIDE.md](../USERGUIDE.md).

Pin the version you tested against (`-RequiredVersion`), and repin every consumer when you move to a newer one.
`RedactPotentialSecrets` is on by default. The module does not export `Set-Window` / `Publish-SetWindowCode`; a consumer
that needs them carries its own copy.

**Server-side failures surface.** `Get-SBResult` sets `$ErrorActionPreference` in both the module and the global scope, so a
scriptblock that fails on the elevated server returns with `$StrError` populated instead of looking like a success. (A module
function resolves that preference from the global scope, never from its caller, so setting it only locally was not enough.)

## Minimal pattern

```powershell
Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
Import-Module -Name NamedPipe -Force -RequiredVersion <version> -ErrorAction Stop

$Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
$Session = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
    $StrAdminRequired = $True       # spawns elevated server (single UAC prompt)
    $StrWait          = $False      # close server window after pipe closes
    $StrNoExitOnError = $False      # $True also echoes a server-side error to the console; you check .Error either way
    $StrInfoDisplay   = 0           # 0=silent, 1=progress, 2=verbose, 4=debug
    $StrDepth         = 4           # serialization depth (keep <=10 for ACLs)
}
$ServerClientParams = $Session.$StrServerClientParams
$SendRequestParams  = $Session.$StrSendRequestParams
$SendRequestParams.$StrType = $StrScriptBlock

try
{
    $cmd = 'Get-Service | Select-Object Name, Status'
    $SendRequestParams.$StrDataObject = $cmd | Send-Request @SendRequestParams
    $rows = $SendRequestParams.$StrDataObject.$StrResult
    if ($SendRequestParams.$StrDataObject.$StrError)
    { Write-Host ('server error: {0}' -f $SendRequestParams.$StrDataObject.$StrError) -ForegroundColor Red }
}
finally
{
    Stop-PipeSession -SendRequestParams $SendRequestParams `
        -PipeInfo $ServerClientParams.$StrPipeInfo
}
```

## Lazy-create-and-reuse pattern (one UAC prompt, multiple sections)

When a script has many independent sections, each requesting work over the pipe, lazy-create the session on first use and
reuse it. Use `Test-PipeSession` to detect a stale connection.

```powershell
$Script:PipeSession            = $null
$Script:PipeServerClientParams = $null
$Script:PipeSendRequestParams  = $null

function Get-AdminPipeSession
{
    if ($Script:PipeSession -and
        (Test-PipeSession -PipeInfo $Script:PipeServerClientParams.$StrPipeInfo))
    { return $Script:PipeSession }

    Remove-Module -Name NamedPipe -Force -ErrorAction SilentlyContinue
    Import-Module -Name NamedPipe -Force -RequiredVersion <version> -ErrorAction Stop

    $Private:MyBoundParameters = $PSCmdlet.MyInvocation.BoundParameters
    $Script:PipeSession = Start-PipeSession -MyParameters $Private:MyBoundParameters -Options @{
        $StrAdminRequired = $True
        $StrWait          = $False
        $StrNoExitOnError = $False
        $StrInfoDisplay   = 0
        $StrDepth         = 4
    }
    $Script:PipeServerClientParams = $Script:PipeSession.$StrServerClientParams
    $Script:PipeSendRequestParams  = $Script:PipeSession.$StrSendRequestParams
    $Script:PipeSendRequestParams.$StrType = $StrScriptBlock
    return $Script:PipeSession
}

function Stop-AdminPipeSession
{
    if ($Script:PipeSession)
    {
        Stop-PipeSession -SendRequestParams $Script:PipeSendRequestParams `
            -PipeInfo $Script:PipeServerClientParams.$StrPipeInfo
        $Script:PipeSession = $null
    }
}

function Invoke-AdminCommand
{
    Param ([Parameter(Mandatory)][String]$Command)
    $null = Get-AdminPipeSession
    $Script:PipeSendRequestParams.$StrDataObject = $Command | Send-Request @Script:PipeSendRequestParams
    if ($Script:PipeSendRequestParams.$StrDataObject.$StrError)
    {
        Write-Host ('  ! server error: {0}' -f $Script:PipeSendRequestParams.$StrDataObject.$StrError) -ForegroundColor Red
    }
    return $Script:PipeSendRequestParams.$StrDataObject.$StrResult
}

# Each section just calls Invoke-AdminCommand; the UAC prompt fires once, on the first call.
# Always wrap the work in try/finally and call Stop-AdminPipeSession at the end.
```

## Sending work - what to put in `$Command`

`Send-Request` sends the value of `$SendRequestParams.$StrDataObject` (a string) and the server runs it as a scriptblock. The
result of the scriptblock comes back in `$StrResult`. Errors come back in `$StrError`.

- **Use a self-contained scriptblock string.** Every variable the body needs must either be defined inside the string or
  substituted in by the caller. The server has its own scope; `$Script:Foo`, `$using:Foo`, etc. from the caller are NOT available.
- **Return structured data.** Emit `[PSCustomObject]@{...}` records and process them on the caller side. Avoid `Write-Host`
  inside the command - it goes to the server's hidden window, not your console.
- **Helper functions.** Define them inside the command string (function definitions at the top of the scriptblock work fine),
  or build a `$Script:AdminPrelude` text variable and prepend it to every command.
- **Stamps and other caller state.** Embed the value by string-formatting it into the command before sending, e.g.
  `$cmd = ('$stamp = "{0}"; ...' -f $Script:Stamp)`.

## Requests that might hang - give them a timeout (0.16+)

By default `Send-Request` waits for ever. For anything that could loop or block, say how long you are prepared to wait:

```powershell
$SendRequestParams.$StrDataObject = $Command | Send-Request @SendRequestParams -TimeoutSeconds 60 -MaxRuntimeSeconds 1800
$r = $SendRequestParams.$StrDataObject
if ($r.$StrCancelled)      { <# stopped; the session is still open #> }
elseif ($r.$StrTimedOut)   { <# server was terminated; open a new session #> }
```

- `-TimeoutSeconds` is an inactivity limit: each `Send-ProgressInfo` message restarts it. `-MaxRuntimeSeconds` is the
  absolute cap that progress cannot extend. Use both for a long job that reports progress.
- A cancel keeps the session; a request that cannot be cancelled gets the server killed (use `-NoKillOnTimeout` to
  decide yourself). Either way the work is **abandoned, not rolled back** - keep destructive steps repeatable.
- From another runspace, `Get-PipeRequestStatus`, `Stop-PipeRequest` and `Stop-PipeServer` work on the same
  `PipeInfo`, including against an elevated server from a non-elevated caller.
- A server started with `Wait` stays open for `WaitSeconds` (default 300), not for ever.
- **0.17: after a timeout whose cancel was NOT honoured (`-NoKillOnTimeout`), do not send another request on that session.**
  `Send-Request` now refuses with an error saying so; call `Stop-PipeSession` and start a new session.
- **0.17: every pipe line is authenticated and integrity-checked.** An `.Error` starting `Pipe frame rejected`, `Receive-Data: response carries
  frame id` or `Receive-Data: request frame id` means a line was altered, truncated, forged, replayed, from a different module version, or a stale response. It is also written to the
  catch-audit log. It should never happen in normal use: keep the audit record and report it rather than retrying blindly.

- **0.18: the client checks which process serves the pipe, and an elevated server takes the nonce over the pipe.** `Start-PipeSession`
  fails with `refusing to use the pipe - it is served by process X, not the server process Y this session started` if another process
  answers the pipe name (nothing is sent). Nothing in your script changes; do not turn `VerifyServerPid` off except to diagnose that
  message. Frames now carry a direction (`NPF3`); a "not an NPF3 frame" error from a peer on 0.17 is the usual version-mix symptom.
- **0.18: to learn what a `RequestPolicy` would refuse before enforcing it, add `Mode = 'Audit'` to the policy.** Nothing is blocked;
  each request the policy would have refused writes one Warning to the Application log (source `NamedPipe`, event id 4514) with the
  request id, the first command and the reasons - never the request text or values. Remove `Mode` to enforce.

- **0.19: an elevated session only starts from administrator-only folders.** NamedPipe and your module (`ModuleToLoad.Path`) must be
  installed for all users (Program Files); otherwise `Start-PipeSession` throws "refusing to start an elevated server", before any
  UAC prompt. The check covers every file in those folders, what the manifest names outside them, and the PowerShell
  installation itself (per-user PowerShell is refused). The elevated process repeats the check on NamedPipe's own folder before
  it loads any NamedPipe code, and does not depend on command names to do so. Development or synced folder only:
  `-Options @{ AllowUntrustedModulePath = $true }`. The elevated server also does not see current-user modules. PowerShell 7
  limit: once a request starts a new runspace, the rest of that request sees them again, as does the inside of a job it starts,
  so load by full path there. A request's change to `PSModulePath` does not last beyond the request, and a module path
  containing `[` or `]` is refused.
- **0.19: messages are limited to `MaxMessageSize` characters** (default 256 M). An over-limit request or result comes back in
  `.Error`; return less or raise the option.
- **0.20: put a `RequestPolicy.psd1` in your module's folder.** The elevated server reads it itself (a client can only tighten it),
  refuses a built-in never-allow list, and can accept function-call requests (`Send-Request -Type FunctionCall`) that carry a
  function name and data instead of script text. See "Writing a request policy for your own module" below.
- **Without a policy file or `RequestPolicy`, or with `Mode = 'Audit'`, the server runs whatever your script sends.** Never build a
  command from input you do not trust.

**Fail closed (0.22).** Pass `RequestPolicy = @{ RequirePolicyFile = $true }` in the session options and a missing `RequestPolicy.psd1` makes the server refuse everything (4516) instead of running it; with a file present it changes nothing. Prefer function calls to script text.

**Security.** Enforcing a request policy is the consumer's responsibility. No `RequestPolicy.psd1` means the elevated server runs whatever the client sends; `Mode = 'Audit'` only logs (4514); only `Mode = 'Enforce'` in an administrator-only policy file refuses (4515). Ship Enforce, and move from Audit once the log shows no 4514. NamedPipe cannot enforce a policy for a consumer that ships none or ships Audit.

## Writing a request policy for your own module (0.20+; co-consumers 0.21+)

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

## Common pitfalls

- **`$PipeOptions[$StrModuleToLoad]` from a consumer module's scope.** The exported `$Str*` variables are `$null` in PS7
  consumer-module scope, and `$PipeOptions[$null]` silently sets a null-keyed entry. Use the literal string `'ModuleToLoad'`
  in consumer code (see "Consumer Module Import" in the user guide).
- **Skipping `Stop-PipeSession`.** It leaves the elevated server window open. Always wrap requests in
  `try { } finally { Stop-PipeSession ... }`.
- **`Depth > 10` with ACL objects.** The recursive ACL graph causes an OutOfMemoryException. The default `$StrDepth = 2` is
  safe; only raise it if you know the payload shape.
- **`$_` in a built command string.** When you build the command with `-replace`, .NET regex expands `$_` in the replacement
  to the whole input string. Write `$$_` for a literal `$_`, or use `[regex]::Replace` with a scriptblock replacement.
