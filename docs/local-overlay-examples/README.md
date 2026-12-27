# Local Overlay Examples

Need the broader docs map first? Start at [`docs/README.md`](../README.md).

This directory ships **starter templates** for the local extension points that
the baseline leaves to each user's home directory or user-owned tool config:

| Example | Location pattern | Consumers | Lifecycle |
| --- | --- | --- | --- |
| `env.sh.example` | `$XDG_CONFIG_HOME/oh-my-devenv/env.sh` | Bash and Zsh | persistent environment |
| `bootstrap.env.example` | `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env` (Unix), `$HOME/.config/oh-my-devenv/bootstrap.env` (Windows) | bootstrap scripts | bootstrap settings |
| `secrets.sh.example` | `$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh` | interactive Bash and Zsh | interactive secrets |
| `zshrc.zsh.example` | `$XDG_CONFIG_HOME/oh-my-devenv/zshrc.zsh` | Zsh | interactive shell |
| `bashrc.bash.example` | `$XDG_CONFIG_HOME/oh-my-devenv/bashrc.bash` | Bash | interactive shell |
| `profile.local.ps1.example` | `$HOME/.config/oh-my-devenv/powershell/profile.local.ps1` | PowerShell 7 | interactive shell |
| `secrets.local.ps1.example` | `$HOME/.config/oh-my-devenv/powershell/secrets.local.ps1` | interactive PowerShell 7 | interactive secrets |
| `git-config.example` | `$XDG_CONFIG_HOME/oh-my-devenv/git/config` | Git include | tool-native configuration |
| `git-pre-push.example` | `$XDG_CONFIG_HOME/oh-my-devenv/git/hooks/*` | Git configured hooks (2.54+) | tool-native guardrails |
| `ssh-config.d.corp.conf.example` | `$HOME/.ssh/config.d/*.conf` | OpenSSH Include | tool-native configuration |
| `npmrc.example` | `$HOME/.npmrc` | npm | tool-native configuration |
| `mise-config.local.toml.example` | `$XDG_CONFIG_HOME/mise/config.local.toml` | mise | tool-native configuration |
| `ghostty-config.local.ghostty.example` | `$XDG_CONFIG_HOME/ghostty/config.local.ghostty` | Ghostty | tool-native configuration |

[`bootstrap/manifests/local-overlays.tsv`](../../bootstrap/manifests/local-overlays.tsv)
owns six required tab-separated fields. In order, they are `id`, `example`,
`location`, `match` (`exact` or `glob`), `platform` (`unix`, `windows`, or
`both`), and `sensitivity` (`standard` or `secret`).
The environment check uses the rows for its platform. Both uninstallers
protect all rows.

## Import an overlay pack

**Review every file before applying.** Shells, Git, and other tools can
execute imported configuration later. The importer checks placement and
file type. It does not inspect content for credentials or safe commands.

Build a dedicated directory or Git repository for the receiving platform.
Run `omd overlay list` on that machine. Use only available IDs from its
inventory. For example, a pack with Git preferences and an SSH fragment
has this structure.

```text
pack/
├── gitconfig
└── ssh_config/
    └── work.conf
```

- For an exact slot, use its ID as the root filename. For a glob slot, use
  its ID as the directory name. Supply complete leaf names with the exact
  suffix from the pattern. Start with an ASCII letter or digit. Use only
  ASCII letters, digits, dots, underscores, and hyphens. Avoid consecutive
  dots, trailing dots, and Windows device names.
- Omit manifests, README files, and hidden metadata. Export a clean
  directory if your local checkout includes `.git`. Empty packs, empty
  slot directories, nested directories, links, special files, unknown or
  unavailable slots, and unsafe destinations fail validation.
- Keep all secrets out of packs. Import rejects every slot whose inventory
  row sets `sensitivity` to `secret`, regardless of its ID. Provision secret
  slots locally with `omd overlay init <id>` and a secret manager.

Preview a directory, inspect its contents, then apply it. Keep the source
and destination trees stable during import.

```console
omd overlay import ./pack
omd overlay import ./pack --apply
```

For a remote pack, use a credential-free HTTPS Git URL without a query or
fragment. Use brackets around IPv6 hosts. Percent-encode spaces in the path
as `%20`. Preview prints
the full HEAD commit. Review that exact revision, then substitute the
printed 40-digit hexadecimal SHA in the second command.

```console
omd overlay import <https-git-url>
omd overlay import <https-git-url> --apply --commit <full-sha>
```

