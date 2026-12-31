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
- Tested on Windows 11 with Windows PowerShell 5.1, PowerShell 7.6.11 and PowerShell 7.7.1 (release 0.22.2)

## Installation

Open PowerShell with **Run as administrator** and paste this. It installs the module for PowerShell 7 and Windows PowerShell 5.1; for
PowerShell 7 only, leave the second folder out of the `foreach` line.

```powershell
& {
    $ErrorActionPreference = 'Stop'
    $name = 'NamedPipe'; $release = '0.22.2'; $version = '0.22'
    $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Warning 'Nothing was installed. Open PowerShell with "Run as administrator" and paste this again.'
        return
    }
    foreach ($root in 'C:\Program Files\PowerShell\Modules', 'C:\Program Files\WindowsPowerShell\Modules') {
        $dest = "$root\$name\$version"; $new = "$root\$name-new"; $old = "$root\$name-old"
        if ((Test-Path "$dest\$name.psd1") -and (Select-String "$dest\$name.psd1" -Pattern "^\s*Release\s*=\s*'$release'" -Quiet)) {
            "$dest already has release $release"; continue
        }
        foreach ($left in $new, $old) { if (Test-Path $left) { Remove-Item $left -Recurse -Force } }
        New-Item -ItemType Directory -Force $new, "$root\$name" | Out-Null
        Invoke-WebRequest "https://github.com/RG255/$name/archive/refs/tags/v$release.zip" -OutFile "$new\$name.zip" -UseBasicParsing
        Expand-Archive "$new\$name.zip" $new
        if (-not (Test-Path "$new\$name-$release\$name.psd1")) { throw "The download does not contain $name $release. Nothing was changed." }
        if (Test-Path $dest) { Move-Item $dest $old }
        Move-Item "$new\$name-$release" $dest
        foreach ($left in $new, $old) { if (Test-Path $left) { Remove-Item $left -Recurse -Force } }
        "$dest now has release $release"
    }
}
```

With git, clone into the same place instead: `git clone https://github.com/RG255/NamedPipe "C:\Program Files\PowerShell\Modules\NamedPipe\0.22"`.

Then import:

```powershell
Import-Module NamedPipe -RequiredVersion 0.22
```

**Which release is installed:** the folder is named after the module version (0.22), so ask for the release:

```powershell
Get-Module NamedPipe -ListAvailable | Select-Object Name, Version, @{ n = 'Release'; e = { $_.PrivateData.Release } }, ModuleBase
```

**Updating:** run the same command with the new release number. Release 0.22.3 replaces 0.22.2 in the `0.22` folder, so any changes you made to
files in that folder are lost. Open a new PowerShell window afterwards. A new main version, such as 0.23, is installed beside 0.22 and does not
replace it.

**Windows PowerShell 5.1** on a new PC blocks scripts ("running scripts is disabled on this system"). Run this once, as the user who will use the
module and not as administrator:

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

### Why install it this way?

This module can run commands as administrator after you approve a UAC prompt. If its files were in a folder that ordinary programs can change, such as Documents or Downloads, a malicious program could alter them, and you would then be giving it administrator rights without knowing.

- **Program Files:** only administrators can change files there, so what you approve is what you installed. The elevated session refuses to start from a folder that a standard user can change.
- **Unpacked in place:** files unpacked in Downloads and then moved can keep permissions that let your own account change them.
- **Administrator rights once:** you need them to install or update. After that, use an ordinary PowerShell window, and UAC asks when it's needed.
- **Using NamedPipe in your own module?** Include a `RequestPolicy.psd1` with `Mode = 'Enforce'`, listing the functions your module needs. Without one, the elevated session runs whatever your module sends it. See **Security** above.

This protects the files after installation. It doesn't prove the download is trustworthy, so only install from this repository, and read the code first if you want to be sure.

## Tests

The tests need [Pester](https://www.powershellgallery.com/packages/Pester) 5 (tested with 5.7.1). Windows comes with Pester 3.4.0, which cannot run them.
You don't need Pester to use the module. PSScriptAnalyzer is not needed.

Install it once in each PowerShell you test with (Windows PowerShell 5.1 and PowerShell 7 have separate folders):

```powershell
Install-Module Pester -RequiredVersion 5.7.1 -Scope CurrentUser -Force -SkipPublisherCheck
```

`-SkipPublisherCheck` is needed because the Pester that comes with Windows is signed by a different publisher.

Then, in a new window, from the module's version folder:

```powershell
Import-Module Pester -MinimumVersion 5.0
Invoke-Pester -Path .\Tests -Output Detailed
```

The suite runs from the folder it is in (the module need not be installed) and never elevates.

Run it under both Windows PowerShell 5.1 and PowerShell 7. The tests that deliberately provoke integrity-frame rejections redirect
`$env:ProgramData` to a temporary folder, so they do not write to your real catch-audit log. The scripts in `Tests\` named
`Test-*.ps1` / `Start-PipeTest*.ps1` are live end-to-end checks that start real server processes (`Test-ElevatedCancel.ps1` and `Test-ElevatedCodePath.ps1` raise a UAC prompt).

## Documentation

See [USERGUIDE.md](USERGUIDE.md) for full usage, architecture, and integration examples, and
[Docs/UsingFromScripts.md](Docs/UsingFromScripts.md) for a short guide to the session patterns and pitfalls when
calling NamedPipe from your own scripts.
