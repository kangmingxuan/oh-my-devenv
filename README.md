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
  <a href="#try-it-in-docker">Try in Docker</a> ·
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
with best-effort maintenance. Fork it or borrow the parts you need.
See [Why chezmoi + mise](docs/design/00-cross-platform-bootstrap.en.md) for a
comparison with Nix, Home Manager, Ansible, and Dev Containers.

## What you get

- **Finished shells** — On Unix, Zsh with oh-my-zsh, autosuggestions, syntax highlighting, and completions, plus managed Bash and zoxide. On Windows, PowerShell with Oh My Posh, fzf shortcuts, zoxide, and completions.
- **Modern CLI toolkit** — ripgrep, fd, bat, fzf, jq, direnv, tmux, shellcheck, shfmt, and [more](bootstrap/manifests/system/). Windows gets a smaller WinGet set.
- **Pinned runtimes and tools** — Python and `uv` via [mise](https://mise.jdx.dev/), plus `pre-commit`. The default [Node.js and Python tools stacks](docs/01-onboarding.md#nodejs-toolchain-and-python-tools) add Node.js, `ruff`, and `basedpyright`. The opt-in [Go toolchain stack](docs/01-onboarding.md#go-toolchain-stack) adds Go, golangci-lint, `gopls`, and `dlv`.
- **One source across platforms** — macOS (Intel and Apple Silicon), Ubuntu / Debian, and Arch Linux share one templated baseline. Native Windows has its own hooks.
- **Secrets stay local** — Credentials, private hosts, and machine-only settings live in [local overlays](docs/local-overlay-examples/README.md), so the public baseline is safe to clone.
- **Optional desktop baseline** — Chosen once on first run: Maple Mono NF CN, plus Ghostty on macOS and supported Linux, or PowerToys and Windows Terminal settings on Windows.

## Quick start

First run asks for your Git name and email and which optional layers to install.
Use a preset to skip the layer prompts, or preview changes in [Safe to try](#safe-to-try).

| Preset | Use for |
| --- | --- |
| `workstation` | Desktop development machine |
| `server` | Headless development host with the default language stacks |
| `minimal` | Lightweight host or container without the desktop baseline or optional stacks |

See [`presets.tsv`](bootstrap/manifests/presets.tsv) for exact answers. Add other languages and tools in project config or a [machine-local mise overlay](docs/local-overlay-examples/README.md#mise-machine-local-configuration).

### macOS and Linux

Run in Bash or Zsh with `curl` available. Leave `XDG_CONFIG_HOME` unset or set it to exactly `$HOME/.config`; any other value stops the install. Fully upgrade Arch first. Linux package installs request `sudo` when needed.

```bash
(script=$(mktemp) || exit; trap 'rm -f "$script"' EXIT; curl -fsSL https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.sh -o "$script" && bash "$script")
```

Add `--dry-run` to preview, or `--preset <preset>` to pick a first-install preset, right after `bash "$script"` (before the closing `)`).

<details>
<summary><b>Manual install without the bootstrap script</b></summary>

**1. Install `git`, `curl`, and `chezmoi`.**

**macOS**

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

**Ubuntu / Debian**

```bash
sudo apt-get update
sudo apt-get install -y git curl
sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"
command -v git curl chezmoi
```

Requires Git 2.35 or newer for `merge.conflictstyle = zdiff3` (Ubuntu 24.04+ and Debian 12+ satisfy this).

**Arch Linux / Omarchy**

```bash
sudo pacman -Syu --needed git curl chezmoi
command -v git curl chezmoi
```

Fully upgrade Arch before applying. The bootstrap does not refresh package databases or upgrade the system.

Check that the last line prints a path for each tool. Run step 2 in the same terminal.

**2. Apply the baseline.**

```bash
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

For SSH, run `chezmoi init --apply --branch stable git@github.com:kangmingxuan/oh-my-devenv.git`.
Omit `--branch stable` to track `main`, the edge branch.
The [Go toolchain stack](docs/01-onboarding.md#go-toolchain-stack) and [AI agent CLI stack](docs/01-onboarding.md#ai-agent-cli-stack) default to off in interactive setup and every preset. See the [agent manifest](bootstrap/manifests/ecosystem/agent-clis.txt) for the tools in the AI agent CLI stack.

**3. Check the result.** Look for `All checks passed.` in the environment check. Open a new terminal to load the tools.

</details>

### Native Windows Quick Start

Run in an **unelevated** terminal under your user account. Use built-in Windows PowerShell or `pwsh` with WinGet and OpenSSH on `PATH`.

```powershell
$s = Join-Path $env:TEMP "oh-my-devenv-install-$([guid]::NewGuid()).ps1"; try { Invoke-WebRequest -UseBasicParsing -ErrorAction Stop https://raw.githubusercontent.com/kangmingxuan/oh-my-devenv/stable/bootstrap/install.ps1 -OutFile $s; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s } finally { Remove-Item -LiteralPath $s -ErrorAction SilentlyContinue }
```

Add `-DryRun` after `-File $s` to preview, or add `-Preset <preset>` to pick a first-install preset.

> [!NOTE]
> - `-ExecutionPolicy Bypass` applies only to the installer and its child processes.
> - The installer uses WinGet to install PowerShell when needed and continues in `pwsh`. A machine-wide install can prompt for UAC elevation.
> - The architecture-matched Microsoft Visual C++ 2015+ Redistributable must already be installed at machine scope.
> - The [desktop baseline](docs/01-onboarding.md#desktop-option) needs Windows Terminal on `PATH` and an unredirected `LocalAppData`. Otherwise, decline the desktop option or pick a preset with `desktopBaseline` set to `false` in [`presets.tsv`](bootstrap/manifests/presets.tsv).
> - If device policy blocks scripts, hooks, the WinGet source, or an installer, stop and contact your administrator.

Building Linux software on Windows? Follow the Ubuntu steps inside WSL. See [Native Windows and WSL](docs/01-onboarding.md#native-windows-and-wsl).

<details>
<summary><b>Manual Windows steps</b></summary>

Install the prerequisites with WinGet.

```powershell
winget install --id Microsoft.PowerShell --exact --source winget
winget install --id Git.Git --exact --source winget --scope user
winget install --id twpayne.chezmoi --exact --source winget
```

Open a new PowerShell (`pwsh`) session at version 7.6 or later. Check the version, command paths, and execution policy.

```powershell
$PSVersionTable.PSVersion
Get-Command git, ssh, chezmoi, winget -CommandType Application
Get-ExecutionPolicy
```

If `ssh` is missing, enable the Windows OpenSSH Client optional feature or add an existing OpenSSH client to `PATH`. Check the desktop prerequisites above if you plan to enable that option. Then apply.

```powershell
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git
```

For SSH, replace the URL with `git@github.com:kangmingxuan/oh-my-devenv.git`.
Omit `--branch stable` to track `main`, the edge branch.

After apply succeeds, open a new `pwsh` terminal to load the prompt and completions. See [Native Windows](docs/01-onboarding.md#native-windows) for what apply installs, backups, checks, and uninstall.

</details>

### Try it in Docker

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

The [`minimal` preset](bootstrap/manifests/presets.tsv) installs the shell, core CLI tools, and pinned Python and `uv` without the desktop baseline or optional stacks.
Exit Zsh to discard the container and keep your host dotfiles and tools as they were.

### Unattended init

Initialize a fresh host with stdin closed and all desktop and stack choices off, then review `chezmoi diff` before running `chezmoi apply`.

<details>
<summary><b>Show unattended init command</b></summary>

Install the prerequisites for your platform. Replace `<name>` and `<email>` with your Git author details.

```bash
chezmoi init --no-tty --branch stable \
  --promptString 'Git author name=<name>,Git author email address=<email>' \
  --promptBool 'Install desktop baseline=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' \
  https://github.com/kangmingxuan/oh-my-devenv.git </dev/null
```

Set any stack you need to `true` before running the command. For named presets, see the [bootstrap reference](docs/02-reference.md#bootstrap-presets).

</details>

## Safe to try

- **Preview before writing** — Pass `--dry-run` or `-DryRun` to the installer, or run `chezmoi init --branch stable <repo-url>` without `--apply` and inspect `chezmoi diff` (diffs omit [install hooks](docs/01-onboarding.md#what-to-expect-during-apply); `init` reuses an existing checkout, so check its remote first).
- **Automatic first-run backup** — On Unix, first apply copies existing managed-path contents to `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`, following symlinks and skipping dangling ones (see [Native Windows](docs/01-onboarding.md#native-windows) for Windows).
- **Previewable uninstall and restore** — `omd uninstall` previews removable managed files and bootstrap-owned directories before `--confirm` archives and removes them (keeping packages, runtimes, `~/.oh-my-zsh`, and first-run backups). `omd restore [<timestamp>]` previews recovery before `--apply`. After a confirmed uninstall, use the recovery command it prints ([recovery guide](docs/03-maintenance.md#restore-first-run-backups)).
- **Existing dotfiles or restricted networks** — Read the [reset notes](docs/03-maintenance.md#disposable-environment-reset) before applying over another dotfiles setup, or start from [local overlay examples](docs/local-overlay-examples/README.md) for mirrors and proxies.

<details>
<summary><b>Run from a reviewed local checkout</b></summary>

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

</details>

## How it works

```mermaid
flowchart LR
    A["First chezmoi init --apply"] --> B["Render dotfiles"]
    B --> C["Install layers<br/>packages · shell · mise runtimes · tools"]
    C --> D["Environment check"]
    D --> E["All checks passed."]
```

chezmoi renders dotfiles and runs ordered hooks using the package and tool manifests
and the managed mise configuration. The final check runs on every apply, as shown
in the [onboarding guide](docs/01-onboarding.md).

## Everyday commands

| Task | Command |
| --- | --- |
| Pull and apply updates on your tracked branch | `omd update` |
| Reapply after editing the local source or config | `chezmoi apply` |
| Check the environment without changing files. Add `--format json` for [structured output](docs/02-reference.md#structured-environment-check). | `omd check` |
| Print the troubleshooting workflow for an agent | `omd doctor` |
| Show source, configuration, destination, and backup paths | `omd where` |
| List local overlays and their state. Use `omd overlay import <source>` to preview [non-secret packs](docs/local-overlay-examples/README.md#import-an-overlay-pack). | `omd overlay list` |
| Preview baseline removal | `omd uninstall` |
| Preview or restore first-run backups | `omd restore [<timestamp>] [--apply]` |

`omd update` follows your current branch's upstream. Use `stable` for tagged releases
or `main` for edge changes. Use `chezmoi update` if `omd` is unavailable. Review
[CHANGELOG.md](CHANGELOG.md) and the [upgrade checklist](docs/03-maintenance.md#upgrade-checklist)
before upgrading across releases, especially major releases. See
[day-to-day commands](docs/02-reference.md#day-to-day-commands) for all flags.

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