If HEAD moves, preview and review again. A commit identifies the bytes.
Verify the author separately. Import uses a temporary shallow bare clone
with empty templates, disabled hooks, HTTPS-only transport, no redirects,
no submodules, and no interactive prompts. It isolates Git from system
and user configuration. Git reads regular blobs directly without checkout
or filters. Use a trusted Git executable on PATH.

If your proxy or CA settings exist only in Git configuration, set them in
the calling process before preview and apply. Import forwards only nonempty
values for these network settings.

- Proxy settings are `HTTPS_PROXY`, `https_proxy`, `ALL_PROXY`, `all_proxy`,
  `NO_PROXY`, and `no_proxy`.
- CA settings are `GIT_SSL_CAINFO`, `GIT_SSL_CAPATH`, `SSL_CERT_FILE`,
  `SSL_CERT_DIR`, and `CURL_CA_BUNDLE`. Support depends on Git and its TLS
  backend. On Windows, import selects Schannel for the Windows certificate
  store unless you set `GIT_SSL_CAINFO` or `GIT_SSL_CAPATH`.

Import does not forward TLS verification overrides, askpass programs,
credential helpers, SSH settings, or loader settings. If access requires
other settings, retrieve and review a clean local directory separately.

Preview writes no destination files or directories. Both modes validate
the entire pack first. Fix every `reject` and preview again. Apply creates
missing files exclusively. On Unix it sets mode `0600` or `0755` for
Git hooks. Register hooks separately after review. Existing regular files
produce `conflict-skip` and stay unchanged. Compare and merge manually.
A publication failure can leave earlier files and new directories in place.
Inspect the `created` lines and preview again before retrying.


## Why `.example`?

Every overlay template in this directory ends in `.example` on purpose.

- The `docs/**` rule in `.chezmoiignore` keeps these files out of `$HOME`.
  The `.example` suffix keeps their names from matching live overlay slots.
- The suffix makes it obvious in code review that the file is documentation,
  not something that ships live. Grepping for `.example` quickly enumerates
  every "safe to read" template in the repo.

## Workflow

The config root is fixed at `$HOME/.config`. The managed shells export
`XDG_CONFIG_HOME` with that value. Before the first apply, initialize it with
`export XDG_CONFIG_HOME="$HOME/.config"`. Apply and `check.sh` reject other
values, including empty and relative values. Shells warn once and use the fixed
root. Local env files must not change it. `XDG_DATA_HOME` still supports custom
absolute roots exported before the shell or chezmoi starts.

