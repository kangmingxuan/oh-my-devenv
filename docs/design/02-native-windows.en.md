# Technical Design: Native Windows Platform

Status: accepted. Phases 3, 4, and 5 passed the hosted Windows smoke and apply jobs. During the first live validation, apply completed on a Windows ARM64 client after the Delve build and uv index issues were resolved. The account belonged to Administrators and ran unelevated (section 17). A second live apply completed on a Windows 11 x64 client with a pre-existing mise when rerun in a new terminal; PR #79 later fixed the stale `GOROOT` failure. That account also belonged to Administrators and ran unelevated. A third live apply was the first apply on a clean client: on a Windows 11 x64 client with no manually installed mise or runtimes, apply completed after PR #84 and a user-level uv index. Oh My Posh was installed manually after a transient WinGet failure. That account also belonged to Administrators and ran unelevated. Standard-user accounts are out of scope and unverified.

## 1. Summary

Add native Windows as a fourth platform in this repository. Windows is a reduced platform: it shares the baseline data with macOS and Linux, but it does not reproduce the Unix shell layer.

- Keep one chezmoi source for all platforms.
- Share the runtime, ecosystem-tool, and Git data with the Unix platforms by default.
- Implement Windows hooks and helpers in PowerShell 7.
- Install Windows system packages with winget.
- Use a PowerShell profile instead of Zsh and Bash.
- Use Windows Terminal instead of Ghostty in the desktop baseline.

