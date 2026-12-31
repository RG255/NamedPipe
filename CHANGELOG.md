# NamedPipe Changelog

## Version 0.22 - 2026-12-22 (supersedes 0.21; live from 2026-12-22)

Theme: fixes from two external reviews of 0.21.0. Each finding was checked against the code first.

### Release 0.22.2 (2026-12-30, no change to the code)

- The manifest names the GitHub release (`PrivateData.Release`), because the folder keeps the module version.
- README: one command installs or updates the module from the release zip, for PowerShell 7 and Windows PowerShell 5.1, and the reasons for installing it this way. `Tests\ReadmeInstall.Tests.ps1` runs that command on scratch folders. The PowerShell versions it was tested on are listed.
- Four tests no longer fail when PowerShell was started through a link to its folder.
- README: says what to install to run the tests: Pester 5, because the Pester 3.4.0 that comes with Windows cannot run them.

### Second review (2026-12-25, amended in place, no version change, no consumer change)

- **Crash log (finding 275).** The log a failing server writes again holds the line number and the whole stack trace.
- **`Enable-PipeRequestLearning` (finding 276).** A relative folder is made absolute before anything is changed, so the permissions are set on the folder you named.
- **Exit handler.** The handler that closes the server when PowerShell exits had lost its reference to the pipe and did nothing. It works now.

### Repo review fixes (amended in place, no version change, no consumer change)

- **Common parameters (finding 9).** A request may carry only `-Verbose` and `-ErrorAction Stop`. Every other common parameter (`-ErrorAction SilentlyContinue`/`Ignore`/`Continue`, `-Debug`, `-WarningAction`, `-InformationAction`, `-ProgressAction`, the `*Variable` ones, `-OutBuffer`, `-PipelineVariable`) is refused, so a `Write-Error` inside an allowed function can no longer be turned into a success. Function calls: refused in every Mode, like a parameter the function does not have (a request the policy cannot pass on as written is never run, also in Audit; the refusal names the parameter). `ErrorAction` accepts Stop as the text in any case, the enum value or its number 1 (Inquire, 3, is refused); a function's own parameter named like an abbreviation of a common one is not mistaken for it (values may arrive deserialized). Script text: the same rule, for the name, its aliases (`-ea`, `-ev`, `-ov`, `-wa`, ...) and any abbreviation that can only mean a common parameter, in both the `-ea Stop` and `-ea:Stop` forms; a value that is not a literal Stop is refused; a name that is exactly one of the called command's own parameters is not treated as a common parameter. A splatted variable (`@name`) is refused in script text, because it could carry any parameter. `WhatIf` and `Confirm` are not common parameters in this sense (a function has them only if it declares ShouldProcess) and stay allowed: `-Confirm:$false` only silences a prompt the non-interactive server cannot answer, and `-WhatIf` makes the function do nothing, it cannot widen what runs.
- **A reply that cannot be serialized (finding 10).** `Send-Data` on the server used to catch the failure and return, so the client waited for ever. Nothing written yet: a short error reply takes the result's place. Part of a message written, or the error reply fails too: the connection is closed so the client gets an error. A failed progress message is dropped (nothing written, connection kept), never sent as a reply.
- **Session secret (finding 11).** When the client is already elevated and starts the server without a UAC prompt, the nonce is also kept off the spawn command line; the first-connect handshake (nonce adopted from the starting process only), PID hand-off and re-listen work the same for this route.
- **Falsy Data (finding 12).** `Data` of `0`, `$false` or an empty string is passed to script-text requests (the test is `$null -ne`, as for function calls).
- Tests: `Tests\ReviewFindings.Tests.ps1`.
### 0.22.1 (amended in place; no consumer repin)

- **Redaction.** `RedactPattern` bit 4 (`Command`) is not run (0.22), but the text it was meant to scrub used to be shown and traced unredacted. The server now hides the whole display and trace line (`<hidden: RedactPattern.Command is no longer supported>`), and `Start-PipeSession` warns once. No supplied consumer sets bit 4.
- **Fail closed.** `Get-PipeReservedCommandName` throws when the list cannot be built; the server then loads no co-consumer (4516, "could not be worked out") instead of checking against an empty list.
- **Never-allow list:** adds `Invoke-Item` (`ii`), `Invoke-CimMethod`, `Invoke-WmiMethod`, `msiexec`. The list applies to request text only, never to function bodies; no consumer sends these in request text (VHDTools, VaultTools and ConfigureDefender send function calls with `AllowedCommands = @()`). `Register-ScheduledTask` is NOT added: the scheduled-task helpers vendored into Macrium send it as script text, so it needs a decision first.
- **Start-PipeSession** warns when the server does not answer within 10 seconds and stops waiting at once when the server process has exited.
- **Policy status:** the POLICY line has an optional `;script=<mode>` and `Get-PipeRequestStatus -Policy` returns `ScriptMode`, because script text can be Enforce while the primary reports Audit.
- `Tests\Test-ElevatedCodePath.ps1` says it needs `HKLM\SOFTWARE\NamedPipe\AllowUntrustedModulePath = 1`.

### Security

- **Provider-qualified variables refused (critical).** `Test-RequestPolicy` allowed any variable expression, so `${C:\file}`, `$env:NAME` and `$function:Name` passed an allowlist that named only harmless commands. A variable whose path is drive-qualified is now refused, also inside an expandable string. Script text stays the weaker path: avoid it, or rely on this check and the never-allow list.
- **Trailing `&` refused** (PowerShell 7 background operator).
- **Longer never-allow list:** `Start-Process`/`saps`/`start`, `New-Object`, `Set-Alias`/`sal`, `New-Alias`/`nal`, `wscript`, `cscript`, `mshta`, `rundll32`, `regsvr32`. The three supplied consumers send function calls only, so none is affected.
- **No code from a start option.** `RedactPattern` bit 4 (`Command`) made the elevated server run a ScriptBlock taken from the start options. It is no longer run; bits 1 and 2 are unchanged. (Options come from the starting process, not from a connected client, but a start option must not run code in the server.)
- **`AllowUntrustedModulePath` needs a machine-wide switch.** An elevated server honours it only when the DWORD `AllowUntrustedModulePath` = 1 exists under `HKLM\SOFTWARE\NamedPipe` (administrator-writable); otherwise it warns and ignores the override. Development sessions that run elevated from a source tree need this value set once.
- **Separate script-text policy.** An Enforce co-consumer used to turn the primary's function-call Mode to Enforce. The shared policy is no longer modified: script text is judged by the stricter of the primary and its co-consumers, function calls by their owner's policy.
- **Co-consumers cannot shadow commands.** A co-consumer that exports a name the primary exports or allows, or that an earlier co-consumer exports, is refused (4516) - unless the shared name is a function whose definition text is exactly the same in both modules (the vendored CommonScripts helpers such as `*-MyCatchAudit*` and `*-MyFunctionTrace*`, which VHDTools and VaultTools both carry). The check runs after the import (`-NoClobber`), compares the function definition text, and on any difference, or for a cmdlet, alias or name a policy allows, removes the module again and logs 4516 naming the command and both SHA-256 hashes. For an allowed identical name the copy already loaded (primary first, then earlier co-consumers) is the one that runs in script text; the co-consumer keeps its own copy inside its module. The shared helpers hold no module state: they use `$env:`, `$Global:` variables and their parameters. Both modules must carry the same CommonScripts version.
- **Health pipe:** the server confirms that the pipe it stops is served by its own process before sending the token.

### Added

- **`RequirePolicyFile`** (key of the client `RequestPolicy` start option, value `$true`): when the consumer module ships no `RequestPolicy.psd1`, every request is refused (4516, source `failed`) instead of running. A present file is unaffected (an Audit file stays Audit). ConfigureDefender, VHDTools and VaultTools can opt in with `RequestPolicy = @{ RequirePolicyFile = $true }`.
- **Ready wait.** `Start-PipeSession` waits (best effort, at most 10 seconds) until `Test-PipeSession` succeeds before returning.
- `Get-PipeReservedCommandName` (internal).

### Fixed

- `InitialiseModule.psm1` finds `NamedPipe.psd1` beside itself, so a copy extracted into a folder not named `NamedPipe` imports.
- Removed the leftover `Tests\HealthPipeTest.ps1` (fixed pipe name, no token).

### Limits and notes

- The default `MaxMessageSize` (256 million characters) is unchanged: lowering it needs measured transfer sizes for VaultTools. Consumers can set a smaller value through `Resolve-PipeMaxMessageSize`.
- Not covered by tests: anything that needs a real elevated server (the registry switch, the ready wait with co-consumers).
- Tests: `Tests\Review022.Tests.ps1`.
## Version 0.21 - 2026-12-18 (superseded by 0.22; was live 2026-12-19 to 2026-12-22)

Theme: co-consumer sessions - one elevated session serves the primary consumer module plus modules it names, each under its own policy.

### Added

- **`CoConsumers` key in `RequestPolicy.psd1`** (a list of module names, at most 20; no paths, wildcards or versions; `NamedPipe` is
  refused; duplicates dropped). Read only from the administrator-only policy file of the module named in the client's `ModuleToLoad`;
  a client policy cannot add one and a co-consumer's own `CoConsumers` list is not followed. The list is read once at server start.
- **`Resolve-PipeCoConsumer` (internal).** For each name: finds the installed copy (the version in `LiveVersion.psd1` first, else the
  newest; an elevated server prefers a copy in an administrator-only folder), applies the same checks as the primary
  (`Resolve-PipeServerModule`, administrator-only folder for an elevated server), requires the co-consumer's own valid
  `RequestPolicy.psd1`, then imports it in the server. Not installed: event 4520, skipped. No, invalid or non-admin-only policy: event
  4516, not imported. Loaded: event 4521.
- **Function-call resolution** looks among the primary's exports and each loaded co-consumer's exports. A name exported by more than
  one module is refused as ambiguous. A co-consumer's function runs only if its own `AllowedFunctions` lists it, under its own
  `Mode`; refusal text carries `[co-consumer Name]`. The never-allow list applies to all.
