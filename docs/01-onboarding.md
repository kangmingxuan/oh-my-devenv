# Onboarding — what happens around your first apply

This page provides more detail around the first install in the [Quick Start](../README.md#quick-start) in the root README. Use it when you want more detail on prompts, hook order, success signals, corporate-network exceptions, or troubleshooting.

## Where this page fits

The exact prerequisite install commands and real bootstrap URLs live in the [Quick Start](../README.md#quick-start) section of the root README. This page explains what happens around that first run and what to do if it fails.

For a fresh headless VM or server, use the [unattended init command](../README.md#unattended-init).
It supplies every prompt answer explicitly and saves a minimal configuration.
Set the answer for each stack you need to `true` before you run the command.

You still need **SSH or HTTPS access** to the Git host that holds this repository before the bootstrap can work. Bootstrap installs Python and adds Go and Node.js when you select their stacks.

The public baseline does not hard-code private Git rewrites. If your environment needs private-host rewrites, SSH aliases, or host-specific guardrails, keep them in the XDG-based overlays under `$XDG_CONFIG_HOME/oh-my-devenv/` or the other tool-owned slots documented under `docs/local-overlay-examples/`.

The desktop choice is one platform-specific bundle rather than a set of
component switches. macOS installs Ghostty and Maple Mono NF CN. Supported
Ubuntu and Arch Linux desktops install Ghostty and the font. Supported Ubuntu
installs a Fontconfig rule as well. Native Windows installs PowerToys, the font,
and a Windows Terminal fragment. See [What gets installed](02-reference.md#what-gets-installed).

## Release channels

From a reviewed checkout, use `bootstrap/install.sh` on Unix. On Windows, run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1
```

`-ExecutionPolicy Bypass` applies only to the installer process and its child
processes. Group Policy takes precedence. If it blocks scripts, contact your
device administrator. For a reviewed archive downloaded in a browser, use
`Unblock-File` on the archive before extracting it if required.

The Windows installer uses WinGet to install PowerShell 7.6 or later if needed
and continues under `pwsh`. Pass a preset to seed first-time choices. With an
existing config, the installer runs `chezmoi apply` and refuses a preset. Use
`chezmoi edit-config` and apply to
change saved choices. Manual `chezmoi init` regenerates the config and drops
hand-added `[scriptEnv]` entries. Follow the
[rollout guide](03-maintenance.md#release--rollout) to preserve local settings.
See the [bootstrap reference](02-reference.md#bootstrap-presets) for the options.

Use `stable` for tagged releases or `main` for edge updates. See the
[release channel guide](02-reference.md#release-channels) to select or switch
channels.

## What you'll be prompted for

`chezmoi` asks for a **Git author name**, **email address**, and whether to
install the **Go toolchain**, **Node.js toolchain**, **Python tools**, and
**AI agent CLIs**. The [stack manifest](../bootstrap/manifests/stacks.txt)
lists the exact questions. The `Install desktop baseline` prompt selects the
[desktop bundle for your platform](02-reference.md#what-gets-installed).
`chezmoi` saves the answers in this machine's local configuration.

The desktop choice defaults to yes on macOS and Windows, and on Arch Linux and
Ubuntu 26.04+ outside WSL when the init process can see a graphical-session signal
(`XDG_CURRENT_DESKTOP`, `WAYLAND_DISPLAY`, or `DISPLAY`). It defaults to no
elsewhere. A `microsoft` kernel always excludes the desktop baseline, even when
WSLg sets `DISPLAY`. The answer is persisted as `desktopBaseline` in the local
chezmoi data, so later applies do not guess again. To change it deliberately,
edit the local config, set `desktopBaseline = true` or `false` under `[data]`,
and apply:

```bash
chezmoi edit-config
chezmoi apply
```

The Git values become the default identity in the managed `~/.gitconfig`.
The managed `merge.conflictstyle = zdiff3` default requires Git 2.35 or newer
(satisfied by Ubuntu 24.04+, Debian 12+, Arch Linux, current macOS Homebrew,
and Windows WinGet). Use the
[local Git include](local-overlay-examples/README.md#git-configuration-and-hooks)
to override the managed diff, fetch, and merge defaults. If
you later need a different identity for a specific repository, prefer repo-local
`git config user.name ...` / `git config user.email ...` in that repository
instead of duplicating the machine-wide default in a shared overlay.

### Go toolchain stack

The `Install Go toolchain stack` prompt defaults to no on every supported
platform and in every preset in [`presets.tsv`](../bootstrap/manifests/presets.tsv).
It controls Go, golangci-lint, gopls, Delve, managed completions for
golangci-lint and dlv, and the managed shell `PATH` entry for Go.
To enable Go during unattended init, pass `--promptBool 'Install Go toolchain stack=true'`
along with the answers for the other prompts. A regular `chezmoi init` keeps
your saved choice.

Go's own defaults apply on every platform. The managed mise configuration
disables mise's `GOBIN` injection when the Go stack is on. Shell startup
builds the Go `PATH` entry from the inherited environment.

On Unix, if you set `GOBIN` or `GOPATH` in your local `env.sh` overlay, also
add the Go binary directory to `PATH` there with `path_reorder_front`. Do the
same for custom settings saved with `go env -w`. Use `GOBIN` when set, or the
first `GOPATH` entry plus `/bin`.

On Windows, the managed profile and the user `Path` writer derive their Go
entry from the environment. They use `GOBIN` when set. Otherwise they use
the `bin` directory under the first `GOPATH` entry, or `$HOME\go\bin` when
`GOPATH` is unset.

If you customize `GOBIN` or `GOPATH` with `go env -w`, prepend the Go binary
directory to `PATH` in `profile.local.ps1` when it must take precedence.
Use the saved `GOBIN` when set, or the first saved `GOPATH` entry plus
`\bin`. Substitute your directory for the example below.

```powershell
$goBin = 'D:\dev\go-bin'
$env:PATH = "$goBin;$env:PATH"
```

Open a new PowerShell session and run `(Get-Command '<go-tool>').Source`.
Replace `<go-tool>` with an installed command from the
[Go tools manifest](../bootstrap/manifests/ecosystem/go-tools.txt) to confirm
its resolved path. To make the custom
directory available to other Windows applications, add it to the user `Path`.

To change the selection, run `chezmoi edit-config`, set `go` under
`[data.stacks]`, then run `chezmoi apply`. For upgrades from a version before
this prompt, follow the [rollout guide](03-maintenance.md#release--rollout).

After you turn Go off and apply, Unix and Windows shell startup stop adding
the Go binary directory to `PATH`. An existing Windows user
`Path` entry stays with its ownership record for the baseline uninstaller.
Apply prunes the generated Go completions it owns. Installed mise versions and
Go tool binaries stay on disk.

For manual cleanup, record the Go binary directory before opting out. On Unix,
resolve the global Go executable with `mise which go` from `/`. From `/`,
query that executable with `env -u GOROOT GOTOOLCHAIN=local` and the arguments
`env GOBIN`. If it succeeds with an empty value, query `env GOPATH` in the
same way and append `/bin` to its first colon-separated entry. List the
installed versions with `mise ls`. Run
`mise uninstall <tool>@<version>` for each Go stack tool version you no
longer use, or use `mise prune` to remove versions unused by all tracked
configurations. On Unix, run
`rm -- "/path/to/go/bin/<go-tool>"` with your recorded path.
On Windows, use
`Remove-Item -LiteralPath 'C:\path\to\go\bin\<go-tool>.exe'`.
Replace `<go-tool>` with the name of each binary you no longer need.

You can select Go in the local mise overlay while the stack is off. Set any
Go variables and add your binary directory to `PATH` in the local `env.sh`
or `profile.local.ps1` overlay. The environment check still checks the
effective mise tool inventory.

### Node.js toolchain and Python tools

The `Install Node.js toolchain stack` and `Install Python tools stack` prompts
default to yes on every supported platform. The Node stack adds Node.js to the
managed mise configuration. The Python tools stack adds `ruff`,
`basedpyright`, and the managed `ruff` completion. Python, uv, and
`pre-commit` are core. You can enable Python tools with Node.js off because
`basedpyright` brings its own Node.js dependency.

To change either choice, edit `node` or `python-tools` under
`[data.stacks]` with `chezmoi edit-config`. Run
`chezmoi apply` afterward. For unattended init, use
`--promptBool 'Install Node.js toolchain stack=false,Install Python tools stack=false'`
to turn off both stacks.

Apply stops installing and checking disabled tools and prunes the owned
`ruff` completion when Python tools are off. Installed versions and tools
stay on disk. Run `uv tool list` to see installed packages. For each package
you no longer use from the `python-tools` rows in the
[uv tool manifest](../bootstrap/manifests/ecosystem/uv-tools.txt), run
`uv tool uninstall <package>` with its listed name.
Run `mise ls` to list installed tool versions. Run
`mise uninstall '<tool>@<version>'` for each Node.js toolchain version you
no longer use. Substitute the tool name and version from the list.
The local `npmrc` overlay stays user-owned. The environment check still
includes Node.js when a local mise overlay selects it.

### AI agent CLI stack

`Install AI agent CLI stack` defaults to no during interactive init on macOS,
Linux, and native Windows. Every preset in [`presets.tsv`](../bootstrap/manifests/presets.tsv)
also sets `agents = false`. Hook 51 uses official installers for missing
Codex CLI (`codex`), Claude Code (`claude`), Antigravity CLI (`agy`), and `herdr-core`. With the
desktop baseline also enabled on a supported platform, it installs `herdr-app`
after the core. Windows ARM64 skips both Herdr tools. Intel Macs get the core
and skip the GUI. Existing launchers on PATH keep their update mechanism. The
environment check runs `--version` for each selected, supported launcher.
It reports that sign-in was untested and whether the
[optional secrets overlay](local-overlay-examples/README.md#automation-tokens)
is present. Hook 55 provides native completions for Codex with the agent stack
enabled and for GitHub CLI as a core tool.
See the [agent CLI manifest](../bootstrap/manifests/ecosystem/agent-clis.txt).

In a new terminal, start each installed coding agent and follow its sign-in
prompts. If `herdr-core` is installed, run `herdr-core --skill` for the guide
to starting and coordinating agents. If `herdr-app` is installed, open
**Herdr** from your application launcher or the Windows Start menu. Herdr
itself needs no account. On Linux, the GUI requires a desktop session and a
working Vulkan driver.

If `claude` does not resolve, the native installer may migrate older copies.
The migration can remove the legacy local installation and matching profile
aliases and uninstall the old global npm package. Check for an older copy
before apply if you intend to keep it.

For unattended init, pass `--promptBool 'Install AI agent CLI stack=true'` to
enable this stack. To change the saved choice, run `chezmoi edit-config`, set
`agents` under `[data.stacks]`, and run `chezmoi apply`. Disabling the stack keeps
installed copies and their account and configuration data. To remove a copy, replace
`<launcher>` with its command name from the agent CLI manifest. Run the
command for your shell to list matching paths in precedence order.

```bash
type -a '<launcher>'
```

```powershell
Get-Command -All -CommandType Application -Name '<launcher>' | Select-Object -ExpandProperty Path
```

Identify the installer or package manager that owns the selected path before
removing it. Use that package manager's uninstall command for a package-managed
copy. For a direct install, remove only its identified launcher, installation
files, and any vendor-specific PATH entry you no longer use. Keep account and
configuration directories unless you also intend to erase their data.
Before removing `herdr-core`, finish work in its terminals and quit the GUI.
From a terminal outside Herdr, invoke the verified `herdr-core` launcher with
the same user, `HC_SESSION`, and socket context (`HC_SOCKET` or configured
socket) as the intended core. Run `herdr-core server status --json` and compare
the reported core PID with the intended process before running
`herdr-core server stop`, then run `herdr-core server status --json` again to
confirm the same endpoint is down. On Windows, a running core holds
`herdr-core.exe` open. For an older `herdr` TUI installation, follow the
[manual cleanup steps](../CHANGELOG.md#manual-removal-of-the-legacy-herdr-tui).

- [Codex installation methods](https://github.com/openai/codex#quickstart)
  and the [standalone removal discussion](https://github.com/openai/codex/discussions/34373).
- [Claude Code uninstall instructions](https://code.claude.com/docs/en/setup#uninstall-claude-code).
- [Antigravity CLI installation locations](https://antigravity.google/docs/cli-getting-started)
  and [PATH troubleshooting](https://antigravity.google/docs/cli/troubleshooting#configure-your-shell-path).
- [Herdr Core](https://herdr.dev/core/) and its [upstream README](https://github.com/herdrdev/herdr-core).
- [Herdr GUI downloads](https://herdr.dev/download/) and its [upstream README](https://github.com/herdrdev/herdr-app).

### Desktop assets

On supported Ubuntu machines, the desktop baseline also manages
`$XDG_CONFIG_HOME/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf`. This rule
works around an observed Ubuntu issue where Ghostty falls back to the distro's
monospace font despite its explicit `font-family` setting. It applies only to
Ghostty's `monospace` requests (`prgname=ghostty`); other applications keep their
font preferences. On other platforms, or with `desktopBaseline` disabled, the
template renders empty and chezmoi removes a previously deployed file.

## Apply behavior

The main source deploys configuration from `dot_config/` to `$HOME/.config`.
Local overlays under the config root use this same root.

After apply, open a new shell and run `omd where` to confirm the source,
configuration, and destination. Run `omd check` to repeat the environment
check. Use `omd overlay list` to find the overlay examples for this platform.

The generated chezmoi config excludes scripts from `chezmoi status`, so routine hook runs do not make a clean setup look locally modified.

The managed `mise` config turns GitHub attestation verification off, because fresh machines behind a shared egress IP can otherwise hit GitHub API rate limits while fetching `uv`, `golangci-lint`, or Python. To enable attestation verification, set the `MISE_GITHUB_ATTESTATIONS` and `MISE_AQUA_GITHUB_ATTESTATIONS` environment variables to `true` before you run `chezmoi apply` again.

## Restricted network?

If you are on a corporate or otherwise restricted network, public registries may be slow or blocked. Keep those private endpoints local to your machine rather than baking them into the public baseline. Start from [**Local overlay examples**](local-overlay-examples/README.md) before your first apply:

- Keep internal npm scopes in `~/.npmrc`, not in shell startup files
- Keep internal indexes for project dependencies in each project's `uv` configuration. For bootstrap tool installs, use the platform settings below

See the restricted-network settings for [Windows](#restricted-network-on-windows)
and [macOS and Linux](#restricted-network-on-macos-and-linux).

## macOS and Linux

### What you'll have in 5 minutes on macOS and Linux

After a successful first `chezmoi apply`, you should have:

- **Shells**: managed `zsh` and `bash`; `zsh` includes [oh-my-zsh](https://ohmyz.sh/) and the plugins listed in this repo’s manifest.
- **Runtimes**: [mise](https://mise.jdx.dev/) manages core Python. The optional Go and Node.js toolchain stacks add their respective runtimes.
- **Tooling** includes `git`, `curl`, `uv`, `shellcheck`, `shfmt`, and `pre-commit`. The default Python tools stack adds `ruff` and `basedpyright`. Enabling the Go stack adds `golangci-lint` and the CLI tools in `bootstrap/manifests/ecosystem/go-tools.txt`.
- **Agent CLIs** include Codex CLI, Claude Code, Antigravity CLI, and `herdr-core` when you enable the agent stack. Selecting a supported desktop also adds `herdr-app` on Linux and Apple Silicon Macs.
- **Dotfiles**: managed copies of `~/.zshrc`, `~/.bashrc`, `~/.gitconfig`, mise config, and related files — one maintainer's deliberate, opinionated defaults.
- **Optional desktop baseline**: an all-or-nothing platform bundle with Ghostty and Maple Mono NF CN on supported workstations.
- **Python workflow**: `uv` as the only documented package / auth / publish path; no pip-era machine-global config in the baseline.

Exact versions move with tagged releases on `stable` or with `main` on the edge branch. The final check prints core tool versions and validates selected tool versions.

### What to expect during apply

Bootstrap is split into ordered hooks under `.chezmoiscripts/`:

0. **`run_before_00-*`** — rejects unsupported `XDG_CONFIG_HOME` before file updates, then prints the interactive startup banner with the platform and, when available and space permits, the source revision (hide it with `NO_LOGO=1`).
1. **`run_once_before_10-*`** — one-time prerequisites and, if needed, **backup** of any pre-existing managed files before they are overwritten.
2. **`run_onchange_after_20-*`** — shared system packages (`apt` on Debian / Ubuntu, `pacman` on Arch Linux, Homebrew on macOS).
3. **`run_onchange_after_22-*`** — when selected, installs the platform desktop bundle: Ghostty and Maple Mono NF CN everywhere supported.
4. **`run_onchange_after_25-*`** — shell assets (oh-my-zsh and plugins from the manifest).
5. **`run_onchange_after_30-*`** — install mise itself.
6. **`run_onchange_after_40-*`** — install language runtimes via mise.
7. **`run_onchange_after_50-*`** — sync Go and uv tools through `go install` and the global mise-selected `uv tool`.
8. **`run_onchange_after_51-*`** — install missing agent launchers for the selected stack, desktop choice, and architecture.
9. **`run_after_55-*`** — on every apply, regenerate completions where no native
   completion exists. macOS generates Zsh completions. Linux generates Bash
   and Zsh completions. Write missing or changed files.
10. **`run_after_60-*`** — run the shared environment check and print next steps on every apply.

Leave `XDG_CONFIG_HOME` unset or set it to exactly `$HOME/.config`. Apply and
`check.sh` reject other values, including empty and relative values. Managed
shells warn once and use `$HOME/.config`.

### How to tell it worked

The last hook calls `bootstrap/scripts/check.sh`. After you reload or open a
new shell, run the same check at any time:

```bash
omd check
```

Before reloading, or as a fallback, run
`bash "$(chezmoi source-path)/bootstrap/scripts/check.sh"` directly. The script
resolves the repository from its own location, so you can run it from any directory. Apply uses the same check and adds next steps after the summary.
For example, the end of a successful apply can look like this in plain mode:

```text
  [info] Core tools in this environment:
  [ok] git 2.47.1

All checks passed. (8 core tools)
  [next] Reload your shell (open a new terminal) so PATH picks up the baseline tools.
```

If a check fails, the script exits with a nonzero status and prints diagnostics.

### Restricted network on macOS and Linux

- Put persistent Go settings in `$XDG_CONFIG_HOME/oh-my-devenv/env.sh`
- Put bootstrap endpoint overrides such as `GOPROXY`, `UV_INDEX_URL`, `DOTFILES_GITHUB_BASE_URL`, or the Homebrew domains in `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env` as literal `KEY=VALUE` entries. Use `--repo` to select the initial checkout in the Unix installer.
- If the public Python package hosts are blocked, point uv at your organization's package index in `$XDG_CONFIG_HOME/uv/uv.toml`. Use the same `[[index]]` block as the [Windows example](#restricted-network-on-windows).
  - uv discovers this user-level configuration by default, including when the apply hooks install uv tools.
  - Make sure the index serves package files at reachable URLs, not just package listings.
  - A `UV_INDEX_URL` entry in `bootstrap.env` applies to bootstrap and its child processes.
  - Use one default index setting. If you use `uv.toml`, remove a conflicting `UV_INDEX_URL` from `bootstrap.env`.
  - uv does not read `pip.conf` or `PIP_INDEX_URL`.
- On Ubuntu and Arch Linux, the pinned Maple Mono archive uses a resumable download and SHA-256 verification. If GitHub Releases is unavailable, set **`DOTFILES_MAPLE_MONO_URL`** to an alternate URL serving the exact same archive.

### Reload your shell

**Reload your shell** (or `source` your `~/.zshrc` / `~/.bashrc`) so `PATH`, completions, and any optional `$XDG_CONFIG_HOME/oh-my-devenv/env.sh` exports pick up the new tools.

### Troubleshoot on macOS and Linux

1. Run **`omd check`** and capture its diagnostics. As a fallback, run **`bash "$(chezmoi source-path)/bootstrap/scripts/check.sh"`**. Neither command applies or installs changes.
2. Re-run with **`chezmoi apply --verbose --debug`** and capture the failing step.
3. If the bootstrap warned about overwriting existing files, inspect backups under **`${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`**, where each file keeps its original absolute path.

Uninstall keeps these first-run backups in place, including with `--no-backup`.
Use [`omd restore [<timestamp>] [--apply]`](03-maintenance.md#restore-first-run-backups).
Preview the snapshot first, then add `--apply` to restore missing files.
After uninstall, use the direct recovery command printed by the uninstaller.

### Update and uninstall on macOS and Linux

Use `omd update` for routine updates. If `omd` is unavailable, use
`chezmoi update` with the same source and config. See the
[rollout guide](03-maintenance.md#release--rollout).

Preview removal with `omd uninstall`, then run `omd uninstall --confirm` after
review. As a direct-script fallback, run
`bash "$(chezmoi source-path)/bootstrap/scripts/uninstall.sh"` for preview and
add `--confirm` for removal. See the [uninstall guide](03-maintenance.md#disposable-environment-reset)
for backup and recovery details.

## Native Windows

### Prerequisites

The WinGet mise package requires the Microsoft Visual C++ 2015+ Redistributable
that matches its architecture (x64 or ARM64). The redistributable installs at
machine scope. If your device lacks it, ask an administrator to install it
before you apply. Hook 00 checks for the native runtime and for `ssh` on PATH
before chezmoi writes managed files. If `ssh` is missing, enable the Windows
OpenSSH Client optional feature or add an existing OpenSSH client to PATH.

Use native PowerShell 7.6 or later. Check the effective execution policy with
`Get-ExecutionPolicy` inside `pwsh`. If policy blocks the hooks, the source,
or an installer, stop and contact the device administrator.

If your saved config lacks the Windows hook interpreter settings, follow the
[config regeneration steps](03-maintenance.md#release--rollout) before the
next apply. Windows hooks use
`pwsh -NoProfile`. The environment check starts a separate shell to verify the profile.

On a restricted network, follow the [Windows restricted-network instructions](#restricted-network-on-windows) before you apply.

### What apply installs

Follow the [Windows quick start](../README.md#native-windows-quick-start). A
successful apply configures Git, OpenSSH, and mise under your home directory
and deploys the PowerShell profile body. It imports the user-scope packages in
`bootstrap/manifests/system/winget-packages.json` from the built-in `winget`
source and leaves installed versions in place. To update a package, run
`winget list` and copy its installed package ID. Substitute that ID in
`winget upgrade --id '<package-id>' --exact`.
Apply installs mise with WinGet when it is missing. It also installs the
runtimes in the shared mise configuration, the selected Go and uv tools in
`bootstrap/manifests/ecosystem/`.

### Prompt and completions

Open a PowerShell 7 (`pwsh`) tab to load the managed profile. If Windows
Terminal opens Windows PowerShell by default, set **Settings → Startup → Default
profile** to **PowerShell**.

The system baseline installs Oh My Posh. The managed PowerShell profile requires
Oh My Posh 29.22.1 or later on PATH to load the robbyrussell theme from disk.
Older versions do not export `POSH_CONFIG`, so the profile warns and keeps the
previous prompt. In a new terminal with no prompt customization, this is the
default PowerShell prompt. Follow the [WinGet update steps above](#what-apply-installs)
if PATH selects an older WinGet installation.

The profile also sets Emacs line editing and binds Tab to a completion menu,
matching the Unix Oh My Zsh baseline. Ctrl+E moves to the end of the line.
At the end of the input, it accepts an inline suggestion,
as with zsh-autosuggestions in the Oh My Zsh baseline.
The local PowerShell overlay runs after initialization and can override the
prompt and these key settings.

Interactive sessions and prompt probes cache mise and zoxide initialization scripts in
`%LOCALAPPDATA%\oh-my-devenv\cache\powershell`. They run Oh My Posh initialization
on every load. Redirected script hosts run mise and zoxide directly and skip the prompt.
If an unsafe path or a damaged entry blocks a cache lookup, the profile warns and
runs the installed tool. Move the reported file or directory aside to restore caching.

The system baseline also installs fzf and zoxide through WinGet. In a new
interactive PowerShell terminal, press Ctrl+R to recall a command into the
buffer, Ctrl+T to insert selected paths, or Alt+C to switch directories.
These bindings require PSReadLine and fzf 0.52.0 or later on `PATH`. Use `z`
to jump to a frequently visited directory or `zi` to choose one interactively
when `zoxide` is on `PATH`. The `zi` picker uses fullscreen by default for
non-ASCII input. Set `_ZO_FZF_OPTS` to customize it; `zi` does not read
`FZF_DEFAULT_OPTS`. The local overlay can
override the fzf bindings and define a custom prompt. zoxide wraps the final
prompt after the overlay. Directory tracking continues when you reload the
profile in the same PowerShell session.

Apply installs PowerShell completions for available core commands and
available commands in enabled stacks. It logs and skips a selected command
when its application is absent from `PATH`. Each inventory command must have a PowerShell generator
adapter. If no shipped script exists, apply runs the generator and fails if it
fails or returns empty or invalid PowerShell. Hook 55 reads the shipped script
or runs the generator on every apply. It writes missing or changed files.
Open a new interactive PowerShell 7.6 or later (`pwsh`) terminal with profile
loading enabled. The first Tab for each managed command loads its script from
`%LOCALAPPDATA%\oh-my-devenv\completions\powershell`.

### Desktop option

The desktop option requires Windows Terminal on `PATH` and the default
LocalAppData location under your home directory. It installs PowerToys and the
Maple Mono NF CN faces for the current user. It also deploys a Windows Terminal
fragment for the PowerShell profile. Sign out and back in if Windows Terminal cannot find the new
font. With `stacks.agents = true`, the desktop option also selects `herdr-app`
on Windows x64. Hook 51 installs the core first. On Windows ARM64 it reports
an architecture skip for each selected Herdr tool. To disable the desktop
option, set `desktopBaseline = false` in your chezmoi configuration and apply
again. This removes the project's Terminal fragment. It keeps installed
packages, fonts, and Herdr copies, and stops installing or checking the GUI.

### Restricted network on Windows

Use `$HOME/.config/oh-my-devenv/bootstrap.env` for [supported bootstrap settings](local-overlay-examples/README.md#bootstrap-settings).
Use `GOPROXY` and `UV_INDEX_URL` for ecosystem tools. Set `DOTFILES_GITHUB_BASE_URL`
for a GitHub mirror that serves the pinned Maple Mono release path. Use
`DOTFILES_MAPLE_MONO_URL` for an exact URL serving that same archive. Use
`-Repo` to select the initial checkout in the Windows installer.

To set a package index for uv outside bootstrap as well, configure
`%APPDATA%\uv\uv.toml` and omit `UV_INDEX_URL` from `bootstrap.env`.

```toml
[[index]]
url = "https://<your-package-index>/simple"
default = true
```

uv does not read `pip.ini` or `PIP_INDEX_URL`. If the public package file host
is blocked, the index must serve the package files as well as the package list.
Apply installs uv before the uv tools. If apply stops while it installs the uv
tools, open a new PowerShell session and run
`uvx --isolated --no-cache <tool> --version` with a command from the uv tool
manifest that supports `--version`. This checks that uv can download and run
the tool. `--isolated` ignores an installed copy. Apply again after the check.
[uv configuration files](https://docs.astral.sh/uv/concepts/configuration-files/),
[uv indexes](https://docs.astral.sh/uv/concepts/indexes/),
[pip compatibility](https://docs.astral.sh/uv/pip/compatibility/#configuration-files-and-environment-variables)

### Backups and profile

On the first apply, review any backup under
`%LOCALAPPDATA%\oh-my-devenv\chezmoi-first-run-backup`. The path follows the
effective LocalApplicationData known folder. A run directory holds the previous
versions under `drives\<drive letter>\...`. Keep the backups private. If
OpenSSH rejects an existing file or drop-in due to its permissions, review the
file's owner and ACL. The checker leaves ACLs under your control.

Every apply checks for the managed line in `$PROFILE.CurrentUserAllHosts` and
adds it if needed. This uses the Documents location that PowerShell resolves.
Apply takes a separate pre-edit copy when it adds the line to an existing
profile. Start a new PowerShell session to load the profile. Put machine-local
settings in the [PowerShell overlay](local-overlay-examples/profile.local.ps1.example)
at `~/.config/oh-my-devenv/powershell/profile.local.ps1`. With the Go stack
enabled, the profile prepends the overlay's `GOBIN` to `PATH` if the overlay
sets it and `PATH` lacks that entry.
Apply adds the mise shims directory, `~/.local/bin`, and, when the Go stack is enabled, the Go binary directory
to the user `Path`. Restart an already running app if it still sees the old
`Path`. Apply records missing entries in
`%LOCALAPPDATA%\oh-my-devenv\user-path.json` before it adds them. If the registry
write fails, reapply to add the entries that are still missing. If apply or
uninstall rejects the record, back it up and repair the JSON array manually.
Keep only fully qualified paths that the baseline added. Remove empty entries
and exact duplicates.

### Check and uninstall

Apply prints `All checks passed.` after
the configuration, packages, runtimes, tools, user `Path`, PowerShell
completions, and any enabled desktop assets pass inspection. The check verifies
the files listed by `chezmoi managed` for the selected configuration. It lists
core tool versions before the summary. Apply then prints the steps to load the
managed profile and find local settings.

```powershell
omd check
omd uninstall             # Preview
omd uninstall --confirm   # Remove after review
```

As direct-script fallbacks, run these commands from any directory:

```powershell
& (Join-Path (chezmoi source-path) 'bootstrap/windows/check.ps1')
& (Join-Path (chezmoi source-path) 'bootstrap/windows/uninstall.ps1')  # Preview
& (Join-Path (chezmoi source-path) 'bootstrap/windows/uninstall.ps1') -Apply
```

See [Day-to-day commands](02-reference.md#day-to-day-commands) for `omd update`
and the direct update fallback.

Close editors and wait for running Git commands to finish before uninstall
because the pre-delete backup holds the content seen when it ran.
Uninstall backs up the files it will remove and the profile it will edit.
Review the verified backup under `%LOCALAPPDATA%\oh-my-devenv\chezmoi-uninstall-backup`.
If backup fails, uninstall stops before it changes the profile or removes
files. The preview lists managed configuration, recorded user `Path` entries,
owned initialization cache files, completion scripts and fonts, and recorded
font registrations that still point to those fonts. With `--confirm` (script: `-Apply`), uninstall
backs up owned cache files and checks their ownership again before removal.
The environment check and both uninstall modes accept an absent cache. They stop
if a cache directory is unsafe or any `*.ps1` entry is unowned, damaged, or a
directory. Move the reported item aside and retry.
Uninstall keeps the first-run backups, installed packages, mise, runtimes, Go
tools, uv tools, unowned completion scripts, and pre-existing matching fonts.
If uninstall owns the user `Path` entry for `%USERPROFILE%\.local\bin` and the
directory is non-empty, it keeps the entry and its ownership record.
To remove the recorded entry while keeping the files, pass
`-Apply -RemoveNonEmptyBinPath` to the direct script. `-RemoveNonEmptyBinPath`
is available only on the direct script. You can also run uninstall again after
the directory is empty.
Close applications that are using a font if uninstall reports that it cannot
delete the file.
After removal, uninstall resets chezmoi's script and entry state so that the
next `chezmoi apply` backs up any files that already exist at managed targets.
If apply used a custom configuration file, pass the same file with
`omd --config <path> uninstall` (script: `-Config`).

### Native Windows and WSL

Choose the environment that matches your project:

| If your project targets | Use |
| --- | --- |
| Windows executables, Windows SDKs, or desktop integration | The [native Windows quick start](../README.md#native-windows-quick-start) |
| Linux executables, Linux build scripts, or Linux CI | The [macOS and Linux steps](../README.md#macos-and-linux) for Ubuntu / Debian, from inside an existing Ubuntu WSL distribution |
| Both Windows and Linux | Both quick starts, with separate checkouts and home directories |

Apply the baseline
separately in the Windows home and the WSL home if you use both environments.
Keep separate checkouts and dependency trees. Put native builds on the Windows
filesystem. Put Linux builds under your WSL home, for example `~/src`. A Dev
Drive provides no expected speedup for Linux builds under `/mnt/...`.
[WSL filesystems](https://learn.microsoft.com/en-us/windows/wsl/filesystems),
[Dev Drive and WSL](https://learn.microsoft.com/en-us/windows/dev-drive/#does-dev-drive-work-with-wsl-project-files)

For optional developer setup, see [Windows developer setup](05-windows-dev-setup.md).

## What to do next

1. If you need machine-only tweaks, start from the templates under [`docs/local-overlay-examples/`](local-overlay-examples/README.md) — they are **not** deployed by default.
2. Keep [`02-reference.md`](02-reference.md) handy for day-to-day commands and every environment variable / flag, or jump to [`docs/README.md`](README.md) for the full docs map.

## Something broke

Open an issue using the repository's bug-report workflow so the report includes OS, command, and logs.

Do **not** paste secrets, tokens, or internal hostnames into public issues.