WSL is not part of this design. WSL is a Linux environment and keeps the existing Linux path.
See [Native Windows and WSL](../01-onboarding.md#native-windows-and-wsl) for checkout placement.

## 2. Decisions and Ownership

The maintainer made these decisions on 2026-11-20, except where another date is stated:

| Decision | Detail |
| --- | --- |
| Support native Windows | The work environment depends on native Windows, so WSL alone does not meet the need. |
| Use the current repository | Do not start a separate repository. |
| Share runtimes and ecosystem tools | On 2026-11-21, the maintainer confirmed that Windows uses the shared mise language versions and ecosystem tool manifests. Select Windows system packages for their usefulness on Windows. |
| Install Oh My Posh by default | On 2026-11-21, the maintainer chose Oh My Posh as the PowerShell counterpart of oh-my-zsh. |
| Approve the Windows system inventory | On 2026-11-21, the maintainer approved the initial five-package design proposal. Later PRs expanded it to the current [system manifest](../../bootstrap/manifests/system/winget-packages.json) listed in section 10. |
| Scope Windows as a general development baseline | Windows content stays public and general. Employer-specific content stays out of the repository. |
| Defer the Windows tool inventory | The maintainer had yet to collect the full set of daily Windows tools. Start with the approved Windows system inventory. |
| Use the current-user, all-hosts PowerShell profile | The design proposal identified this target. The maintainer approved it. |
| Request two design reviews | The maintainer asked the design author to weigh both reviews alongside the fact-checks. |
| Persist the managed directories in the user `Path` | The maintainer decided this on 2026-11-21, so that applications started outside PowerShell find the managed tools. The design author developed the mechanism in section 7. |
| Target the default Windows account, not standard-user accounts | The maintainer decided this on 2026-11-24. The maintainer and most colleagues use the account that Windows creates at first sign-in with a Microsoft account. That account belongs to Administrators and runs unelevated. Hooks still install at user scope and do not request elevation. Standard-user accounts are out of scope and unverified. |

The design author proposed the other decisions within the scope above. Section 16 identifies which findings the design author adopted. The maintainer approved phase 3 on 2026-11-21 and deferred the first live Windows apply until after all planned phases. Within that approval, the design author chose the installation scope, installer and checker behavior, device-policy handling, desktop installation and validation, and the phase 3 uninstall boundary.

The maintainer approved phase 4 on 2026-11-22 after PR #66 merged. The shared inventories
and persistent user `Path` implement the maintainer's decisions above. Within the
phase 4 approval, the design author chose the WinGet command, runtime hook and hash
inputs, shared tool eligibility, ecosystem installer behavior, user `Path`
ownership, uninstall, checker, path-length diagnostics, and hosted CI tests
(items 1–9 in the phase 4 implementation plan).

The maintainer approved phase 5 on 2026-11-22 after PR #67 merged. Within
that approval, the design author made decisions 1–6 in the phase 5 plan. They cover the uninstall
scope, font ownership, hook 55, profile loading, checker and uninstaller
integration, and the Windows CI checks.

## 3. Goals and Non-Goals

### Goals

- `chezmoi init --apply` on a supported Windows machine deploys the Windows configuration and runs the Windows hooks.
- The Windows hooks install system packages, mise, runtimes, and ecosystem tools, and end with an environment check.
- Re-running `chezmoi apply` is safe.
- Windows-only targets and hooks do not deploy, run, or change rendered content on macOS or Linux, and Unix-only targets and hooks do not deploy or run on Windows. Tests enforce this boundary.
- A change to shared data, such as a version in the mise config, can rerun hooks on every platform. This is the intended effect of sharing.

### Non-goals

- Bash, Zsh, or oh-my-zsh on Windows, including Git Bash, MSYS2, and Cygwin as run environments for this repository's Bash scripts.
- Ghostty on Windows.
- Setup of WSL itself, Docker, or container runtimes.
- Windows PowerShell 5.1.
- Hooks that require administrator elevation. Prefer user-scope installs.
- Employer-specific tools, feeds, credentials, or device policy workarounds.

## 4. Repository Layout

```text
.gitattributes                         # new; LF line endings for the source
.chezmoiscripts/
├── run_..._NN-<name>.sh.tmpl          # Unix hooks, unchanged
└── run_..._NN-<name>.ps1.tmpl         # new; Windows hooks
bootstrap/
├── manifests/
│   ├── system/winget-packages.json    # new; Windows system packages
│   ├── ecosystem/*.txt                # shared, unchanged format
│   ├── desktop/winget-packages.json   # Windows desktop packages
│   └── desktop/maple-mono-nf-cn.env   # shared font facts
├── scripts/                           # Unix Bash helpers, unchanged
└── windows/                           # new; PowerShell helpers and tests
dot_config/
├── mise/config.toml.tmpl              # shared target
└── oh-my-devenv/powershell/           # profile, environment, init cache, overlay audit, completion loader, theme, and stack-go.txt.tmpl
AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv/  # new; desktop only
```

Rules:

- Put bootstrap PowerShell helpers under `bootstrap/windows/`. Deploy the helpers that the profile needs beside the profile.
- Do not let a Bash helper call a PowerShell helper, and do not let a PowerShell helper call a Bash helper.
- Put new manifests in the existing layer directories (`system/`, `desktop/`, `ecosystem/`). This keeps the layer model of the cross-platform design.
- `bootstrap/` stays source-only. The existing `.chezmoiignore` rule already covers `bootstrap/windows/`.
- The Windows Terminal fragment is the only target outside a dot-path under the home directory. The smoke suite asserts that every managed target is a dot-path. Extend that assertion to allow exactly the fragment directory on Windows, and keep it strict everywhere else.

## 5. Platform Dispatch

Keep the platform decisions in the same places that the Unix platforms use:

- `.chezmoitemplates/system-package-manager` returns `winget` when `.chezmoi.os` is `windows`.
- `.chezmoitemplates/desktop-platform-supported` returns `true` on Windows.
- `.chezmoi.toml.tmpl` defaults the desktop-baseline prompt to yes on Windows. Its platform-neutral prompt text is `Install desktop baseline`. [What gets installed](../02-reference.md#what-gets-installed) lists each platform bundle.

Gate both hooks and deployed files through `.chezmoiignore`:

- Write ignore patterns as target paths relative to the home directory, not as source paths. A script's target name drops its `run_` attributes and `.tmpl` suffix, so `.chezmoiscripts/*.ps1` matches every Windows hook. A disposable test with chezmoi v2.73.2 confirmed this pattern.
- On Windows, ignore `.chezmoiscripts/*.sh` and the Unix-only targets: Zsh and Bash files, `.local/share/oh-my-devenv/xdg.sh`, Fontconfig, and Ghostty.
- Outside Windows, ignore `.chezmoiscripts/*.ps1` and the Windows-only targets: the PowerShell profile, Oh My Posh theme, and Windows Terminal fragment.
- Do not edit the existing Unix hook templates for this gate. `.chezmoiignore` keeps the gate in one place instead of ten templates. chezmoi hashes the rendered script, so a wrapper reruns a Unix hook only when it changes the rendered output, but each edited template is still a place where the gate can drift.

## 6. Hook Mapping

Keep the Unix hook numbers, so the order of the layers is the same on every platform.

| No. | Unix hook | Windows hook | Phase |
| --- | --- | --- | --- |
| 00 | Banner and XDG root check | `run_before_`: banner; fail when the interpreter is not PowerShell 7.6 or later | 2 |
| 10 | Prerequisites and first-run backup | `run_once_before_`: check `git`, first-run backup | 2 |
| 15 | — | `run_after_`, every apply: ensure the profile dot-source line (section 9, phase 2) and the persistent user `Path` entries (section 7, phase 4) | 2 |
| 20 | System packages | Check `winget`, then `winget import` from `winget-packages.json` | 3 |
| 22 | Desktop assets | Check Windows Terminal, import the desktop packages, and install Maple Mono NF CN in the user font directory | 3 |
| 25 | oh-my-zsh assets | None | — |
| 30 | Install mise | Install mise with winget when `mise` is not on `PATH` | 4 |
| 40 | Runtimes | `mise install` | 4 |
| 50 | Ecosystem tools | Go and uv tools from the shared manifests | 4 |
| 51 | Agent CLIs | Install missing launchers when the [agents stack](03-optional-stacks.en.md#11-agents-stack-design) is enabled | Optional stacks phase 4 (v0.9.0) |
| 55 | Shell completions | `run_after_`, every apply. Reconcile PowerShell completions against the shared shell inventory and current `PATH`. | 5 |
| 60 | Environment check | `check.ps1` | 2 |

Hash triggers work as on Unix. Each `run_onchange_` Windows hook includes the hashes of its manifest and its helper scripts.

Hook 30 uses winget, so mise comes from the same package manager as the other system tools. This matches the Homebrew route on macOS. The mise documentation recommends its own PowerShell install script instead: winget releases can lag, and mise turns off `mise self-update` for winget installs. Upgrade mise with `winget upgrade jdx.mise`. Hook 30 skips the install when `mise` is already on `PATH`. Otherwise it installs the
exact `jdx.mise` package from the `winget` source with user scope and confirms
`mise --version` after refreshing the hook environment. A WinGet error stops
apply under the same device-policy rule as hook 20.
[WinGet package manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/j/jdx/mise/2026.11.12/jdx.mise.installer.yaml)

> On 2026-12-02, the design author updated the hook 55 design within the maintainer-approved
> scope for the completion fix. On each apply, hook 55 reconciles selected completion
> targets from their current sources. It writes a managed file only if the
> target is missing or its bytes differ. This supersedes the fingerprint
> rules in this document. On a successful Windows apply, hook 55 replaces old
> fingerprint headers with the bare ownership marker for selected commands
> on `PATH`. It prunes obsolete owned PowerShell completions.

On every apply, hook 55 reads the one-command-per-line inventory in
[`bootstrap/manifests/shell/completions.txt`](../../bootstrap/manifests/shell/completions.txt).
It reconciles selected targets from their current sources on every apply. It writes a managed file only when it is missing or its bytes differ. Each managed script uses the bare ownership marker.
When it needs a completion for a command on `PATH`, it prefers a script in the
upstream installation location `%LOCALAPPDATA%\PowerShell\completions` and
otherwise uses the CLI's generator. Install and check require a PowerShell
generator adapter for every selected command. The selection includes core
commands and commands in enabled stacks. Install and check log and skip a
selected command when its application is absent from `PATH`. Install stores
the marked scripts under `%LOCALAPPDATA%\oh-my-devenv\completions\powershell`.
It prunes owned scripts when the command leaves the inventory, its stack is
disabled, or its application is absent from `PATH`.
Check reports missing or obsolete scripts.
List returns owned scripts, including obsolete entries, for uninstall.
[mise completion setup](https://mise.jdx.dev/shell-setup.html#autocompletion)

## 7. PowerShell Rules

- Require PowerShell 7.6 or later before the first `chezmoi init --apply`, together with `git` and `chezmoi`. 7.6 is the current LTS branch. The PowerShell support lifecycle table gives its end of support as 2028-11-14, and gives 2026-11-10 for 7.4 and 7.5. The Microsoft Lifecycle catalog shows one day later for each; the design uses the earlier dates. Every PowerShell feature this design uses exists in 7.6.
- The quick start installs PowerShell with `winget install --id Microsoft.PowerShell --exact --source winget`. On a fresh client with the unrestricted winget source, omitting `--version` selects the highest applicable release, which can be a non-LTS release. Existing installs and source policy can change the result or make the install fail. The inspected winget catalog has no separate LTS package ID.
- Write Windows hooks and helpers for PowerShell 7.6 or later only.
- On Windows, `.chezmoi.toml.tmpl` sets `[interpreters.ps1]` to `pwsh -NoLogo -NoProfile -File`. Hooks run independently of the user's PowerShell profile. Hook 15 maintains the profile entry and hook 60 verifies startup in a separate shell. Run `chezmoi init` to refresh an existing configuration before apply. [chezmoi interpreter configuration](https://www.chezmoi.io/reference/configuration-file/interpreters/).
- Install `pwsh` before starting chezmoi so every hook can resolve the interpreter from the initial `PATH`.
- The WinGet `jdx.mise` package requires the Microsoft Visual C++ 2015+ Redistributable that matches its architecture (x64 or ARM64). The redistributable installs at machine scope. If a device lacks it, an administrator must install it before apply; the hooks do not request elevation. Hook 30 stops if WinGet fails.
- Hook 00 fails when the running PowerShell version is below 7.6. This is a compatibility floor only; hook 00 does not check support status. The user keeps PowerShell on a supported release with its latest servicing update, as for any other prerequisite. Record the minimum in `AGENTS.md` next to the Bash 3.2 rule.
- Start every script with `Set-StrictMode -Version Latest` and `$ErrorActionPreference = 'Stop'`.
- Check the exit code of every native command. `$ErrorActionPreference` does not stop on a failed native command by default.

### Environment in hooks

> 2026-12-04 decision. Go owns its defaults on Windows. The Go stack disables
> mise's `GOBIN` injection. The installer and checks that need the Go binary
> directory query the global Go executable selected by mise. The profile and
> user `Path` writer derive their entries from the environment. A custom
> directory saved with `go env -w` also needs a local `PATH` entry. The
> original environment design follows.

Every hook that runs in the chezmoi process inherits the `PATH` that chezmoi started with. An installer that changes the persistent user or machine `Path` does not change that process environment. A shared helper therefore builds the hook environment at the start of each hook:

1. Read the current machine and user `Path` values.
2. For managed-path callers, prepend the mise shims directory under `%LOCALAPPDATA%\mise` and `~/.local/bin`.
3. For Go-aware callers with the Go stack enabled, keep existing `GOPATH` and `GOBIN` values and prepend `$GOBIN`. If `GOPATH` is empty, set it to `~/go`. If `GOBIN` is empty, set it to the `bin` directory under the first `GOPATH` entry.

In phase 3, the hook helper merges the process, machine, and current user
`Path` values. WinGet writes user-scope portable paths to
`HKCU\Environment\Path`. With symlink support, it uses
`%LOCALAPPDATA%\Microsoft\WinGet\Links`. Without it, WinGet can
add the package directory. The checker reads those values again after
hook 20. Hooks 30 and 40 prepend the mise shims and `~/.local/bin`. Hook 50, hook 51, the completion installer, and the checker also set missing Go defaults and prepend `$GOBIN` when the Go stack is enabled.
[WinGet portable installer](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCLICore/PortableInstaller.cpp),
[WinGet Path registry implementation](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCommonCore/PathVariable.cpp).

### Persistent user Path

The maintainer decided to add the managed directories to the persistent user `Path` (section 2). Applications started from the Windows shell, such as an IDE launched from the Start menu, do not load the PowerShell profile. The persistent entries let them find the managed tools.

- Hook 15 adds the mise shims directory and `~/.local/bin` to the user `Path` in `HKCU\Environment` on every apply. It also adds `$GOBIN` when the Go stack is enabled. After opt-out, an existing `$GOBIN` entry remains. Uninstall removes it only if hook 15 added and recorded it.
- Add only missing entries. Never add an entry twice. Keep every other entry and its order.
- Write the resolved directory paths. Do not add a new `%GOBIN%` reference, because `GOBIN` is not persisted.
- Record each missing entry in `oh-my-devenv/user-path.json` under the effective LocalApplicationData folder before writing the registry. Reapply keeps this record and adds any entries still missing. An entry already present at apply time is not newly added to the record. If the managed directory is later absent from the user `Path`, the next apply adds it and records it if it is not already recorded.
- Keep the registry value type and the unexpanded entries, such as `%USERPROFILE%` references. Do not write the expanded value back.
- Broadcast `WM_SETTINGCHANGE` with `Environment` when the registry value changes. Applications that are already running and do not handle the notification see the change only after a restart.
- Do not change the machine `Path`. It needs elevation.
- Do not persist `GOPATH` or `GOBIN`. Their values match the Go defaults.
- The uninstall preview lists recorded entries still in the user `Path`. Uninstall with `-Apply` removes one exact occurrence per recorded entry. By default, it retains an owned `~/.local/bin` entry when that directory is non-empty. Pass `-RemoveNonEmptyBinPath` to remove that entry as well. The record contains only retained entries. Uninstall deletes the record when no owned entries remain. Entries that existed before the first apply and other user entries stay in place.
- `check.ps1` fails when the user `Path` lacks any required directory listed above for the effective Go stack choice, including a directory whose entry existed before the first apply. The ownership record controls uninstall removal, not the set of directories to check.
- The `Path` writer, reader, and uninstaller take the registry target as an explicit parameter. Smoke tests pass a fixture target and mock the change notification, because a temporary home does not isolate `HKCU`. The real apply job checks and restores the runner account's user `Path`.
- The profile keeps its own `PATH` setup. It sets the order in PowerShell sessions and works without the persistent entries.

`check.ps1` checks command resolution through a newly started PowerShell that loads the profile. It builds the child `Path` from the persistent machine and user `Path` values. It removes every occurrence of the directories the profile restores. This lets the check detect a profile that omits a required directory. The hosted tests explicitly supply the directory that contains their Oh My Posh executable to the probe.

In phase 2, the fresh process checks that the managed profile body completed
and that it added the managed directories. The smoke fixtures reject a profile
that returns before the managed line and a profile that signals completion
without adding the required paths. Phase 4 also verifies that the fresh profile
resolves the selected mise commands and the selected Go and uv commands from their shared
manifests. The first result for each bare command name must be the expected
application.

### First-run backup

Hook 10 keeps the Unix contract for file content: before the first apply overwrites a target, copy each pre-existing managed file and symlink target into a timestamped backup directory, and fail visibly on any error. The Unix hook also keeps file mode and times with `cp -p`; on Windows, keep the last-write time and do not claim to keep ACLs.

- List the managed files and symlinks with the same chezmoi executable, config, source, and destination as the running apply, as the Unix hook does. Give the listing its own temporary persistent state, pass `--format=`, and delete the temporary state in `finally`. Capture stdout and stderr separately, so an error message never becomes a backup path. Check the exit code before reading the list.
- With the chezmoi version inspected for this design, ordinary local-drive paths use forward slashes and a drive letter, for example `C:/Users/Example/.ssh/config`. chezmoi also recognizes UNC paths; this design rejects UNC and device paths with a clear error.
- Backup root: `oh-my-devenv\chezmoi-first-run-backup` under the effective LocalApplicationData folder. Resolve the folder through the known-folder API, and fail when the result is empty. XDG stays Unix-only.
- The backup helpers take the backup root as an explicit parameter. Production passes the LocalApplicationData path; every test passes a directory inside its fixture root, so a test never writes the runner account's real backup root.
- Map each path to `drives\<drive letter>\<rest of the path>` under the run directory, so the colon disappears and different drives do not collide. Verify that the mapped path stays inside the run directory.
- Create the run directory only when a file needs a copy. Never reuse an earlier run directory.
- Skip only confirmed missing files and confirmed dangling links, and log each skipped dangling link. Treat access errors, unreadable metadata, link loops, and unsupported path kinds as failures. Do not infer absence from a false existence check.
- Copy file content with `Copy-Item -LiteralPath` to a new regular file. In the inspected PowerShell 7.6 implementation, copying a local file symlink copies the target content, like `cp -L`. Fail on a directory or a link to a directory; do not copy recursively.
- Read back each copy: compare its length and content hash with the source. The hash comparison detects most changes during the copy, but the backup is not an atomic snapshot.
- On any listing, mapping, copy, or readback error, report the source and destination and exit nonzero before chezmoi writes the targets. Keep partial backups for inspection.
- Print the completed backup directory, or report that no copy was needed. The uninstall keeps the backups.
- After removing the managed configuration, uninstall resets the apply configuration's `scriptState` and `entryState` buckets. The next apply runs hook 10 again. The uninstall preview lists both buckets.
- A backup can contain secrets. Like the Unix hook, the backup does not check or change permissions.

Tests:

- Pester fixtures for the path mapper and the backup helper: spaces, Unicode, wildcard characters, several drive letters, regular files, file symlinks, dangling links, directory links, denied reads and writes, failed and empty listings, path containment, and run-directory collisions. Run them under the selected PowerShell and chezmoi versions before phase 2 is accepted.
- A disposable Windows apply in which the backup copy fails on purpose. It expects a nonzero exit and an unchanged old target.

### Windows details in the helpers

- A uv tool environment keeps its interpreter at `Scripts\python.exe`, not `bin/python`.
- When the mise-managed Go targets `GOARCH=arm64`, the Go installer passes `-tags=exp.winarm64` to `go install` for Delve only. Delve v1.27.2 builds for Windows ARM64 only with this experimental tag. For this Delve build, the explicit tag replaces any build tags set through `GOFLAGS`. Other tools keep their existing build flags. The maintainer chose this on 2026-11-22 after the first live apply failed in hook 50 while building Delve on an ARM64 device. Hosted x64 smoke tests cover the argument construction. The first live apply on native ARM64 then built and installed Delve with this tag. The hosted ARM64 apply job also builds it (section 13). [Delve Windows architecture check](https://github.com/go-delve/delve/blob/v1.27.2/pkg/proc/native/support_sentinel_windows.go)
- Executables have an `.exe` suffix. The shadow check that compares the resolved command with the installer-owned binary includes the suffix.
- The checker reads the Go command import path and module version with `go version -m` and the uv package version with `uv tool list`. It checks the uv tool interpreter against its recorded version and the mise-selected Python.
- The Unix helpers run global mise commands from `/`, so the project config of the caller's working directory does not apply. The PowerShell helpers run them from the root of the system drive (`$env:SystemDrive\`) for the same reason. mise searches for project config from the current directory up to the drive root, so a temporary directory under the user profile does not isolate the commands: a config file in a parent directory still applies. A config file in the root directory itself still applies, on Unix and on Windows. The user-global config, by default `%USERPROFILE%\.config\mise\config.toml`, applies independently of that search. On Unix the default system config directory `/etc/mise` is absolute; on Windows it resolves on the drive of the current directory, so running from the system drive root selects `\etc\mise` on that drive.

## 8. Shared Data

The soft consistency rule from section 2 works like this:

| Data | Windows behavior |
| --- | --- |
| `dot_config/mise/config.toml.tmpl` | Same target and same versions. mise reads its global config from `%USERPROFILE%\.config\mise` on Windows. When a tool does not work on Windows, exclude it in the template with a `.chezmoi.os` condition. |
| `ecosystem/go-tools.txt`, `ecosystem/uv-tools.txt` | The Windows installers read the same files with the same parsing rules. |
| `shell/completions.txt` | Hook 55 reads the shared command names. Each platform resolves its own shell assets and generator commands. |
| `dot_gitconfig.tmpl` | Shared Git identity and portable defaults. The `[core]` section applies only to Windows. `check.ps1` requires Git's global configuration paths to include the managed `.gitconfig`. |
| `private_dot_ssh/private_config.tmpl` | Same template. The Windows branch leaves out `ControlMaster`, `ControlPath`, and `ControlPersist`. Windows OpenSSH parses them, but its connection multiplexing functions are empty stubs, so the Windows branch omits those settings. Keep `Include`, `ForwardAgent`, `TCPKeepAlive`, `ServerAliveInterval`, `ServerAliveCountMax`, and `SendEnv`. Windows OpenSSH checks the owner and ACL of the config files and fails on unsafe ones. chezmoi does not turn `private_` into a Windows ACL. `check.ps1` reads back the path and version of the `ssh` executable it uses, and checks that the managed file exists at that executable's default user config path. It then runs `ssh -v -G` with a test host name and no `-F`, checks the exit code, and checks that the debug output contains a `Reading configuration data` line for the managed file. A setting value in the output does not prove its source, because defaults and other config files can supply the same value. OpenSSH 10.5p1 on macOS prints that debug line; the phase-2 native fixture confirms it on Windows. The inspected source skips the owner and ACL check for a top-level file given with `-F`, and ignores a missing default config file. Local drop-ins are optional; the check covers the drop-ins that exist. Do not rewrite ACLs automatically. These statements come from the public Win32-OpenSSH 9.5p1 and 10.4 sources. The actual Windows `ssh` executable and its version can differ, for example one from Git for Windows, so phase 2 confirms them with native fixtures in an isolated home: an unsafe top-level ACL and an unsafe drop-in ACL must fail. |
| `desktop/maple-mono-nf-cn.env` | Same font facts, including the release base URL, version, archive name, and SHA-256 digest. Parse the quoted values explicitly. |
| System packages | Platform-specific by nature. Windows gets its own winget manifest. |

Do not design a per-entry platform marker for the ecosystem manifests now. Add one only when a concrete entry fails on Windows. Then design the smallest marker for that case and update every reader of the manifest in the same change, as `AGENTS.md` requires.

Bash and PowerShell have separate readers for shared manifests. For
`uv-tools.txt` and `completions.txt`, the chezmoi `selected-manifest-rows`
template partial validates rows for hook 50 hashes and hook 55 stack selection. The Unix smoke suite covers template rendering. When a manifest
format changes, update every applicable reader and its tests in the same change.

## 9. Configuration Targets

### PowerShell profile

Interactive sessions and prompt probes cache generated mise and zoxide scripts under `%LOCALAPPDATA%\oh-my-devenv\cache\powershell`. Each entry records a fingerprint of the generator, arguments, and inputs, plus a checksum of the script. A WinGet link uses the resolved target's identity. Each interactive session or prompt probe runs native Oh My Posh init synchronously before the local overlay. The zoxide script wraps the final prompt. Redirected script hosts without a prompt probe run mise and zoxide directly and skip Oh My Posh.

The mise entry depends on the incoming `PATH`, the contents of global TOML files, and the state of each `MISE_*` variable allowed by `Get-MiseInitContext` in `init-cache.ps1`. For example, the profile can reuse the entry with a custom `MISE_INSTALLS_DIR` and a `MISE_BASH_PATH` such as `bash.exe`. Changing, emptying, or unsetting an allowed variable refreshes the entry.

The profile calls the generator directly for inherited `__MISE_*` state, any other `MISE_*` variable (including `MISE_SHIMS_DIR`), or custom project settings. It also calls the generator directly if a nonempty `XDG_CONFIG_HOME` or `MISE_CONFIG_DIR` is not fully qualified. Session encryption keys stay in memory. The startup hook runs synchronously on both paths.

If an unsafe directory or invalid entry blocks a cache lookup, the profile warns, preserves the item, and runs the installed tool. The environment check and both uninstall modes accept an absent cache. They stop on an unsafe directory or any unowned, damaged, or non-file `*.ps1` entry. Move the reported item aside and retry. Uninstall lists owned entries in preview. With `-Apply`, it backs them up and rechecks ownership before removal.

Use the current-user, all-hosts profile, `$PROFILE.CurrentUserAllHosts`. Without redirection, its path is `Documents\PowerShell\profile.ps1` in the user's home directory. PowerShell 7 hosts that load the standard profiles read this file. This includes the VS Code PowerShell extension while its `powershell.enableProfileLoading` setting is on, which is the default. Profile loading can be turned off, for example with `pwsh -NoProfile`, or blocked by the execution policy. Writing this current-user file normally needs no elevation. The plain `$PROFILE` value is the current-user, current-host profile: it depends on the host that resolves it, and other hosts do not load it.

The profile path depends on the Documents known folder. OneDrive folder redirection can move that folder, and so can a user who changes the Documents location. A source-tree name such as `Documents/PowerShell/...` maps to one fixed target path, so it does not follow the redirection. Cloud-file placeholders in a redirected folder are accepted as regular files.

chezmoi could compute the target path from config data through `.chezmoiexternal`. The design author chose a stub because PowerShell itself resolves the profile path and the stub needs no extra config data.

- chezmoi deploys the profile body to `~/.config/oh-my-devenv/powershell/profile.ps1`.
- Hook 15 runs after chezmoi updates the targets, on every apply. It resolves `$PROFILE.CurrentUserAllHosts`, creates the file when it is missing, keeps any existing content, and adds the managed line when it is not present. The profile is outside the managed-path backup of hook 10. Before hook 15 adds the line to an existing profile, it copies the profile into a new directory under the backup root and reads the copy back, as hook 10 does. Any copy or readback error stops the hook before it edits the profile. Hook 15 then appends to the file and keeps the existing bytes. It adds a line break first when the file does not end with one. A file with a UTF-16 BOM gets the line in UTF-16. A file with a UTF-8 BOM or with no BOM gets the line in UTF-8. The hook stops when a file without a BOM is not valid UTF-8. A file without a BOM can be valid in several encodings, so the hook treats such a file as UTF-8 and relies on the pre-edit copy for recovery. On an append error, the hook reports the profile and backup paths. Hook 15 runs after chezmoi writes the targets, so its failure does not undo them. Fixture tests cover each supported encoding, a file without a final line break, a failed copy, a failed append, and a byte-level comparison of the kept content. It never adds the line twice. Running on every apply repairs a deleted line and follows a moved Documents folder.
- The managed line loads the body only when the body file exists, so a removed body does not break PowerShell startup.
- The profile helper takes the profile path as an explicit parameter. Production passes `$PROFILE.CurrentUserAllHosts`; tests pass a path inside the fixture, so a test never writes the real profile of the runner user.
- `check.ps1` fails when the file at `$PROFILE.CurrentUserAllHosts` does not contain the managed line.

The body mirrors the Unix env templates where they apply on Windows:

- When PSReadLine is loaded, set its edit mode to Emacs and bind Tab to `MenuComplete` before mise activation. It also binds `UpArrow` and `DownArrow` to `HistorySearchBackward` and `HistorySearchForward` for prefix history search, matching Oh My Zsh on Unix. Interactive hosts load PSReadLine before the profile; script hosts skip this step. PSReadLine defaults to the Windows edit mode on Windows. The Unix baseline uses Oh My Zsh, which selects Emacs key bindings and menu completion. The maintainer chose Emacs mode and menu completion on 2026-11-23. The local overlay can override these settings. [PSReadLine options](https://learn.microsoft.com/powershell/module/psreadline/set-psreadlineoption), [PSReadLine key handlers](https://learn.microsoft.com/powershell/module/psreadline/set-psreadlinekeyhandler), [Oh My Zsh key bindings](https://github.com/ohmyzsh/ohmyzsh/blob/master/lib/key-bindings.zsh), [Oh My Zsh completion](https://github.com/ohmyzsh/ohmyzsh/blob/master/lib/completion.zsh)
- The profile binds Ctrl+E after setting Emacs mode. Ctrl+E calls `EndOfLine` before the end of the input and `AcceptSuggestion` at the end of the input. This matches inline suggestion acceptance with `zsh-autosuggestions` on Unix. The local overlay can override the binding. The maintainer approved this binding on 2026-12-23.
- The original profile set `GOPATH` to `~/go` and `GOBIN` to the `bin` directory under the first workspace when these variables were unset. The 2026-12-04 decision in Section 7 supersedes those profile exports.
- Prepend the mise shims directory and `~/.local/bin` to `PATH`. When the Go stack is enabled, also prepend the Go directory derived from inherited `GOBIN`, the first `GOPATH` entry, or Go's default workspace under the home directory.
- Set `BAT_THEME` to the same value as the Unix env templates.
- In interactive sessions and prompt probes, the profile sets `[Environment]::CurrentDirectory` to the current FileSystem directory. It adds a `LocationChangedAction` handler to keep the process working directory in sync after `Set-Location`. Other providers, such as `Env:`, keep the last process working directory. Reloading the profile replaces only its own handler.
- When `mise` is on `PATH`, the profile reuses an eligible cached activation script or calls `mise activate pwsh`. The profile executes the script and runs `_mise_hook` synchronously.
- After mise activation, resolve the first `oh-my-posh` application on `PATH`. When it exists, initialize it with the managed `~/.config/oh-my-devenv/powershell/robbyrussell.omp.json`. This local theme follows the Unix `robbyrussell` profile. The theme and its MIT notice are from [Oh My Posh v33.0.0](https://github.com/JanDeDobbeleer/oh-my-posh/tree/v33.0.0).
- The theme disables automatic upgrades and upgrade notices. A device-level `oh-my-posh enable upgrade` or `oh-my-posh enable notice` overrides these theme settings. The theme does not enable `async`. In async mode, Oh My Posh loads its module on the first prompt draw and returns no prompt text, so PowerShell draws its default prompt once. The profile uses `init pwsh`. Oh My Posh loads its rendering module and installs its prompt function during profile startup, so the first prompt uses the theme. The theme loads from disk. Its path and Git segments use local state. The maintainer chose synchronous loading on 2026-11-23 after the first live apply showed the default first prompt. [Feature selection](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/config/config.go#L144-L191), [upgrade settings](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/config/config.go#L246-L272), [enable command](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/cli/enable.go#L17-L54), [PowerShell init generator](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/shell/init.go#L46-L63), [source command](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/shell/init.go#L229-L291).
- A script host with redirected console input or output skips Oh My Posh initialization. It still loads the rest of the profile and the local overlay. The checker explicitly enables Oh My Posh initialization in its fresh PowerShell process so it can verify the same init path.
- The init script exports the resolved `POSH_CONFIG` and a `POSH_SESSION_ID`. After the generated script installs the prompt function, the profile records that config path before the overlay runs. The checker clears inherited values in its fresh PowerShell process and requires that recorded path to match the deployed theme. [Session variables](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/shell/init.go#L315-L326), [prompt installation](https://github.com/JanDeDobbeleer/oh-my-posh/blob/v33.0.0/src/shell/scripts/omp.ps1#L981-L996).
- Oh My Posh activation requires a nonempty `POSH_SESSION_ID`, a nonempty `POSH_CONFIG`, and a new `prompt` function. The profile clears both variables before `Invoke-Expression` so each activation must set them. If startup or activation fails, the profile preserves the prior state or restores `prompt`, `POSH_SESSION_ID`, and `POSH_CONFIG` if activation started. When only `POSH_CONFIG` is missing, the warning directs the user to `omd check`. The profile leaves `OH_MY_DEVENV_POSH_CONFIG` unset and continues loading.
- During a probe, the profile records the executable path after `init` returns and before the local overlay runs. For a different theme, `profile-probe.ps1` reports the expected and actual paths. If the managed config marker is missing, it queries the recorded `.exe` with `--version` for up to three seconds and reports the observed version when available. The diagnostic gives recovery steps and cites the upstream addition of `POSH_CONFIG` in [Oh My Posh v29.22.1](https://github.com/JanDeDobbeleer/oh-my-posh/releases/tag/v29.22.1). `check.ps1` marks either result as a failed profile check.
- With PSReadLine loaded and `fzf` on `PATH`, the profile binds Ctrl+R, Ctrl+T, and Alt+C after setting Emacs edit mode. The bindings require fzf 0.52.0 or later for Ctrl+R's `--highlight-line` option. Ctrl+R searches PSReadLine history and replaces the buffer without executing it. It preserves multiline entries. Ctrl+T inserts selected paths at the cursor and quotes them as needed. Alt+C changes to the selected directory and redraws the prompt. The path walkers include hidden entries and follow links. fzf reads `FZF_DEFAULT_OPTS` directly. [fzf changelog](https://github.com/junegunn/fzf/blob/0.52.0/CHANGELOG.md), [fzf Zsh key bindings](https://github.com/junegunn/fzf/blob/v0.75.0/shell/key-bindings.zsh)
- The Unix fzf bindings default to `--height 40%`, and the Windows bindings use fullscreen (`--no-height`) because fzf requires it for non-ASCII input on Windows. [fzf 0.54.2 changelog](https://github.com/junegunn/fzf/blob/v0.54.2/CHANGELOG.md#0542), [issue #3799](https://github.com/junegunn/fzf/issues/3799)
- Before the overlay, register a native argument completer for each owned completion file if both console streams are unredirected or `OH_MY_DEVENV_PROBE_PROMPT=1`. The first Tab for a command rechecks ownership and dot-sources its script in a module session scope. It repeats completion with the original input and cursor position. The generated completer retains its helper functions for later requests. Reloading the profile registers fresh loaders. The checker enables the probe flag in a fresh redirected process and uses `TabExpansion2` to verify subcommands for each supported probe (`chezmoi` and `uv`) selected and available on `PATH`.
- In an interactive console, audit and load `secrets.local.ps1` before `profile.local.ps1`. Warn and skip unsafe files or parents, including linked secrets or a broad secrets ACL grant. The standard profile overlay may link to a readable regular file. The profile overlay also loads in redirected hosts and can rebind keys or choose the prompt. The final zoxide step controls the tracking wrapper and defines its default `z` and `zi` aliases after the overlay.
- After the optional overlay, prepend any missing managed directories, including the effective `GOBIN` when the Go stack is enabled, on every profile load. Preserve the existing `PATH` order and entries.
- If `zoxide` is on `PATH` after that restoration, the profile reuses an eligible cached script or calls `zoxide init powershell`. The profile executes the script as its last prompt step to wrap the final prompt for directory tracking. On reload, reset zoxide's initialization guard if an earlier step replaced the wrapper. The guard preserves an active wrapper, including one installed by the overlay. [zoxide PowerShell template](https://github.com/ajeetdsouza/zoxide/blob/v0.10.0/templates/powershell.txt#L86-L98)
- When `zoxide` is on `PATH` and `_ZO_FZF_OPTS` is unset or empty, set session options for `zi` to the zoxide 0.10.0 defaults with fullscreen enabled for non-ASCII input. Preserve any nonempty `_ZO_FZF_OPTS` value. zoxide passes `_ZO_FZF_OPTS` to fzf as `FZF_DEFAULT_OPTS`, so `zi` does not read the user's `FZF_DEFAULT_OPTS`. zoxide adds no preview on Windows. [zoxide picker defaults](https://github.com/ajeetdsouza/zoxide/blob/v0.10.0/src/cmd/query.rs#L93-L119), [preview](https://github.com/ajeetdsouza/zoxide/blob/v0.10.0/src/util.rs#L54-L58)

The profile affects PowerShell sessions only. Applications started from the Windows shell, such as an IDE launched from the Start menu, do not load it. The persistent user `Path` entries cover these applications (section 7).

### Windows Terminal

The baseline does not own Windows Terminal's `settings.json`, so the settings that the user changes in the Terminal UI stay under user control. The baseline deploys a JSON fragment instead.

- Location: `%LOCALAPPDATA%\Microsoft\Windows Terminal\Fragments\oh-my-devenv\`. This is the documented per-user fragment location. The folder is outside Documents, so Documents redirection does not move it.
- The source path `AppData/Local/...` maps to the chezmoi destination. With the desktop baseline enabled, hook 00 compares that path with the effective LocalAppData known folder before chezmoi writes the fragment. Hook 22 and `check.ps1` use the same check.
- A fragment can add profiles and color schemes, and it can update the built-in and dynamic profiles. It cannot change global settings.
- The fragment uses `profiles[].updates` with the preferred dynamic PowerShell profile GUID `{574e775e-4f2a-5b96-ac1e-a2962a402336}`. It sets `font.face` from the `desktop-font-family` partial. [Fragment format](https://learn.microsoft.com/en-us/windows/terminal/json-fragment-extensions), [PowerShell profile generator](https://github.com/microsoft/terminal/blob/main/src/cascadia/TerminalSettingsModel/PowershellCoreProfileGenerator.cpp), [Font settings](https://learn.microsoft.com/en-us/windows/terminal/customize-settings/profile-appearance#font-face).
- Deploy the fragment only when `desktopBaseline` is true.

### XDG

The XDG root check in hook 00 stays Unix-only. Windows does not export `XDG_*` variables. Windows targets use `~/.config` as a literal path, which matches the mise default on Windows.

### Line endings

Add a `.gitattributes` file with `* text=auto eol=lf` in phase 2, and list it in `.chezmoiignore`. A Windows checkout then keeps LF line endings, so the Bash scripts stay valid when the repository is edited on Windows, and the hook hashes match the Unix checkouts. PowerShell 7 runs `.ps1` files with LF line endings.

The file is required, not optional. The Git for Windows installer sets `core.autocrlf=true` in the system Git config by default. Without a repository LF rule, an effective `core.autocrlf=true` can check out text sources with CRLF line endings. chezmoi can preserve those endings in managed output; templates can also generate LF line endings.

On Windows only, `dot_gitconfig.tmpl` also sets `core.autocrlf = input` and `core.longpaths = true` before the local Git include. With `core.autocrlf = input`, Git normalizes CRLF to LF when new text files without overriding attributes are added, and checkout does not convert LF to CRLF; text already stored with CRLF stays CRLF. With `core.longpaths = true`, Git built-ins handle paths longer than 260 characters. The [local Git include](../local-overlay-examples/README.md#git-configuration-and-hooks) can override both Windows settings and the portable diff, fetch, and merge defaults. `.gitattributes` remains required because the source repository can be checked out before the managed Git config is applied.

## 10. System Packages

Use `winget import` with a JSON file in the format that `winget export` produces.

- Use the [WinGet 2.0 export schema](https://github.com/microsoft/winget-cli/blob/master/schemas/JSON/packages/packages.schema.2.0.json) with the built-in `winget` source. Validate its name, type, and identifier. Set `Scope` to `user` on each entry and omit `Version`.
- Run the import without interactive prompts and accept the agreements on the command line.
- Pass `--no-upgrade`. Hook 20 ensures that each package is present; upgrades stay a separate user action (`winget upgrade`). An installer upgrade can need elevation or a restart, which a hook must not trigger. The Arch Linux path also leaves a full upgrade to the user.
- Hook 20 fails when WinGet is missing, the source cannot be opened, or an install fails. The error identifies the source and manifest entries and includes the WinGet diagnostic. Device policy can block the source or installation. Use the existing source and contact the device administrator if policy blocks it.
- `check.ps1` exports the installed inventory with `winget export --source winget`. It compares complete package IDs in the JSON from the built-in source against the manifest. It reports all absent IDs and includes the native diagnostic if export fails. [WinGet export](https://learn.microsoft.com/en-us/windows/package-manager/winget/export).

The [system manifest](../../bootstrap/manifests/system/winget-packages.json) holds the approved list.

| Package ID | Installer |
| --- | --- |
| `Git.Git` | User-scope Inno |
| `GitHub.cli` | Portable in a ZIP archive |
| `BurntSushi.ripgrep.MSVC` | Portable in a ZIP archive |
| `jqlang.jq` | Portable |
| `sharkdp.bat`, `sharkdp.fd` | Portable in a ZIP archive |
| `mvdan.shfmt` | Portable |
| `JanDeDobbeleer.OhMyPosh` | MSIX, declared as `appx` in the [catalog](https://github.com/microsoft/winget-pkgs/blob/master/manifests/j/JanDeDobbeleer/OhMyPosh/33.0.0/JanDeDobbeleer.OhMyPosh.installer.yaml) |
| `junegunn.fzf` | Portable in a ZIP archive. User scope selects it over the machine-scope MSI. [Catalog](https://github.com/microsoft/winget-pkgs/blob/master/manifests/j/junegunn/fzf/0.75.0/junegunn.fzf.installer.yaml) |
| `ajeetdsouza.zoxide` | Portable in a ZIP archive. [Catalog](https://github.com/microsoft/winget-pkgs/blob/master/manifests/a/ajeetdsouza/zoxide/0.10.0/ajeetdsouza.zoxide.installer.yaml) |

WinGet applies the manifest's user scope to the Oh My Posh MSIX.
[Installer type mapping](https://github.com/microsoft/winget-cli/blob/v1.11.510/src/AppInstallerCommonCore/Manifest/ManifestCommon.cpp#L144-L151),
[scope filter](https://github.com/microsoft/winget-cli/blob/v1.11.510/src/AppInstallerCommonCore/Manifest/ManifestComparator.cpp#L469-L484).

| Excluded or deferred tools | Reason |
| --- | --- |
| `yq` | YAML editing has limited use in this Windows baseline. |
| `shellcheck` | Windows has no managed Bash or Zsh scripts to lint on-host. `shfmt` is installed (section 10, #185); repository pre-commit supplies its own `shellcheck` package for linting. |
| Everything | Fast NTFS indexing without elevation uses a service that requires administrator rights to install. [Everything Service](https://www.voidtools.com/support/everything/everything_service/) |
| 7-Zip | Windows 11 24H2 extracts ordinary 7z and RAR archives in File Explorer. [Microsoft Support](https://support.microsoft.com/en-gb/windows/experience/storage-filemanagement/zip-and-unzip-files) |
| DevToys | The current DevToys app catalog entry is a 2.0 preview. [WinGet catalog](https://github.com/microsoft/winget-pkgs/tree/master/manifests/d/DevToys-app/DevToys) |
| `gsudo` | Elevation is outside the baseline. |
| `lazygit`, `delta` | Discuss separately in the mise layer. |
| `curl`, `wget`, `tree`, `zip`, `unzip` | Windows supplies `curl.exe` and built-in directory and archive tools. |
| `ca-certificates`, `bash-completion`, `zsh` | These Unix packages do not apply to the Windows baseline. |
| `direnv` | It evaluates `.envrc` in Bash. [Upstream implementation](https://github.com/direnv/direnv#how-it-works) |
| Native build toolchains | Install them as project prerequisites. See [Native build prerequisites](../05-windows-dev-setup.md#native-build-prerequisites). |
| Multiplexer, `gnupg`, `pinentry` | In the 2026-12-21 cross-platform parity review, the design author recommended these as candidates for a minor release after 1.0, within the alignment scope the maintainer approved. Version 1.0 can ship independently. |

## 11. Desktop Baseline

On Windows, the desktop baseline includes PowerToys, Maple Mono NF CN, and the Windows Terminal fragment.

- Hook 22 imports the [desktop manifest](../../bootstrap/manifests/desktop/winget-packages.json) when `desktopBaseline` is enabled. `Microsoft.PowerToys` has a user-scope Burn installer. The hook uses the same import flags, source checks, and failure handling as hook 20. The checker uses one export to verify the complete IDs of both enabled layers. [PowerToys catalog manifest](https://github.com/microsoft/winget-pkgs/blob/master/manifests/m/Microsoft/PowerToys/0.102.3101/Microsoft.PowerToys.installer.yaml).

- Hook 22 reads `maple-mono-nf-cn.env` and builds the archive URL from the release base URL, version, and archive name. It validates the archive digest before extracting the required TrueType files and keeps files whose bytes already match.
- Copy the files to `%LOCALAPPDATA%\Microsoft\Windows\Fonts`. Register each full file path as a string value under `HKCU\Software\Microsoft\Windows NT\CurrentVersion\Fonts`. This persists the fonts for the current user. If the fonts are unavailable in the current session, sign out and back in. [Microsoft's font installer implementation](https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerCommonCore/Fonts.cpp), [FontLab's per-user registry implementation](https://github.com/fontlaborg/fontlift-win-cli/blob/main/src/sys_utils.cpp).
- With `desktopBaseline` enabled, hooks 00 and 22 and the checker require the destination's `AppData/Local` to match the effective LocalAppData. They also require Windows Terminal discoverable as `wt.exe` or `WindowsTerminal.exe` on `PATH`. Windows 11 normally provides Terminal. An installation with its alias disabled must expose its executable on `PATH`.
- The checker requires every face's file and registration. It parses the deployed JSON and verifies that the fragment sets the manifest family on the PowerShell 7 profile.
- When `desktopBaseline` is false, the fragment template renders empty and chezmoi removes that file on apply. A missing or non-boolean `desktopBaseline` stops apply. Uninstall also removes the managed fragment. [Chezmoi template behavior](https://www.chezmoi.io/reference/templates/)
- Before hook 22 writes a font file or creates a registration, it records ownership of that item in `%LOCALAPPDATA%\oh-my-devenv\fonts.json`. Existing matching files and registrations stay under their prior ownership. A conflicting unowned file or registration stops the font installer. If an unowned file conflicts, remove or rename it and reapply. The checker validates the record when present. Install, check, and uninstall compare registry paths using the shared path normalization.
- Hook 22 logs when font installation starts. If Windows blocks replacement of an existing font, the installer reports the file path and system error. Uninstall the existing font in Windows Settings (Personalization > Fonts), or close applications using the font, then reapply.
- Uninstall previews and removes recorded font files and recorded HKCU values that still point to those files. It attempts file and registry cleanup independently. It removes the record once there are no owned items left. If any removal fails, it keeps only the remaining owned items in the record and reports the errors together. Close applications using a locked font and retry uninstall.
- Uninstall keeps WinGet packages, mise, mise-managed runtimes, and Go and uv tools. This follows Unix, where packages such as Git can pre-exist and serve other applications. Both uninstallers keep first-run backups in place. On Unix, `--confirm --no-backup` also keeps the first-run backups.

## 12. Local Overlays

These existing overlays also apply on Windows: `gitconfig`, `git_hooks`, `ssh_config`, `npmrc`, and `mise`.

See [Git SSH on Windows](../05-windows-dev-setup.md#git-ssh-on-windows) for the optional
client selection and [Dev Drive caches](../05-windows-dev-setup.md#dev-drive-caches)
for cache placement.

Windows bootstrap reads the `bootstrap_env` overlay for ecosystem tools and
Maple Mono downloads. The `env`, `secrets`, `zshrc`, `bashrc`, and `ghostty`
overlays apply to Unix.

The [overlay inventory](../../bootstrap/manifests/local-overlays.tsv) defines two Windows slots: `powershell_profile` for `profile.local.ps1` and `powershell_secrets` for `secrets.local.ps1`. Section 9 describes their audit and load order.

## 13. Validation

- Unix smoke tests:
  - Render the ignore rules with Windows chezmoi data and assert that no `.sh` hook and no Unix-only target is managed. Render with macOS and Linux data and assert that no `.ps1` hook and no Windows-only target is managed.
  - Render the shared Git and SSH targets across platforms. Parse the rendered Terminal fragment. Check the desktop hook gate and fragment removal when the desktop option is disabled or omitted.
- Windows smoke job on a hosted Windows runner:
  - Lint the PowerShell code with PSScriptAnalyzer.
  - Run the Pester tests for the helpers, including the shared-manifest test cases.
  - Apply and reapply the main source in a temporary home with WinGet, mise, Go, and uv stubs. Use a fixture profile path and registry key. Check uninstall with the same key. Test the desktop installer separately with stubbed downloads and isolated font and registry targets.
- The hosted Windows apply job requires WinGet and Terminal. It runs the real WinGet import, desktop hook, and checker. The hosted Windows Server stalls when launching the registered Oh My Posh MSIX. The fixture copies the installed executable to a temporary directory and uses that copy for the real prompt probe. The first live apply confirmed launch through the Windows app execution alias on a client; section 17 records it. The job restores the font files and registry values after testing.
- The phase-4 apply job runs the real WinGet, mise, Go, and uv paths. It checks
  the first apply, unchanged reapply, and ownership-based uninstall. It
  restores the original runner user `Path` bytes and registry type and removes
  the test ownership record. The job logs requested and installed versions for
  each mise tool, identified path-length errors, and the longest path found
  under the mise data and uv tool directories.
- A second hosted apply job runs the same fixture on a native ARM64 Windows 11 runner. Before provisioning, WinGet was not on the ARM64 runner's `PATH`, and the ARM64 VC++ runtime was not installed. The preinstalled Windows Terminal had no `wt.exe` alias for the runner user. Before the fixture runs, a workflow step provisions WinGet through the `Microsoft.WinGet.Client` module and the runtime through WinGet. It registers Terminal again for the runner user. The smoke job runs on x64 only.
- Every Windows job installs chezmoi with WinGet, as the README does, and checks that the resolved chezmoi matches the runner architecture.
- Phase 5 smoke tests cover shipped and generated completions, changes in command availability between applies, and font ownership. Windows CI requires at least one positive completion probe from the checker. The hosted apply job runs the real hook 55 and measures completion registration time in fresh PowerShell processes. When the runner provides an unredirected console, the interactive fixture also requires at least one positive probe. The job verifies that uninstall removes owned assets while installed packages and tools remain, then restores the runner's font files, font registry values, user Path, and configuration files.
- Section 17 records hosted coverage. The hosted jobs leave the clean-client install and the Oh My Posh app execution alias unverified. Section 17 also records the live applies, which ran after all planned phases. The first covered the alias, and the third was a first apply on a clean client.
- Run both Windows jobs under the same `needs-checks` condition as the Unix jobs, and feed them into the existing single required check. This avoids a second path classifier that could skip Windows CI after a change to a shared file.
- Live installs on a real Windows machine follow the same local validation policy as the Unix platforms.

## 14. Phases

| Phase | Scope | Exit criterion |
| --- | --- | --- |
| 1 | Windows tool inventory (maintainer) | The initial system proposal was approved. In the 2026-12-21 cross-platform parity review, the design author recommended further optional additions as candidates for a minor release after 1.0, within the alignment scope the maintainer approved. Version 1.0 can ship independently. |
| 2 | Configuration only: platform dispatch, `.gitattributes`, hooks 00, 10, 15, and 60, PowerShell profile and its overlay, shared Git, SSH, and mise targets, minimal uninstall (remove the managed profile line and the managed targets), Windows smoke and apply jobs, repository rules | An apply on Windows deploys the configuration, and `check.ps1` passes for the delivered layers. Unix output does not change. |
| 3 | System packages and the desktop baseline | Hooks 20 and 22 install their manifests, and `check.ps1` checks them. |
| 4 | mise, runtimes, and ecosystem tools, and the persistent user `Path` entries | Hooks 30, 40, and 50 install the shared inventories. Hook 15 adds the user `Path` entries, and the uninstall removes them. `check.ps1` checks them. |
| 5 | Full lifecycle and PowerShell completions | Hook 55 reconciles completions on each apply. Hook 60 checks the files and the fresh profile's completion results. Uninstall covers managed configuration, owned Path entries, completions, and fonts. It preserves installed packages and tools and keeps first-run backups. |

`check.ps1` checks only the layers that the current phase delivers. Each phase adds the checks for its layers.

## 15. Alternatives Considered

| Alternative | Result | Reason |
| --- | --- | --- |
| Separate repository | Rejected by the maintainer | The shared data would exist twice and drift. |
| Reuse the Bash scripts through Git Bash or MSYS2 | Rejected | Paths, permissions, and package management differ. The result is fragile and still needs a Windows package layer. |
| Gate hooks with an OS condition inside each template | Rejected | It edits every Unix hook template. `.chezmoiignore` gates hooks in one place. |
| Scoop instead of winget | Rejected for the baseline | The package layer uses the built-in winget source and stops when device policy blocks it. |
| `winget configure` with a DSC file | Rejected for now | It adds a second configuration system. `winget import` covers the need. |
| Move cross-platform CLIs from the system layer to mise on every platform | Deferred | It would improve consistency, but it changes the Unix design. Evaluate it separately. |
| Copy the Windows Terminal fragment from hook 22 instead of deploying it as a target | Rejected | chezmoi then no longer tracks or removes the file, and the check and uninstall need their own logic for it. Allowing one exception in the dot-path assertion is smaller. |
| Shared fixture files for the Bash and PowerShell parsers | Rejected | The rules are small. Reusing the existing test cases in Pester is simpler. |

## 16. Review History

| Round | Reviewer | Result |
| --- | --- | --- |
| Fact-check 1–4 | Fact-check reviewer | All findings applied: execution policy in phase 2, existing-profile handling, scope of the chezmoi target-path claim, tmux rationale, target paths in ignore rules, conditional profile loading, the rendered-hash rationale for the hook gate, a clean child environment for the profile check, the LocalAppData location check. |
| Design review | First design reviewer | Adopted: ignore-based hook gate, hook `PATH` rebuild, the profile-repair requirement (the design author took the every-apply trigger from the second review), `--no-upgrade`, `.gitattributes` in phase 2, per-phase `check.ps1`, Go and mise paths in the profile, overlay in phase 2, Windows helper details, multi-platform render of the Git and SSH templates, prompt text, Pester test cases, one `needs-checks` condition. Not adopted: copying the fragment from a hook; moving the CLIs to mise (kept as deferred). The design author left persistent `Path` for apps outside PowerShell to the maintainer. The maintainer approved it on 2026-11-21 (section 7). |
| Design review | Second design reviewer | Adopted: narrowed isolation goal, `winget` check moved to hook 20, guarded mise activation, every-apply profile hook, `GOBIN` on `PATH`, test-only profile path, real Windows apply job and minimal uninstall in phase 2, Windows Terminal presence check. |
| Device probe | Maintainer | The maintainer ran a read-only probe on a Windows machine on 2026-11-21. The design author used the results for general findings only: the `core.autocrlf` reason for `.gitattributes`, the need to check execution policy under PowerShell 7, and the long-path question. The probe results are not part of the repository. |

The review files are not part of the repository.

## 17. Validation History

The first hosted Windows smoke job ran PowerShell 7.6.10. Its effective
execution policy was `RemoteSigned` from `LocalMachine`. On that runner,
chezmoi rendered `.chezmoi.homeDir` and `.chezmoi.destDir` with forward slashes
and `joinPath` with backslashes. Neither Windows job in that run reached apply.
[Hosted run 44885242196](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44885242196)

The second hosted Windows apply job confirmed the Git include. Native Git
reported `C:\Users\runneradmin\.config\oh-my-devenv\git\config` as the origin
and returned the fixture value `loaded`. Windows OpenSSH 9.5p2 read the managed
default configuration and rejected unsafe ACLs on the top-level configuration
and a local drop-in. These results apply to the tools on that runner.
[Hosted apply job 136793367571](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44886671628/job/136793367571)

Sections 2, 9, 10, and 11 record the approved phase-3 baseline and its verification rules.

The hosted phase-3 run on `905d27a` passed all jobs. Windows smoke passed 74 Pester tests and skipped one. Windows apply completed the user-scope WinGet imports, including PowerToys. It verified the managed prompt using a copy of the installed Oh My Posh executable. A separate plain `pwsh -File` loaded the profile and overlay and exited. At that point, the first apply and Oh My Posh app execution alias check on a user device remained pending. [Full CI run](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44912366118), [Windows smoke](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44912366118/job/136870704931), [Windows apply](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44912366118/job/136870704962).

The hosted phase-4 run on `edde9e9` passed all jobs. WinGet installed mise
2026.11.12 on the x64 runner. mise installed all six shared tools: Go 1.27.1,
golangci-lint v2.14.0, Node 24.21.0, Python 3.13.16, usage 6.12.0, and uv 0.11.33.
The longest observed paths were 165 characters under the mise data directory
and 203 under the uv tools directory. The captured apply log had no path-length
error that matched the diagnostic patterns. These runner paths do not establish behavior for longer client paths. [Full CI run](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44985641100), [Windows smoke](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44985641100/job/137095504120), [Windows apply](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/44985641100/job/137095504118).

The third live apply below covers a first apply on a clean Windows client. The WinGet mise
package requires the architecture-matched Microsoft Visual C++ 2015+
Redistributable at machine scope. If it is missing, ask the device
administrator to provision it before apply.


The hosted phase 5 run on `c30194a` passed all jobs. Windows smoke passed
132 Pester tests and skipped one. The Windows apply job installed seven
PowerShell completions. It skipped `bat` because the application was absent
from `PATH`. Added completion load times in fresh PowerShell processes were
227, 233, and 238 ms, with a median of 233 ms. An unredirected profile probe
completed `chezmoi` and `uv` commands after the profile returned. Uninstall removed the managed configuration,
owned user `Path` entries, completions, and desktop font files and registrations.
WinGet packages, mise, runtimes, and Go and uv tools remained installed.
[Full CI run](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/45017493063), [Windows smoke](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/45017493063/job/137192897238), [Windows apply](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/45017493063/job/137192897275).

The first live apply ran on 2026-11-22 and 2026-11-23 on a Windows Enterprise
ARM64 client with PowerShell 7.7.0 and chezmoi v2.74.1. The account belonged to
Administrators and ran unelevated, so a clean standard-user client remained
unverified at the time. The `pwsh` execution policy was `RemoteSigned` from `LocalMachine`,
and chezmoi ran the `.ps1` hooks. The architecture-matched VC++ runtime was
already present at machine scope.

- Hook 50 first stopped while it built Delve. After the Delve tag change, it installed the Go tools on native ARM64. [PR #69](https://github.com/kangmingxuan/oh-my-devenv/pull/69)
- Device network policy blocked the public Python package file host, so the uv tool installs stopped. A user-level uv index that points to the organization's package mirror resolved it. The [onboarding guide](../01-onboarding.md#native-windows) describes this setting.
- After these changes, hook 60 printed `All checks passed.`
- `oh-my-posh` resolved to the app execution alias under `%LOCALAPPDATA%\Microsoft\WindowsApps`, and the profile loaded the managed theme through it.
- With `async` enabled, each new terminal drew the default PowerShell prompt first. The theme now loads synchronously. [PR #70](https://github.com/kangmingxuan/oh-my-devenv/pull/70)
- After PR #70, startup times were means of three runs. A `pwsh` without a profile took 251 ms. With the profile and redirected output, which skips the prompt and completions, it took 620 ms. With prompt and completion loading forced through `OH_MY_DEVENV_PROBE_PROMPT=1`, it took 1,403 ms. The maintainer judged this acceptable.
- Completion of a partial `mise` subcommand worked. After a trailing space, `mise <Tab>` offered file names, because the upstream generated completer drops the trailing space. [jdx/usage#1671](https://github.com/jdx/usage/issues/1671)
- Follow-up on 2026-12-02: mise v2026.12.0 uses the PowerShell completion generator from usage v7.4.1, which includes the upstream fix. [jdx/usage#1672](https://github.com/jdx/usage/pull/1672) On the client of the third live apply below, after the upgrade to that mise version, `mise <Tab>` still offered file names in the tested terminal. Of the two completion paths checked, only `$env:LOCALAPPDATA\oh-my-devenv\completions\powershell\mise.ps1` existed. Its last-write time was 2026-12-01 17:24:03. In the same PowerShell session, the user ran `mise completion powershell | Out-String | Invoke-Expression`. The same input then offered subcommands. After the user deleted that file and reran `chezmoi apply`, the user reported that completion worked. At the time, hook 55 skipped an existing owned completion when its stored fingerprint matched the current input fingerprint. That fingerprint excluded the installed mise version.

The second live apply ran on 2026-11-24 on a personal Windows 11 Pro x64
client, version 26H2, build 26300.10075, with PowerShell 7.7.0 and chezmoi
v2.74.2. The account belonged to Administrators and ran unelevated. oh-my-devenv
had not been installed before. mise and Go had been installed manually, and mise kept its tools under
`C:\.mise-installs`.

- The first apply ran in a terminal that had activated the earlier mise configuration. That terminal carried `GOROOT` for Go 1.25.12. Apply selected Go 1.27.1, and hook 50 stopped on its first `go install` with `compile: version "go1.25.12" does not match go tool version "go1.27.1"`. The same apply completed in a new terminal. The Go tool sync now ignores an inherited `GOROOT` on both platforms. [PR #79](https://github.com/kangmingxuan/oh-my-devenv/pull/79)
- After the rerun, hook 60 printed `All checks passed.` with 10 core tools. It skipped the `bat` completion because `bat` was not on `PATH`.
- Windows Terminal rendered the rich CLI output: the banner gradient and the `❯`, `✓`, and `›` marks. Legacy conhost was not checked. [PR #77](https://github.com/kangmingxuan/oh-my-devenv/pull/77)

The third live apply ran on 2026-11-24 on a Windows 11 Enterprise x64 client,
version 10.0.26200, with PowerShell 7.6.10 and chezmoi v2.74.2. The account
belonged to Administrators and ran unelevated. The effective `pwsh` execution
policy was `RemoteSigned`. The user had not installed oh-my-devenv, mise, or language runtimes on it
before, so this run was the first apply on a clean client.
OneDrive redirected the Documents folder, and the console used code page 437.

- On the first attempt, the Oh My Posh WinGet install failed with `0x800704c7` while the machine was unattended. A later manual install succeeded without a UAC prompt. The design author judged the failure transient and made no code change.
- At code page 437, stderr status lines showed `?` in place of the glyph. Stderr now writes UTF-16 to an attached console. A later manual probe at code page 437 showed a red `✗` and a Chinese detail line. [PR #83](https://github.com/kangmingxuan/oh-my-devenv/pull/83)
- Hook 15 stopped with `Unsupported reparse point` on the profile path. The profile was a OneDrive cloud-file placeholder (reparse tag `0x9000601a`) with no link target. A file reparse point that is not a link is now treated as a regular file. [PR #84](https://github.com/kangmingxuan/oh-my-devenv/pull/84)
- Network policy blocked the public Python package hosts, so the uv tool installs stopped. A user-level uv index, as on the first live apply, resolved it.
- After these changes, hook 60 printed `All checks passed.`
- New terminals loaded the managed prompt. PowerShell reported profile load times of 4,972 ms and 2,765 ms in two sessions. The cause was not investigated.

The first successful hosted ARM64 apply job ran on `b46276c`. The runner image
was `win11-vs2026-arm64` 20261115.219.1 with PowerShell 7.6.10. The workflow
installed WinGet v1.29.380 and the ARM64 chezmoi v2.74.1. WinGet installed mise
2026.11.12 for `windows-arm64`. mise installed Go 1.27.1 for `windows/arm64`,
and hook 50 built Delve v1.27.2. Hook 60 printed `All checks passed.` The job
runs as the runner administrator, so it does not replace a first apply
on a clean client. [Full CI run](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/45130784147), [Windows ARM64 apply](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/45130784147/job/137545577528).

## 18. Sources

- chezmoi `.ps1` interpreter default and fallback: <https://www.chezmoi.io/reference/configuration-file/interpreters/>
- chezmoi scripts and their `run_`, `run_once_`, `run_onchange_`, and `after_` attributes: <https://www.chezmoi.io/user-guide/use-scripts-to-perform-actions/>
- chezmoi `.chezmoiignore`: <https://www.chezmoi.io/reference/special-files/chezmoiignore/>
- chezmoi `.chezmoiexternal` with `targetPath`: <https://www.chezmoi.io/reference/special-files/chezmoiexternal-format/>
- mise directories on Windows: <https://mise.jdx.dev/directories.html>
- mise installation on Windows: <https://mise.jdx.dev/installing-mise.html>
- mise activation in PowerShell: <https://mise.jdx.dev/shell-setup.html>
- `winget import`: <https://learn.microsoft.com/en-us/windows/package-manager/winget/import>
- Windows Terminal JSON fragments: <https://learn.microsoft.com/en-us/windows/terminal/json-fragment-extensions>
- PowerShell profile types and locations: <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_profiles>
- PowerShell execution policies: <https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies>
- PowerShell support lifecycle: <https://learn.microsoft.com/en-us/powershell/scripting/install/powershell-support-lifecycle>
- Installing PowerShell with winget: <https://learn.microsoft.com/en-us/powershell/scripting/install/install-powershell-on-windows#install-powershell-using-winget>
- Win32-OpenSSH project scope: <https://github.com/PowerShell/Win32-OpenSSH/wiki/Project-Scope>
- Win32-OpenSSH multiplexing stubs: <https://github.com/PowerShell/openssh-portable/blob/274893f8d1fe86c4d128b514c3af4bc10cdc0c99/contrib/win32/win32compat/no-ops.c>
- chezmoi on Windows: <https://www.chezmoi.io/user-guide/machines/windows/>