- **Stricter setting wins** for script text: Enforce if any loaded module enforces, `RequireFunctionCalls` if any requires it.
- **Events 4520 (Warning, co-consumer not installed) and 4521 (Information, co-consumer loaded).** 4514-4519 are reused with the
  co-consumer name in the message.
- **Health command `POLICY`** and **`Get-PipeRequestStatus -Policy`**: policy source, mode, counts, each co-consumer with its mode and
  skipped names. Counts, modes and names only; a consistency check, not a boundary.
- Tests: `Tests\CoConsumer021.Tests.ps1`.

### Documentation (2026-12-21, no code change)

- New USERGUIDE section "Security: enforcing a request policy is your responsibility" (no policy = unrestricted, Audit only logs 4514, Enforce refuses 4515; the consumer must ship an administrator-only Enforce policy), linked from "Running as Administrator" and "Writing a request policy"; short forms in README and Docs\UsingFromScripts.md; trust warning under Co-consumers.

### Limits

- The co-consumer set is fixed when the elevated server starts; a change needs a new session.
- Learn mode records the primary module only.
- The client policy tightens only the primary's policy; a co-consumer is governed by its own file alone.

## Version 0.20 - 2026-12-18 (supersedes 0.19)

Theme: the request policy moves to the elevated server and the consumer's own folder; function-call requests; learn mode; logging.

### Added

- **Server-side `RequestPolicy.psd1`.** Read once at elevated server start from the consumer module's folder (data only, via
  `Import-PowerShellDataFile`). Keys: `SchemaVersion`, `Mode` (`Audit` / `Enforce`, missing means Enforce), `AllowedCommands`,
  `AllowedFunctions`, `AllowComputedArguments`, `RequireFunctionCalls`. A client `RequestPolicy` may only tighten it (Enforce wins,
  lists intersect). No file and no client policy: today's behaviour, with a Warning (4519). A file that is invalid, unreadable or
  not administrator-only: every request refused (4516). The start-up folder check already covers the file.
- **Built-in never-allow list**, applied before any allowlist and not removable by a file: `Invoke-Expression`/`iex`, `Add-Type`,
  `Invoke-Command`/`icm`, `Start-Job`/`sajb`, `Start-ThreadJob`, `Import-Module`/`ipmo`, `powershell`, `pwsh`, `cmd`, and any
  `-EncodedCommand` (including abbreviations). Path leaves, module-qualified names and aliases are resolved first. The policy
  check already refused member, type, convert, scriptblock, sub-expression, `&`, `.`, assignment, redirection and pipeline-chain
  constructs by node type; tests now prove it.
- **Function-call requests**: `Send-Request -Type FunctionCall`. The request is a function name, the parameters are data. The server
  looks the name up only among the functions the verified consumer module exports, checks `AllowedFunctions`, checks every
  parameter key against the function's declared parameters, and splats. `RequireFunctionCalls = $true` refuses all script text.
- **Learn mode**: `Enable-PipeRequestLearning` (administrator, time-bounded, 14 days at most) writes `RequestPolicy.learn.psd1` in the
  consumer's administrator-only folder. While the window is open the server records command and function names (never arguments,
  never never-allow names) into `RequestPolicy.learned.psd1`, blocks nothing, and never touches `RequestPolicy.psd1`. Refused
  while an Enforce policy is in force.
- **`Get-PipeRequestCommand`**: static scan of a consumer's scripts for the commands and functions they send.
- **`Resolve-PipeMaxMessageSize`**: reads a `MaxMessageSize` value from a consumer's options safely (a real whole number from 1 to
  2147483647, only from an administrator-only file; otherwise a warning and `$null`).
- **Event Log** (source `NamedPipe`): 4515 refusal under Enforce, 4516 policy load failure, 4517 learn start/stop/refused, 4518
  ignored entry, 4519 no policy. 4514 (Audit) is unchanged. Entries carry command names and reasons, never arguments.
- `Tests\Policy020.Tests.ps1`.

### Changed

- `Add-Type` and the other never-allow names now report `command never allowed` rather than `command not allowed`.
- The default `MaxMessageSize` is unchanged (268,435,456). Measured largest legitimate messages in this module's own tests are
  under 100 KB; about 1,048,576 is a sensible per-consumer value.

### Fixed

- **A session that had read from the pipe could not be passed to `Start-PipeServerOrClient -SerialData` (present since 0.19).** The
  bounded line reader kept its 64 K buffers as a property on the `StreamReader`, so serialising the session (as a reconnect or a
  hand-off script does with `ConvertTo-Serial`) produced about 1.7 million characters, which is split into chunks; a chunk list is not
  a valid `-SerialData` string and the call failed with "The input is not a valid Base-64 string". The state is now kept beside the
  reader in a weak table and adds no property to it; a session serialises to about 18,000 characters again. `Tests\Serialise020.Tests.ps1`.
- `Send-Data` now writes a catch-audit entry when sending fails (for example a write to a pipe writer that is already closed). The
  error was already returned to the caller in `.Error`; it was just not recorded.
- `Tests\Start-PipeTest.ps1` passes the session to the reconnect as one UTF-8 string without chunking.

### Tests

- The admin-only tree tests no longer assume the account that owns the temp folder. `Tests\TestFixtureTrust.ps1` trusts, for those
  tests only, the accounts that hold rights on the fixture folder and its parents (never Everyone, Users or Authenticated Users), so
  they pass for a standard user, an administrator or a profile owned by another account. Production trust rules are unchanged.

- Audit019.Tests.ps1 now runs with a throwaway ProgramData: its re-imported forced copies sent on a pipe whose server had gone, and since Send-Data audits that failure the entries reached the real catch-audit log. Serialise020.Tests.ps1 asserts the real Send-Data entry is written, into a throwaway folder.

### Not changed

- The elevated-start folder checks, frame format and nonce handover are as in 0.19.

## Version 0.19 - 2026-12-16 (supersedes 0.18)

Theme: what an elevated server may load, which account a pipe is granted to, and how much a peer can make the other end buffer.

### Changed (check these before moving a script to 0.19)

- **An elevated server refuses code a standard user could change.** Before the server process is started (so before any UAC
  prompt), the NamedPipe folder and the consumer module's folder, every file and folder in them, and every folder above them must
  be owned by and writable only by SYSTEM, Administrators or TrustedInstaller; anything missing, linked or unreadable counts as
  not safe. What a module manifest names outside its folder (nested modules, scripts, assemblies, type and format files) is
  checked too, and a named file that does not exist or a manifest that cannot be read as data is refused. 0.18 only warned.
  Install modules under the all-users Program Files module path. For a development or synced folder only, pass
  `-Options @{ AllowUntrustedModulePath = $true }` (a real `$true`); it warns instead.
- **The elevated process checks NamedPipe's own folder itself, before it loads any of NamedPipe's code.** The server's bootstrap
  judges the folder it was started from (every file and folder in it, and every folder above it, no links) with plain .NET calls
  only, so a function named like a cmdlet (for example `Get-Acl` or `Get-ChildItem`) defined in the session cannot change the
  verdict; it no longer relies on the client's check. It refuses when anything is owned or writable by a non-administrator, and
  the override passes `-AllowUntrustedModulePath` on the spawn command line (the serialised parameters can only be read with the
  module) and warns. The consumer folder is judged by the same .NET check as well as by the module check. This bootstrap script
  is already running when it checks, so the check protects what is loaded after it (the module code and the consumer), not the
  script file itself. The .NET check does not subtract a Deny entry of the same account (the module check does), so it is
  stricter; the module check's reading of manifest references outside the folder is unchanged.
- **The PowerShell that is started elevated is checked the same way**, with its whole installation folder (including
  `$PSHOME\Modules`). Junctions and symbolic links in its path are followed first and the real file is the one started. A
  per-user or unzipped-to-a-user-folder PowerShell is refused. A Microsoft Store installation may be refused too, as its folders
  cannot be read by a standard user.
- **The consumer module is loaded by full path, never by name.** `ModuleToLoad` is resolved in the client (the `Path` given, else
  the loaded module of that name and version, else the first copy on `PSModulePath`), and the server imports exactly that file
  after checking its folder again. A missing or relative `Path` is now an error; the fallback to name and version is gone.
- **NamedPipe is not imported a second time.** The server uses the copy its script belongs to, which is always the client's. A
  `ModuleToLoad` naming another NamedPipe version or copy, or a consumer whose manifest requires another NamedPipe version, is
  refused.
- **An elevated server's `PSModulePath` keeps only administrator-only folders**, so modules installed for the current user are no
  longer found or auto-loaded inside it (not applied with the override). A folder other than the four standard PowerShell module
  folders is kept only if everything inside it passes as well. PowerShell 7 puts the current user's module folder back whenever a
  runspace is opened, so the server removes it again after opening its own and before and after every request; a change a request
  makes to `PSModulePath` therefore does not last beyond that request.
- **For an elevated server a consumer given by name and version resolves to the first administrator-only copy** on
  `PSModulePath`, when the module is not already loaded in the client.
- **A module path containing `[` or `]` is refused**, because `Import-Module` reads it as a wildcard pattern and can load a
  different file.
- **Access identities are checked by their full name.** `AccessIdentifier` / `-AccessList` entries are resolved to a SID, the same
  lookup that grants the access; 0.18 dropped the domain and checked for a local account of that name. An unknown domain or name
  is rejected.
- **Pipe lines and messages have a size limit.** New option `MaxMessageSize` (characters of one serialized message, default
  268,435,456). A client does not send a larger request and keeps its session; a server answers with an error in place of a larger
  result; a peer that sends more anyway is rejected and disconnected. Chunked transfers are also limited to 262,144 chunks and to
  what they declare. The first line of a connection, read before authentication, is limited to 256 characters and health-pipe
  lines to 1,024.

### Added

- `Tests\Audit019.Tests.ps1`, `Tests\Audit019Paths.Tests.ps1`, and `Tests\Test-ElevatedCodePath.ps1` (a live check run by hand).

### Internal tidy-up

- Lint: functions that only create or change this session's own objects carry a suppression note saying why they take no
  `-WhatIf`. The internal `Set-WindowParameters` (in the vendored `Set-Window.ps1`) is now `Set-WindowParameter`, and the test
  helper `Invoke-RequiredActions` is now `Invoke-RequiredAction`. No exported name or parameter changed.

