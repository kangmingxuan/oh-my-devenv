# Technical Design: Cross-Platform Development Environment Bootstrap with chezmoi

## 1. Goals

Provide a repeatable and maintainable development environment bootstrap plan for:

- macOS
- Ubuntu / Debian
- Arch Linux family

The [Windows design](02-native-windows.en.md) covers native Windows.

Requirements:

- Use `chezmoi` as the single source of truth for dotfiles
- Automatically install required tools on a new machine
- Clearly separate responsibilities across system tools, language runtimes, and ecosystem tools
- Offer one explicit, all-or-nothing platform desktop baseline on supported workstations without affecting server or CI installs
- Exclude the desktop baseline on a `microsoft` kernel, even when WSLg sets `DISPLAY`

## 2. Design Decision

Use the following layered model:

1. **chezmoi**: only manages configuration files and script orchestration
2. **System package manager**:
   - macOS uses `Homebrew`
   - Ubuntu / Debian use `apt`
   - Arch Linux family uses `pacman`
   - Native Windows uses `winget`
3. **Desktop asset installer**: installs the selected platform bundle from a separate inventory. See the [desktop bundles in the reference](../02-reference.md#what-gets-installed).
4. **mise**: manages runtime versions and binary-distributed tools such as Go / Node / Python / `golangci-lint` / `uv`
5. **Language ecosystem tool installers**: manage tools built against or run on mise-managed runtimes. This layer owns rebuilding those tools when the baseline runtime configuration changes.
   - Go: `go install` (for tools such as `gopls` and `dlv`)
   - Python: `uv tool`
   - Node: global install only when truly necessary
6. **Shell asset installer**: manages shell frameworks and plugins that are explicit runtime dependencies of the dotfiles but are not a good fit for the system package manager
   - install `oh-my-zsh` and selected plugins
7. **Agent CLI installer**: installs missing launchers through official vendor installers when the agents stack is enabled. See the [optional stacks design](03-optional-stacks.en.md).

See the [reference hook table](../02-reference.md#bootstrap-hooks) for cadence
on Unix and native Windows. See the [native Windows design](02-native-windows.en.md)
for the Windows-specific adapters.

**Constraint: Do not use Homebrew on Linux.**

## 3. Responsibility Boundaries

### Managed by chezmoi

- Shell configuration
- Git configuration
- Ghostty configuration when the machine selects the desktop baseline
- Template files
- Installation script orchestration

### Managed by system package manager

- Core CLI utilities
- Build tools
- Common Unix utilities
- Ghostty on supported desktop platforms
- OrbStack on the selected macOS desktop baseline

Examples:

- `git`
- `curl`
- `wget`
- `bash-completion`
- `tmux`
- `jq`
- `ripgrep`
- `fzf`
- `direnv`
- `tree`
- `zip`
- `unzip`
- `build-essential` (Debian / Ubuntu) or `base-devel` (Arch Linux)

### Managed by mise

- `go`
- `golangci-lint`
- `node`
- `python`
- other runtimes

### Managed by ecosystem installers

- `gopls`
- `dlv`
- `ruff`
- `basedpyright`
- other language ecosystem tools

## 4. Repository Structure

Recommended structure:

```text
.
├── .chezmoi.toml.tmpl
├── .chezmoiscripts/
│   ├── run_before_00-banner.sh.tmpl
│   ├── run_once_before_10-bootstrap.sh.tmpl
│   ├── run_onchange_after_20-install-system-packages.sh.tmpl
│   ├── run_onchange_after_22-install-desktop-assets.sh.tmpl
│   ├── run_onchange_after_25-install-shell-assets.sh.tmpl
│   ├── run_onchange_after_30-install-mise.sh.tmpl
│   ├── run_onchange_after_40-install-runtimes.sh.tmpl
│   ├── run_onchange_after_50-sync-ecosystem-tools.sh.tmpl
│   ├── run_onchange_after_51-install-agent-clis.sh.tmpl
│   ├── run_after_55-install-shell-completions.sh.tmpl
│   └── run_after_60-check.sh.tmpl
├── bootstrap/
│   ├── manifests/
│   │   ├── desktop/
│   │   │   ├── apt-packages.txt
│   │   │   ├── Brewfile
│   │   │   ├── maple-mono-nf-cn.env
│   │   │   └── pacman-packages.txt
│   │   ├── shell/
│   │   │   ├── completions.txt
│   │   │   └── oh-my-zsh-plugins.txt
│   │   ├── system/
│   │   │   ├── apt-packages.txt
│   │   │   ├── Brewfile
│   │   │   └── pacman-packages.txt
│   │   ├── ecosystem/
│   │   │   ├── agent-clis.txt
│   │   │   ├── go-tools.txt
│   │   │   └── uv-tools.txt
│   │   └── local-overlays.tsv
│   └── scripts/
│       ├── check.sh
│       ├── common.sh
│       ├── install-agent-clis.sh
│       ├── install-apt-packages.sh
│       ├── install-brew-packages.sh
│       ├── install-maple-mono-font.sh
│       ├── install-go-tools.sh
│       ├── install-oh-my-zsh-assets.sh
│       ├── install-pacman-packages.sh
│       ├── install-shell-completions.sh
│       ├── install-uv-tools.sh
│       ├── local-overlays.sh
│       ├── run-smoke-tests.sh
│       └── uninstall.sh
├── dot_local/share/oh-my-devenv/
│   └── xdg.sh
└── dot_config/
    ├── fontconfig/conf.d/
    │   └── 99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl
    ├── ghostty/
    │   └── config.ghostty.tmpl
    └── mise/
        └── config.toml.tmpl
```

See the [Windows layout](02-native-windows.en.md#4-repository-layout) for PowerShell files.

## 5. Bootstrap Flow

New machine initialization flow:

1. Install minimum prerequisites: `git`, `curl`, `chezmoi`
2. Run `chezmoi init --apply <repo>`
3. Let `chezmoi` trigger follow-up scripts automatically:
   - Install system tools
   - Install selected desktop assets on supported workstations
   - Install shell assets
   - Install `mise`
   - Install runtimes
   - Sync Go and uv tools
   - Install missing agent CLIs if selected
   - Install shell completions
   - Run checks

Requirement: keep the bootstrap layer lightweight and avoid putting heavy installation logic directly in one place.

## 6. Script Order

Recommended execution order:

1. `run_before_00-banner.sh.tmpl`
2. `run_once_before_10-bootstrap.sh.tmpl`
3. `run_onchange_after_20-install-system-packages.sh.tmpl`
4. `run_onchange_after_22-install-desktop-assets.sh.tmpl`
5. `run_onchange_after_25-install-shell-assets.sh.tmpl`
6. `run_onchange_after_30-install-mise.sh.tmpl`
7. `run_onchange_after_40-install-runtimes.sh.tmpl`
8. `run_onchange_after_50-sync-ecosystem-tools.sh.tmpl`
9. `run_onchange_after_51-install-agent-clis.sh.tmpl`
10. `run_after_55-install-shell-completions.sh.tmpl` (every apply)
11. `run_after_60-check.sh.tmpl` (every apply)

Native Windows uses the same division between hooks 50 and 51. See the
[agents stack design](03-optional-stacks.en.md#11-agents-stack-design).

Requirements:

- For `run_onchange_` scripts, use template hash (for example `{{ include "bootstrap/manifests/system/apt-packages.txt" | sha256sum }}`) as a trigger so list changes re-run the script
- Keep bootstrap manifests and scripts in a root-level `bootstrap/` directory, exclude that directory from the target state via `.chezmoiignore`, and call them from `.chezmoiscripts` via absolute paths built from `{{ .chezmoi.sourceDir }}`
- All scripts must be idempotent
- Use `bash` with `set -euo pipefail`
- Avoid unnecessary interactive prompts (such as apt or pacman confirmation); the Linux apt and pacman paths should preflight `sudo -v` once and run installs in noninteractive mode
- Print clear error messages on failure

## 7. Platform Strategy

### macOS

- Use Homebrew for system tools
- Manage package list with `Brewfile`
- Install via `brew bundle`
- When `desktopBaseline` is selected, install Ghostty, Maple Mono NF CN, and OrbStack together from the separate desktop `Brewfile`
- Install the OrbStack cask without claiming that first-launch setup, Docker runtime state, or licensing is complete
- Manage shell framework and plugins outside Homebrew via a dedicated shell asset script that uses `git clone`

### Ubuntu / Debian

- Use only `apt` for system tools
- Store package list in `apt-packages.txt`
- Do not introduce Homebrew
- Install `zsh` via `apt` when the shell layer depends on it
- Reuse the same shell asset script as macOS to install `oh-my-zsh` and plugins
- Only Ubuntu 26.04+ outside WSL participates in the selected desktop baseline: install Ghostty and Fontconfig through apt and the pinned, verified Maple Mono archive in the user font directory
- Only on the supported Ubuntu desktop baseline, retain the Fontconfig workaround for Ghostty ignoring its explicit font-family setting; match `prgname=ghostty` and `monospace`. Other applications and platforms keep their font preferences. Elsewhere, or when disabled, the template renders empty and chezmoi removes any previously deployed file; font validation checks registered faces rather than the system monospace alias

### Arch Linux Family

- Use only `pacman` for system tools
- Store package list in `pacman-packages.txt`
- Detect derivatives through `.chezmoi.osRelease.idLike`
- Install with `pacman -S --needed` against the existing synchronized databases; never refresh with `-Sy` alone, because a full system upgrade is a separate user action
- Install `zsh` via `pacman` when the shell layer depends on it
- Reuse the same shell asset script as macOS to install `oh-my-zsh` and plugins
- Arch Linux outside WSL participates in the selected desktop baseline: install Ghostty and Fontconfig through pacman and the pinned, verified Maple Mono archive in the user font directory; the Ubuntu Fontconfig workaround does not apply

### WSL desktop-baseline exclusion

- Never install the desktop baseline on a `microsoft` kernel, even when WSLg sets `DISPLAY`

## 8. Platform Detection

Use native `chezmoi` template variables for OS-level branching, and do not maintain an extra `detect-platform` script:

- Distinguish OS: `{{ if eq .chezmoi.os "darwin" }}` or `{{ if eq .chezmoi.os "linux" }}`
- Distinguish Linux distribution and release through `.chezmoi.osRelease.id` and `.chezmoi.osRelease.versionID`; route derivatives to a package manager through `.chezmoi.osRelease.idLike`
- Detect the WSL desktop-baseline exclusion by checking `.chezmoi.kernel.osrelease` for `microsoft`; no persisted custom platform flag is needed
- Treat macOS, native Windows, the Arch Linux family outside WSL, or Ubuntu outside WSL with `versionID >= 26.04` as an installation-supported desktop platform
- Use `XDG_CURRENT_DESKTOP`, `WAYLAND_DISPLAY`, or `DISPLAY` only to choose the initial prompt default on a supported Linux desktop. Persist the user's `desktopBaseline` answer and never infer it again during routine applies

## 9. Manifest File Conventions

### `apt-packages.txt`

- One package per line
- Empty lines allowed
- `#` comments allowed

Example:

```text
# Core
git
curl
wget
ca-certificates
bash-completion
build-essential
pkg-config

# CLI
tmux
jq
ripgrep
fzf
direnv
fd-find
bat
```

### `pacman-packages.txt`

- Use the same line format as `apt-packages.txt`
- List Arch package names; the installer rejects entries that are not valid pacman package names

### `go-tools.txt`

The current entries live in [`bootstrap/manifests/ecosystem/go-tools.txt`](../../bootstrap/manifests/ecosystem/go-tools.txt).

Notes:

- `go-tools.txt` uses native `go install` `module@version` syntax
- Pin exact versions so clean installs and existing machines converge
- Bump versions intentionally so the manifest hash triggers the ecosystem-tool hook
- Keep each tool compatible with the pinned Go runtime; gopls v0.22 and newer require Go 1.26

### `uv-tools.txt`

The current entries live in [`bootstrap/manifests/ecosystem/uv-tools.txt`](../../bootstrap/manifests/ecosystem/uv-tools.txt).

Notes:

- `uv-tools.txt` accepts `name` or `name==version` with a literal normalized pin.
  A TAB can assign the requirement to an optional stack. See the
  [manifest grammar](../03-maintenance.md#uv-tool-requirements).
- Prefer pinned versions for fast-moving CLI tools that directly affect diagnostics and local automation behavior

### `config.toml.tmpl`

- [`dot_config/mise/config.toml.tmpl`](../../dot_config/mise/config.toml.tmpl) pins each runtime and binary-distributed tool in its `[tools]` table
- Hook 40 hashes the full rendered configuration. The ecosystem-tool hash omits the Node entry.

## 10. Helper Script Responsibilities

### `install-apt-packages`

- Run only on Ubuntu / Debian
- Read `apt-packages.txt` from a source-only manifest path under `bootstrap/manifests/`
- Use a shared helper to preflight `sudo -v` and fail with an explicit error when credentials cannot be acquired
- Run `apt-get update` and batch installs in noninteractive mode

### `install-pacman-packages`

- Run only on the Arch Linux family
- Read `pacman-packages.txt` from a source-only manifest path under `bootstrap/manifests/`
- Validate every package name before calling pacman, and preflight `sudo -v` through the shared helper
- Run one batched `pacman -S --needed --noconfirm` against the existing databases and propagate its failure

### `install-brew-packages`

- Run only on macOS
- Validate `brew` exists
- Run `brew bundle` from a source-only `Brewfile` under `bootstrap/manifests/`
- Keep baseline CLI tools in the system `Brewfile` and the selected Ghostty/font/OrbStack bundle in the desktop `Brewfile`; unrelated GUI apps remain outside this repository's bootstrap contract

### `install-maple-mono-font`

- Run only from the supported Linux desktop path (the Arch Linux family and Ubuntu)
- Load the font family, required PostScript faces, pinned release URL, and SHA-256 digest from `bootstrap/manifests/desktop/maple-mono-nf-cn.env` through the shared loader in `common.sh`; the same manifest feeds the environment check and the Ghostty and Fontconfig templates through the `desktop-font-family` partial
- Reuse a compatible existing font installation instead of creating a duplicate
- Resume interrupted downloads, verify the digest and required PostScript names, and only replace a directory marked as baseline-owned
- Install under `${XDG_DATA_HOME:-$HOME/.local/share}/fonts` and refresh Fontconfig

### `install-oh-my-zsh-assets`

- Validate `zsh` is available before installing shell assets
- Ensure `oh-my-zsh` exists at `$HOME/.oh-my-zsh`
- Reuse an existing tree. Uninstall preserves the entire tree because it can contain user files.
- Read plugin entries from `bootstrap/manifests/shell/oh-my-zsh-plugins.txt`
- Manage plugins with `git clone` / `git pull --ff-only`
- Skip updates for directories that contain local modifications to avoid overwriting user changes
- `dot_zshrc.tmpl` uses the same manifest to generate the enabled oh-my-zsh plugin list; keep `zsh-completions` as a special `fpath` case instead of adding it to `plugins=()`

### `install-shell-completions`

- Read `bootstrap/manifests/shell/completions.txt`, where each row is `<command>` or `<command><TAB><stack>`. Detect native files per command and shell on the running machine. Use Homebrew site-functions on macOS, system site-functions and vendor-completions for Linux Zsh, and system bash-completion files for Linux Bash. Generate only missing assets
- Apply one shell policy per platform: Linux may receive Bash and Zsh assets, macOS Zsh assets only, in each case only where no native file exists
- On every apply, construct the selected managed completion content from its current source. Compare it with the installed file byte for byte and write only missing or changed files.
- Keep the command-specific generator adapters in the script, because the CLIs expose completion generation through different subcommands and flags; the one adapter exception wraps Debian package-owned `batcat` completion as `bat`. Where native `bat` files exist, as in the Arch package, no `bat` asset is generated
- Write each asset atomically so a failing generator leaves the previous valid file in place
- If a completion target already exists, require a marked regular file. Refuse to overwrite any other item, including a symlink, and stop with an error.
- Stamp each generated file with a stable ownership marker (after `#compdef` in Zsh files); after every current entry installs, prune marked files superseded by native assets or no longer targeted by the manifest, and never delete unmarked files or follow symlinks
- Serve `install`, `check`, and `list` from the same inventory; `check` reports obsolete owned files as stale, `list` appends them to the current targets, and `uninstall.sh` enumerates the assets through `list`

### `install-go-tools`

- Validate `go` is available
- Read `go-tools.txt` from a source-only manifest path under `bootstrap/manifests/`
- Call `setup_go_env` from `bootstrap/scripts/common.sh` to keep Go tools on a stable install path
- Default `GOBIN` to `$HOME/go/bin` when no override is provided
- Require every entry to pin an exact `module@vX.Y.Z` version and fail before installing anything otherwise
- Resolve the global Go executable with `mise which go` from `/`. Install every tool on each run. With the Go stack enabled, a change to the repository's Go pin schedules hook 50 to rebuild the tools. A Go pin change confined to `config.local.toml` does not schedule that rebuild. Go can reuse cached build results for unchanged tools.
- Tool ownership follows the manifest that declares the tool: the mise configuration owns binary-distributed tools such as `golangci-lint`, and `go-tools.txt` owns `go install` tools

### `install-uv-tools`

- Read `uv-tools.txt` from a source-only manifest path under `bootstrap/manifests/`
- Resolve the absolute uv executable with `mise which uv` from `/` once per invocation. Use it for every `uv tool` operation in the installer and checker.
- Install tools from the manifest using the declared requirement specifiers and `--python` with the global interpreter selected by `mise which python` from `/`, including the user's `config.local.toml` overlay independently of the caller's project directory
- Skip healthy tools already installed at the pinned version unless `DOTFILES_FORCE_REINSTALL=1`
- Rebuild an installed tool when its interpreter is missing, differs from the recorded Python version, or differs from the global mise-selected Python version (X.Y.Z); uninstall it first, because `uv tool install --reinstall` keeps the stale environment
- Rerun hook 50 when the shared Python or uv pin changes. A Python version change only in the user's `config.local.toml` overlay can leave an environment stale. `check.sh` reports it.
- Repeated execution must be safe

### `check.sh` and `run_after_60-check`

- Keep the environment checks in `bootstrap/scripts/check.sh` so users, hook 60, and CI call the same implementation
- Accept an optional chezmoi config path; use chezmoi's normal configuration selection when the caller omits it
- Resolve the package manager and desktop support through the root template partials. Standalone checks read the saved desktop and stack choices through chezmoi.
- Consume the same declared inventories as the installers instead of a second hard-coded tool list
- Validate apt manifests with `dpkg-query`, pacman manifests with `pacman -Q`, Brewfiles with `brew bundle check`, and the global mise configuration, including `config.local.toml`, with `mise ls --current --missing` run from `/`
- Check that PATH selects each installer-owned Go and uv binary for the selected rows.
- Resolve global Go once with `mise which go` from `/`. Use `go version -m` to check each selected Go binary's command path and module version against its manifest row.
- Read `uv tool list` once with the global mise-selected uv. Require a listing for each selected row and a version match for each pin.
- Print the corresponding installer command when the installed Go or uv version differs from the manifest.
- Report installed uv tool environments for manifest entries whose interpreter is missing or differs from the recorded or global mise-selected Python version
- Check the completion manifest through the installer's `check` action, and check the font manifest's family and faces through Fontconfig on Linux or the user font directory on macOS
- Print the mise-managed toolchain from `mise current` run from `/`, so the summary follows the global configuration rather than the caller's project
- Run hook 60 on every apply. Pass the active chezmoi config and effective desktop and stack choices to the script. Keep the next-steps output in the hook.

## 11. PATH and Compatibility

Dotfiles must ensure:

- `mise` is correctly activated
- `~/.local/bin` and `~/bin` are in `PATH`

For Debian/Ubuntu naming differences, keep compatibility handling minimal:

- Keep shell startup support packages such as `bash-completion` in the system package layer
- Leave native completions package-owned. Generate only missing assets during bootstrap into the standard XDG Bash and Zsh directories; shell startup only discovers them
- Provide first-class Bash completion on Linux and intentionally limited Bash support on macOS
- Add Homebrew's standard site-functions directory on macOS and keep `zsh-completions` last in `fpath` as a fallback
- Use `fzf --bash` on Linux and `fzf --zsh` on macOS and Linux
- `fd-find` maps to `fd`
- Handle `bat` / `batcat` difference only when needed

Do not introduce a complex compatibility layer.

## 12. Implementation Constraints (for AI coding tools)

Implementation must follow these rules:

1. Do not introduce Homebrew on Linux
2. Do not replace `chezmoi`
3. Do not introduce extra systems such as Nix, Ansible, or Dev Containers
4. Prefer simple Bash scripts
5. Keep directory structure and responsibility boundaries clear
6. Keep scripts repeatable
7. Keep OS branch logic explicit
8. Prefer maintainability over over-abstraction

## 13. Acceptance Criteria

On a fresh machine, after execution, all of the following should hold:

1. `chezmoi apply` succeeds
2. System tools are installed
3. `mise` is installed and activated
4. Runtimes are installed
5. Ecosystem tools are installed
6. No obvious `command not found` errors on new shell startup
7. Re-running `chezmoi apply` does not break the environment

## 14. Final Summary

The [Windows design](02-native-windows.en.md) covers native Windows.

The final chosen approach is:

- `chezmoi` manages configuration and orchestration
- The main source manages mise, Ghostty, and Fontconfig through `dot_config/` at `$HOME/.config`
- Leave `XDG_CONFIG_HOME` unset or set it to exactly `$HOME/.config`; apply and `check.sh` reject every other value, including empty and relative values
- The every-apply banner hook rejects unsupported config roots before reading `bootstrap.env`, running later hooks, or updating targets; an apply that excludes scripts skips this check
- Managed shells warn once and use `$HOME/.config` when another value is set; `XDG_DATA_HOME` behavior is unchanged
- The main source manages `~/.config` as 0755 and the three configuration files as 0644; this can change the old root's permissions on the next apply
- Desktop templates use the existing platform partial and render empty when inactive, so main chezmoi removes previously deployed desktop files while preserving user overlays
- Main-source inventory provides first-run backups and uninstall targets; users migrate old nested state and custom roots manually as documented in `CHANGELOG.md`
- macOS uses Homebrew for system tools
- Optional vendor applications keep their shell and SSH initialization in user-owned local overlays
- Ubuntu / Debian use `apt` for system tools
- The Arch Linux family uses `pacman` for system tools
- `mise` manages language runtimes
- Language ecosystem tools are installed through native ecosystem methods
- The overall solution must stay lightweight, explicit, idempotent, and maintainable