On native Windows, PowerShell loads its overlay from the fixed `~/.config`
root. Git, Git hooks, SSH, npm, and mise use the shared overlay locations in
that root or directly under the home directory, as shown in the table.
PowerShell runs the overlay after Oh My Posh initializes. Define your own
`prompt` function in the overlay to replace the managed prompt.
For cache settings, see [Dev Drive caches](../05-windows-dev-setup.md#dev-drive-caches).

1. Pick the example file that matches the extension point you want to use.
2. Copy it to the real overlay location shown in the table above, **dropping the
   `.example` suffix**. For `~/.ssh/config.d/*.conf`, also rename it to something
   meaningful for you (e.g. `~/.ssh/config.d/work.conf`).
3. Fill in the `<placeholder>` tokens. The environment check warns about
   unresolved tokens in active lines. Each warning includes the overlay ID,
   path, and line number. The check fails on entries that are not readable
   regular files and on unsafe permissions on secrets files. On Unix and
   Windows, `omd check` and `omd overlay list` accept symlinks to readable
   regular files for `standard` overlays other than `bootstrap.env`. Both
   commands reject symlinks for `secret` overlays, `bootstrap.env`, and overlay
   parent directories. `omd overlay init` and `omd overlay import` reject
   linked destinations. `omd restore` and uninstall protect all overlay paths,
   including symlinks. Unix bootstrap checks the parent directories before it
   reads `bootstrap.env`. Move a symlink or non-directory parent aside, or
   restore search permission on an inaccessible directory, before you retry.
4. For SSH config, the baseline-managed `~/.ssh/config` already includes
   `~/.ssh/config.d/*.conf` before its `Host *` catch-all. If you adapt these
   examples outside this baseline or keep a hand-managed top-level config, add
   that `Include` line before any `Host *` block.
5. For shell overlays, open a new shell to verify. Shell startup reads
   `env.sh`, `secrets.sh`, and the shell-specific rc overlay when present.
6. For a Git hook copied from `git-pre-push.example`, follow the registration
   steps below, then test it against one repo that should match your rule and
   one that should not before you trust it.
7. For Ghostty overrides, open a new terminal window after copying the example;
   `ghostty +show-config` should exit successfully and show the effective values.
8. For machine-local mise tools, prefer `mise use --path` as documented below;
   it installs the tool and updates the overlay without editing the managed
   global config.
9. Keep responsibilities clean:
   - `$XDG_CONFIG_HOME/oh-my-devenv/env.sh` is for persistent, non-secret exports and quiet shared initialization that Bash and Zsh should load.
   - `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env` is for non-secret settings consumed only by bootstrap tooling.
   - `$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh` is for shell-compatible secrets that interactive Bash and Zsh read automatically; bootstrap and non-interactive shell commands never read it automatically.
   - `$XDG_CONFIG_HOME/oh-my-devenv/zshrc.zsh` and `$XDG_CONFIG_HOME/oh-my-devenv/bashrc.bash` are late interactive-only overlays for aliases, functions, and prompt tweaks.
   - `$XDG_CONFIG_HOME/oh-my-devenv/git/config` is for user-owned Git preferences and guardrail registration. It can override the managed `~/.gitconfig` values.
   - `$XDG_CONFIG_HOME/oh-my-devenv/git/hooks/*` contains user-owned Git 2.54+ configured hooks, not public baseline behavior.
   - `~/.npmrc` is the right home for scoped internal npm registry configuration.
   - `$XDG_CONFIG_HOME/mise/config.local.toml` is for machine-only global mise tools and settings merged with the managed baseline.
   - `$XDG_CONFIG_HOME/ghostty/config.local.ghostty` is for machine-only appearance, sizing, or keybinding overrides on top of the shared Ghostty baseline.

## Bootstrap settings

Use a regular UTF-8 file with one literal `KEY=VALUE` per line. An initial UTF-8
BOM, blank lines, and whole-line `#` comments are allowed. The
[bootstrap environment inventory](../../bootstrap/manifests/bootstrap-env.tsv)
lists the allowed keys, value kinds, and platforms.

- For `url`, use an absolute `https://` URL with a hostname, an optional
  decimal port from 1 to 65535, and an optional path. Paths use letters,
  digits, `.`, `_`, `~`, `+`, `/`, `-`, and `%HH` escapes.
- For `goproxy`, use one or more HTTPS URLs, `direct`, or `off`. Separate
  items with `,` or `|`. Leave out empty items and whitespace.
- For `flag`, use `1`.

Leave out credentials, queries, fragments, quotes, `export`, and shell
expansions. Put only the keys for your platform in the file.

Bootstrap validates the whole file before using any value. A valid entry
overrides the same process variable. Omitted keys retain their inherited
values. Shell startup reads its own overlays. Set path variables such as
`XDG_STATE_HOME`, `MISE_DATA_DIR`, and `MISE_SHIMS_DIR` in the invoking
environment or the chezmoi `[scriptEnv]` table for hooks. On Unix,
`omd uninstall` also uses the configured `[scriptEnv]` value of
`XDG_STATE_HOME` when set. For direct `uninstall.sh`, export the original
`XDG_STATE_HOME` in the invoking environment before preview and removal.
Before regenerating a config with hand-written `[scriptEnv]` entries, follow
the [rollout guide](../03-maintenance.md#release--rollout).

Correct the reported line or move the file aside and retry the failed apply.
An edit to `bootstrap.env` alone does not rerun successful onchange hooks.
Use the checker’s repair command for an affected tool. To rerun the Unix
Oh My Zsh installer directly, use the current checkout's plugin manifest.
Existing clones keep their Git remotes.

```bash
source_dir="$(chezmoi source-path)"
bash "$source_dir/bootstrap/scripts/install-oh-my-zsh-assets.sh" \
  "$source_dir/bootstrap/manifests/shell/oh-my-zsh-plugins.txt"
```

## mise Machine-Local Configuration

mise natively merges `$XDG_CONFIG_HOME/mise/config.local.toml` with the managed
`config.toml`, with conflicting local values taking precedence. This overlay
requires mise 2026.8.5 or newer. Check the installed version and, when
necessary, update it through the same installation channel:

```bash
mise --version
brew upgrade mise    # macOS Homebrew install
mise self-update     # standalone Linux install
```

Create or update the overlay with an explicit path:

```bash
mise_local_config="$HOME/.config/mise/config.local.toml"
install -d "$(dirname "$mise_local_config")"
mise use --path "$mise_local_config" --pin <tool>@<version>
```

Use `mise config set --file "$mise_local_config" <key> <value>` when you only
want to update TOML without installing a tool. Verify the active configuration
afterward:

```bash
mise config ls
mise current
```

An overlay edit alone does not trigger hook 40 or hook 50. `mise use --path`
installs the tool itself. After `mise config set`, install the new selection with
`(cd / && mise install <tool>)`. When the overlay changes the Python version,
also rebuild the uv tools as described in
[Dependencies](../03-maintenance.md#dependencies). Then run `omd check` or use
the direct checker on macOS or Linux:

```bash
bash "$(chezmoi source-path)/bootstrap/scripts/check.sh"
```

Do not use `mise use --global` for machine-only tools because it writes the
chezmoi-managed `config.toml`. `mise use --env local` is also a different scope:
it writes a project-local `mise.local.toml` in the current directory.

`omd check` and hook 60 check all tools in the effective global mise
configuration, including `config.local.toml`, for missing installs. On native
Windows, the profile command probe covers only managed baseline mise tools.
An overlay-only key such as `rust` or `aqua:*` can differ from its executable
name without failing that probe.

### Extra language toolchains

Prefer `mise.toml`, `rust-toolchain.toml`, or `global.json` for per-project
toolchain versions. For a tool you want on the whole machine, use the
`mise use --path ... --pin <tool>@<version>` command above to write to
`$XDG_CONFIG_HOME/mise/config.local.toml`.

- **Rust.** Prefer native `rustup` with `rust-toolchain.toml`. Pass
  `--no-modify-path` to `rustup-init` to avoid edits to managed shell files
  such as `~/.profile`, `~/.bashrc`, `~/.bash_profile`, and `~/.zshenv` on Unix.
  The flag also skips the user `Path` update on Windows. On Unix, add
  `~/.cargo/bin` with `path_reorder_front` in [`env.sh`](#path-ordering-in-envsh).
  On Windows, add it to `Path` in your [local PowerShell profile](profile.local.ps1.example).
  A global mise `rust` pin sets `RUSTUP_TOOLCHAIN`, which takes precedence over
  the project file unless you enable mise's idiomatic version files for `rust`.
  On native Windows, builds for the default MSVC target require the Visual
  Studio C++ build tools and Windows SDK.
  See [Native build prerequisites](../05-windows-dev-setup.md#native-build-prerequisites)
  for the administrator-installed tools.
- **.NET.** Add `dotnet` to `config.local.toml`, use a vendor SDK installer,
  or install the SDK through WinGet on Windows. With mise's default shared
  installs, a `dotnet` pin installs that SDK and .NET applies the selection
  rules in `global.json` or uses the newest installed SDK if the file is absent.
  Install the distro's ICU runtime package in a minimal Linux container that
  needs globalization. Use the release-specific `libicu<NN>` package on Debian
  or Ubuntu, or `icu` on Arch. If Visual Studio or a system-wide `dotnet` is
  also installed, check `DOTNET_ROOT` for runtime lookup and run `dotnet --info`
  in the project to confirm which SDK it selects.

## Git Configuration and Hooks

The managed `~/.gitconfig` sets your default identity and the portable diff,
fetch, and merge defaults in [`dot_gitconfig.tmpl`](../../dot_gitconfig.tmpl).
Git 2.35 or newer is required for the `zdiff3` conflict style. The managed
config loads the local Git include last so it can override all three defaults.

On Windows, use the user-owned Git include to
[select System32 OpenSSH](../05-windows-dev-setup.md#git-ssh-on-windows) if you want
Git to use the Windows SSH agent.

Copy the Git config and guardrail examples into the project-owned XDG namespace.
If either target exists, merge the examples into your local files manually.

```bash
(
  set -eC
  export XDG_CONFIG_HOME="$HOME/.config"
  examples="$(chezmoi source-path)/docs/local-overlay-examples"
  git_overlay="$XDG_CONFIG_HOME/oh-my-devenv/git"
  git_config="$git_overlay/config"
  pre_push="$git_overlay/hooks/pre-push"
  for target in "$git_config" "$pre_push"; do
    if [[ -e "$target" || -L "$target" ]]; then
      printf 'Target already exists: %s. Merge the examples manually.\n' "$target" >&2
      exit 1
    fi
  done
  for example in "$examples/git-config.example" "$examples/git-pre-push.example"; do
    if [[ ! -f "$example" || ! -r "$example" ]]; then
      printf 'Cannot read Git overlay example: %s\n' "$example" >&2
      exit 1
    fi
  done
  install -d "$git_overlay/hooks"
  cat <"$examples/git-config.example" >"$git_config"
  cat <"$examples/git-pre-push.example" >"$pre_push"
  chmod 755 "$pre_push"
  git config --file "$git_config" hook.oh-my-devenv-identity-guard.command "$pre_push"
  git config --file "$git_config" hook.oh-my-devenv-identity-guard.event pre-push
)
```

Git does not expand `$XDG_CONFIG_HOME` in config values, so the setup commands
store its resolved absolute value. The equivalent commented config block stays
in `git-config.example` as reference. This configured-hook mechanism requires
Git 2.54 or newer. It adds the machine guardrail without setting
`core.hooksPath`; Git runs the repository's traditional `.git/hooks/pre-push`
afterward.

Verify the effective hook list before relying on it:

```bash
git hook list --show-scope pre-push
```

Older Git versions are not supported for this optional central guardrail. Keep
using repository-local `.git/hooks/*` on those machines instead; the project
does not ship a wrapper or compatibility path.

## PATH Ordering in `env.sh`

Bash and Zsh define `path_reorder_front` before they load
`$XDG_CONFIG_HOME/oh-my-devenv/env.sh`. It is the only PATH helper the overlay
should call:

```bash
path_reorder_front "$HOME/<preferred-tool>/bin" "$HOME/<fallback-tool>/bin"
```

The first argument ends up first in `PATH`. Empty and missing directories are
skipped quietly. Each moved directory appears exactly once, the remaining
entries keep their relative order, and repeating the call leaves `PATH`
unchanged. Directories are compared as literal strings, so paths containing
spaces or `*`, `?`, and `[` are safe. Zsh additionally keeps every `PATH` entry
unique through `typeset -U`.

## Optional Vendor Integrations

Vendor-specific shell integration stays in local overlays. The shared templates
do not detect or initialize JetBrains Toolbox.

To expose JetBrains Toolbox launchers, add the path for your platform to
`$XDG_CONFIG_HOME/oh-my-devenv/env.sh`:

```bash
# macOS:
toolbox_scripts="$HOME/Library/Application Support/JetBrains/Toolbox/scripts"
# Linux (use this assignment instead on Linux):
# toolbox_scripts="$HOME/.local/share/JetBrains/Toolbox/scripts"

if [[ -d "$toolbox_scripts" && ":$PATH:" != *":$toolbox_scripts:"* ]]; then
  export PATH="${PATH:+$PATH:}$toolbox_scripts"
fi
unset toolbox_scripts
```

This overlay is protected by the canonical overlay inventory and remains outside
chezmoi ownership.

## Automation Tokens

Replace `<agent-command>` with an installed command from the first column of
the [agent CLI manifest](../../bootstrap/manifests/ecosystem/agent-clis.txt).

On Unix, keep local automation tokens in `secrets.sh`. `omd overlay init secrets`
creates it with user-only permissions. If you copy the example by hand, run
`omd check` before adding tokens; if it reports a mode error, apply the
suggested repair and check again.
Interactive shells source it automatically. To start a tool with tokens in a non-interactive shell, source the file first.

```bash
source "$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh"
<agent-command>
```

On Windows, keep tokens in `secrets.local.ps1`. `omd overlay init powershell_secrets`
creates it with the same protected DACL as the commands in the example: access
for SYSTEM, Administrators, and the current user only. If you copy the example by hand,
follow the SID-based NTFS permission steps in [the PowerShell example](secrets.local.ps1.example)
before adding tokens. PowerShell loads the file before `profile.local.ps1` when the
console input and output are both unredirected. Startup warns and skips
secrets files that fail the file type or NTFS permission check. To use tokens
in a non-interactive session, dot-source the file before starting the tool.

```powershell
. "$HOME/.config/oh-my-devenv/powershell/secrets.local.ps1"
<agent-command>
```

## What Belongs Here vs. Upstream

These overlays exist specifically for values that **must not** be part of the
public baseline:

- Personal identity (your real name and email for git commits)
- Corporate or private hostnames, proxies, rewrites, and aliases that must not enter the public baseline
- Secrets (tokens, credentials) — even revoked ones
- Machine-local toggles that only make sense on one workstation

If you find yourself copy-pasting the same public, non-secret content into more
than a few local overlays, consider whether it belongs in the opinionated
baseline itself. Add it only when it matches the maintained design; do not add
a compatibility profile merely to accommodate alternatives.

## What Does **Not** Belong Here

- Anything with a real hostname, IP address, user handle, or token, even in a
  comment. The directory is committed to the repo and scanned by gitleaks.
- Any local overlay that replaces or edits `~/.ssh/config` itself. The baseline
  owns that top-level config; local host additions should stay in
  `~/.ssh/config.d/*.conf` fragments.
- The default machine-wide `[user]` block that the baseline already writes into
  `~/.gitconfig`. Keep that machine-wide fallback in the managed file; use the
  XDG Git overlay only for exceptions.
- Settings that should apply to every baseline installation. Define shared
  defaults in the managed configuration and use overlays for local exceptions.