### Not changed

- `RequestPolicy` is still opt-in. Without a policy, or with `Mode = 'Audit'`, the server runs whatever the authenticated client
  sends.

### Limits of the checks

- Code is not analysed: a module that dot-sources, imports or starts something by a path built at run time is not followed there.
- The four standard module folders on `PSModulePath` are judged as folders only, not module by module.
- A job, `Start-ThreadJob`, `ForEach-Object -Parallel` or new runspace made by a request has the current user's module folder on
  its `PSModulePath` in PowerShell 7, and so does the rest of that request afterwards. In such code, load modules by full path or
  set `$env:PSModulePath` again first.
- The checks run once, when the server starts; they assume that only an administrator can change what passed.
- Starting an elevated server takes longer, typically by about a second.

## Version 0.18 - 2026-11-11 (supersedes 0.17)

Theme: tighter session set-up - who a pipe client or server will talk to is now checked, and the frame carries a direction.

- Amended 2026-12-01 (vendored files): function-trace `-Detail` text is kept on one line (control characters become a space).
- Amended 2026-12-01 (vendored files): re-vendored the shared functions: function trace: `-Option` 5, 6 and 7 also trace helper functions, new `Enable-MyFunctionTrace -Filter` (wildcards; cleared by `Disable-MyFunctionTrace`; a plain name also matches a function traced from a `begin` block, which the log shows as `Name<Begin>`), `-Option` values offered on Tab; loading the module no longer leaves VariableNotFound records in `$Error`; output-type declarations added. An elevated server now receives the trace filter in force when its session starts.
Amended 2026-11-30 (vendored files): re-vendored the catch-audit functions: they no longer leave VariableNotFound records in `$Error` when they create their globals (the first caught error in a process used to show eight of them in the error report).

