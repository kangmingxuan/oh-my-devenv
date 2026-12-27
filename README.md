<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/logo-dark.svg">
    <img src="docs/assets/logo-light.svg" alt="oh-my-devenv" width="420">
  </picture>
</p>

<p align="center">
  <strong>One command turns a clean machine into a ready-to-code development environment.</strong><br>
  macOS · Ubuntu / Debian · Arch Linux · native Windows — managed by <a href="https://www.chezmoi.io/">chezmoi</a>
</p>

<p align="center">
  <a href="https://github.com/kangmingxuan/oh-my-devenv/actions/workflows/ci.yml"><img src="https://github.com/kangmingxuan/oh-my-devenv/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20Windows-informational" alt="Platforms: macOS, Linux, Windows">
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#what-you-get">What you get</a> ·
  <a href="#safe-to-try">Safe to try</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="README.zh.md">中文</a>
</p>

<p align="center">
  <img src="docs/assets/demo.gif" alt="Applying oh-my-devenv with one command: interactive prompts, the environment check passing, and a fresh Zsh shell with pinned runtimes ready" width="820">
</p>

## Scope

oh-my-devenv is one maintainer's opinionated, CI-tested baseline for macOS,
Ubuntu / Debian, Arch Linux, and native Windows. It follows one current design
and receives best-effort maintenance. Fork it or borrow the parts you need.
See [Why chezmoi + mise](docs/design/00-cross-platform-bootstrap.en.md) for a
comparison with Nix, Home Manager, Ansible, and Dev Containers.

## What you get

<table>
  <tr>
    <td width="50%" valign="top"><strong>One command</strong><br>The bootstrap installer sets up missing prerequisites and runs <code>chezmoi init --apply</code> on first install. Apply installs the selected layers through ordered hooks and ends with an environment check.</td>
    <td width="50%" valign="top"><strong>One source for supported platforms</strong><br>macOS (Intel and Apple Silicon), Ubuntu / Debian, and Arch Linux share one templated baseline. Native Windows has its own hooks.</td>
  </tr>
  <tr>
    <td valign="top"><strong>Pinned runtimes</strong><br>Python and uv through <a href="https://mise.jdx.dev/">mise</a>, plus <code>pre-commit</code>. The default <a href="docs/01-onboarding.md#go-toolchain-stack">Go</a>, <a href="docs/01-onboarding.md#nodejs-toolchain-and-python-tools">Node.js, and Python tools stacks</a> add Go, golangci-lint, <code>gopls</code>, <code>dlv</code>, Node.js, <code>ruff</code>, and <code>basedpyright</code>.</td>
    <td valign="top"><strong>Shells that feel finished</strong><br>On macOS and Linux: Zsh with oh-my-zsh, autosuggestions, syntax highlighting, and generated completions, plus managed Bash and zoxide directory jumps. Linux also gets Bash completions and fzf Bash integration. On Windows: PowerShell with Oh My Posh, fzf shortcuts, zoxide directory jumps, and completions.</td>
  </tr>
  <tr>
    <td valign="top"><strong>Modern CLI toolkit</strong><br>On macOS and Linux: ripgrep, fd, bat, fzf, jq, direnv, tmux, shellcheck, shfmt, and more. Windows gets a smaller WinGet set.</td>
    <td valign="top"><strong>Secrets stay local</strong><br>Credentials, private hosts, and machine-only values live in local overlays, so the public baseline is safe to clone.</td>
  </tr>
  <tr>
    <td valign="top"><strong>Optional desktop baseline</strong><br>Maple Mono NF CN on every desktop-baseline platform. Ghostty on macOS and supported Linux. PowerToys and Windows Terminal settings on Windows. You choose it once at first run.</td>
    <td valign="top"><strong>Backed up and removable</strong><br>The first apply backs up the contents of existing files at managed paths. An uninstall script previews the files and directories it can remove, then removes them on confirmation.</td>
  </tr>
</table>

## Quick start

**One-command install for macOS and Linux**

Run this in a Bash or Zsh terminal with `curl` available.

```bash
(script=$(mktemp) || exit; trap 'rm -f "$script"' EXIT; curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$script" && bash "$script")
```

