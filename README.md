# NamedPipe

A PowerShell module providing persistent Inter-Process Communication (IPC) between
PowerShell processes using Windows Named Pipes. Allows a non-elevated client to dispatch
commands to an elevated server process and receive results - without re-prompting UAC
for each operation.

## Key Functions

| Function | Description |
|----------|-------------|
| `Start-PipeSession` | Start an elevated pipe server and return session parameters |
| `Stop-PipeSession` | Shut down the pipe server cleanly |
| `Test-PipeSession` | Check whether a pipe session is still alive |
| `Send-Request` | Send a command string to the server and return the result (`-TimeoutSeconds` / `-MaxRuntimeSeconds` to bound a long request) |
| `Get-PipeRequestStatus` | Ask the server whether it is idle or busy (works from another runspace) |
| `Stop-PipeRequest` | Cancel the running request; the session stays open |
| `Stop-PipeServer` | Terminate the server process (last resort for a request that cannot be cancelled) |
| `Enable-PipeRequestLearning` | Administrator: let the next elevated server record the command and function names a consumer sends (time-bounded) |
| `Get-PipeRequestCommand` | Scan a consumer's scripts for the commands and functions they send, to build a request policy |
| `Resolve-PipeMaxMessageSize` | Read a `MaxMessageSize` value from a consumer's administrator-only options file |

From 0.20 the elevated server reads a request policy (`RequestPolicy.psd1`) from the consumer module's own folder, refuses a built-in
never-allow list, and accepts function-call requests (`Send-Request -Type FunctionCall`) that carry only a function name and data.
See "Writing a request policy for your own module" in the user guide.

**Security.** Enforcing a request policy is the consumer's responsibility. No `RequestPolicy.psd1` means the elevated server runs whatever the client sends; `Mode = 'Audit'` only logs (4514); only `Mode = 'Enforce'` in an administrator-only policy file refuses (4515). Ship Enforce, and move from Audit once the log shows no 4514. NamedPipe cannot enforce a policy for a consumer that ships none or ships Audit.

From 0.22 a consumer can set `RequestPolicy = @{ RequirePolicyFile = $true }` in its session options: with no `RequestPolicy.psd1` the server then refuses every request instead of running it. Script text is the weaker path (prefer function calls); 0.22 refuses provider-qualified variables such as `${C:\file}` and a trailing `&`.

From 0.21 the policy file may also name `CoConsumers` (other module names): one elevated session then serves the primary module and those modules, each only under its own `RequestPolicy.psd1`; a name that is not installed is skipped.

Every line on the pipe is an authenticated, integrity-checked frame that also carries its direction (0.17, 0.18), the client checks
which process serves the pipe before it sends the session nonce (0.18), and a request that hangs can be cancelled or its
server killed from a non-elevated caller (0.16). A request policy can be run in a non-blocking Audit mode first (0.18). From 0.19 an
elevated server only loads code from administrator-only folders, so install the module (and your own) as below before using
`AdminRequired`. A request policy is opt-in: without a `RequestPolicy.psd1` (0.20) or session policy, or in Audit mode, the server runs whatever the authenticated client sends.
See the user guide's "What's New" sections.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+
- Windows only (named pipe server/client)

## Installation

Clone or copy this repository into a folder named after the version, inside a module folder on your
`$env:PSModulePath`. For an all-users install (admin rights needed, and a location only administrators can
write to, which matters because this module can start elevated processes):

```powershell
# PowerShell 7
git clone https://github.com/RG255/NamedPipe "C:\Program Files\PowerShell\Modules\NamedPipe\0.22"
# Windows PowerShell 5.1
git clone https://github.com/RG255/NamedPipe "C:\Program Files\WindowsPowerShell\Modules\NamedPipe\0.22"
```

Then import:

```powershell
Import-Module NamedPipe -RequiredVersion 0.22
```

## Tests

The Pester suite needs Pester 5. It runs from the folder it is in (no installation needed) and never elevates:

```powershell
Invoke-Pester -Path .\Tests -Output Detailed
```

Run it under both Windows PowerShell 5.1 and PowerShell 7. The tests that deliberately provoke integrity-frame rejections redirect
`$env:ProgramData` to a temporary folder, so they do not write to your real catch-audit log. The scripts in `Tests\` named
`Test-*.ps1` / `Start-PipeTest*.ps1` are live end-to-end checks that start real server processes (`Test-ElevatedCancel.ps1` and `Test-ElevatedCodePath.ps1` raise a UAC prompt).

## Documentation

See [USERGUIDE.md](USERGUIDE.md) for full usage, architecture, and integration examples, and
[Docs/UsingFromScripts.md](Docs/UsingFromScripts.md) for a short guide to the session patterns and pitfalls when
calling NamedPipe from your own scripts.