Amended 2026-11-30 (vendored files): re-vendored the shared CommonScripts set; `Get-MyError` now reads a missing property as `$null` (it threw under a caller's `Set-StrictMode` when `$Global:Error` held a bare exception or string), and the shared functions carry the guarded function-trace stamp or a `never traced` comment. No behaviour change while tracing is off.

Amended 2026-11-30 (comments only): documented why the health-listener event writer and an example function carry no function-trace stamp.

Amended 2026-11-26: added `LiveVersion.psd1` (states the live version; read only when no copy sits beside the version folders); the help of `Clear-MyFunctionTraceLog` shows in `Get-Help` again; the "truncated or altered" test now tolerates the error text wrapping.

Amended 2026-11-26 (tests only): new `Tests\CancelRace.Tests.ps1` (8) covers a cancel that meets a finishing, running or failing request in `Get-SBResult`: a late cancel keeps the real result, a stop reports "Request cancelled by the client", a cancel followed by a throw keeps the error and is marked cancelled, and nothing carries into the next request.

Amended 2026-11-26 (test script only): `Tests\Start-PipeTest.ps1` printed "Get-Process rejected:" in red even when the request succeeded; it now prints it only when the request returned an error.

### Changed (wire format - both ends are always the same module version; a 0.17 peer is refused with the usual "not an NPF3 frame" message)

- **Frame direction.** Frames are now `NPF3|<direction>|<id>|<length>|<mac>|<payload>` (`C` = client request, `S` = server response or
  progress). The direction is covered by the authentication code and `Receive-Data` checks it against the end that is reading, so a
  request frame is never accepted as a response (or the reverse). `ConvertTo-PipeFrame`, `ConvertFrom-PipeFrame` and
  `Get-PipeFrameMac` (internal) gained a mandatory `-Direction`.
- **The client checks the server process.** When `Start-PipeSession` connects, the client first confirms (kernel-reported PID) that the
  pipe is served by the server process it started, and refuses the connection otherwise, before sending the nonce. The same check guards
  the command token sent to the health pipe. The option `VerifyServerPid` (default `$true`) switches the check off for diagnosis only.
  The client also connects with identification-level impersonation (the server can learn who connected, nothing more).

- **Smaller messages.** The serialized text (message payloads and the server start-up data on the command line) is UTF-8 before Base64 instead of UTF-16: about half the length (typical request 2,932 to 1,468 characters on PowerShell 7; 5,572 to 2,788 on 5.1), so more fits in the 32,767-character command line. Receivers still read the older UTF-16 form. Values keep their exact text, including accented characters, emoji and whitespace-only strings.

### Added

- **Nonce delivery to an elevated server.** An elevated server is no longer given the session nonce as part of its start-up command. The
  server adopts the nonce the client presents as its first line, and only from the process that started it (kernel-reported PID); any
  other connection is turned away and the server keeps waiting. Automatic whenever the server is started elevated; the option
  `NonceViaPipe` forces it on (`$true`) or off (`$false`) for every server. A non-elevated server keeps the earlier behaviour unless
  the option is set.
- **`RequestPolicy` Audit mode.** An optional `Mode = 'Audit'` key in the policy hashtable evaluates the policy but blocks nothing: a request
  the policy would have rejected runs unchanged, and one Warning entry (Application log, source `NamedPipe`, event id 4514) names the
  request id, the first command and the reasons, never the request text or argument values. Absent or any other value enforces as before.
  Intended for finding out what a real workflow sends before an `AllowedCommands` list is written. See the User Guide.
- Internal helpers: `Get-PipePeerProcessId`, `New-PipeNonce`, `Write-PipePolicyAuditEvent`, `Write-PipeEventLogEntry`.
- Tests: `Tests\Branch018.Tests.ps1` (32 tests; four start a non-elevated server). Existing frame tests follow the new frame. Suite total 335 per host (347 with the serializer tests below).

### Changed

- `Set-ObjectParameterSet` takes the options it falls back on only through the new `-MyOptions` parameter. It no longer reads a variable named
  `MyOptions` from the caller's scope, so its result no longer depends on invisible caller state; `Start-PipeSession` passes `-MyOptions`
  explicitly. A script that relied on a global `$MyOptions` being picked up must pass `-MyOptions $MyOptions`.
- The server log folder (`%APPDATA%\NamedPipe-Logs`) is opened once through a handle that refuses a junction or symbolic link and cannot be
  renamed or replaced while held; log files are created, and expired ones deleted, through that folder (each file through its own checked
  handle). A link swapped in between the check and the use can no longer redirect an elevated write or delete: the folder is refused, nothing
  is written or deleted, and the refusal is recorded in the catch audit. Ordinary folders behave as before. Internal helper: `Open-SafeLogFolder`.
- A variable that cannot be created at import now stops the import with a clear error naming the module and the variable, instead of leaving
  the module half-loaded. The Linux and macOS loading loops test their own information flags (`FLInfoOn`, `FMInfoOn`) instead of the Windows one.
- Tests: `Tests\LogFolderAndOptions.Tests.ps1` (22) and `Tests\ModuleImport.Tests.ps1` (8).
- The session nonce and the `Test-PipeSession` challenge come from the operating system's cryptographic generator (same 32-hex shape).
- Consumers pin `RequiredVersion 0.18` once they move; 0.17 stays available until nothing pins it.

### Amended 2026-11-22

- **Health-pipe catch records are no longer lost by a non-elevated server.** `Write-HealthPipeCatchRecord` used to drop a record when the
  persisted catch-audit file could not be written (access denied). It now saves that one record to the process's catch-audit spill file
  (`<ProgramData>\CatchAudit\Spill`), the same file and format `Write-MyCatchAudit` uses, and an elevated reader imports it (Origin=Spill; the
  health-pipe `Origin` field is not part of the spill format). Silent while the spill works; one warning per process only if the spill write
  also fails. Other write failures (full disk, missing folder) are still dropped as before.
- Tests: `Tests\HealthPipeSpill.Tests.ps1` (6).

### Amended 2026-11-24

- Amended 2026-11-24: catch-audit set is safe under strict mode (the vendored catch-audit functions no longer throw on a global variable that was never set, so a module running under `Set-StrictMode -Version Latest` records and reads back entries; behaviour with strict mode off is unchanged).

- **Shared utilities refreshed** from the vendoring master (the catch-audit spill importer and ACL helper, the catch-audit pending notice, `ConvertTo-ParameterSet`, `Invoke-FileManagement`, `Write-MyCatchAudit`).
- **`Set-ObjectParameterSet` reads no caller-scope variables.** New optional parameters `-AccessList` (access identifiers for the server `ServerClientParams` dataset, used when `-MyParameters` has no `AccessIdentifier`) and `-DataObject` (an existing DataObject whose client/server PID and user carry into the new `DataObject` dataset), alongside `-MyOptions`. A variable of the same name in the caller's scope is ignored. `Send-ProgressInfo` builds its progress object without them, so those four fields are empty on a progress message.
- **The health-pipe spill file cannot outgrow the importer's limits.** The spill writer counts lines and bytes per runspace, but the listener and main runspaces share one spill file per process. `Write-HealthPipeCatchRecord` now checks the file's size and line count first and drops (and counts) a record that would pass 1,000,000 bytes or 1000 lines.
- **Module loader:** removed the unused `$Base` variables from the OS loading loops; `MyInitialCallingScript` is set with `Set-Variable` (it is a published variable nothing in the module reads directly), so the script analyser is clean for the `.psm1`.
- Tests: `Tests\LogFolderAndOptions.Tests.ps1` (+2), `Tests\HealthPipeSpill.Tests.ps1` (+3).
- **Final shared-utility refresh.** The catch-audit spill-import offer is now carried: `Get-MyCatchAuditLog -ImportSpill` and `Show-MyCatchAuditSummary -ImportSpill` ask once, from a non-elevated interactive console, whether to import pending spilled entries through an elevated step (refused unless the module is in an admin-only location). `Get-MyCatchAuditLog -Persisted` also lists the spill entries the account can read, marked `ImportState = 'pending import'`. A denied persisted catch-audit write that was spilled is now silent (one warning per process only if the spill itself fails). New vendored internal helpers: `Request-MyCatchAuditSpillImport`, `Test-MyCatchAuditInteractive`, `Invoke-MyElevatedScript` and the shared admin-only path check (`Test-MyAdminOnlyPath`, `Get-MyPathAclFinding`, `Get-MyAclFinding`, `Get-MyAclPolicy`, `Get-MyTrustedSid`, `Expand-MyFileRight`). All nine have explicit `$false` entries in the export table; the exported function set is unchanged.
- **`Test-ServerCodePathTrusted` uses the shared admin-only path check** (same output: one text line per problem, empty = trusted). A missing, empty or relative path is now NOT trusted (it used to return nothing, i.e. trusted); a junction or symbolic link anywhere on the path is a finding (judged by reparse tag; it used to be unchecked); an unreadable ACL is a finding. `Start-PipeServerOrClient` warns about a folder that does not exist with its own wording instead of "not admin-only". Behaviour for a deployed (admin-only) copy is unchanged: silent, and the server starts. A folder that is not trusted still produces one warning per process and the server still starts.
- Tests: `Tests\SpillImportWiring.Tests.ps1` (10), `Tests\Hardening.Tests.ps1` (+9).

## Version 0.17 - 2026-11-04 (supersedes 0.16)

- 2026-11-08: Fixed (shared utilities): request parameter values are now always quoted and escaped when the server rebuilds the command (previously some unusual text could escape the quoting). Only a real boolean or `[switch]` becomes `$True`/`$False`; the STRINGS `'true'`/`'false'` now arrive as text, not as booleans. Also: errors from string-compiled code (such as pipe-server scriptblocks) are no longer dropped from the catch-audit log; the audit triage no longer deletes entries that arrive while it prompts; `Assert-File`/`Assert-Folder` fixes for bare names and wildcard characters.

- 2026-11-08: Catch-audit spill file: entries a non-elevated session cannot persist are saved to `C:\ProgramData\CatchAudit\Spill` and imported by an elevated reader or deploy (Origin=Spill). The pipe health record writer (`Write-HealthPipeCatchRecord`) is separate and unchanged.
- 2026-11-08: Fixed: `Protect-MyFunctionTraceFolder -Check` wrongly reported the function-trace folder as locked down when Users had an inheritable allow (or any allow wider than list + add a file); it now reports it as NOT locked down. Applying it was never affected.

### Fixed (independent code review, 2026-11-10; no protocol or option change)

- Serialized requests and results: a string value made only of spaces (for example `'   '`) now arrives unchanged instead of
  as an empty string. Message size and wire format are unchanged.

- Health pipe: all commands, including the internal stop signal, are now authenticated the same way; the listener's reads are
  time-bounded and it backs off when pipe creation keeps failing instead of retrying at full speed.
- `Test-PipeSession` and the command helpers bound their write as well as the reply wait and return `$false` / `<no reply>` on timeout.
- Starting an elevated server from a location that is not administrator-only (for example a working tree rather than the deployed
  Program Files copy) now prints a one-time warning. Nothing is blocked.
- `Get-SBResult`: `Parameters` may be a string, a hashtable, an ordered dictionary or a PSCustomObject; any other type is now reported as
  an error instead of silently running the command with no arguments. `Get-SBResult -Command` works and returns the DataObject.
- `Test-AccessIdentifier`: the 1-part and 2-part forms (`'Users'`, `'Users:Deny'`) now complete correctly.
- `ChunkSize` 0 (no chunking) is honoured instead of becoming 32768.
- `Receive-Data` no longer reads, returns or modifies the caller's own `$DataObject` after a failed read, and drops the partial chunk
  buffer of an aborted chunked transfer.
- The capability nonce comparison is constant-time; verbose displays no longer print the nonce, frame key, command token or the
  serialized session on the spawn command line.
- `Exit-Pipe`: `-DataObject` is position 0 and `-PipeInfo` position 1. Importing the module no longer clears the caller's `$Error`, and
  an import failure reports the error that stopped it.
- The server's connection wait no longer sleeps in 500 ms steps and disposes its cancellation source.
- Help: `Test-RequestPolicy` `AllowComputedArguments` now says what it permits (variable interpolation in double-quoted strings).
- The server's diagnostics-log writer and its retention sweep leave a redirected (junction/symlink) log folder alone.
- Tests: `Tests\Hardening.Tests.ps1` (30 tests; they mock the catch-audit writer). Suite total 303 per host.

Theme: the data pipe now checks that what arrives is what was sent, and that a response belongs to the request in flight.

### Changed (wire format - both ends are always the same module version, so there is no fallback to unframed lines)

- **Integrity frame on every line.** `Send-Data` wraps each line (single message or chunk) as
  `NPF2|<id>|<length>|<mac>|<payload>`; `Receive-Data` verifies the marker, the length and the authentication code and rejects the
  line with a specific error if any check fails. The code covers the id, the length and the payload, and is an HMAC-SHA256 keyed with a
  key both ends derive from the session nonce (`PipeInfo.FrameKey`, label distinct from the command token's), so a frame cannot be
  altered or forged by anyone without the nonce; a session with no nonce falls back to an unkeyed SHA-256 (damage detection only).
  New internal helpers `ConvertTo-PipeFrame`, `ConvertFrom-PipeFrame`, `Get-PipeFrameMac`, `Get-PipeFrameKey`. Chunked transfers keep
  their existing per-transfer checksum as well.
- **Replays refused.** The server requires each request id to be higher than the last one accepted on the connection; a new
  connection (re-listen, hand-off client) starts a new sequence.
- **Request id.** The client gives each request a new id and expects the response (and any progress messages) to carry it; the
  server answers with the id of the request it accepted. A response with any other id - for example the late answer of a request
  that was abandoned after a timeout - is discarded with an error instead of being returned for the wrong request.
- **Rejections are audited.** Every integrity-frame rejection also writes a catch-audit record (message only, never the payload),
  so an anomaly is recorded centrally instead of only surfacing as an Error on one caller's returned object.

### Fixed (found in an independent code review of 0.16, 2026-10-20)

- `Get-SBResult`: a CANCEL that arrived after the request had already completed marked it Cancelled and discarded the real result.
  Cancelled now requires the nested pipeline to be Stopped (or the cancel flag set while it had not completed).
- `Send-Request` refuses to send while an earlier timed request on the same session is still unresolved (`-NoKillOnTimeout` with an
  unhonoured cancel), returning an error that says to start a new session, instead of desynchronising the stream.

### Tests (2026-11-06)

- The integrity-frame refusal tests (8 of them) redirect `$env:ProgramData` to a temporary folder for their duration, so they no longer
  add synthetic records to the machine's real catch-audit log; one new test asserts the audit record is written to the redirected
  log and carries the message only. No module code changed.

## Version 0.16 - 2026-10-13 (supersedes 0.15)

Theme: a request that loops or blocks on console input in a hidden elevated server can now be recovered from a
non-elevated client, instead of wedging the session for ever.

### Added

- **Health-pipe command channel** (STATUS / CANCEL / KILL), authenticated with a command token derived one-way from the
  session nonce (`PipeInfo.CommandToken`; it cannot be used to connect to the data pipe). Every CANCEL / KILL / refusal is
  written to the Application Event Log (source `NamedPipe`, ids 4511 / 4512 / 4513).
- **Requests run in a nested pipeline** in the server's own runspace, so CANCEL can stop them and the session survives.
  Result shapes, `$Error` growth and module-private function resolution match the old inline execution.
- **`Send-Request -TimeoutSeconds`** (inactivity; progress messages restart it), **`-MaxRuntimeSeconds`** (absolute),
  **`-CancelGraceSeconds`**, **`-NoKillOnTimeout`**. On expiry: CANCEL, then KILL if the cancel is not honoured. A honoured
  cancel returns the server's response with `Cancelled = $true` and the session stays open. Defaults are unbounded, so
  existing callers are unchanged.
- **New exports:** `Get-PipeRequestStatus`, `Stop-PipeRequest`, `Stop-PipeServer`; `Stop-PipeSession -Force`.
- **Server launched `-NonInteractive`:** `Read-Host` / `pause` inside a request fail immediately with an ordinary error.
- **Bounded `Wait`:** the unbounded `Pause` is replaced by `WaitSeconds` (default 300, clamped 1..3600), ended early by a key.
- **`Test-PipeSession`, `Stop-PipeSession` and the command helpers accept a whole `ServerClientParams`** where a
  `PipeInfo` is expected (the PipeInfo is unwrapped; any other wrong argument still just fails the caller's own
  checks). Found when a consumer passed the whole object: `Test-PipeSession` answered a silent `$false` for a live
  session, no ExitPipe was ever sent, and every close leaked a hidden elevated server.
- New tests: `Test-CommandChannel.ps1`, `Test-RequestTimeout.ps1`, `Test-ElevatedCancel.ps1` (one UAC prompt).
- New examples: `07-Timeout-And-Cancel.ps1`, `08-Status-And-Stop-From-Another-Runspace.ps1`,
  `09-NonInteractive-And-Bounded-Wait.ps1`; `Tests\Start-PipeTest.ps1` gains a command-channel section (skip it with
  `-SkipCommandChannel`; it also skips itself when a RequestPolicy is active).

### Fixed

- **A Windows PowerShell 5.1 client could not start a server at all** (since 0.15): `Start-Process -WhatIf:$false` throws
  there because `Start-Process` has no `-WhatIf` in 5.1. A local `$WhatIfPreference = $false` is used instead.

### Behaviour notes

- A timed-out request is **abandoned, not rolled back**: whatever it had already done stays done.
- Raw console input (`[Console]::ReadKey`, native console readers) cannot be interrupted; that is what the KILL
  escalation is for. Busy loops, sleeps and native programs are cancelled in about 10 ms.
- A cancelled or killed server leaves its Event Log trail; the data pipe's capability nonce is unchanged and unexposed.

## Version 0.15 - 2026-09-19 (branched 2026-09-19)

### Fixed (2026-10-06, in place - no version bump)

- **`Get-MyError` reported the wrong records** (shared utility, vendored here from CommonScripts). When `$Error` held more
  than `-MaxErrors` records (default 10) it formatted the OLDEST ones while its own note said "most recent". It now reports
  the newest `-MaxErrors`, oldest of those first, so a failure reaches the reader instead of old unrelated history.
- **A failed pipe request reports only its own failure.** `Get-SBResult` now sizes the error report to the records that
  request added (at least the failing one, at most 10) instead of everything a long-lived server had accumulated.
- **Documentation:** `NoExitOnError` is described correctly (it only controls whether `Send-Request` also echoes the error
  to the console; it has never closed the connection). New `Docs\UsingFromScripts.md`; the user guide is brought up to
  date (title, the v0.14 renames, the exported-function table).

### Changed - deliberate behavior change, not silent

`Get-SBResult.ps1`'s built-in (`RedactPattern` bit 1) redaction of the `[Server] Executing:` console
echo / persistent function-trace log was replaced with a real structural base64 check, gated behind a
new option, `RedactPotentialSecrets` (default `$true`). A matched value now displays as
`<base64 encoded>` instead of `<redacted>`.

**Why**: the previous version was an unconditional regex ("any 40+ character run of
`[A-Za-z0-9+/=]`") that could not distinguish a real secret from a coincidentally long/base64-shaped
non-secret value, and it missed short secrets entirely. Found via live trace-log auditing during a
VHDTools mount operation.

**What changed, precisely**:
- Bit 1 is no longer unconditional - it now runs only when `RedactPotentialSecrets` is `$true`
  (the default, so existing consumers see no config-side change).
- The check itself is now real: each QUOTED VALUE in the request text is tested as a whole for
  structural base64 validity (new exported function `Test-Base64String.ps1`: length-modulo-4, then a
  real `[Convert]::FromBase64String` decode), rather than a blind character-count regex.
- The masked label changed from `<redacted>` to `<base64 encoded>` - more honest about what was
  actually detected (a base64-shaped value), since this check can never confirm actual sensitivity.

**A real implementation mistake was made and corrected in the same development pass, worth recording
here rather than glossing over**: the first version of the new check matched maximal RUNS of
base64-alphabet characters anywhere in the text instead of whole quoted values. This fragmented at
every non-base64 character (`\`, `:`, `-`, `.`, `$`), so an entirely ordinary, non-secret quoted path
like `'X:\vhd\Sample\tvhd-p.psd1'` lost several short fragments (`tvhd`, `psd1`, `vhdx`) to false
positives, along with a 20-character parameter name (`CheckGroupMembership`) and this module's own
`-Data:$Data` marker text - six false positives in one realistic command line. Caught by a real
Pester test failure (not by review), and fixed by testing whole quoted values instead, since a real
secret in this codebase's request text is always an entire quoted string value
(`ConvertTo-ParameterSet` quotes every string parameter) - nothing legitimate needs to be pulled
apart to find something hidden inside it. See `USERGUIDE.md`'s `RedactPotentialSecrets` section for
the full explanation, including what this check does and does not catch.

### Added

- `Test-Base64String` (exported) - structural base64 validity test, usable standalone.
- `Examples\06-RedactPotentialSecrets-QuotedValues.ps1` - demonstrates the false-positive bug and its
  fix, the "potential not confirmed" distinction, and turning `RedactPotentialSecrets` off.
- New Pester coverage for this area (previously untested): `Test-Base64String`,
  `Get-SBResult - RedactPotentialSecrets display transform`, and
  `Get-SBResult - RedactPotentialSecrets end-to-end gating` Describe blocks in `NamedPipe.Tests.ps1`,
  the last of which calls the real `Get-SBResult`/`Set-ObjectParameterSet` (not a re-implementation)
  and intercepts the real console-echo call via `Mock Send-ProgressInfo`.

### Fixed

`Set-ObjectParameterSet.ps1`'s `$StrMyOptions` dataset case silently dropped four options -
`RedactPotentialSecrets`, `RedactPattern`, `RequestPolicy`, `ModuleToLoad` - when a caller passed them
via raw `-MyParameters` straight into that dataset call, since that case's own switch never listed
them (only `InfoDisplay`/`Depth`/`ChunkSize`/timeouts round-tripped that way). All four were still
reachable via `Start-PipeSession`'s `-Options` merge (its documented mechanism, and the only path any
real consumer uses), so nothing shipped was actually broken - found while adding end-to-end Pester
coverage for `RedactPotentialSecrets`, when a test built the natural way (mirroring the sibling
`InfoDisplay`/`Depth` tests) failed. Fixed by adding the same four fields to the `$StrMyOptions` case,
with defaults matching what the Server/Client case already falls back to, so all four now round-trip
through `MyOptions` identically regardless of which of the two supported paths a caller uses.

### Added (2026-09-21) - protecting the function-trace log folder

- **`Protect-MyFunctionTraceFolder`** (exported; `-Check` reports without elevation, `-WhatIf` supported).
  The trace folder under `<ProgramData>\FunctionTrace` inherited ProgramData's defaults, which let every local
  user read every log. Run elevated, this gives SYSTEM/Administrators full control, lets users list the folder
  and add a file (not read others' files), and lets each user keep writing to their own logs; an elevated
  server running as an administrator can still write to the log its client created. Existing logs are reset.
- **`Enable-MyFunctionTrace` warns once** when the folder is not locked down, naming the command above. It never
  blocks tracing; `$env:MyFunctionTraceNoAclWarning = '1'` silences it.
- Fixed the ACL grant design along the way: a plain "list" right is not enough to open a directory - the
  folder needs read+execute (`RX`, not inherited) so users can list it and rename/archive their own logs.

### Removed (2026-09-20) - leftovers of the retired breakpoint-list facility

The breakpoint functions were removed earlier (see the 2026-09-17 cleanup below); this removes what they
left behind. Nothing in this repo used any of it:

- The `'BreakPoint'` dataset of `Set-ObjectParameterSet` (its `-Dataset` validate-set entry, validate-script
  clause and `Switch` case, which read a `$BPList` that no longer exists).
- The `$StrBreakpoint` and `$StrBreakPointID` module variables.
- Commented-out `Initialize-BPList` / `Set-Breakpoint` / `Remove-Breakpoint` calls in the `Tests\Start-PipeTest*.ps1`
  scripts, and the stray `Get-PSBreakpoint` call at their end.

### Function-trace facility (vendored from CommonScripts, 2026-09-20)

- `Enable-MyFunctionTrace`: `-Option` is now **mandatory** and validated 1-3 (it used to default to 1 and
  accept 0). Prints the single confirmation line `Function-call tracing is ON (Option=N) ... Log: <path>`.
  New `-NewSession` switch.
- **One trace file per window.** `Enable-MyFunctionTrace` creates a session id and `Get-MyFunctionTracePath`
  returns `FunctionTrace-Session-<Id>.log` (id sanitised to `[A-Za-z0-9_-]`), so windows tracing at once do
  not interleave; a client and its own elevated server share the file through the id. No session id = the
  shared `FunctionTrace.log` as before. `Clear-MyFunctionTraceLog` keeps the id in the archive name;
  `Clear-MyFunctionTraceArchive` also prunes old session files (age rule only).
- `Write-MyFunctionTrace`: the hardcoded `-Detail` caller allowlist (which named NamedPipe's `Get-SBResult`
  in every module's copy of this file) is **removed** - `-Detail` is appended for any caller, which owns its
  own guard and content. New generic `-SkipFrames` lets a thin wrapper attribute the line to its caller.
  `Get-SBResult` is unchanged.
- Known gap, deliberately deferred: the trace folder has no explicit ACL (see USERGUIDE "Function tracing").

### Unaffected

`RedactPattern` bits 2 (consumer regex) and 4 (consumer command) are unchanged - already opt-in via
`RedactPattern.Option`, independent of `RedactPotentialSecrets`. `DataObject.Data` (the out-of-band
channel) is unaffected and remains the real structural protection for a value a consumer knows is
sensitive - `RedactPotentialSecrets` is a backstop/noise-reducer for everything else, not a
replacement for using `.Data` correctly.

## Version 0.14 - 2026-09-12 (branched 2026-09-12)

### Breaking changes
PSScriptAnalyzer cleanup pass.
Zero external usage confirmed (public repo, 0 stars/forks/subscribers/releases) - hard renames, no
back-compat aliases:

- `ConvertTo-Parameters` -> `ConvertTo-ParameterSet`
- `Set-ObjectParams` -> `Set-ObjectParameterSet`
- `Remove-Breakpoints` -> `Remove-Breakpoint`
- `Set-Breakpoints` -> `Set-Breakpoint`
- `Get-MyErrors` -> `Get-MyError` - a vendored CommonScripts utility (not NamedPipe's own), renamed
  at the master and re-vendored into every consumer (NamedPipe, VHDTools); ConfigureDefender and
  DnsTools only referenced it in doc-comments, not actual vendored code, so no functional change
  there. NamedPipe 0.13's own vendored copy is left untouched (frozen backstop).
- `Test-UserOrGroupExists` -> `Test-AccessIdentifier` (not exported) - not just a lint dodge: the
  function validates a full `Identity:AllowOrDeny:AccessRight` string end-to-end, and
  "AccessIdentifier" names what is actually validated where "UserOrGroupExists" only ever described
  the identity-lookup part.
- Internal-only: `Initialize-Folders` -> `Initialize-Folder`, `Publish-Variables` -> `Publish-Variable`,
  `Invoke-InitFunctions` -> `Invoke-InitFunction` (all three defined inline in `InitialiseModule.psm1`).
- `Get-ChildWindowHandles` -> `Get-ChildWindowHandle` - another vendored CommonScripts utility (like
  `Get-MyError`), renamed at the master to match its already-singular siblings
  (`Get-WindowHandleByTitle`, `Get-ProcessIdFromWindowHandle`) and re-vendored into every consumer
  (NamedPipe, VHDTools, InstalledInventory). `Set-Window.ps1`'s own internal call site (its only real
  caller) was updated at the master too. NamedPipe 0.13's vendored copies of both
  `Get-ChildWindowHandles.ps1` and `Set-Window.ps1`/`Publish-SetWindowCode.ps1` are left untouched
  (frozen backstop) - the first attempt at this sync briefly broke 0.13 by pulling the master's
  updated `Set-Window.ps1` (which now calls the new name) into 0.13 without also renaming 0.13's own
  `Get-ChildWindowHandles.ps1`; fixed by removing all three files from 0.13's vendored set.

### Not renamed (vendored, left as accepted debt)
The nested `Set-WindowParameters` function (inside `Set-Window.ps1`) is also a `PSUseSingularNouns`
hit, but renaming it would mean editing live logic inside a vendored file shared with VHDTools and
other modules beyond the one already-updated call site - left as accepted debt.

### Changes - out-of-band data channel + dead-weight cleanup (2026-09-17, in-place, no version bump)

Landed in place rather than as a new version branch: purely additive (gated entirely behind
`DataObject.Data` being populated, which no existing caller does today) and a removal of confirmed
dead code, so nothing in this entry changes behaviour for any existing caller.

- **`Get-SBResult.ps1`**: when `DataObject.Data` is populated, its value is now closure-injected so
  it never has to be embedded as a literal anywhere in the generated command text. Motivated by a
  trace-log review finding that every request value - including anything a consumer passes, secrets
  or otherwise - was ending up in the literal scriptblock source, visible via the console echo, the
  trace log's `Detail:` line, and a pre-existing, unredacted `Show-VerboseData` dump of the full
  request. `Get-SBResult` has no opinion about what `.Data` holds, why a consumer wants it out-of-band,
  or whether the request is a single command or a whole multi-statement script - it works identically
  for credential material, a large/verbose value (e.g. a whole config file), or any other value a
  consumer doesn't want appearing in that text. Whether `-Data:$Data` is ALSO appended to `Request`'s
  own text (so a named function can receive it as an ordinary bound `-Data` parameter, including a
  Mandatory one) is decided by the SHAPE of the request, not by whether `.Parameters` happens to be
  set:
  - **`DataObject.Parameters` set, OR `Request` is a single line** (a bare command or pipeline):
    appended automatically.
  - **`Request` spans multiple lines** (a genuine multi-statement script body - assignments, an `If`
    block, several calls): never appended - appending would corrupt whatever the LAST line happens to
    be. The closure alone already makes `$Data`/`$Data.<Key>` resolvable via a bare reference anywhere
    in that body, so the consumer just writes it directly wherever needed. VaultTools' BitLocker
    command templates (`Unlock-VaultBitLockerDevice.ps1` and others) are the real example of this
    shape found this session; an earlier revision of this fix used `.Parameters`' presence alone as
    the signal instead of request shape, which wrongly left a bare single-line command with no other
    parameters (e.g. one whose own `-Data` parameter is Mandatory) with nothing appended - corrected
    before this landed.

  Neither shape is preferred by NamedPipe itself - a consumer with its own reasons for a compound
  multi-statement request is exactly as well supported as one that prefers one-action-per-round-trip
  dispatch (VHDTools/VaultTools' own convention, adopted for their own reasons - VHDTools' original
  `ChangePassword` flow was in fact rewritten FROM a multi-statement scriptblock INTO three separate
  atomic `Invoke-VHDAction` round trips for exactly this reason - not because NamedPipe requires or
  nudges toward either shape).
  See the `DataObject` section of `USERGUIDE.md`.
- **Removed dead code, confirmed via full-repo grep with zero references anywhere, in NamedPipe or
  any consumer**:
  - `$StrExtVHDX`/`$StrExtVHD`/`$StrExtVSSLOG` (`Functions\DefineVariables.ps1`) - VHD/backup-domain
    constants that had no business in a generic transport module's shared variable table; VHDTools
    already carries its own independent copies.
  - `Initialize-BPList`/`Set-Breakpoint`/`Remove-Breakpoint` (`FunctionsWindows\`) - a dynamic
    breakpoint-list facility built when debugging the elevated, separate-process server side used to
    be hard. Every remaining invocation anywhere in the repo (including this module's own tests) was
    commented-out scaffolding. Replaced by documenting PowerShell's own built-in
    `Enter-PSHostProcess`/`Debug-Runspace` remote debugging (needs no code here at all - the server's
    PID is already exposed via `ServerPID`) - see "Debugging the server side" in `USERGUIDE.md`.

## Version 0.13 - 2026-08-13 (branched 2026-08-11)

### Fixes - health-pipe listener catch-audit visibility (2026-09-11)

- **The health-pipe PING/PONG listener's two catches were silently unrecoverable.** That loop runs
  inside a bare `[RunspaceFactory]::CreateRunspace()` runspace with no module functions loaded into
  it, so `Write-MyCatchAudit` genuinely could not be called there - the function isn't loaded (calling
  it would throw a NEW unhandled error from inside the catch), and even a dot-sourced copy would
  append into that runspace's OWN separate `$Global:MyCatchAuditLog`, which nothing else ever reads
  (PowerShell's `$Global:` scope is runspace-local, not process-wide).
  New `Write-HealthPipeCatchRecord.ps1` - a hand-written, disk-only analog of `Write-MyCatchAudit` -
  is dot-sourced into that runspace at runtime (its file path, and the resolved persisted-log path,
  cross the runspace boundary as plain argument strings, which do carry over) and persists straight to
  the shared `$env:ProgramData\CatchAudit\CatchAudit.jsonl` log, bypassing `$Global:` capture entirely.
  Entries are tagged `Origin: 'HealthPipeListener'` so they're identifiable, and carry the same
  `-Teardown`/live-echo semantics as `Write-MyCatchAudit` (`$env:MyCatchAuditVerbose` is OS-process-
  level, so the toggle still works with no extra plumbing). The listener's per-iteration pipe
  `Dispose()` (a genuine teardown catch, inside its own `Finally`) uses `-Teardown`; the main
  `WaitForConnection`/read/respond cycle catch does not.

### Fixes - Receive-Data reliability (2026-09-10)

- **A failed deserialize could silently return `$null` with no error set.** `Receive-Data`'s
  non-chunked path assumed `$received.IsChunked -eq $false` meant "a legitimate single message,"
  without ever checking that `$received` was actually something - a malformed line throws (already
  caught), but a line that legitimately deserializes to a genuine `$null` fell through to
  `$DataObject = $received` = `$null`, with `.Error` never set. Now checked explicitly and routed
  through the same `throw` -> outer `Catch` -> `.Error` convention every other failure path here
  already uses.
- **No timeout existed anywhere in `Receive-Data`, including waiting for the NEXT chunk of an
  already-started transfer.** A sender that began streaming chunks and then broke mid-transfer
  (crash, dropped connection, hung process) left the receiving side blocked forever with no error -
  not a hang a caller could detect or recover from. Added `ChunkReadTimeout` (new PipeInfo/Options
  field, default 30000ms, flows through the same ServerClientParams -> PipeInfo path as `ChunkSize`/
  `Depth`) bounding ONLY that chunk-continuation read. The FIRST read (waiting for a request/response,
  where a slow-but-healthy server-side operation is legitimately indistinguishable from "nothing
  yet") is deliberately left unbounded - timing that out would misfire on exactly the case that
  should succeed.
- New integration coverage exercises `Receive-Data` itself over a real pipe (previously only its
  `ConvertTo-Serial`/`ConvertFrom-Serial` layer was tested): single message, multi-chunk, corrupted
  checksum, unexpected mid-chunk data, failed deserialize, an unbounded-by-design first read, and the
  new `ChunkReadTimeout` firing on a genuine mid-chunk stall.

### Fixes - server-side errors reaching the client

- **A scriptblock that FAILED on the elevated server could return to the caller looking like a
  success.** `Get-SBResult` invoked the caller's scriptblock with only its own local
  `$ErrorActionPreference` set to `Stop`. A module function resolves that preference from the
  **global** scope, never from its caller, so the local setting had no effect on code running inside
  the invoked block: anything that failed *non-terminatingly* wrote to the error stream and carried
  on, and the client received a partial or empty result with `$StrError` empty. The caller had no
  way to tell a completed operation from a failed one.
  `Get-SBResult` now sets **both** the local and the global preference to `Stop` before invoking, and
  restores the previous global value in a `Finally`.
- **`Save-ServerLog` set its "a log was written" flag unconditionally**, including on the path where
  no log was written. That flag suppresses later diagnostics, so the failure it should have reported
  was the exact case it silenced. The flag is now set only when a log is actually written.

### Verification

- Proven against all four consumers doing real work, not just the headless harness: VHDTools VHD
  builds, two unattended Macrium production backups, VaultTools, and the ConfigureDefender GUI.
- Module suite 159 passed / 0 failed / 1 skipped. Regression coverage for the specific defect lives
  outside this repo (it needs a consumer and a UAC prompt): `Test-PipeErrorPropagation.ps1` pins the
  symptom and `Test-PipeServerErrorCount.ps1` the cause - the server reporting `BEFORE=0 AFTER=0
  EAP=Stop` while an error had in fact occurred.

### Notes

- 0.12 is frozen; its history is contained in this line. Consumers pinning `RequiredVersion = '0.12'`
  keep working unchanged - repin to 0.13 to pick up the fix, since the whole point is that a failure
  which used to be invisible now surfaces.

## Version 0.12 - 2026-07-31 (branched 2026-07-21)

### Fixes - crash-log path redaction (security review 2026-07-31)
- The pipe server's crash handler redacted only `D:\...` paths from the stack trace / error detail written
  to the server log and Event Log - the author's development drive. On any other machine, and for every
  user of the public GitHub repo (who will be on `C:`), it redacted NOTHING, leaking full paths including
  `C:\Users\<username>\...` - so the control was ineffective anywhere but the development machine. Now
  matches any drive-qualified path
  plus UNC (`\\server\share\...`), which the module can genuinely emit given it supports loading modules
  from network drives. Same fix applied to 0.9 (committed to the public repo), 0.10 and 0.11.

### Changes - leak-proof PID hand-off (see PID-HANDOFF-DESIGN.md)
- Branched from 0.11 (which is the tested BACKSTOP: all transport hardening done + ConfigureDefender
  migrated). 0.12 is the sandbox for the VHDTools GUI->terminal hand-off over the nonce-gated pipe WITHOUT
  passing the nonce out-of-band. The authenticated client vouches for the terminal's PID (`HANDOFF X`); the
  terminal proves it is that PID (`HANDIN` + `GetNamedPipeClientProcessId`, kernel-set/unspoofable) and the
  server returns the nonce over that PID-verified channel. Nothing sensitive leaves the client process.
- **Server side DONE + TESTED + DEPLOYED 2026-07-21.** `HANDOFF` request (arms `$ExpectedHandinPid` with the
  PID in `$StrRequest`); `HANDIN` accept-gate (`GetNamedPipeClientProcessId` verifies the connecting PID, then
  returns the nonce); client hand-in mode (`$StrHandin` option). Method proven first by `C:\Temp\pid-handoff-test.ps1`
  (4/4); module regression `Tests\Test-PipeHandoff.ps1` 2/2 through a real spawned server (correct-PID child
  admitted, wrong-PID refused). Normal nonce/re-listen/connect-deadline/log paths all still green.
- **Client side DONE 2026-07-22.** VHDTools 0.4 `Connect-VHDExistingPipe` (HANDIN when `VHD_PIPE_NAME` is set,
  reclaim-by-nonce otherwise), `New-VHDPipeSession` reconnect block, and the `Show-VHDManager` sequenced-reclaim
  DispatcherTimer. Built on 0.12 primitives with no further NamedPipe change.
- **Consumer migration DONE.** VHDTools 0.4, Macrium 0.2 and VaultTools 0.3 all pin `RequiredVersion = '0.12'`.
- **PROVEN IN THE REAL WORLD 2026-07-31.** The full round trip - GUI hands its elevated session to a terminal
  and reclaims it afterwards - verified in a real WPF session, not just the headless harness. This was the last
  open gate: the PID hand-off is why 0.12 branched, and it now works in its actual usage mode.

## Version 0.11 - 2026-07-17 (complete - superseded by 0.12)

### Changes - transport hardening (Item 2 of the injection-hardening plan)

- Branched from 0.10 as a sandbox for the riskier transport work; 0.10 stays the tested backstop.
- **Pipe mandatory integrity label** (`Set-PipeIntegrityLabel`, internal): the data pipe is labelled
  Medium at creation via post-create `SetSecurityInfo(LABEL_SECURITY_INFORMATION)`, so a Low-integrity
  process cannot connect. Automatic, needs no privilege, and never blocks pipe creation (graceful on
  failure). See USERGUIDE "What's New in v0.11" for a plain-English explanation of integrity levels.
- Removed the broad "Interactive" (`S-1-5-4`) fallback on the health pipe; it now grants only the exact
  current-user SID.
- Regression tests: `Tests\Test-PipeIntegrityLabel.ps1` (Low-IL blocked / Medium allowed) and a label
  check in `Tests\Start-PipeTest.ps1`.
- **Capability-nonce client authentication (hardening 4.2):** the server holds a per-session nonce
  (auto-generated in `Set-ObjectParameterSet`, carried in `ServerClientParams`, so both the spawned server and
  the inheriting client share it). On every connection the server reads the client's FIRST line and admits
  it only if it matches the nonce; a wrong or absent first line is disconnected and the server keeps
  listening. Admission is by the SECRET, not by PID - so the VHDTools GUI->terminal hand-off (a different
  process presenting the same nonce) still works, while a blind pipe-name enumerator is refused. Backward
  compatible: no nonce configured -> the check is skipped. The client-side `ServerClientParams.Nonce` is
  exposed so a consumer can forward it to a hand-off process. Regression test:
  `Tests\Test-PipeNonceAuth.ps1` (positive/hand-off, wrong-nonce refused, correct-nonce recovery - all
  pass against the deployed module).
- **Server diagnostics log (hardening 4.5, step 1a):** the spawned server buffers timestamped lifecycle
  milestones (pipe created, client connected/validated, connection rejected, outcome) in memory and, on
  exit, writes ONE per-session file `%APPDATA%\NamedPipe-Logs\server-<yyyyMMdd-HHmmss>-<pipename>.log` - but
  only on a FAILURE outcome (`crashed` / `timed-out-unclaimed` / `unknown-exit`, always), or on a CLEAN exit
  when new `InfoDisplay` bit 8 is set; a clean silent run discards the buffer (no file, no churn = identical
  to prior behaviour). This closes the previously-SILENT timeout/unclaimed path (which logged nothing) and
  unifies the old `server-error-<ts>.log` crash log onto the new name. Content is kept secrets-free: no
  nonce/arguments, and drive-letter paths are redacted. Internal helpers `Add-ServerLogEntry` /
  `Save-ServerLog` (idempotent, never throw). Tests: `Tests\Test-ServerLogE2E.ps1` (real server: discard at
  0, keep at bit 8) + unit `C:\Temp\test-serverlog.ps1` (flush rules / redaction / coalescing / filename).
- **`InfoDisplay` bit 8 (step 1b):** new bit `8` = keep a CLEAN run's server log (failures are logged
  regardless). New named constant `$InfoDisplayBitKeepLog = 8`; every `InfoDisplay` `ValidateRange` widened
  `(0,7)`->`(0,15)`; bitmask docs/USERGUIDE updated (`15` = all).
- **Log retention + reader helpers (step 1c):** `LogRetentionDays` session option (default `14`; `0` = keep
  forever) prunes old `server-*.log` at server startup (`Remove-OldServerLog`, internal). New exported
  helpers `Get-PipeServerLog` / `Show-PipeServerLog` find and print logs so a non-admin consumer never needs
  the path. Unit-tested (retention + reader 8/8).
- **Event Log pointer (step 1d):** on a FAILURE outcome the server also writes a one-line **Application-log**
  entry (source `NamedPipe`, Error for `crashed` / Warning for the timeouts) that points at the full
  diagnostics file - the Event Log is the searchable index, the file is the detail. Uses the .NET
  `EventLog` API (PS7 has no `Write-EventLog`); wrapped so a missing source or lack of permission degrades
  silently to file-only. New exported `Register-PipeEventSource` (idempotent, needs admin) creates the
  source; `Deploy-Modules.ps1` runs it over its existing elevation whenever NamedPipe is deployed (both the
  RunAs and vault-session routes). Writing to the source afterwards needs no admin. Test: `C:\Temp\test-serverlog-1d.ps1`
  (Error event points at the file on crash; a clean discarded run writes no event).
  For a git-cloned copy that never runs Deploy, the **elevated server self-registers the source at startup**
  (`if ($Administrator) { Register-PipeEventSource }`), so it self-provisions on first elevated use.
- **Step 1 (server diagnostics log) is COMPLETE** (1a core / 1b bit 8 / 1c retention+readers / 1d Event Log).
- **Connect-deadline / kill-unclaimed (4.3):** an unclaimed elevated server now **self-terminates in
  ~`ClientConnectTimeout`** (a first-connect budget measured from pipe creation, as an overall stopwatch so a
  wrong-nonce squatter cannot keep it alive) instead of lingering the full 60s re-listen window; only the
  FIRST connect uses this short budget, re-listen after a validated session still uses `ServerWaitTimeout`, so
  live/reuse/hand-off sessions are unaffected. The **unconditional crash `Pause` is removed** - it now honours
  `-Wait` like the post-session Pause, so with no `-Wait` the server self-terminates on any exit (crash
  included, captured by the log) and `-Wait` becomes the single opt-in "hold the window so I can look" switch.
  `Register-EngineEvent PowerShell.Exiting` disposes the pipe as belt-and-braces. Test `Tests\Test-ConnectDeadline.ps1`
  (unclaimed server gone in 6.6s not 60s, with a `timed-out-unclaimed` log). (Idle timeout was DROPPED - plan
  §4.4. PID-auth was REPLACED by the capability nonce - plan §4.2.)
- Downstream follow-up (NOT in this module): when VHDTools migrates from 0.9 to 0.11, its hand-off client
  (`New-VHDPipeSession`, reading `$env:VHD_PIPE_NAME`) must also read the nonce from a second env var and
  present it, or the 0.11 server will refuse the terminal reconnect.

## Version 0.10 - 2026-07-17 (in progress)

### Changes - injection hardening (Item 1 of the plan)

- Branched from 0.9. **`RequestPolicy` option** (`Test-RequestPolicy`, gated in `Get-SBResult`): a
  default-deny AST allowlist that constrains what the elevated server will execute - only allowlisted
  command calls with literal/variable/array/hashtable arguments run; everything else (Add-Type, `&`/`.`,
  Invoke-Expression, `.NET` method/type expressions, computed arguments, and any non-allowed AST node such
  as a LanguageMode assignment) is refused before execution. Opt-in via `Start-PipeSession -Options`;
  no policy = unchanged behaviour. See USERGUIDE "What's New in v0.10".

## Version 0.8 - 2026-04-14

### Changes

- Branched from 0.7 as stable baseline before server re-listen implementation.
- New GUID assigned (0.8 is a separate installable module version).
- Pending: server re-listen support (outer loop in Start-PipeServerOrClient.ps1 so server
  waits for a new client after the current client disconnects, rather than exiting).
  Required for VHDTools pipe session hand-off between GUI and terminal windows.

## Version 0.9 - 2026-02-01

### Bug Fixes

#### 1. Fixed Set-PipeSecurity.ps1 Error Handling
- **File**: `FunctionsWindows\Set-PipeSecurity.ps1`
- **Lines**: 86-90
- **Issue**: Catch block referenced undefined `$DataObject` variable causing secondary errors
- **Fix**: Replaced with proper error handling that throws to caller
- **Impact**: Error handling now works correctly without causing additional errors

#### 2. Fixed Receive-Data.ps1 Uninitialized Variable
- **File**: `FunctionsWindows\Receive-Data.ps1`
- **Lines**: 51-66
- **Issue**: If deserialization failed on line 45, catch block tried to access uninitialized `$DataObject`
- **Fix**: Added null check and creates minimal error object when `$DataObject` doesn't exist
- **Impact**: Graceful error handling even when deserialization completely fails

### Enhancements

#### 3. Configurable Timeout Parameters
- **File**: `FunctionsWindows\Start-PipeServerOrClient.ps1`
- **Lines**: 56-59, 119, 231
- **Added**: Two new configurable properties in `ServerClientParams` object:
  - `ServerWaitTimeout`: Server wait timeout in seconds (default: 60)
  - `ClientConnectTimeout`: Client connection timeout in milliseconds (default: 10000)
- **Usage**: Set these properties in `ServerClientParams` before calling the function to override defaults
- **Impact**: Users can now customize timeouts based on their network/system requirements
- **Backward Compatible**: Yes - uses same defaults as hard-coded values in v0.8

#### 4. Resource Cleanup with Try-Finally Blocks
- **File**: `FunctionsWindows\Start-PipeServerOrClient.ps1`
- **Lines**: 202-217 (server), 222-242 (client restructured)
- **Added**: Finally blocks to ensure proper disposal of:
  - StreamReader (`$StrReader`)
  - StreamWriter (`$StrWriter`)
  - Named Pipe (`$StrPipe`)
- **Impact**: Prevents resource leaks even when errors occur
- **Note**: Disposal is wrapped in try-catch to prevent disposal errors from masking original errors

#### 5. Improved ConvertTo-Serial.ps1 Readability
- **File**: `Functions\ConvertTo-Serial.ps1`
- **Lines**: 48-65
- **Changed**: Broke down complex one-liner into clear, commented steps:
  1. Serialize PowerShell object to XML
  2. Remove CR/LF/TAB characters
  3. Remove unnecessary spaces between XML tags
  4. Convert to JSON and compress
  5. Encode as Unicode bytes
  6. Convert to Base64 string
- **Impact**: Much easier to understand, debug, and maintain
- **Backward Compatible**: Yes - produces identical output

#### 6. Refactored Format-MyTextLine.ps1
- **File**: `Functions\Format-MyTextLine.ps1`
- **Lines**: 99-143
- **Changed**: Simplified Split-MyLine function logic
  - Removed Test-Value filter (unnecessary complexity)
  - Clearer break point detection using array iteration
  - Added inline comments explaining logic
  - Same functionality, more maintainable code
- **Impact**: Easier to understand, debug, and maintain

#### 7. Module Trimming - Removed Non-Pipe Functions
- **Initially Removed**: 21 function files (4 later restored as required dependencies)
- **FunctionsWindows** (9 files permanently removed):
  - Assert-File.ps1, Assert-Folder.ps1, Assert-Links.ps1
  - Assert-Service.ps1, Assert-UserGroup.ps1
  - Initialize-BPList.ps1, Set-Breakpoint.ps1, Remove-Breakpoint.ps1
  - ~~Publish-Code.ps1~~ (restored - required by Set-Window)
  - ~~Test-AccessIdentifier.ps1~~ (restored - required by Set-ObjectParameterSet)
- **Functions** (7 files permanently removed):
  - Convert-BytesToFile.ps1, Convert-FileToBytes.ps1
  - ConvertFrom-Base64.ps1, ConvertTo-Base64.ps1
  - Expand-String.ps1, Expand-Variables.ps1
  - Get-ConfigurationFile.ps1, Get-FreeDriveLetter.ps1
  - ~~Get-SBResult.ps1~~ (restored - core pipe function)
  - ~~ConvertTo-ParameterSet.ps1~~ (restored - required by Get-SBResult)
- **Net Impact**: 16 files removed (41% reduction), focused solely on named pipe IPC

#### 8. Trimmed DefineVariables.ps1
- **File**: `Functions\DefineVariables.ps1`
- **Changed**: Removed unused variables not required by pipe functions
  - Removed: Most Regex patterns, file extensions (StrExt*), DayOfWeek/MonthOfYear hashtables
  - Removed: Unused Str* constants (StrUTF8, StrAscii, StrBackSlash, StrTab, etc.)
  - Removed: Unused variable option constants (VOAllScope, VOPrivate, VSGlobal, etc.)
  - Kept: All logging, window, and module variables needed by pipe functions
- **Impact**: ~50% reduction in variables (from 50+ to 25), faster module load

#### 9. Silent Module Import by Default
- **File**: `Functions\DefineVariables.ps1`
- **Lines**: 40-56
- **Changed**: Set VInfoOn, FInfoOn, FWInfoOn to $False
- **Impact**: Module imports silently without verbose output
- **Note**: Set these to $True for debugging/development

#### 10. Fixed Test Script
- **File**: `Tests\Start-PipeTest.ps1`
- **Lines**: 2-6, 76, 181, 233
- **Changed**:
  - Replaced `#requires -Modules` with `Import-Module -Force` for reliable reloading
  - Commented out calls to removed breakpoint functions
  - Set $StrInfoDisplay to $False for quiet testing
- **Impact**: Test script works with trimmed module, avoids module caching issues

#### 11. Fixed Module Initialization Bug
- **File**: `InitialiseModule.psm1`
- **Lines**: 246-253
- **Issue**: Variable existence check `(Get-Variable...).value` threw error when variable didn't exist
- **Fix**: Removed problematic check - DefineVariables*.ps1 files now always load at module init
- **Impact**: Module now loads correctly with all variables properly exported

#### 12. Restored Required Dependencies
After testing, discovered some removed files were actually needed:
- **Publish-Code.ps1** (FunctionsWindows): Required by Set-Window - compiles C# Window class for Win32 API calls
- **Get-SBResult.ps1** (Functions): Core pipe function - executes scriptblocks sent through pipe
- **ConvertTo-ParameterSet.ps1** (Functions): Required dependency for Get-SBResult
- **Test-AccessIdentifier.ps1** (FunctionsWindows): Required dependency for Set-ObjectParameterSet access control validation
- **Impact**: These functions are essential for core pipe functionality

### Version Update
- **File**: `NamedPipe.psd1`
- **Line**: 15
- **Remains**: ModuleVersion '0.9'

## Files Modified in v0.9 (Updated)
**Modified:**
1. `FunctionsWindows\Set-PipeSecurity.ps1` - Error handling fix
2. `FunctionsWindows\Receive-Data.ps1` - Uninitialized variable fix
3. `FunctionsWindows\Start-PipeServerOrClient.ps1` - Timeout params, resource cleanup
4. `Functions\ConvertTo-Serial.ps1` - Readability improvements
5. `Functions\Format-MyTextLine.ps1` - Refactored Split-MyLine logic
6. `Functions\DefineVariables.ps1` - Trimmed to 25 core variables
7. `Tests\Start-PipeTest.ps1` - Removed breakpoint function calls
8. `InitialiseModule.psm1` - Fixed variable existence check bug

**Removed (16 files):**
- FunctionsWindows: Assert-* (5 files), Initialize-BPList, Set/Remove-Breakpoint
- Functions: Convert-BytesToFile/FileToBytes, ConvertFrom/To-Base64, Expand-*, Get-ConfigurationFile, Get-FreeDriveLetter

**Restored (4 files - required dependencies):**
- FunctionsWindows: Publish-Code, Test-AccessIdentifier
- Functions: Get-SBResult, ConvertTo-ParameterSet

**Final Count (25 files):**
- 16 FunctionsWindows: Core pipe functions + 3 DefineVariables*.ps1 + Publish-Code + Test-AccessIdentifier
- 9 Functions: Core helpers (serialization, scriptblock execution, logging, error handling, text formatting)

## Backward Compatibility
All changes in version 0.9 are fully backward compatible with version 0.8 **for core pipe functionality**.

**Breaking Changes:**
- Removed non-pipe utility functions (Assert-*, Convert-Bytes*, Base64, Expand-*, etc.)
- If your scripts depend on these removed functions, they will break
- Core pipe functions (Start-PipeServerOrClient, Send/Receive-Data, etc.) remain unchanged

**Migration Path:**
- Scripts using only named pipe functions: No changes required
- Scripts using removed utilities: Extract those functions to a separate utility module

## Known Issues Not Addressed
The following were identified during code review but not changed in v0.9 (working as designed):
- Line 116 in Start-PipeServerOrClient.ps1 uses literal property name vs `$Str*` variable (style inconsistency only)
- Exit-Pipe.ps1 uses `Exit` command which terminates entire PowerShell session (by design)
- Empty wait loop comment on lines 122-127 (placeholder for future enhancements)

## Module Statistics (v0.9)

### Before Trimming
- **Functions folder**: 18 .ps1 files
- **FunctionsWindows folder**: 21 .ps1 files
- **Total**: 39 function files
- **DefineVariables.ps1**: 600+ lines, 50+ variables
- **Exported functions**: ~26 functions

### After Trimming (Final)
- **Functions folder**: 9 .ps1 files (removed 7, restored 2)
  - Removed: Convert-Bytes*, Base64, Expand-*, Get-ConfigurationFile, Get-FreeDriveLetter
  - Restored: Get-SBResult, ConvertTo-ParameterSet
- **FunctionsWindows folder**: 16 .ps1 files (removed 9, restored 2)
  - Removed: Assert-* (5), Initialize-BPList, Set/Remove-Breakpoint
  - Restored: Publish-Code, Test-AccessIdentifier
- **Total**: 25 function files (9 Functions, 16 FunctionsWindows)
- **DefineVariables.ps1**: ~300 lines, 25 variables
- **Exported functions**: 24 functions (20 core pipe + 4 window helper functions)

### Improvements
- ✅ 41% reduction in function files (39 → 25)
- ✅ 50% reduction in variables (50+ → 25)
- ✅ Silent module import by default
- ✅ Fixed module initialization bug
- ✅ Cleaner, more maintainable code
- ✅ Focused solely on named pipe IPC functionality

## Notes for Implementation in Other Scripts
- Named pipe server must be started before client connects
- Use `ServerWaitTimeout` and `ClientConnectTimeout` properties to customize timeouts
- Objects are serialized via PSSerializer → XML → JSON → Base64 for transport
- Security ACLs can be configured via `AccessIdentifier` parameter in format:
  - Single value: `"username"` (grants ReadWrite/Allow)
  - Two values: `"username:Deny"` (grants ReadWrite with specified access)
  - Three values: `"username:Allow:FullControl"` (grants specified rights and access)
- Module imports silently - set VInfoOn/FInfoOn/FWInfoOn to $True in DefineVariables.ps1 for verbose output