Add `--dry-run` after `bash "$script"` to preview without installing, or download
the script to inspect it before running it. For a named first-run preset, add
`--preset <preset>`.

**One-command install for native Windows**

Run this in the built-in Windows PowerShell or `pwsh` with WinGet and OpenSSH
on `PATH`.

```powershell
$s = Join-Path $env:TEMP "oh-my-devenv-install-$([guid]::NewGuid()).ps1"; try { Invoke-WebRequest -UseBasicParsing -ErrorAction Stop https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.ps1 -OutFile $s; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s } finally { Remove-Item -LiteralPath $s -ErrorAction SilentlyContinue }
```

Add `-DryRun` after `-File $s` to preview without installing, or add
`-Preset <preset>` to choose a first-run preset. `-ExecutionPolicy Bypass`
applies only to the installer process and its child processes. The installer
uses WinGet to install PowerShell when needed and continues in `pwsh`.

Start from an unelevated terminal under your user account (do not use Run as
Administrator). Machine-wide installation of PowerShell can prompt for UAC
elevation. The architecture-matched Visual C++ 2015+ Redistributable must
already be installed at machine scope. If it is missing, or device policy
blocks scripts or WinGet, contact your administrator. For the Windows desktop
baseline, see the [desktop option prerequisites](docs/01-onboarding.md#desktop-option).
If Windows Terminal is unavailable on `PATH` or LocalAppData is redirected,
decline the desktop option during interactive setup or choose a preset with
the desktop baseline disabled.

Choose `workstation` for a desktop development machine, `server` for a headless
development host with the default language stacks, or `minimal` for a
lightweight host or container without the desktop baseline or optional stacks.
See [`presets.tsv`](bootstrap/manifests/presets.tsv) for the exact answers. Add
languages or tools outside the built-in stacks in project configuration or a
[machine-local mise overlay](docs/local-overlay-examples/README.md#mise-machine-local-configuration).

### From a reviewed checkout

From a reviewed checkout, `bash bootstrap/install.sh --dry-run --preset '<preset>'`
previews the bootstrap. Remove `--dry-run` to install missing prerequisites,
check out the branch shown in the preview, and run `chezmoi init --apply`.
On Windows, use
`powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1 -DryRun -Preset '<preset>'` and remove
`-DryRun` to run it. The installer uses the directory printed by
`chezmoi source-path` and clones the selected branch tip if absent. To apply
the exact commit you reviewed, put a clean checkout of that commit on the
selected branch at that path, with its `origin` matching the selected
repository URL. See the [bootstrap reference](docs/02-reference.md#bootstrap-presets)
for options and preset ownership.

- **Existing dotfiles** → [Safe to try](#safe-to-try) shows how to review changes before apply.
- **Headless VM, SSH session, or unattended server** → [Unattended init](#unattended-init).

For manual installation, follow the steps for your platform.

### macOS and Linux

**1. Install `git`, `curl`, and `chezmoi`.**

<details>
<summary><b>macOS</b></summary>

```bash
if ! command -v brew >/dev/null 2>&1; then
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi
if [[ -x /opt/homebrew/bin/brew ]]; then
  eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
  eval "$(/usr/local/bin/brew shellenv)"
fi
brew install git curl chezmoi
command -v git curl chezmoi
```

</details>

<details>
<summary><b>Ubuntu / Debian</b></summary>

```bash
sudo apt-get update
sudo apt-get install -y git curl
sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"
command -v git curl chezmoi
```

Requires Git 2.35 or newer for the managed `merge.conflictstyle = zdiff3`
default (Ubuntu 24.04+ and Debian 12+ satisfy this).

</details>

<details>
<summary><b>Arch Linux / Omarchy</b></summary>

```bash
sudo pacman -Syu --needed git curl chezmoi
command -v git curl chezmoi
```

Keep Arch fully upgraded before you apply. The bootstrap does not refresh the
package databases or upgrade the whole system.

</details>

Continue when the last line prints a path for each of `git`, `curl`, and `chezmoi`.
Run step 2 in the same terminal.

> [!IMPORTANT]
> Leave `XDG_CONFIG_HOME` unset, or set it to exactly `$HOME/.config`. Apply
> stops on any other value.

**2. Apply the baseline.**

```bash
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

For SSH, use `chezmoi init --apply --branch stable git@github.com:kangmingxuan/oh-my-devenv.git`.
Omit `--branch stable` to track `main`, the edge branch.
chezmoi asks for your Git name and email, then whether to install the desktop
baseline and the Go, Node.js, Python tools, and AI agent CLI stacks. The agent stack defaults to off
in interactive setup and in every preset in [`presets.tsv`](bootstrap/manifests/presets.tsv). `Install AI agent CLI stack` adds Codex CLI, Claude Code, Antigravity
CLI, and `herdr-core`. Select the desktop baseline as well to get the Herdr GUI
(`herdr-app`) on supported desktops. Windows ARM64 skips both Herdr tools, and
Intel Macs skip the GUI. See the [agent manifest](bootstrap/manifests/ecosystem/agent-clis.txt).
On Linux, the system package step asks for `sudo`.

**3. Check the result.** Look for `All checks passed.` in the
environment-check summary. Open a new terminal so that your shell picks up the new tools.

### Native Windows Quick Start

<details>
<summary><b>Show the Windows steps</b></summary>

Install the prerequisites with winget:

```powershell
winget install --id Microsoft.PowerShell --exact --source winget
winget install --id Git.Git --exact --source winget --scope user
winget install --id twpayne.chezmoi --exact --source winget
```

The WinGet mise package requires the Microsoft Visual C++ 2015+ Redistributable
for the matching architecture (x64 or ARM64) at machine scope. If it is
missing, ask the device administrator to install it before apply.

Open a new PowerShell (`pwsh`) session. Confirm that the version is 7.6 or
later, and that Git, OpenSSH, chezmoi, and winget are on `PATH`:

```powershell
$PSVersionTable.PSVersion
Get-Command git, ssh, chezmoi, winget -CommandType Application
Get-ExecutionPolicy
```

If `ssh` is missing, enable the Windows OpenSSH Client optional feature or put an
available OpenSSH client on `PATH`. For the
desktop baseline, Windows Terminal must be on `PATH`. Then apply:

```powershell
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

For SSH, replace the URL with `git@github.com:kangmingxuan/oh-my-devenv.git`.
Omit `--branch stable` to track `main`, the edge branch.

After apply succeeds, open a new `pwsh` terminal to load the prompt and
completions. If device policy blocks the hooks, the `winget` source, or an
installer, stop and contact your device administrator. See
[Native Windows](docs/01-onboarding.md#native-windows) for what apply installs,
backups, checks, and uninstall.

</details>

Building Linux software on Windows? Apply the macOS and Linux steps inside an
Ubuntu WSL distribution instead. See
[Native Windows and WSL](docs/01-onboarding.md#native-windows-and-wsl) to pick
the right one.

### Unattended init

Install the prerequisites for your platform. Replace `<name>` and `<email>`
with your Git author details. On a fresh host, run this command to initialize
with stdin closed. All desktop and stack prompts answer `false`.
See [bootstrap presets](docs/02-reference.md#bootstrap-presets) for named presets.

```bash
chezmoi init --no-tty --branch stable \
  --promptString 'Git author name=<name>,Git author email address=<email>' \
  --promptBool 'Install desktop baseline=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' \
  https://github.com/kangmingxuan/oh-my-devenv.git </dev/null
```

Change the answer for any stack you need to `true`. Review `chezmoi diff`, then
run `chezmoi apply` to install the selected baseline.

## Safe to try

### Try it in a disposable container

```bash
docker run --rm -it ubuntu:26.04 bash -ec '
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl
  s=$(mktemp)
  trap '\''rm -f "$s"'\'' EXIT
  curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$s"
  bash "$s" --preset minimal --name "Demo User" --email demo@example.invalid
  zsh -i
'
```

The [`minimal` preset](bootstrap/manifests/presets.tsv) installs the shell, core
CLI tools, and pinned Python and uv without the desktop or optional stacks.
Exit Zsh to discard the container and keep your host dotfiles and tools as they were.

### Preview, remove, and restore

The instructions below are for macOS and Linux. On native Windows, see
[Native Windows](docs/01-onboarding.md#native-windows) for the backup path, the
check, and uninstall.

- **Preview first.** On a machine without a chezmoi source, run
  `chezmoi init --branch stable <repo-url>` without `--apply`, then `chezmoi diff` to see the
  file changes. Run `chezmoi apply` when you are ready. If the chezmoi source
  directory already holds a Git checkout, `init` reuses it; check that checkout
  and its remote before you continue.
  The diff leaves out the install hooks; the
  [hook list](docs/01-onboarding.md#what-to-expect-during-apply) describes them.
- **Your files are backed up.** The first apply copies the contents of existing
  files at managed paths to
  `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`.
  It follows symlinks and skips dangling ones.
- **Preview removal.** Run `omd uninstall` or
  `bash "$(chezmoi source-path)/bootstrap/scripts/uninstall.sh"` to list the
  managed files and bootstrap-owned directories selected for removal. Add
  `--confirm` after review to archive and remove them. Uninstall keeps installed packages,
  runtimes, `~/.oh-my-zsh`, and first-run backups.
- **Recover first-run backups.**
  Preview recovery with `omd restore [<timestamp>]`. Add `--apply` to fill
  missing files. After uninstall, run the direct command printed by uninstall
  from the retained source checkout. See [first-run recovery](docs/03-maintenance.md#restore-first-run-backups).
- **Coming from another dotfiles setup?** Read the [reset notes](docs/03-maintenance.md#disposable-environment-reset)
  before you apply. On a restricted network, start from the
  [local overlay examples](docs/local-overlay-examples/README.md).

## How it works

```mermaid
flowchart LR
    A["First chezmoi init --apply"] --> B["Render dotfiles"]
    B --> C["Install layers<br/>packages · shell · mise runtimes · tools"]
    C --> D["Environment check"]
    D --> E["All checks passed."]
```

chezmoi renders your dotfiles, then runs ordered hooks. The hooks read package
and tool manifests under `bootstrap/manifests/` and runtimes from the managed
mise configuration. The final check runs on every apply. The
[onboarding guide](docs/01-onboarding.md) walks through each hook.

## Everyday commands

| Task | Command |
| --- | --- |
| Update a current installation with the saved configuration | `omd update` |
| Upgrade an existing installation | Read the [release notes](CHANGELOG.md) and follow the [upgrade checklist](docs/03-maintenance.md#upgrade-checklist). Use `chezmoi update` if `omd` is unavailable. |
| Reapply after you edit the local source | `chezmoi apply` |
| Check the environment without applying configuration or installing tools | `omd check` |
| Get a [structured check report](docs/02-reference.md#structured-environment-check) | `omd check --format json` |
| Print the troubleshooting workflow for an agent | `omd doctor` |
| Find the source, configuration, destination, and first-run backups | `omd where` |
| List local overlays and their current state | `omd overlay list` |
| Preview a [non-secret overlay pack](docs/local-overlay-examples/README.md#import-an-overlay-pack) | `omd overlay import <source>` |
| Preview baseline removal | `omd uninstall` |
| Preview or restore files saved on first apply | `omd restore [<timestamp>] [--apply]` |

`omd update` follows the upstream of your current branch. Use `stable` for tagged
releases or `main` for edge changes. See [the command reference](docs/02-reference.md#day-to-day-commands)
and [CHANGELOG.md](CHANGELOG.md) for upgrade notes.

Before updating across a major release, review [CHANGELOG.md](CHANGELOG.md).

## Documentation

- [Onboarding](docs/01-onboarding.md) — prompts, hook order, success signals, and troubleshooting.
- [When to fork](docs/forking.md) — choose between overlay packs and a separate baseline.
- [Local overlay examples](docs/local-overlay-examples/README.md) — templates for private and machine-only values.
- [Documentation map](docs/README.md) — every guide in one place.
- [Contributing](CONTRIBUTING.md) — scope rules and secret hygiene.
- [Security](.github/SECURITY.md) — trust model, bootstrap security, and vulnerability reporting.
- [Changelog](CHANGELOG.md) — user-visible changes by release.

## License

Released under the [MIT License](LICENSE).
