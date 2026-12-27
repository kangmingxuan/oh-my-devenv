# Reference

A lookup page for the things you reach for after the first install: the bootstrap
hooks, what actually gets installed, the day-to-day commands, and common
environment variables and flags.

For the guided first-run story, read [`01-onboarding.md`](01-onboarding.md). For
copy-paste customization, see [`local-overlay-examples/README.md`](local-overlay-examples/README.md).

## Bootstrap presets

[`presets.tsv`](../bootstrap/manifests/presets.tsv) owns the preset names and
answers. Choose `workstation` for a desktop development machine, `server` for a
headless development host with the default language stacks, or `minimal` for a
lightweight host or container with the desktop baseline and optional stacks off.
Presets seed the existing desktop and stack questions on first init;
they do not create a saved preset or profile setting. Existing chezmoi config
blocks preset initialization. Use `chezmoi edit-config` and `chezmoi apply` to
change saved choices.

Run `bash bootstrap/install.sh --help` for the Unix options. Run
`powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1 -Help`
for the Windows options.
Both accept a preset, branch, repository URL, Git author name and email. Use
`--dry-run` or `-DryRun` to see the selected repository and branch without
installing packages, cloning, or writing to the home directory. A preview does
not validate the preset name. Both installers look up the name in the selected
checkout when you run the installation. The installer
checks an existing source checkout's origin, branch, and cleanliness. It
installs missing bootstrap prerequisites. First install uses `chezmoi init --apply`.
With an existing config, the installer uses `chezmoi apply`. A manual `chezmoi init`
regenerates the config and drops hand-added `[scriptEnv]` entries. Follow the
[rollout guide](03-maintenance.md#release--rollout) to preserve local settings.
On Windows, WinGet and OpenSSH must be available. Run the installer from a
script file. It installs PowerShell 7.6 or later if needed and continues under
`pwsh`. Use `-DryRun` to preview the PowerShell installation.
`-ExecutionPolicy Bypass` applies only to the installer process and its child
processes. Group Policy takes precedence. If it blocks scripts, contact your
device administrator. For a reviewed archive downloaded in a browser, use
`Unblock-File` on the archive before extracting it if required.

## Bootstrap hooks

`chezmoi apply` runs hooks 00 and 10 before writing managed targets. It then
runs the after hooks from `.chezmoiscripts/`. Change-triggered (`run_onchange_*`)
hooks run on first apply and when their rendered contents change. The contents
include hashes of the manifests, installers, and shared code each hook uses.

| Hook | Purpose | Unix cadence | Native Windows cadence |
| --- | --- | --- | --- |
| 00 | Check the Unix configuration root or the Windows environment and print the startup banner with the platform and, when available and space permits, the source revision. Suppress the banner with `NO_LOGO=1`. | Every apply, before writes | Every apply, before writes |
| 10 | Back up pre-existing managed files and ensure bootstrap prerequisites. | Once, before writes | Once, before writes |
| 15 | Reconcile the PowerShell profile and user `Path`. | — | Every apply |
| 20 | Install system packages with the platform package manager. | On change | On change |
| 22 | Install the platform desktop assets when selected. | On change | On change |
| 25 | Install Oh My Zsh and the plugins from the shell manifest. | On change | — |
| 30 | Install mise. | On change | On change |
| 40 | Run `mise install` for the pinned runtimes. | On change | On change |
| 50 | Sync Go tools when Go is enabled and use global mise-selected uv to sync core and selected uv tools. | On change | On change |
| 51 | Install missing launchers in agent-manifest order when `stacks.agents` is enabled. Desktop rows also require the effective desktop selection. Report excluded architectures. | On change | On change |
| 55 | Reconcile Bash and Zsh completions on Unix and PowerShell completions on Windows. Write missing or changed files. | Every apply | Every apply |
| 60 | Run the environment check with the effective desktop and stack choices, then print next steps. | Every apply | Every apply |

See the [native Windows design](design/02-native-windows.en.md)
and the [optional stacks design](design/03-optional-stacks.en.md) for platform
and installer details.

Hook 50 checks an installed Go tool's command path, module version, Go
toolchain version, and target architecture. On Unix, it also checks the
target OS. On Windows, it checks the required Delve build tag on ARM64.
The installer keeps the tool when all applicable checks pass.

Hook 60 delegates to `bootstrap/scripts/check.sh` on Unix and
`bootstrap/windows/check.ps1` on Windows. Both print **`All checks passed.`**
and core tool versions on success.
They verify selected Go tools against the command path and module version in
the manifest. They verify pinned uv tools against the installed version and
require unpinned uv tools to be listed by uv.

On Unix, the main source manages configuration through `dot_config/` at `$HOME/.config`.
It manages the config directory as 0755 and the three config files as 0644.
The Unix first-run backup copies pre-existing main-source file and symlink targets,
skipping dangling symlinks, to the same
absolute path beneath
`${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup/<timestamp>/`.
On Windows, the first-run backup uses `oh-my-devenv/chezmoi-first-run-backup`
under the effective LocalApplicationData folder. See [Windows backups and profile](01-onboarding.md#backups-and-profile).
On both platforms, hook 10 publishes the timestamped directory only after all
copies succeed. `omd restore` ignores leftover `.staging-*` directories.
Ghostty and Fontconfig templates render empty when inactive. chezmoi then removes
previously deployed files. Local overlays remain user-owned.

## What gets installed

Each layer is driven by a manifest. The lists below name the tools; the manifest
is the source of truth for exact packages and pinned versions.

| Layer | Installed by | Manifest | Includes |
| --- | --- | --- | --- |
| System packages | `apt` (Debian / Ubuntu) | [`bootstrap/manifests/system/apt-packages.txt`](../bootstrap/manifests/system/apt-packages.txt) | git, curl, wget, zsh, tmux, jq, ripgrep, fzf, zoxide, gh, nano, direnv, fd-find, bat, tree, zip, unzip, shellcheck, shfmt, build-essential, pkg-config |
| System packages | Homebrew (macOS) | [`bootstrap/manifests/system/Brewfile`](../bootstrap/manifests/system/Brewfile) | CLI tools including gh and zoxide, plus yq, gnupg, and pinentry-mac |
| System packages | `pacman` (Arch families) | [`bootstrap/manifests/system/pacman-packages.txt`](../bootstrap/manifests/system/pacman-packages.txt) | CLI tools including github-cli, zoxide, and nano; Arch names include base-devel, pkgconf, and fd |
| System packages | WinGet (native Windows) | [`bootstrap/manifests/system/winget-packages.json`](../bootstrap/manifests/system/winget-packages.json) | Git, GitHub CLI, ripgrep, jq, bat, fd, shfmt, Oh My Posh, fzf, and zoxide |
| Desktop assets | Homebrew (macOS) | [`bootstrap/manifests/desktop/Brewfile`](../bootstrap/manifests/desktop/Brewfile) | Ghostty and Maple Mono NF CN |
| Desktop packages | `pacman` (Arch Linux outside WSL) | [`bootstrap/manifests/desktop/pacman-packages.txt`](../bootstrap/manifests/desktop/pacman-packages.txt) | Ghostty and Fontconfig |
| Desktop packages | WinGet (native Windows) | [`bootstrap/manifests/desktop/winget-packages.json`](../bootstrap/manifests/desktop/winget-packages.json) | PowerToys |
| Desktop terminal | `apt` + managed config (Ubuntu 26.04+) | [`bootstrap/manifests/desktop/apt-packages.txt`](../bootstrap/manifests/desktop/apt-packages.txt) | Ghostty, Fontconfig support, and a Ghostty-specific font-discovery workaround |
| Desktop font | verified archive (Arch Linux / Ubuntu 26.04+ / native Windows) | [`bootstrap/manifests/desktop/maple-mono-nf-cn.env`](../bootstrap/manifests/desktop/maple-mono-nf-cn.env) | the font family for the managed desktop templates, the required faces for the checks, and the pinned archive that Linux and Windows verify before they install the extracted fonts into their user font directories |
| Runtimes and binary tools | [mise](https://mise.jdx.dev/) | [`dot_config/mise/config.toml.tmpl`](../dot_config/mise/config.toml.tmpl) | python, uv, usage. The Node.js stack adds node. The Go stack adds go and golangci-lint. |
| Go tools | `go install` | [`bootstrap/manifests/ecosystem/go-tools.txt`](../bootstrap/manifests/ecosystem/go-tools.txt) | gopls and dlv when the Go stack is enabled |
| Python tools | `uv tool` | [`bootstrap/manifests/ecosystem/uv-tools.txt`](../bootstrap/manifests/ecosystem/uv-tools.txt) | pre-commit. The Python tools stack adds ruff and basedpyright. |
| Shell assets | git clone | [`bootstrap/manifests/shell/oh-my-zsh-plugins.txt`](../bootstrap/manifests/shell/oh-my-zsh-plugins.txt) | oh-my-zsh + zsh-autosuggestions, zsh-completions, zsh-syntax-highlighting |
| Agent CLIs and Herdr GUI | Hook 51, official vendor installers | [`bootstrap/manifests/ecosystem/agent-clis.txt`](../bootstrap/manifests/ecosystem/agent-clis.txt) | Codex CLI, Claude Code, Antigravity CLI, and `herdr-core` with agents enabled. The `herdr-app` row also requires a supported desktop selection. See the architecture exceptions below. |
| Shell completions | native assets or CLI generators | [`bootstrap/manifests/shell/completions.txt`](../bootstrap/manifests/shell/completions.txt) | Bash and Zsh on Linux, Zsh on macOS, and PowerShell on Windows. An optional tab-separated stack column limits a row to that stack. |

Linux installs nano as a terminal editor. The baseline does not set `EDITOR`;
you can select an editor in your local environment. Unix interactive shells
initialize zoxide when it is available, providing `z` and `zi`, and hook
direnv when it is available.

Interactive init enables Node.js and Python tools by default. The Go and AI
agent CLI stacks default to off during interactive init and in every preset in
[`presets.tsv`](../bootstrap/manifests/presets.tsv). See the onboarding guide for
[Go](01-onboarding.md#go-toolchain-stack),
[Node.js and Python tools](01-onboarding.md#nodejs-toolchain-and-python-tools),
and [AI agent CLIs](01-onboarding.md#ai-agent-cli-stack).

The [stack manifest](../bootstrap/manifests/stacks.txt) uses ASCII rows of
`name<TAB>prompt` separated by LF. The final LF is optional. An empty file
contains zero stacks. Blank rows are invalid. Names match `[a-z][a-z0-9-]*`.
Prompts start with an ASCII letter and contain only ASCII letters, digits,
spaces, and `. + / ( ) -`. Prompts cannot end with a space or contain two
consecutive spaces. Names and prompts must each be unique. The desktop prompt
key is reserved.

The `Install desktop baseline` prompt sets the saved `desktopBaseline` choice.
It selects the platform bundle installed by hook 22. See the
[desktop manifests](../bootstrap/manifests/desktop/) for exact contents.

- macOS includes Ghostty and Maple Mono NF CN.
- Arch Linux and Ubuntu 26.04+ outside WSL include Ghostty and Maple Mono NF
  CN. A `microsoft` kernel excludes desktop assets, even when WSLg sets `DISPLAY`.
- Native Windows includes PowerToys, Maple Mono NF CN, and a managed Windows
  Terminal fragment. The bundle requires Windows Terminal on `PATH`. See the
  [Windows desktop design](design/02-native-windows.en.md#11-desktop-baseline).

| `stacks.agents` | Effective desktop selection | Herdr tools installed and checked by hook 51 and hook 60 |
| --- | --- | --- |
| Off | Either | None |
| On | Off | `herdr-core` |
| On | On | `herdr-core`, then `herdr-app` |

On Unix the desktop selection requires both `desktopBaseline = true` and a
platform accepted by [the desktop rule](../.chezmoitemplates/desktop-platform-supported).
On Windows it uses `desktopBaseline` directly. Windows ARM64 skips both
Herdr tools when selected. Intel Macs skip only `herdr-app`. Apple Silicon
running under Rosetta remains eligible. Turning either choice off preserves
the installed copies. Hook 22 installs desktop packages and fonts independently
of the agents choice.

Ghostty selects the manifest font through its own `font-family` configuration.
On supported Ubuntu 26.04+ desktops outside WSL only,
`$XDG_CONFIG_HOME/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf` works
around an observed failure to honor that setting. The rule matches both
`prgname=ghostty` and `monospace`; it leaves other applications and explicitly
preferred font families alone. Elsewhere the template renders empty, so chezmoi
does not manage the file. The final check verifies
Ghostty's configuration and the installed faces declared in
`bootstrap/manifests/desktop/maple-mono-nf-cn.env`, without imposing a system
`monospace` preference. Ubuntu rendering remains the manual acceptance check
for this narrowly scoped workaround.

## Release channels

On a fresh checkout, `chezmoi init` without `--branch` uses the remote's
default branch. For this repository, that is `main`, the edge branch. Pass
`--branch stable` to follow tagged releases. The entry installers
`bootstrap/install.sh` and `bootstrap/install.ps1` default to `stable`.
`omd update` follows the current branch's configured upstream. See
[CHANGELOG.md](../CHANGELOG.md) for upgrade notes. The `stable` branch must
exist on `origin` before you use it. See the
[channel policy](design/01-release-and-versioning.en.md#4-release-channels).

To switch an existing `main` checkout to `stable`, first check that the source
checkout has no uncommitted changes and that resetting any existing local
`stable` branch will not discard commits you need. On macOS or Linux, run:

```bash
git -C "$(chezmoi source-path)" fetch origin stable
git -C "$(chezmoi source-path)" checkout -B stable --track origin/stable
git -C "$(chezmoi source-path)" status -sb
```

In PowerShell, run:

```powershell
git -C "$(chezmoi source-path)" fetch origin stable
git -C "$(chezmoi source-path)" checkout -B stable --track origin/stable
git -C "$(chezmoi source-path)" status -sb
```

Stop if a command fails. Confirm the final status shows `stable` tracking
`origin/stable`. Run `chezmoi diff` to preview the managed changes, then run
`chezmoi apply` when ready.

## Day-to-day commands

After the first apply, run `omd --help` in a new shell. On native Windows,
`omd` resolves to `omd.ps1` in PowerShell and to `omd.cmd` in Command Prompt.
If an existing installation lacks this command, use `chezmoi update` with its
current source and config. See the [rollout guide](03-maintenance.md#release--rollout).

```bash
# Pull the latest source and apply it with the saved configuration
omd update

# Re-render managed files from your local source checkout (no fetch)
chezmoi apply

# Check the current environment without applying or installing changes
omd check

# Print the diagnostic workflow for an agent
omd doctor

# Select an explicit chezmoi config for the environment check
omd --config /path/to/chezmoi.toml check

# Inspect managed configuration through the main source
chezmoi status ~/.config
chezmoi diff ~/.config

# First-time bootstrap on a clean machine
chezmoi init --apply --branch stable https://github.com/kangmingxuan/oh-my-devenv.git

# Change this machine's persisted desktop-baseline choice:
# edit [data].desktopBaseline, then apply
chezmoi edit-config
chezmoi apply

# Show the source, config, destination, first-run backup root, and Git revision
omd where

# Find templates and the state of local overlays
omd overlay list

# Runtime status (versions and what is installed)
mise current
mise list

# Preview baseline removal
omd uninstall

# Preview first-run backup recovery
omd restore
```

`omd update` requires an attached Git branch with an upstream and clean tracked
files. It runs `chezmoi update` once against that checkout and preserves the
config file. Use `omd --config <path> update` to select an explicit config.
A changed config template can produce a warning while apply continues with
the saved settings. Review the release notes for changes to the template.
If a required desktop or stack setting is missing or invalid, the pull can
succeed and apply exits nonzero before hooks or managed writes. Inspect Git
status and the reported key, then follow the
[recovery steps](03-maintenance.md#release--rollout).

Run `omd overlay init <id>` to copy an example into a new local overlay. Use
`omd overlay list` to find the ID and target. For a glob, supply the file stem.
For example, `omd overlay init ssh_config --name work` creates `work.conf` in
the SSH include directory. Review the new file and edit active placeholders
before running `omd check`. To enable a Git hook, follow its registration
instructions. See [Local overlay examples](local-overlay-examples/README.md).

Run `omd overlay import <dir|https-git-url> [--apply] [--commit <full-sha>]`
to preview a [pack of non-secret overlays](local-overlay-examples/README.md#import-an-overlay-pack).
Review executable configuration before adding `--apply`. For HTTPS Git,
pass the full HEAD SHA from preview with `--commit`. A changed HEAD requires
a new preview. The installed inventory resolves destinations under HOME.
Apply skips existing regular files and stops on unsafe entries. If a write
fails, inspect previously created files before retrying.

Use `--config <path>` or `--config=<path>` before the subcommand. `omd where`
and `omd restore` use the selected configuration's `scriptEnv` for the
first-run backup root.
On Unix, both commands work even if `bootstrap.env` needs repair. They still
require `XDG_CONFIG_HOME` to be unset or equal to `$HOME/.config`.
The setting is `OH_MY_DEVENV_WINDOWS_BACKUP_ROOT` on Windows or
`XDG_STATE_HOME` on Unix. Unix `omd uninstall` also uses this state directory
and requires the same config file and destination as the uninstaller's
default chezmoi context. If the launcher reports a missing or invalid managed
environment helper, run `chezmoi apply` with the intended configuration.
For uninstall flags, see
[Disposable environment reset](03-maintenance.md#disposable-environment-reset).
Commands return `0` on success, `1` for an operational failure, or `2` for a
usage error. Update, check, and uninstall forward the delegated exit status.

`omd restore [<timestamp>] [--apply]` previews first-run backup recovery by
default. When several snapshots exist, select a timestamp for apply. Apply
restores missing files and preserves files that already occupy their targets.
Differing contents or occupied non-file paths are conflicts. Apply reports
every conflict and exits `1` if any remain. An explicit `--config` must target
HOME. Unix also requires the standard `XDG_CONFIG_HOME`.
After uninstall, use the [retained-source recovery command](03-maintenance.md#restore-first-run-backups).

The environment check resolves the repository from the script location. Run it
from any directory. It reads the platform rules and persisted `desktopBaseline`
and `[data.stacks]` choices through chezmoi. Omit the config argument to use
chezmoi's normal config selection. The script exits non-zero and prints
diagnostic hints when a check fails. Hook 60 uses the same script with apply's effective choices.
Only the hook prints the next-steps block.

`omd check` applies the selected configuration's `[scriptEnv]` to the checker
process, including in text mode. On Windows it also uses the configuration's
destination. Hook 60 and the standalone check use the same profile, registry,
and probe directory defaults.

For a direct Unix check, use `bash bootstrap/scripts/check.sh [chezmoi-config-file] [enabled-stacks] [desktop-baseline]`.
The stack argument is a quoted, space-separated list. The desktop argument is
`true` or `false`. On Windows run `pwsh -NoProfile -File bootstrap/windows/check.ps1`
from the source checkout. In PowerShell you can also invoke the script with
`&` and pass `-Config`, `-EnabledStacks` (a string array), or
`-DesktopBaseline:$true` / `-DesktopBaseline:$false`. Each explicit selection
overrides its saved value. When reading the saved desktop choice, both checkers
require a boolean.

`omd doctor` prints the [devenv-doctor skill](../.agents/skills/devenv-doctor/SKILL.md)
from the active checkout to stdout. It runs no probes and writes no files.
The skill stays in the checkout. The command takes no arguments. It exits
`0` on success, `2` for usage errors, or `1` with a diagnostic on stderr if
the skill is missing or unreadable.

### Structured environment check

Run `omd check --format json` on either platform. For a direct checker
invocation, put `--format json` before the Unix positional arguments or
pass `-Format Json` to `bootstrap/windows/check.ps1`.

```json
{"schemaVersion":1,"checks":[{"id":"managed.omd","layer":"managed","owner":"baseline","status":"ok","detail":"Managed omd launcher: verified.","repair":null}]}
```

Each check row in the [check catalog](../bootstrap/manifests/checks.tsv)
stores the ID, owner, and platform. The checker derives `layer` from the ID
prefix before the first `.`. An ID can repeat for different subjects. The
`detail` field names the subject and carries any manual steps. The status
is `ok`, `warn`, `error`, or `skip`. A skip includes the reason a probe did
not run. When `repair` is present, it contains one exact runnable command.
Otherwise its value is JSON `null`.

`managed.files` checks presence and type only. On Unix, each selected file
must exist as a regular file. A symbolic link at that path fails the check.
The Unix checker excludes intentional symlink targets and files that
chezmoi renders for removal. `managed.omd` also checks the Unix launcher's
executable bit and its resolution on `PATH`. On Windows, a path through a
symbolic link or junction passes if it resolves to a regular file.

JSON output is UTF-8. On Unix, invalid byte sequences in `detail` become
U+FFFD. A repair command with invalid UTF-8 becomes `null`, with a manual
instruction in `detail`. PowerShell supplies UTF-16 strings, and its JSON
serializer uses ASCII escapes for Unicode.

The same stream contract applies to `omd check --format json` and direct
checker invocations in JSON mode. Each report is one UTF-8 JSON line.

| Outcome | Exit | stdout | stderr |
| --- | --- | --- | --- |
| Clean pass | `0` | One report with only `ok` and `skip` findings | Empty (0 bytes) |
| Pass with warnings | `0` | One report with at least one `warn` and no `error` findings | Warnings and their diagnostic details |
| Completed with check errors | `1` | One report with at least one `error` finding | Warnings, missing-item and error diagnostics, failure details, and the failure summary |
| Fatal failure before a report | `1` | Empty (0 bytes) | Fatal diagnostic |
| Usage error | `2` | Empty (0 bytes) | Usage diagnostic |

On Unix, a relative `XDG_DATA_HOME` produces one `config.xdg` warning and one
stderr diagnostic. The checker uses `$HOME/.local/share`. Unset the variable
or export an absolute path. An unsafe or invalid `bootstrap.env` produces an
`overlay.audit` error. Follow the diagnostic to repair the file or move it
aside before you rerun the check.

Run `omd check` in text mode for the full progress transcript. Capture the
JSON-mode streams separately. Validate the report and its exit code before
using the findings.

If an eligible launcher is missing, rerun `omd check` in text mode with the
same configuration to get the installer command. The command includes the
manifest path and the effective desktop choice.
The Unix signature is `bash bootstrap/scripts/install-agent-clis.sh <manifest> <true|false>`.
The Windows signature is `& '<helper>' -ManifestPath '<manifest>' -IncludeDesktop:$true`
or the same command with `-IncludeDesktop:$false`. Here `<helper>` is the
source checkout's `bootstrap/windows/install-agent-clis.ps1`. For an existing
launcher whose `--version` fails, repair the resolved copy with its own installer.

### Uninstall

Confirmed uninstall keeps the source checkout, local overlays, first-run
backups, and `~/.oh-my-zsh`. See [disposable environment reset](03-maintenance.md#disposable-environment-reset)
for manual Oh My Zsh removal. On Unix, uninstall archives removed files,
including dangling symlinks, unless you pass `--no-backup`. Windows rejects
`--no-backup` and stops before deletion on a dangling link.

On Unix, uninstall creates a new private timestamp directory and writes
archives with mode `0600`. It stops before deletion if the backup base is
linked, a parent under or at HOME is linked, or the timestamp is in use.

Windows uninstall uses the same PowerShell profile as hook 15. An explicit
`-ProfilePath` takes priority. Otherwise, the selected chezmoi configuration's
`scriptEnv` setting for `OH_MY_DEVENV_WINDOWS_PROFILE_PATH` overrides the
inherited variable. With no override, uninstall uses
`$PROFILE.CurrentUserAllHosts`. For an alternate destination, pass
`-ProfilePath` explicitly to `bootstrap/windows/uninstall.ps1`.

On both platforms, uninstall clears the main chezmoi `scriptState` and
`entryState` buckets after removal so a later `chezmoi apply` or
`chezmoi init --apply` can rerun the bootstrap hooks.
The dry run reports these state resets without performing them.

## Environment variables and flags

Persistent tool environment belongs in `$XDG_CONFIG_HOME/oh-my-devenv/env.sh`
and is read by Bash and Zsh. To persist settings for bootstrap scripts, put
supported keys from [`bootstrap-env.tsv`](../bootstrap/manifests/bootstrap-env.tsv)
in `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env`. The inventory includes
`GOPROXY`, `UV_INDEX_URL`, and Homebrew endpoint settings. See the
[bootstrap settings example](local-overlay-examples/README.md#bootstrap-settings).
For a one-off setting not persisted in `bootstrap.env`, export it before
`chezmoi apply`.

### Configuration root

| Variable | Default | Effect |
| --- | --- | --- |
| `XDG_CONFIG_HOME` | `$HOME/.config` | Fixed root for managed configuration and the local overlays under it. Leave it unset or set it to exactly `$HOME/.config`. Apply, direct bootstrap installers, `check.sh`, and `uninstall.sh` reject all other values, including empty and relative values. Managed shells warn once and use `$HOME/.config`. Local env files must not change it. |
| `XDG_DATA_HOME` | `$HOME/.local/share` | Absolute root for generated Bash and Zsh completion assets, the default mise data directory, and other user data. Export it before starting the shell or running `chezmoi`; local env files must not change it. Relative values are ignored with a warning. |

### Shell completion contract

Linux provides first-class Bash and Zsh completion. macOS provides
first-class Zsh completion; its system Bash receives only the basic managed
environment. Windows provides PowerShell completion. The manifest lists one
command per line with an optional tab-separated stack.

On Unix, the installer detects native files per command and shell. It checks
Homebrew's `share/zsh/site-functions` on macOS. It checks
`/usr/share/zsh/site-functions` and `/usr/share/zsh/vendor-completions` on
Linux. It checks `/usr/share/bash-completion/completions` for Linux Bash. It
resolves the Homebrew prefix through `HOMEBREW_PREFIX` or the shared `brew`
lookup. It generates assets only when no native file covers that command and
shell. Native files remain package-owned. On Unix, the Debian `batcat`
wrapper is the sole generator adapter that wraps a package-owned completion.
The wrapper exposes it as `bat`. Where native `bat` files exist, as in the
Arch package, no `bat` asset is generated.

Hook 55 can generate Bash and Zsh assets on Linux. On macOS it can generate
Zsh assets only. It installs them under:

- `$XDG_DATA_HOME/bash-completion/completions/<command>.bash`
- `$XDG_DATA_HOME/zsh/site-functions/_<command>`

Zsh puts the user site-functions directory before system and Homebrew sources
when oh-my-zsh initializes completion. A user-owned completion file takes
precedence over a native file of the same name when its directory appears
earlier in `fpath`. On macOS, Zsh adds Homebrew's standard site-functions
directory when `HOMEBREW_PREFIX` is non-empty and the directory exists.
The `zsh-completions` plugin remains installed but is appended last, so it acts
only as a fallback. Machine-local completion files
use the same standard directories. Shell startup only discovers the installed
Unix completion files through the standard shell paths. It uses no
project-specific loader or glob convention.

On Windows, hook 55 installs PowerShell completions for selected commands on
`PATH`. For the home destination, it writes them under the Windows
LocalApplicationData known folder. For an alternate destination, it uses
`<destination>/AppData/Local`. The path under either root is
`oh-my-devenv/completions/powershell/<command>.ps1`.

Every generated file carries a stable ownership comment marker. On Unix, a leading
`#compdef` line is preserved and the marker follows it; otherwise the marker
is the first line. On Windows, the first line must consist of the exact
ownership marker. The startup loader skips files whose first line differs.
On every apply, hook 55 constructs selected completion content from its
current source and compares the complete marked file byte for byte with the
installed file. It writes only missing or changed files. Unix writes each asset
atomically, so a failed generator leaves the previous valid file in place.
Install replaces marked regular files and refuses unowned targets, including
directories and symlinks. If a target is unowned, install reports the path and
exits with an error before pruning. Inspect the reported path, move the item
aside, and rerun `chezmoi apply`.

The installers use the manifest for `install`, `check`, and `list`. When a
command is no longer selected or a Unix native completion replaces a generated
asset, the next `install` prunes its marked files after the current entries
install. Windows also prunes obsolete owned PowerShell completions.
`check` reports obsolete owned files as missing with a `stale:` detail.
On Unix, `check` rejects symlinks at selected generated completion paths.
Each file must be a regular file with a valid ownership marker and a nonblank
body after the marker. Move conflicting files aside and rerun `chezmoi apply`.

Unix `list` uses all stacks in the manifest. It prints existing owned files at those
targets first, followed by other existing owned files. Windows `list` includes existing owned PowerShell files. Uninstall
enumerates the assets through `list`. Uninstall and obsolete-file cleanup
recheck ownership before deletion. Cleanup skips symlink entries at generated
completion paths before it reads their ownership marker. It preserves unmarked
files and symlinks.

### Output

Bootstrap commands choose the output mode independently for stdout and stderr.
Terminal streams use colored status glyphs. Redirected streams use plain-text
labels. `TERM=dumb` and the PowerShell `$PSStyle.OutputRendering = 'PlainText'`
setting use plain mode on terminal streams as well.

| Variable | Effect |
| --- | --- |
| `NO_LOGO=1` | Hide the startup banner (and skip the banner Git lookup). |
| `NO_COLOR` (non-empty) | Use plain labels and show the banner without color. |
| `CI` (non-empty) | Use plain labels and hide the banner. |
| `COLORTERM=truecolor`, `COLORTERM=24bit`, or a set `WT_SESSION` | Use a truecolor gradient on the banner when rich mode is active. Other rich terminals use magenta. |

The level definitions are in [common.sh](../bootstrap/scripts/common.sh) and
[common.ps1](../bootstrap/windows/common.ps1).

On Windows, the environment check prints an advisory when the user `Path`
contains a direct mise tool installation entry.

### Restricted networks

Set supported endpoint overrides as literal `KEY=VALUE` entries in the
[bootstrap settings overlay](local-overlay-examples/README.md#bootstrap-settings).
The inventory lists which keys apply to Unix and Windows. Bootstrap supports
native tool settings such as `GOPROXY` and `UV_INDEX_URL` and these asset URLs.

| Variable | Default | Effect |
| --- | --- | --- |
| `DOTFILES_MISE_INSTALL_URL` | `https://mise.run` | Linux mise installer URL. |
| `DOTFILES_GITHUB_BASE_URL` | `https://github.com` | Base for new Oh My Zsh core and plugin clones and Maple Mono release downloads. The mirror must serve the original GitHub paths under this base. |
| `DOTFILES_OH_MY_ZSH_GIT_URL` | Oh My Zsh core URL under the GitHub base | Exact core clone URL. It takes precedence over the GitHub base. |

The GitHub asset base applies after checkout. Use `--repo` on Unix or `-Repo`
on Windows to choose a source checkout. Package managers and other tool
installers use their own endpoints.

oh-my-zsh always lives in `~/.oh-my-zsh`, with plugins in its `custom/`
directory. The installer, the managed `~/.zshrc`, and the environment check
ignore inherited `ZSH` and `ZSH_CUSTOM` values.

### Pinned artifact downloads

| Variable | Default | Effect |
| --- | --- | --- |
| `DOTFILES_MAPLE_MONO_URL` | release URL derived from the font manifest and GitHub base | Exact archive URL on supported Linux and Windows desktops. It takes precedence over the GitHub base. The SHA-256 digest must match the manifest. |

### Tool installation

| Variable | Default | Effect |
| --- | --- | --- |
| `DOTFILES_FORCE_REINSTALL=1` | off | Skip the up-to-date check and reinstall the selected uv tools when the installer runs. Setting this variable alone leaves Hook 50's rendered hashes unchanged. |

### mise

| Variable | Default | Effect |
| --- | --- | --- |
| `MISE_DATA_DIR` | `$XDG_DATA_HOME/mise` | mise's data root. Its `shims` subdirectory is the default shim directory. |
| `MISE_SHIMS_DIR` | `$MISE_DATA_DIR/shims` | mise's shim directory. On Unix, the managed shells and bootstrap hooks put it on `PATH`. |

Interactive Bash and Zsh sessions use `mise activate` to put the selected
install directories ahead of the shims. The shims serve non-interactive login
shells and the agents, IDEs, and GUI apps that use their environment. Remote
commands such as `ssh host cmd` use shims when their remote `PATH` includes
the shim directory. Bootstrap hooks and the Windows GUI `Path` also use the
shims. Each shim call resolves the version for its current project.

On Unix, the managed shells and hooks resolve the shim directory with mise's own precedence:
`MISE_SHIMS_DIR`, then `MISE_DATA_DIR`, then `XDG_DATA_HOME`. Export these
variables before starting the shell or running `chezmoi`. The shell `env.sh` overlay loads after the
baseline builds `PATH`, so a value set only there does not move the shim
directory on `PATH`. On Windows, the managed profile and the hooks that add
managed tool paths use `mise\shims` under the effective LocalApplicationData
folder.

The managed `$XDG_CONFIG_HOME/mise/config.toml` disables GitHub attestation
verification (`github_attestations` and `aqua.github_attestations`) because
shared egress IPs exhaust GitHub's anonymous API rate limit. mise's own
environment variables override it for a single run:

```bash
MISE_GITHUB_ATTESTATIONS=true MISE_AQUA_GITHUB_ATTESTATIONS=true chezmoi apply
```

To enable verification persistently on one machine, set these keys in
`$XDG_CONFIG_HOME/mise/config.local.toml`:

```toml
[settings]
github_attestations = true

[settings.aqua]
github_attestations = true
```

Overriding these baseline keys requires [mise 2026.8.5 or newer](local-overlay-examples/README.md#mise-machine-local-configuration).

The managed config also enables mise idiomatic version files for `python` only
(`idiomatic_version_file_enable_tools = ["python"]`). mise then reads a
`.python-version` or `.python-versions` file in the current directory or a
parent directory as a Python version request. A file in a directory below your
home takes precedence over the global `config.toml` pin. A `~/.python-version`
in the home directory itself does not override that pin. A numeric project pin can
give mise and uv the same version request. Each tool applies its own
configuration precedence and resolves its own interpreter, so a uv project can
still get a different Python from uv than plain `python` gets from mise. When the selected version is missing, mise can install it when you
invoke the `python` shim; see the mise
[`auto_install`](https://mise.jdx.dev/configuration/settings.html#auto_install)
and
[`not_found_auto_install`](https://mise.jdx.dev/configuration/settings.html#not_found_auto_install)
settings. Runtime installation, uv tool Python selection, and
the runtime checks run mise from `/` on Unix and from the system drive root on
Windows, regardless of the apply directory, so project pins below the root do
not change them. To turn the behavior off on one machine, set
`idiomatic_version_file_enable_tools = []` under `[settings]` in the
`config.local.toml` overlay.

## Machine-local overlay slots

The baseline reads a small set of user-owned files that it never deploys. The full
table — real location, what reads it, and a copyable `.example` — is in
[`local-overlay-examples/README.md`](local-overlay-examples/README.md). The most
common slots:

- `$XDG_CONFIG_HOME/oh-my-devenv/env.sh` — persistent non-secret exports and quiet shared initialization read by Bash and Zsh.
- `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env` — non-secret settings read only by bootstrap scripts.
- `$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh` — secrets read by interactive shells only.
- `$HOME/.config/oh-my-devenv/powershell/secrets.local.ps1` — secrets read before `profile.local.ps1` in an interactive Windows console.
- `$HOME/.config/oh-my-devenv/powershell/profile.local.ps1` — the `powershell_profile` slot for local PowerShell settings and prompt overrides.
- `$XDG_CONFIG_HOME/oh-my-devenv/git/config` — user-owned Git preferences and overrides for the managed identity and defaults. See [Git configuration and hooks](local-overlay-examples/README.md#git-configuration-and-hooks).
- `$XDG_CONFIG_HOME/oh-my-devenv/git/hooks/*` — optional Git 2.54+ configured hooks that coexist with repository-local `.git/hooks/*`.
- `~/.ssh/config.d/*.conf` — extra SSH hosts.
- `$XDG_CONFIG_HOME/mise/config.local.toml` — machine-only mise tools and settings merged with the managed global baseline; overriding baseline keys requires mise 2026.8.5 or newer.
- `$XDG_CONFIG_HOME/ghostty/config.local.ghostty` — machine-only Ghostty overrides loaded after the managed baseline.

Bash and Zsh warn and skip a shell overlay if a directory from `$HOME` to
its parent is a symlink. Each overlay must be a readable regular file.
Interactive shells also warn and skip `secrets.sh` if it is a symlink or its
mode differs from `0600`. Other shell overlays can link to readable regular
files. Shell startup continues when an overlay is skipped.

On Unix and Windows, `omd check` and `omd overlay list` accept symlinks to
readable regular files for user-owned `standard` overlays other than
`bootstrap.env`. Both commands reject symlinks for `secret` overlays,
`bootstrap.env`, and overlay parent directories. `omd overlay init`
and `omd overlay import` reject linked destinations. `omd restore` and
uninstall protect all overlay paths, including symlinks.

The checker requires mode `0600` on Unix secrets files and rejects broad NTFS
access grants on Windows secrets files. An unresolved `<placeholder>` on an
active line produces a warning with the overlay ID, path, and line number.
See [automation tokens](local-overlay-examples/README.md#automation-tokens)
for permission setup and explicit loading.

## Related documents

- [`01-onboarding.md`](01-onboarding.md) — the guided first-run walkthrough.
- [`local-overlay-examples/README.md`](local-overlay-examples/README.md) — customization templates.
- [`03-maintenance.md`](03-maintenance.md) — maintainer workflow and dependency hygiene.
- [`design/00-cross-platform-bootstrap.en.md`](design/00-cross-platform-bootstrap.en.md) — why the layered model looks the way it does.

### Arch Linux and Omarchy integration

Distribution routing uses `ID` and tokenized `ID_LIKE` from os-release. Arch
families use pacman, Debian/Ubuntu families use apt, and unsupported Linux
families fail in the before hook before managed files are replaced. Arch
package inventories are `bootstrap/manifests/{system,desktop}/pacman-packages.txt`.
The installer uses existing package databases and never runs `pacman -Sy`;
perform a full system upgrade before bootstrap. Only official repository
packages are used; there is no AUR helper dependency.

The optional desktop baseline supports Arch Linux and Ubuntu 26.04+ outside
WSL, plus macOS. Linux receives Ghostty, the verified Maple Mono user-font
archive, and managed Ghostty settings. The Fontconfig workaround is active only
for Ghostty on Ubuntu; Arch keeps its existing generic font preferences. This
does not configure Hyprland or change the default terminal.

The managed `.bash_profile` delegates to `.profile`, ensuring non-interactive
Bash login shells load `.bash/env.bash` and the shared `env.sh` overlay even
when `.bashrc` exits early. The first-run backup includes `.bash_profile`.
Zsh login and interactive shells load the same overlay through their shared
initializer. Plain non-login `bash -c` / `zsh -c` do not load that overlay.

On Omarchy, keep machine-specific integrations in the local `env.sh` (quiet
shared environment/function initialization) and `bashrc.bash` (interactive
preferences). Do not blindly source a second complete shell baseline: avoid
duplicate mise/fzf activation and review PATH order. No private machine
configuration is shipped in this repository. Local mise tool overrides belong
in its native `config.local.toml` overlay.
