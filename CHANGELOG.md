# Changelog

All notable user-visible changes to this repository are documented here. The
format follows [Keep a Changelog 1.1](https://keepachangelog.com/en/1.1.0/); the
versioning and release policy lives in
[`docs/design/01-release-and-versioning.en.md`](docs/design/01-release-and-versioning.en.md).

## [Unreleased]

## [1.0.1] - 2027-01-02

Patch release with Arch Linux and apt package-installer fixes plus parallel Unix
and Windows test runners.

### Changed

- The Unix smoke runner supports listing phases, selecting individual phases,
  and running phases in parallel. Each phase uses a separate Bash process and
  temporary home.
- The Windows Pester runner, `Invoke-Tests.ps1`, supports `-Jobs <N>` to run
  test files in parallel with isolated environments.

### Fixed

- The apt installer rejects package tokens with leading `-` or invalid
  characters and passes `--` before the package names. On systems that use the
  apt package-manager branch, the `install-apt-packages.sh` hash reruns
  `run_onchange_` hook 20 once. The hash also reruns hook 22 once on supported
  apt desktop platforms when `desktopBaseline = true`. This change leaves the
  triggers for all other Unix and Windows `run_once_` and `run_onchange_` hooks
  intact.
- Added `libatomic` to `bootstrap/manifests/system/pacman-packages.txt` so
  `mise`-managed Node.js finds `libatomic.so.1` on Arch Linux after the GCC 16
  packaging split. On Arch-family systems, the updated manifest hash reruns
  `run_onchange_` hook 20 once; no other Unix or Windows `run_once_` or
  `run_onchange_` hook reruns because of this change.

## [1.0.0] - 2026-12-27

First stable release. Freezes the
[1.x public API](docs/design/01-release-and-versioning.en.md#1x-public-api) for
macOS, Ubuntu / Debian, Arch Linux, and native Windows.

### Changed

- The `go` stack defaults to `false` in interactive first-time init and in
  every preset in [`presets.tsv`](bootstrap/manifests/presets.tsv). Saved
  `stacks.go = true` selections carry forward. Commands that check the
  config template warn until `chezmoi init` regenerates the config. Follow the
  [rollout guide](docs/03-maintenance.md#release--rollout) to preserve hand-edited
  `[scriptEnv]` entries.
- Streamlined `README.md` and `README.zh.md` with expanded one-command
  installers, a first-run presets table, and a promoted Docker trial; clarified
  the bootstrap trust model in `.github/SECURITY.md`, Windows launch
  prerequisites, the `1.x` stack scope and versioning rules, and machine-local
  overlay guidance for extra language toolchains. Documented how to apply an
  exact reviewed checkout and clarified that the fork owner check covers raw
  GitHub installer URLs.

### Fixed

- Windows `omd check` and Hook 60 probe profile commands only for managed mise
  tools. Tools such as `rust` and `aqua:*` added through `config.local.toml` no
  longer cause command lookup failures. Checks still honor local version
  overrides for managed tools and detect missing installs for all configured
  tools.

On the next Windows apply, the `mise.ps1` hash reruns `run_onchange_` hooks 30,
40, and 50 once. Neither `.chezmoi.toml.tmpl` nor `presets.tsv` is an input to
`run_once_` or `run_onchange_` hooks, so with unchanged saved choices Windows
`run_once_` hook 10 and `run_onchange_` hooks 20, 22, and 51 do not rerun, and
no Unix `run_once_` or `run_onchange_` hook gains a new input or reruns because
of this release. Hooks 00, 55, and 60 still run on every apply, along with hook
15 on Windows.

## [0.21.0] - 2026-12-26

### Added

- `README.md` and `README.zh.md` provide single-line Unix and Windows bootstrap
  commands that download `bootstrap/install.sh` or `bootstrap/install.ps1` to a
  unique temporary file, plus a disposable `ubuntu:26.04` Docker trial using
  `--preset minimal`.
- `.github/SECURITY.md` documents the bootstrap trust model and upstream
  install scripts. The [maintenance guide](docs/03-maintenance.md#upgrade-checklist)
  adds an upgrade checklist, and the [mise reference](docs/02-reference.md#mise)
  documents enabling GitHub attestation verification persistently in
  `config.local.toml`.

### Changed

- The `agents` stack defaults to `false` in interactive first-time init and in
  every preset in [`presets.tsv`](bootstrap/manifests/presets.tsv). Saved
  `agents = true` selections carry forward. Commands that check the config
  template warn each time that it changed. Apply continues with the saved settings.
  `chezmoi init` clears the warning, regenerates the config, and drops hand-edited
  `[scriptEnv]` entries.
- `bootstrap/install.ps1` installs PowerShell 7.6 or later via WinGet when
  needed and continues under `pwsh` when started from older Windows PowerShell.
  Run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File bootstrap\install.ps1`.
  The policy setting applies to the installer process and its child processes.
  Group Policy takes precedence. If it blocks scripts, contact your device
  administrator. A reviewed browser-downloaded archive may need `Unblock-File`
  before extraction. Use `-DryRun` to preview the PowerShell installation.

### Fixed

- Bootstrap documentation, the demo Dockerfile, and CI use explicit
  `https://get.chezmoi.io` URLs.
- The Unix installer treats the macOS `/usr/bin/git` shim as missing when
  Xcode Command Line Tools are absent. It reports a Git startup failure
  separately from an invalid branch name. Both installers reject branch names
  such as `HEAD` and names that start with `/` before they invoke Git.
- The direct Windows JSON checker exits with status 1 and no report when it
  cannot establish the stack and desktop selection. This includes invalid saved
  selection data or an unavailable chezmoi executable. An unknown explicitly
  selected stack exits with usage status 2 on both platforms. An invalid stack
  inventory exits with status 1 and no JSON report. Windows JSON reports put
  `schemaVersion` first.
- Windows uninstall resolves the user Path registry and ownership record using
  the selected chezmoi config's `[scriptEnv]` over the process environment, as
  Hook 15 and `omd check` do. Uninstall stops if the configuration is missing.
  Restore the config used for apply and retry.
- On Unix, `omd where`, `omd restore`, and uninstall reject a relative
  `XDG_STATE_HOME` and paths with `..` segments. This includes uninstall
  preview and `--confirm --no-backup`. Set `XDG_STATE_HOME` to an absolute path
  without `..` segments; if the selected chezmoi configuration sets it in
  `[scriptEnv]`, correct it there, otherwise export the corrected value in your
  shell.
- Unix JSON checks name the Oh My Zsh installer to run after moving a
  conflicting directory aside. The direct Unix uninstaller returns usage
  status 2 for an unknown argument.
- Overlay setup points Git hook registration to the local Git config. Windows
  overlay initialization matches filename suffixes case-sensitively.

The next Unix apply reruns `run_once_` hook 10 once because its body changed.
If managed files already exist, the hook creates one extra first-run backup
directory. The hook stops before writing that backup if `XDG_STATE_HOME` is
relative or contains a `..` segment. Set `XDG_STATE_HOME` to an absolute path
without `..` segments. If the selected chezmoi configuration sets it in
`[scriptEnv]`, correct it there. Otherwise, export the corrected value in your
shell. Retry apply.

No Unix or Windows `run_onchange_` hook gains a new input or reruns because
of these changes. Windows `run_once_` hook 10 does not rerun.

## [0.20.2] - 2026-12-24

### Changed

- The [maintenance guide](docs/03-maintenance.md#dependencies) and the
  optional-stacks design name `omd check` as the place to see installed agent
  CLI versions. They no longer refer to a separate AI tool maintenance
  workflow that the repository does not provide.
- In PowerShell 7 on Windows, with PSReadLine loaded, Ctrl+E moves to the end of
  the line or accepts an inline suggestion at the end of the input.

### Fixed

- Windows hook 22 logs the start of font installation and reports the affected
  file and recovery steps when replacement fails due to a lock or access denial.
- On Windows, Oh My Posh must set fresh session and theme values each time the
  managed PowerShell 7 profile initializes it. If only `POSH_CONFIG` is missing,
  the startup warning directs you to `omd check`. If a different theme loads,
  the profile check reports the expected and actual paths. When the theme marker
  is missing, the profile check can report the init executable and its observed
  version. It explains the `POSH_CONFIG` requirement introduced in v29.22.1 and
  gives PATH shadowing and WinGet upgrade guidance.

On the next Windows apply, the `desktop.ps1` hash reruns `run_onchange_` hook 22
once when the desktop baseline is enabled. No other Windows or Unix `run_once_`
or `run_onchange_` hook gains a new input or reruns because of these changes.

## [0.20.1] - 2026-12-23

### Changed

- CI runs `smoke-tests-macos` on a hosted Intel runner.
- CI runs `apply-macos` on `main`, weekly, and manual runs, but not on pull
  requests. Pull requests no longer wait for a hosted Apple Silicon runner.
  For changes to macOS installation behavior, [run CI manually](CONTRIBUTING.md#local-validation)
  and record a passing `apply-macos` result at the reviewed SHA before merging.
- CI reuses the Go build cache in the Windows apply jobs, except in the weekly
  run.
- CI runs the PowerShell lint and Pester tests in `unit-tests-windows`, in
  parallel with the fixture round trip in `smoke-tests-windows`.
- Check the GitHub Actions workflow with actionlint and zizmor in pre-commit
  and Linux CI. Pin each action to a commit SHA.
- [Dependabot](.github/dependabot.yml) now uses a 7-day cooldown for
  `github-actions` version updates.
- Pull requests that change only allowlisted prose run documentation checks
  without the Unix and Windows smoke and apply jobs.

### Fixed

- On Windows, the PowerShell profile reports the system error if it cannot
  start an `.exe` initialization tool. If the tool succeeds, the profile trims
  stderr and warns if any text remains. If Oh My Posh
  initialization fails, the profile restores the previous prompt and Oh My Posh
  session and theme settings, warns, and continues. The profile check reports
  that the managed theme did not load and includes the startup warning.

No Unix or Windows `run_once_` or `run_onchange_` hook gains a new input or
reruns because of these changes.

## [0.20.0] - 2026-12-22

### Added

- Interactive Bash and Zsh load the direnv hook when the command is available.
  In PowerShell with PSReadLine loaded, Up and Down search history by prefix.
- `omd overlay list` and `omd overlay init` suggest available shell and secrets
  counterparts on the current platform. The list adds a hint to the state
  column only for unavailable slots with a counterpart.
- Windows Hook 60 identifies PowerShell 7 (`pwsh`) and explains how to select
  it when Windows Terminal opens Windows PowerShell 5.1.

### Changed

- **Breaking change.** Windows check reports replace `ecosystem.tools` with
  `ecosystem.go` and `ecosystem.uv`. Update consumers to handle each tool
  group and its skip status independently.
- Windows `omd check --format json` now reports `chezmoi apply` repairs for
  missing profiles or managed lines (`shell.profile`) and user Path entries
  (`shell.path`) at Hook 15 targets, honoring configured `scriptEnv` overrides.
  Missing managed SSH configs and enabled Windows Terminal fragments normally
  report the apply repair under `managed.files`; if detected later, the
  respective checks report it under `system.ssh` and `desktop.assets`. Invalid
  Windows Terminal fragments report it under `desktop.assets`.
- On the next Windows apply, the backup and ecosystem helper hashes rerun
  `run_onchange_` hook 50 once, and the backup helper hash reruns
  `run_onchange_` hook 22 once when the desktop baseline is enabled. Windows
  `run_once_` hook 10 and `run_onchange_` hooks 20, 30, 40, and 51 do not
  rerun; hooks 15 and 60 still run on every Windows apply. No Unix `run_once_`
  or `run_onchange_` hook gains a new input or reruns because of these changes.

### Fixed

- The Windows checker uses temporary persistent state for `chezmoi data` so
  Hook 60 can compare saved and effective selections during apply. Apply
  repairs preserve explicit stack and desktop selections. Empty or failed
  managed file listings and conflicting entries no longer suggest applying.
  Windows JSON reports now include the Go or uv installer command for
  repairable tool failures; both formats omit it for invalid or unreadable
  inventories and PATH shadowing.
- On Unix, mise and Ghostty checks withhold apply repairs for links and
  other non-regular entries. Inspect conflicting entries and move them aside
  before applying.
- Windows uninstall checks parents from the drive root for reparse points when
  collecting managed files and before deleting managed files or PowerShell
  completions. Before removing the managed profile line, it backs up the
  profile under its resolved path and verifies that the path still resolves to
  the same file location. Use a non-linked destination tree. Profile setup,
  checks, and uninstall reject shared paths, profile links to user-owned
  overlays, links from Windows or shared overlays to the profile, regular-file
  profile ancestors, and linked or non-directory parent directories of Windows
  or shared user-owned overlays. Select a separate PowerShell profile or
  restore regular directories before applying.
- New Windows backup runs restrict access to the current user before copying.
  Profile setup publishes a snapshot only after the copy passes verification.
  Existing backups retain their permissions.
- Unix `omd restore` rejects relative paths and `..` components in
  `XDG_STATE_HOME` and checks backup-directory parents at or below either
  spelling of `$HOME` (logical or physical) after normalizing repeated slashes
  and `.` segments. Use an absolute path and restore any linked ancestors of
  the backup directory under `$HOME` to regular directories before retrying.

## [0.19.0] - 2026-12-21

### Added

- Unix `omd check` now checks the presence and type of expected regular files
  under `managed.files`. It excludes managed symlinks and files rendered for
  removal. On Unix, a missing file, symbolic link, or other non-regular entry
  at an expected file path fails the check. Conflicting non-regular targets in
  `managed.files` and `managed.omd` report `repair: null` and require moving
  the entry aside before applying. When explicit desktop or stack overrides
  passed to `check.sh` differ from saved configuration, apply-based repairs
  include `--override-data` with the effective selection.
- Install shfmt for the current user on native Windows through WinGet.
- Check Bash and POSIX shell formatting in pre-commit and Linux CI using the
  repository's `.editorconfig`.
- Document the `1.x` public API, SemVer bump rules, and release procedure in
  [`docs/design/01-release-and-versioning.en.md`](docs/design/01-release-and-versioning.en.md).

### Fixed

- Unix uninstall writes private `0600` archives inside a `0700` timestamp
  directory. When creating a backup, it rejects relative `XDG_STATE_HOME`
  paths and paths with a `..` component, and stops before removal if the
  backup base or a parent at or below `$HOME` is linked. Use an absolute
  `XDG_STATE_HOME` without `..` segments and restore a real directory before
  retrying. If the timestamp is occupied, retry later. Check permissions on
  earlier archives separately.
- Unix and Windows hook 10 publish first-run snapshots only after all copies
  succeed. New snapshot directories grant access only to the owner with
  mode `0700` on Unix or a protected current-user ACL on Windows.
  Restore ignores incomplete staging directories.
- Unix `omd where` and `omd restore` work with an invalid `bootstrap.env`.
  The checker reports an `overlay.audit` error for that file. A relative
  `XDG_DATA_HOME` now produces one `config.xdg` warning in JSON and one
  diagnostic on stderr.
- PowerShell skips local secrets and profile overlays under linked parents.
  Restore real directories. A standard profile overlay may still link to a
  regular file. Windows uninstall honors `OH_MY_DEVENV_WINDOWS_PROFILE_PATH`.
  The installer now names `-Preset` in its existing-config error.

The next Unix apply reruns `run_once_` hook 10 once; existing managed files
produce an extra first-run backup directory. Because shared Unix bootstrap
files changed, Unix `run_onchange_` hooks 20, 25, 30, 40, and 50 rerun once,
plus hook 22 when the desktop baseline is enabled and hook 51 when the `agents`
stack is enabled. On Unix platforms without desktop support, hook 22 only
warns. On native Windows, the next apply reruns `run_onchange_` hook 20 (for
the updated WinGet manifest), hook 50, and hook 22 when the desktop baseline
is enabled; Windows `run_once_` hook 10 and `run_onchange_` hooks 30, 40, and
51 do not rerun.

## [0.18.5] - 2026-12-20

### Fixed

- Bash and Zsh warn and skip shell overlays with linked parents or unreadable
  files. Use a regular, non-linked `secrets.sh` with mode `0600`. On macOS,
  `omd check` and `omd overlay list` now flag special permission bits on
  `secrets.sh`, including mode `1600`. Other shell overlays can still link to
  readable regular files.
- Unix uninstall stops before backup or removal if a removal candidate under
  `$HOME` has a linked parent at or below `$HOME`. Restore a real directory
  before retrying.
- Unix first-run backups reject linked backup directories and existing
  snapshot names. Retry if another snapshot already uses the same timestamp.
- Windows first-run, profile, and pre-uninstall backups reject a linked
  backup root or ancestor. Move the link aside and restore a real directory.
- The Linux font installer rejects a linked font directory or ownership
  marker. Inspect the link and move it aside before retrying.
- Unix completion management accepts a second-line ownership marker only
  after a `#compdef` directive. Checks reject unowned files, links, and empty
  completion bodies. Move conflicting files aside and run `chezmoi apply`.
- Windows bootstrap rejects linked parents before reading `bootstrap.env`.
  Move the link aside and restore a real directory.
- The Windows checker verifies the selected files from `chezmoi managed`.
  It fails if the list is empty or a required file is missing.
- Windows apply and uninstall reject empty or duplicate entries in the user
  `Path` record before changing it or the registry. Back up the record and
  keep only unique, fully qualified paths that the baseline added.
- Direct Unix bootstrap installers, `uninstall.sh`, and `omd where` reject
  unsupported `XDG_CONFIG_HOME` values. Unset it or set it to `$HOME/.config`.
- Go tool installation and checks validate each complete pinned entry on both
  platforms. Oh My Zsh installation validates all plugin rows before Git runs.
  The Zsh template also rejects rows with more or fewer than two fields.
- Both uninstallers limit inventory retries to a single selection error for
  `desktopBaseline` or a stack in the current inventory.
- The Linux and Windows font readers require a quoted family and reject
  duplicate PostScript names.

The next apply reruns Unix hook 10 once because its body changed. If managed
files already exist, it creates one extra first-run backup directory. If the
backup root or an ancestor under `$HOME` is a link, the hook stops before
writing the backup. Move the link aside and restore a real directory before
retrying.

The shared bootstrap helpers changed on both platforms. The next apply reruns
`run_onchange_` hooks 20, 30, 40, and 50 on Unix and Windows, hook 22 when
the desktop baseline is enabled, and hook 51 when the agent stack is enabled.
Unix also reruns hook 25 for the Oh My Zsh manifest and installer.

## [0.18.4] - 2026-12-19

### Fixed

- On Linux, `require_sudo` now runs `sudo -n true` and skips `sudo -v` when it
  succeeds, instead of calling `sudo -v` unconditionally. This avoids
  unnecessary prompts and non-interactive SSH failures when `sudo -n true`
  already passes, such as on hosts with both `NOPASSWD: ALL` and a
  password-gated sudo rule. Because `common.sh` changed, enabled Unix
  `run_onchange_` hooks rerun once on the next apply.

## [0.18.3] - 2026-12-17

### Fixed

- On Windows, `omd uninstall --no-backup` now reports directly that
  `--no-backup` is unsupported without first asking for `--confirm`. Windows
  `omd --help` and `omd help uninstall` omit `[--no-backup]`.

## [0.18.2] - 2026-12-16

### Fixed

- On Unix and Windows, `omd check --format json` leaves stderr empty on clean
  checks. JSON mode sends warnings and failures to stderr. Run `omd check`
  for the full progress transcript. The next apply on Windows reruns the agent
  CLI hook when the agents stack is enabled.

## [0.18.1] - 2026-12-15

### Fixed

- On Unix and Windows, `omd check` and `omd overlay list` accept symlinks to
  readable regular files for user-owned `standard` overlays other than
  `bootstrap.env`. Both commands reject symlinks for `secret` overlays,
  `bootstrap.env`, and overlay parent directories. Overlay init and import
  reject linked destinations. Restore and uninstall protect all overlay paths,
  including symlinks.
- Unix bootstrap checks the parent directories before reading `bootstrap.env`.

## [0.18.0] - 2026-12-15

### Changed

- **Behavior change.** `omd update` now pulls and applies with the saved
  chezmoi config on Unix and Windows. It preserves hand-written settings.
  A missing or invalid required boolean makes the command exit nonzero after
  the pull and before hooks or managed writes. Automation must handle that
  exit and follow the [recovery steps](docs/03-maintenance.md#release--rollout).
  Guard and checker messages now recommend `chezmoi edit-config` first.
  For the first upgrade to this version, run plain `chezmoi update` once with
  the same source and config. The old dispatcher still passes `--init` and
  can discard local settings while fetching this change.

## [0.17.0] - 2026-12-14

### Added

- Run `omd check --format json` on Unix and Windows for a versioned environment
  check report with stable IDs, statuses, and repair commands where available.
- Run `omd doctor` to print the source-only `devenv-doctor` skill on Unix and
  Windows. It guides agents through diagnosis and review of proposed repairs.

### Changed

- The [restore guide](docs/03-maintenance.md#restore-first-run-backups) now
  explains how the next `chezmoi apply` backs up and replaces restored
  managed files after a confirmed uninstall.
- `omd check` applies the selected chezmoi configuration's `[scriptEnv]` like
  Hook 60. On Windows it checks the configured destination and prints a
  targeted init command if the saved selection is invalid. The text check
  remains the default.
- On Unix the checker reports a missing managed mise config before inspecting
  the configured toolchain.
- The shared Windows helper hash changes. Hooks 20, 22, 30, 40, 50, and 51
  rerun once on the next apply when their respective features are enabled.
- Shared Unix tool lookup changes the hashes for Hooks 20, 22, 25, 30, 40,
  50, and 51. These hooks rerun once on the next apply when their respective
  features are enabled.

### Fixed

- Preserve single-argument Windows `omd` commands such as `omd where`.

## [0.16.0] - 2026-12-14

### Added

- `DOTFILES_GITHUB_BASE_URL` selects a mirror for new Oh My Zsh core and
  plugin clones and Maple Mono release downloads. Exact asset overrides take
  precedence. Use `--repo` or `-Repo` to select the first checkout.
- Windows accepts `DOTFILES_MAPLE_MONO_URL` for the pinned Maple Mono archive.
  The archive still needs to match the manifest's SHA-256 digest.
- Preview and import [non-secret overlay packs](docs/local-overlay-examples/README.md#import-an-overlay-pack)
  from a directory or HTTPS Git with `omd overlay import` on Unix and Windows.
  Review executable configuration before applying. Remote apply requires the
  previewed HEAD SHA. Existing files stay in place. Remote imports forward
  the documented proxy and CA environment variables.
- Mark each local overlay as `standard` or `secret` in the required sixth
  inventory column. Update custom inventories before applying. The new
  inventory and Unix parser change the shared bootstrap hash. Selected Unix
  Hooks 20, 22, 25, 30, 40, 50, and 51 rerun once on the next apply.
- Add a [forking guide](docs/forking.md) and a smoke check for stale GitHub
  repository owners.

### Changed

- `bootstrap.env` is data-only on Unix and Windows. Use the keys in
  `bootstrap/manifests/bootstrap-env.tsv`. File values override process values.
  Migrate existing files manually before applying. For example, change
  `export GOPROXY='https://proxy.example.invalid:8443,direct'` to
  `GOPROXY=https://proxy.example.invalid:8443,direct`. HTTPS URLs accept
  decimal ports from 1 to 65535. Go proxy lists accept HTTPS URLs, `direct`,
  and `off` separated by commas or pipes. Move shell logic and unsupported
  variables out of the file.
- If `bootstrap.env` previously set `XDG_STATE_HOME`, keep the original
  value in the invoking environment or the chezmoi `[scriptEnv]` table for
  hooks. On Unix, `omd uninstall` uses the configured `[scriptEnv]` value
  when set. For direct `uninstall.sh`, export the original value before
  preview and removal so the script finds the original backup root.
- Both entry installers use `chezmoi apply` with an existing config. Presets
  still require first-time init. Manual `chezmoi init` drops hand-added
  `[scriptEnv]` entries.
- On the next apply, Unix Hooks 20, 22, 25, 30, 40, 50, and 51 and Windows
  Hooks 22 and 50 rerun once where applicable because their source hashes change.
  Editing the local `bootstrap.env` alone does not rerun successful hooks.

### Fixed

- Reject symlinks and other non-regular `bootstrap.env` entries before loading
  them. Move the entry aside before retrying.
- On Unix, reject invalid UTF-8 anywhere in `bootstrap.env`, including in
  comments. Save the file as UTF-8 or move it aside before retrying.

## [0.15.0] - 2026-12-14

### Added

- Add `omd restore [<timestamp>] [--apply]` on Unix and Windows. Preview
  first-run snapshots and restore missing files while preserving conflicts
  and local overlays. Confirmed uninstall prints a recovery command that
  runs from the retained checkout after it removes the launchers.
- Deploy the `omd` command on macOS, Linux, and native Windows. Use it to
  inspect the active checkout and backups, update, check the environment,
  create local overlays, or preview and confirm baseline removal. Run
  `chezmoi update --init` to get the command on an existing installation.
- Provide native GitHub CLI completions and enable native Codex completions
  with the agent stack. Check agent launcher versions and report optional
  secrets overlay presence. Sign in from the agent's first launch.
- Add the Windows `secrets.local.ps1` overlay for interactive PowerShell.
  Startup checks the overlay type and NTFS permissions before loading it.
  Environment checks audit platform-specific overlays for unsafe file types
  and secrets permissions. Unresolved placeholders produce path and line
  warnings.
- Add Unix and Windows bootstrap entry points and first-init presets. The
  preset table supplies desktop and stack answers without saving a preset key.
  Existing chezmoi configurations must be changed with `chezmoi edit-config`.
  The Windows installer preserves session PATH entries when it adds paths for
  newly installed prerequisites. Windows presets also support an empty stack
  inventory.
- Print repair commands from the same installer and manifest paths used by the
  Unix and Windows environment checkers. Unix prints each command once in a
  numbered summary. Both checkers leave repair execution to the operator.
- Install GitHub CLI and zoxide on Linux, zoxide on macOS, bat and fd on
  Windows, and nano on Linux. Interactive Unix shells initialize zoxide when
  available. The system manifest changes rerun Hook 20 once on each platform.
- Document unattended initialization for a minimal server and exercise its
  public prompt options in smoke tests and an Ubuntu apply round trip.
- Check for OpenSSH and the architecture-matched Microsoft Visual C++ 2015+
  Redistributable before Windows apply writes managed files. Enable the Windows
  OpenSSH Client or put an existing `ssh` on PATH. Ask the device administrator
  to install or repair the redistributable at machine scope if Hook 00 cannot
  load it. Ensure the native `pwsh` that matches the Windows architecture is
  first on PATH when you run chezmoi.

### Fixed

- Make `omd where` report the first-run backup root from the selected
  chezmoi configuration on Unix and Windows. Unix `omd uninstall` also
  uses the configured state directory. If a launcher cannot find its
  managed environment helper, it prints the path and asks you to run
  `chezmoi apply`.

### Removed

- Remove OrbStack from the macOS desktop baseline in
  `bootstrap/manifests/desktop/Brewfile`. Existing installations remain in place.
  This Brewfile change reruns Hook 22 once on macOS machines with the desktop
  baseline selected.

### Changed

- Add a required platform column to the local overlay inventory. Updating
  `local-overlays.tsv` and `local-overlays.sh` changes the shared bootstrap
  hashes. The affected Unix change-triggered hooks rerun once on the next
  apply when their selections apply.
- Use the SSH agent default identity selection. Set `IdentityFile` and
  `IdentitiesOnly yes` per host in local SSH drop-ins when needed. Disable
  agent forwarding by default, set a three-probe server keepalive limit, and
  use `~/.ssh/cm-%C` for Unix connection multiplexing. The Zsh `z` command
  now comes from zoxide instead of the oh-my-zsh `z` plugin.
- Skip installed Go tools whose package path, pinned module version, Go
  toolchain version, and target architecture match. Unix also checks the
  target OS. Windows checks the required Delve build tag on ARM64.
  This update reruns hook 50 once on Windows and on Unix with Go enabled.
  On Unix, it also reruns hook 51 when both Go and agents are enabled.

## [0.14.0] - 2026-12-13

### Added

- Add the `stable` release branch, fast-forwarded to each tagged release.
  Quick Start recommends `--branch stable`; `main` remains the edge branch.
- Show the source checkout's Git revision in the interactive apply banner when
  available and space permits. Updating `bootstrap/windows/common.ps1` changes
  its hash, so existing Windows machines rerun hooks that hash it once on the
  next apply.
- Check the minimum Git version before apply writes managed files and during
  environment checks. Install Git at or above the
  [required version](bootstrap/manifests/git-min-version.txt) and ensure it is on
  PATH before applying the configuration.

### Changed

- Update the pinned Maple Mono NF CN desktop font archive for Linux and native
  Windows from `7.9` to `8.0-beta.4` (adds decorator/symbol glyphs needed by
  Claude Code and updates Nerd Font to 3.5.0). On native Windows, close
  applications using `Maple Mono NF CN` before running `chezmoi apply` if the
  previous version is still installed so the font files can be replaced. macOS
  continues to install `font-maple-mono-nf-cn` via Homebrew cask.
- Require an explicit Boolean `desktopBaseline` choice. Run `chezmoi init`
  if the saved choice is missing or invalid.
- Trim the Git author name and email address during `chezmoi init` and when
  rendering the managed Git configuration. Apply requires both saved fields
  to be non-blank strings. Use `chezmoi edit-config` to correct `data.name`
  or `data.email`.

### Fixed

- Run the Hook 20 and Hook 22 apt and pacman package installers directly
  when applying as root without `sudo`. Have supported Git, `curl`, and
  `chezmoi` available before apply. The installer changes rerun Hook 20 once
  on existing apt and pacman systems. They also rerun Hook 22 where the Linux
  desktop installer uses those scripts. macOS and Windows Hook 20 hashes are
  unchanged.
- Resolve the Git overlay setup examples from the chezmoi source directory.
  The setup stops when either source is missing or either target exists.
  Merge the examples into existing local files manually.
- Resolve the Unix uninstall script from the chezmoi source directory in the
  reference guide.
- Keep Unix first-run backups in place during uninstall, including with
  `--confirm --no-backup`.
- Allow both uninstallers to enumerate managed targets from the current
  repository inventory when a missing or invalid saved selection blocks
  `chezmoi managed`.
- Keep an owned Windows `%USERPROFILE%\.local\bin` entry on the user `Path`
  while the directory is non-empty. Pass `-RemoveNonEmptyBinPath` to remove
  the entry.
- The uninstall fixes leave `common.sh` and `common.ps1` untouched, preserving
  the hashes used by hooks that depend on these files.

## [0.13.0] - 2026-12-09

### Changed

- Update the Go toolchain and tools within the 1.27 line: Go to `1.27.4`
  (including the 1.27.2–1.27.4 security fixes), `golangci-lint` to `v2.15.0`,
  and `gopls` to `v0.24.0` (LSP 3.18, Go assembly hover and navigation, and the
  experimental `memoryLimit` setting). `gopls` now limits semantic tokens to the
  types and modifiers advertised by the client. Delve remains on `v1.27.2`.
- Move Python from the security-only 3.13 branch to bugfix-supported `3.14.10`
  (including the October 2026 security updates) and update `pre-commit` to
  `4.7.0` (fixes a `language: node` hook regression introduced in 4.6.1;
  requires Python 3.11 or later). NumPy, SciPy, pandas, and PyYAML `6.0.4` ship
  regular `cp314` wheels across all baseline targets. TensorFlow `2.22.0` and
  PyTorch `2.15.0` publish regular `cp314` wheels for macOS ARM64, Linux
  x64/ARM64, and Windows x64, but not for macOS x64 or Windows ARM64.
  TensorFlow's `h5py` dependency still lacks a matching `cp314` wheel within its
  declared range (`>=3.11.0,<3.15.0`), so verify scientific project dependencies
  separately before upgrading those projects.
- Update `uv` from `0.11.33` to `0.13.13` across the 0.12 and 0.13 release
  lines. Upstream changes include: `uv init` defines a build system by default
  (0.12.0), `uv run` discovers projects relative to the script path (0.12.0),
  dependency resolution now permits pre-releases when no compatible stable
  candidate exists (0.12.0), unpinned Python downloads default to Python 3.15
  while `uv` still uses compatible installed interpreters (0.13.0), native
  Python is preferred on Windows ARM64 (0.13.0), and cache entry formats
  changed so `uv` may re-download or rebuild cached dependencies after the
  upgrade (0.13.0). The baseline's `install-uv-tools` hooks still pass
  `--python` with the global mise-selected Python.
- Move Node.js (in the `node` stack) from Maintenance LTS `24.21.0` to Active
  LTS `26.15.0` (`Lithium`), including the December 9, 2026 security fixes
  (`CVE-2026-143941`, `CVE-2026-143942`, `CVE-2026-143943`, `CVE-2026-143948`,
  twelve Medium-severity fixes, one Low-severity fix, and updated OpenSSL 3.5.10,
  `llhttp` 9.5.0, `undici` 8.14.1, and `zstd` 1.6.0). Major upstream changes
  across Node.js 25 and 26 include: Corepack is no longer distributed with
  Node.js (25.0.0), `SlowBuffer`, `fs.F_OK`/`R_OK`/`W_OK`/`X_OK`, and
  `fs.rmdir` `recursive` are removed (25.0.0), official Linux binaries require
  the `libatomic` runtime (25.0.0; normally supplied by the baseline's existing
  system packages), the `Temporal` API is enabled by default (26.0.0),
  `--experimental-transform-types`, legacy `_stream_*` modules, and
  `writeHeader()` are removed (26.0.0), and native addons tied to the Node.js
  module ABI (137 -> 147) need a compatible binary or a rebuild while Node-API
  addons can remain ABI-compatible across major versions. On the next
  successful `chezmoi apply` with the `node` stack enabled, hook 40 reruns on
  Unix and Windows to sync Node.js `26.15.0` (hook 50's ecosystem hash excludes
  `node`, so a Node-only change does not trigger hook 50).
- Refresh the README demo (`docs/assets/demo.gif`) to show the updated runtime
  versions.
- Update `ruff` (in the `python-tools` stack) from `0.15.22` to `0.17.6` across
  the 0.16 and 0.17 release lines. Breaking upstream changes include: default
  enabled lint rules expanded from 59 to 413 while removing 18 opinionated `E`
  and `F` rules from the default set (0.16.0), Python code block formatting in
  Markdown files enabled by default (0.16.0), default `target-version` changed
  from Python 3.10 to 3.11 and unconfigured syntax-check default moved from 3.14
  to 3.15 (0.17.0), `ruff-lsp` support removed (0.17.0), and default rule
  updates plus trailing pragma comment line-length handling changes (0.17.0).
  The macOS and Windows release executables are code-signed (0.17.0). On the
  next successful `chezmoi apply` with the `python-tools` stack enabled, hook
  50 reruns on Unix and Windows to update `ruff` to `0.17.6`.
- Update `usage` from `6.12.0` to `7.5.0`, picking up the v7.4.1 PowerShell
  subcommand completion fix
  ([jdx/usage#1672](https://github.com/jdx/usage/pull/1672)) and v7.5.0
  completion performance improvements. `usage` 7.0.0 removed `usage generate
  fig` and stopped reading `Cargo.toml` in Rust derive macros. The PowerShell
  fix is in generated completion scripts: regenerate scripts previously produced
  by an affected `usage` generator. The standalone `usage` upgrade does not
  itself update `mise`'s embedded generator.
- On the next successful `chezmoi apply`, hooks 40 and 50 rerun on Unix and
  Windows. Hook 40 syncs the selected mise tools. Hook 50 installs or updates
  selected uv tools, including `pre-commit` 4.7.0, and rebuilds environments
  that do not match the global mise-selected Python (3.14.10 by default). With
  the Go stack enabled, hook 50 reinstalls the Go tools using the global
  mise-selected Go (1.27.4 by default). Hook 55 continues to run on every apply
  and updates managed completions when a generator's output changes.

## [0.12.1] - 2026-12-06

### Fixed

- Windows PowerShell can reuse the mise activation script when `MISE_INSTALLS_DIR`,
  `MISE_BASH_PATH`, or the GitHub attestation settings are set. Changing or
  clearing a supported `MISE_*` variable refreshes the cached script.

## [0.12.0] - 2026-12-06

### Changed

- Set `diff.algorithm = histogram`, `fetch.prune = true`, and
  `merge.conflictstyle = zdiff3` in the managed `~/.gitconfig` on all platforms.
  The `zdiff3` default requires Git 2.35 or newer (satisfied by Ubuntu 24.04+,
  Debian 12+, Arch Linux, current macOS Homebrew, and Windows WinGet); older Git
  releases are unsupported because commands such as `git checkout` can reject
  `zdiff3` before reaching later includes. On Git 2.35 or newer, the
  [local Git include](docs/local-overlay-examples/README.md#git-configuration-and-hooks)
  can override all three defaults.
- Interactive PowerShell starts faster on Windows. It loads each managed
  command's completion script on the first Tab for that command.
- Interactive Windows PowerShell sessions and prompt probes reuse mise and zoxide
  init scripts when their inputs match. Each load runs Oh My Posh init synchronously.
  Redirected script hosts run mise and zoxide directly and skip Oh My Posh.
  The environment check and uninstall accept an absent cache. They stop on unsafe
  cache directories and unowned, damaged, or non-file `*.ps1` entries. Move the
  reported item aside and retry. During startup, the profile warns and uses the
  native generator for the affected tool. Uninstall backs up owned entries before removal.

### Fixed

- In interactive PowerShell sessions on Windows, `[Environment]::CurrentDirectory`
  now follows the current `FileSystem` location via `LocationChangedAction`. Tools
  and APIs that read the Win32 process working directory directly (such as
  `herdr-core`, .NET APIs with relative paths, and in-process launches that omit
  an explicit working directory) now observe the active PowerShell directory
  instead of the shell's startup directory.

## [0.11.0] - 2026-12-05

### Changed

- **Breaking change.** The `agents` stack replaces the legacy Herdr TUI
  (`herdr`) with `herdr-core` (`always`) followed by `herdr-app` (`desktop`).
  The GUI requires both `stacks.agents = true` and a supported desktop baseline.
  Hook 51 and the checker report an architecture skip for each selected Herdr
  tool on Windows ARM64 and for the GUI on Intel Macs. Intel Macs still get the
  core. Apple Silicon supports the GUI, including under Rosetta.
- `agent-clis.txt` now requires four tab-separated fields per row in this order:
  command, Unix HTTPS installer URL, Windows HTTPS installer URL, and scope
  (`always` or `desktop`). Update any direct repair calls. Pass `true` or
  `false` after the manifest path to `install-agent-clis.sh`. In PowerShell,
  pass `-ManifestPath '<manifest>'` and `-IncludeDesktop:$true` or
  `-IncludeDesktop:$false` to `install-agent-clis.ps1`.
- When reading saved choices, `check.sh` and `check.ps1` now reject a missing
  or non-boolean `desktopBaseline`. `.chezmoiignore` and templates that read
  `desktopBaseline` now use a shared `desktop-baseline` partial that rejects a
  present non-boolean value before managed writes or hooks run, regardless of
  `stacks.agents`. An omitted key renders desktop selection off so
  `chezmoi managed` can still list targets. For an invalid config, run
  `chezmoi init` and save a boolean choice.
- **Upgrade from a configured v0.10.0 machine.** Run the usual `chezmoi update`.
  The prompt keys stay the same, so this migration needs no `chezmoi init`.
  With the same settings, Unix machines do not retrigger hooks 10–50; of the
  change-triggered Unix hooks, this migration reruns only hook 51 when
  `stacks.agents = true`. On Windows, updating `bootstrap/windows/common.ps1`
  retriggers change-triggered hooks 20, 30, 40, and 50, plus hook 22 when
  `desktopBaseline = true` and hook 51 when `stacks.agents = true`. After those
  hooks succeed, later applies with identical inputs skip them. Every-apply
  hooks keep their usual cadence. Existing TUI installations and worktrees stay
  in place.

#### Manual removal of the legacy Herdr TUI

1. On Unix, run `type -a herdr`. On Windows, run
   `Get-Command -All -CommandType Application herdr`. Identify which installer
   owns each path. Before you remove a copy, identify the local TUI servers
   started by that installation and finish work in those sessions. If multiple
   copies share a TUI configuration, verify which executable started each
   affected server. From a terminal outside the TUI, invoke the verified
   `herdr` executable by its full path using the same user and TUI config
   location as the server. Use `herdr session list` to identify standard
   sessions. To stop the standard default session if it is running and
   affected, run `herdr --session default server stop`. For an affected
   standard named session, run `herdr session stop <name>`. Before and after
   stopping a standard session, check `herdr --session <name> status server`
   (with `default` for the standard default session) and read the reported
   socket and server state. For a server started with a custom
   `HERDR_SOCKET_PATH`, use the verified socket of that server. On Unix, if the
   override is relative, run these commands from the directory in which the
   server bound the socket or use the verified absolute path. With that
   override set, run `herdr status server` and check the reported socket and
   state before running `herdr server stop`. Use both commands without a
   session selector. Recheck the same socket and state after stopping.
   Continue after confirming every affected server has stopped; if you cannot
   identify a server or verify its state, pause removal. For a package-managed
   copy, use the owning package manager's uninstall command.
2. For a direct Unix installation, remove only the verified `herdr` executable.
   For example, run `rm -i -- "$HOME/.local/bin/herdr"` if the lookup confirmed
   that default path. A custom installation can use `HERDR_INSTALL_DIR`.
3. For a Windows standalone installation, identify the legacy `HERDR_HOME`
   (default `%USERPROFILE%\.herdr`) and its `packages\standalone\releases`.
   In **Environment Variables → User variables → Path**, remove only entries
   you verified belong to this TUI, such as a versioned release directory or
   an entry for its `current` or `bin` junction. Keep shared bin directories.
4. Inspect the visible junction with
   `Get-Item -Force -LiteralPath "$env:LOCALAPPDATA\Programs\Herdr\bin" | Select-Object FullName,LinkType,Target`.
   Substitute the verified custom path if applicable. Confirm `LinkType` is
   `Junction` and its target is a release in the identified standalone tree.
   Call `[IO.Directory]::Delete('<verified junction path>')` on the junction
   itself, without recursion. Inspect and detach `packages\standalone\current`
   the same way. Stop if either link has an unexpected type or destination.
5. After verifying the remaining contents, remove only `packages\standalone`
   under that legacy `HERDR_HOME`. For a manually unpacked Windows archive,
   remove only its verified dedicated folder, including its private ConPTY files.
   Preserve the `.herdr` root, worktrees, configuration, other executables, and
   both new installations. Their default directories are
   `%LOCALAPPDATA%\Programs\herdr-core` and `%LOCALAPPDATA%\Programs\herdr-app`.
   If `HC_INSTALL_DIR` overrides the core location, preserve that directory.
   Open a new terminal and repeat the lookup to check which copies remain.

## [0.10.0] - 2026-12-04

### Changed

- The Maple Mono manifest now uses `MAPLE_MONO_RELEASES_URL` for the HTTPS
  release base without an explicit port or trailing slash. Linux and Windows
  derive the archive URL from the base, version, and archive name.
  In a custom manifest, replace the `MAPLE_MONO_URL` assignment with the
  release base.
  Use one path segment each for `MAPLE_MONO_VERSION` and `MAPLE_MONO_ARCHIVE`.
  Start with an ASCII letter or digit. Use only ASCII letters, digits, dots,
  underscores, and hyphens after the first character. Remove extra
  `MAPLE_MONO_*` assignments from custom manifests. The Windows reader now
  rejects unknown keys. If you read the manifest directly, use the new key and
  derive the full URL.
  The Bash loader still provides the derived `MAPLE_MONO_URL`. On Linux, use
  `DOTFILES_MAPLE_MONO_URL` to override the full URL.
- With the desktop baseline enabled, the font change reruns hook 22 once on
  native Windows and on supported Ubuntu and the Arch Linux family outside WSL.
  Compared with the previous source, it changes no hook bodies on
  macOS, Debian, Ubuntu below
  the desktop support floor, WSL, or with the desktop baseline disabled.
- The onboarding cleanup commands use the installed tool names and
  source inventories. The demo image cleanup reads the VHS tag from the
  Dockerfile.

- Unix shell startup and bootstrap use the same Homebrew lookup. On macOS, they
  check `/opt/homebrew/bin/brew`, then `/usr/local/bin/brew`, then `PATH`.
  A Mac with multiple installations now prefers the first available standard
  prefix. A Mac with Homebrew only outside those prefixes uses the executable
  on `PATH`.
- On the next macOS apply, hook 10 runs once because its Homebrew check changed.
  It backs up pre-existing managed files before applying the configuration.
- On the next macOS or supported Linux apply, hooks 20, 25, 30, 40, and 50 rerun
  once because the shared Unix bootstrap code changed. Hook 20 runs the system
  package installer, which can prompt for sudo on Linux. Hook 25 syncs shell
  assets. Hooks 30 and 40 set up mise and install selected runtimes. Hook 50
  syncs ecosystem tools and runs `go install` for every Go manifest entry when
  the Go stack is enabled.
- Hook 22 reruns when the desktop baseline is selected. It can prompt for sudo
  to install packages on a supported Linux desktop. It emits a warning where
  desktop installation is unavailable. Hook 51 reruns agent CLI reconciliation
  when the agents stack is enabled. It runs a vendor installer only when the
  corresponding launcher is missing.
- Unix shells no longer export `GOPATH` or `GOBIN`. Scripts that read these
  variables see empty values unless another source sets them. The Go stack
  disables mise's per-version `GOBIN` injection, so `go install` uses Go's
  own defaults and honors `go env -w` settings. To use a custom `GOBIN` or
  `GOPATH` set in `env.sh` or saved with `go env -w`, add the corresponding
  binary directory to PATH in `env.sh` with `path_reorder_front`.
- A shell started before the upgrade can still export the old `GOPATH` and
  `GOBIN` values. The automatic hook 50 rerun then installs into that old
  directory. To use your saved Go settings, run the upgrade from a clean
  shell without those exports, or unset only `GOPATH` and `GOBIN` before
  the upgrade. Keep deliberately exported overrides if you want to use them.
  If you already upgraded with the old exports, clear them and run
  `bash bootstrap/scripts/install-go-tools.sh bootstrap/manifests/ecosystem/go-tools.txt`
  from the source root. Then run `bash bootstrap/scripts/check.sh`.
- Windows PowerShell and bootstrap stop setting `GOPATH` and `GOBIN`.
  The Go stack disables mise's `GOBIN` injection. `go install` uses Go's
  defaults and honors `go env -w`. Workspace lookup follows Go's Windows
  quoting rules. For custom `GOBIN` or `GOPATH` settings saved
  with `go env -w`, prepend the Go binary directory to `PATH` in
  `profile.local.ps1` when it must take precedence. In a new PowerShell
  session, verify the selected executable with `(Get-Command gopls).Source`
  if `gopls` is installed.
- Windows bootstrap rejects Go bin directories that contain a semicolon.
  PowerShell startup skips the directory and warns once. Set `GOBIN` or the
  first `GOPATH` workspace to a directory without semicolons.
- A Windows shell started before the upgrade can still export the old Go
  defaults. Clear those inherited defaults in the shell that runs the upgrade
  to use your saved Go settings. Keep deliberately exported overrides.
  If you already applied with the old defaults, clear only the obsolete
  process overrides. From the source root, reinstall the Go tools into the
  configured directory and reapply.

  ```powershell
  ./bootstrap/windows/install-go-tools.ps1 -ManifestPath (Resolve-Path ./bootstrap/manifests/ecosystem/go-tools.txt).Path
  chezmoi apply
  ```
- On the next Windows apply, hooks 20, 30, 40, and 50 rerun once. Hook 20
  checks and installs missing WinGet system packages. Hook 30 checks mise
  and installs it when missing. Hook 40 runs `mise install --yes` for the
  selected configuration. Hook 50 syncs uv tools and reinstalls every Go
  manifest entry when the Go stack is enabled.
- On the next Windows apply, hook 22 also reruns with the desktop baseline
  enabled. It reconciles WinGet desktop packages and the managed font. Hook
  51 reruns with the agents stack enabled and installs agents with missing
  launchers. The shared mise template change leaves Unix hooks unchanged.
  Hook 15 still runs on every apply. It checks the Go Path entry before
  editing the profile or writing the user Path.
- Use the `Install desktop baseline` key for `--promptBool` whenever unattended
  init asks the desktop question, including `chezmoi init --prompt`. Update
  commands that use one of these previous keys.
  - `Install desktop baseline (Ghostty + Maple Mono NF CN)`
  - `Install macOS desktop baseline (Ghostty + Maple Mono NF CN + OrbStack)`
  - `Install Windows desktop baseline (PowerToys + Windows Terminal settings + Maple Mono NF CN)`
- After the upgrade, chezmoi warns that its config template changed. Run
  `chezmoi init` to clear the warning and keep complete saved answers.
- Windows hook 55 checks the completion target only when its command is
  selected and its application is on `PATH`. It stops at the first such target
  with a fingerprint header written by v0.3.0 through v0.9.0.
  Inspect the reported path, move the item aside, and rerun `chezmoi apply`.
  Files with these headers for disabled, removed, or unavailable commands are
  skipped at startup and stay on disk for manual inspection and removal.

### Fixed

- Desktop apply CI requires evidence that hook 22 entered the desktop
  installation branch on first apply and restore. The Darwin smoke test also
  distinguishes selected shell completions from generated files.

- The Windows checker probes completions only for selected commands with an
  application on the fresh PowerShell profile's `PATH`. The success detail
  mentions generated completions only after a positive probe. The profile
  check fails if the source has more than one managed Oh My Posh theme.
- The stack inventory readers enforce the same ASCII format. The Bash reader
  applies case-sensitive matching even if the caller enables `nocasematch` or
  `nocaseglob`. Init rejects a stack prompt that duplicates the desktop prompt
  key.
- The Git configuration always includes the overlay from the fixed `.config`
  root, even when a render inherits a custom `XDG_CONFIG_HOME`.
- The Unix desktop font manifest loader requires one assignment per required key
  in the documented grammar. It rejects duplicates, malformed lines, and empty
  face lists.

## [0.9.3] - 2026-12-02

### Changed

- On the next Unix apply, hooks 10, 20, 25, 30, 40, and 50 rerun once.
  Hook 22 also reruns if the desktop baseline is enabled, and hook 51 if
  the agents stack is enabled. Hook 10 backs up existing managed files,
  including files from a previous apply, to a new timestamped directory
  under `$XDG_STATE_HOME/chezmoi-first-run-backup/` before applying changes.
- On the next Windows apply, hook 22 reruns once if the desktop baseline is
  enabled because the shared font manifest changed. It imports desktop
  packages with WinGet `--no-upgrade`, downloads and verifies the pinned
  Maple Mono archive, and reconciles the user font files and registrations.

### Fixed

- Unix bootstrap hooks preserve paths with apostrophes, spaces, dollar signs,
  and backticks when rendering shell commands.
- Unix hook 50 hashes Go tool helpers only when the Go stack is enabled.
  It hashes uv tool helpers on every configuration.

## [0.9.2] - 2026-12-02

### Changed

- Correct documentation that no longer matched the source. The docs now
  state that hook 55 runs on every apply, that Windows Go path handling
  follows the Go stack choice, and how to use `chezmoi --source` to restore
  from a retained alternate checkout.
- The next Unix apply reruns hook 25 once because a maintainer comment in the
  Oh My Zsh plugin manifest changed. The plugin list is unchanged. The rerun can
  update clean Oh My Zsh and plugin checkouts and clone missing repositories.
- The Bash smoke suite moved into phase files under `bootstrap/tests/smoke/`.
  `bash bootstrap/scripts/run-smoke-tests.sh` remains the entry point.

## [0.9.1] - 2026-12-02

### Changed

- Unix hook 55 runs on every apply. On a successful Windows apply, hook 55
  replaces old fingerprint headers with the bare ownership marker for
  selected commands on `PATH`. It prunes obsolete owned PowerShell completions.

### Fixed

- On each apply, hook 55 checks the current source for selected completions.
  This lets it pick up completion changes after a tool upgrade.
  On Windows, a shipped script takes precedence over the command's generator.
  Hook 55 writes a managed file only if it is missing or its bytes differ.
- The Unix environment check verifies the command path and module version of
  selected Go tools and the installed versions of pinned uv tools. It prints
  installer commands when a version differs from the manifest.

## [0.9.0] - 2026-11-30

### Added

- Add the default-on AI agent CLI stack on macOS, Linux, and native Windows.
  Hook 51 uses official installers for missing Codex CLI, Claude Code,
  Antigravity CLI, and Herdr TUI launchers. Answer no to `Install AI agent CLI
  stack` during setup, or set `agents = false` under `[data.stacks]` and
  apply. Opting out skips installation and checks. Installed copies stay on
  disk.

### Changed

- Run `chezmoi update --init` once when upgrading from v0.8.0 or earlier to
  save the new stack choice. If a plain update already stopped on the missing
  choice, run `chezmoi init`, then `chezmoi apply`.
- On the first apply after upgrading from v0.8.0, hook 50 reruns on Unix and
  Windows. It runs one Go tool rebuild when Go is enabled. Unix hooks 25 and
  55 rerun once. Windows hook 55 refreshes generated PowerShell completions
  because its fingerprint changes. The new hook 51 runs when agents is
  enabled and keeps launchers that already resolve.
- Unix hook 60 now checks the environment on every apply. Windows hooks 15,
  55, and 60 continue to run on every apply. Unix hook 60 uses the effective
  desktop choice from apply. The standalone check uses the saved choice.
- Changing the Node.js selection updates runtime installation in hook 40.
  Hooks 50 and 55 use the stack choices relevant to their tools and
  completions. Changing the agents selection controls hook 51 and the
  launcher checks in hook 60.
- Unix hook 55 reruns when the active system or selected desktop package
  inventory changes. It prunes generated files superseded by native
  completions before hook 60 checks them.
- CI uses stub agent installers in smoke tests. Pull requests that touch the
  integration, weekly runs, and manual runs enable real agent installs across
  the apply matrix. Other pull requests and pushes to `main` leave them off.

### Fixed

- Unix tool sync and checks use the absolute uv executable selected by
  global mise configuration for all `uv tool` operations.
- Unix hook 55 refreshes marked regular completion files and refuses to
  overwrite unowned targets, including directories and symlinks. If hook 55
  refuses a target, inspect the reported path. Move the unowned item out of
  that path, then rerun `chezmoi apply`.
- Unix uninstall preserves `~/.oh-my-zsh`, including existing custom plugins
  and themes. To remove Oh My Zsh, back up your custom files and remove the
  tree manually.

## [0.8.0] - 2026-11-30

### Added

- On native Windows, install fzf and zoxide through WinGet for the current
  user. The PowerShell profile adds fzf shortcuts for history, path insertion,
  and directory selection, plus zoxide's `z` and `zi` commands.
- The Windows fzf shortcuts require fzf 0.52.0 or later. Apply does not upgrade
  an older fzf that is already installed.
- fzf on Windows reads non-ASCII input only in fullscreen mode. The Windows fzf
  shortcuts always open fullscreen. The `zi` picker opens fullscreen by
  default; profile load keeps a nonempty `_ZO_FZF_OPTS` value unchanged.
- On Windows, zoxide tracks directories with either the managed prompt or a
  custom overlay prompt, including after the PowerShell profile is reloaded in
  the same session.

### Changed

- The next Windows apply reruns hook 20 because the system WinGet manifest
  hash changes. Hook 55 runs on every apply and refreshes the available
  PowerShell completions because its fingerprint includes that manifest.

## [0.7.0] - 2026-11-29

### Added

- Choose whether to install the Node.js toolchain and Python tools per machine.
  Both prompts default to yes. The Python tools stack includes `ruff` and
  `basedpyright`. Python, uv, and `pre-commit` remain core. To change a
  choice, run `chezmoi init --prompt` or edit `node` and `python-tools`
  under `[data.stacks]`, then apply.
- Opting out skips installation and checks for that stack. Disabling Python
  tools also prunes the owned `ruff` completion. Installed tools and runtime
  versions stay on disk. See the
  [manual cleanup steps](docs/01-onboarding.md#nodejs-toolchain-and-python-tools).

### Changed

- Upgrade from v0.6.0 with `chezmoi update --init`. It keeps the saved Go
  choice and asks for the two new choices. A plain `chezmoi update` pulls the
  source and stops before managed writes or hooks if any stack choice is
  missing. The same guard stops `chezmoi managed` and both uninstallers.
  Run `chezmoi init` and then `chezmoi apply` to recover.
- The uv tools manifest accepts `name` or `name==version` with a literal
  normalized pin. An optional tab-separated owner limits the row to a stack.
  Single-column requirements are core. See the
  [manifest grammar](docs/03-maintenance.md#uv-tool-requirements). uv and completion
  manifest hashes cover the selected rows after validating the entire file.
- The first apply after this upgrade reruns Unix hooks 40, 50, 55, and 60 and
  Windows hooks 40 and 50 because their rendered inputs changed. Windows
  hook 55 refreshes completions when its fingerprint changes. Windows hooks
  55 and 60 run on every apply. After the upgrade, changing Node.js affects
  these same hook inputs via mise. Changing Python tools affects the Unix
  ecosystem, completion, and check hooks, the Windows ecosystem hook, and
  the Windows completion fingerprint.

- mise now reads `.python-version` and `.python-versions` files, in the
  current directory and its parents, as Python version requests. A project
  pin can then select plain `python`, and mise can install a missing version
  when you invoke its shim. To opt out on one machine, set
  `idiomatic_version_file_enable_tools = []` in `config.local.toml`. See the
  [mise reference](docs/02-reference.md#mise). The next apply reruns the Unix
  runtime, ecosystem, completion, and check hooks and the Windows runtime and
  ecosystem hooks, because they hash the rendered mise configuration. On
  Windows, the new fingerprint refreshes completions for available targets.
  The environment check runs on every apply.

### Fixed

- The Unix runtime hook runs `mise install` from `/` regardless of the apply
  destination, so a version file there or in its parents below `/` cannot
  replace the baseline runtime request.

## [0.6.0] - 2026-11-29

### Added

- Choose whether to install the Go toolchain per machine. The
  `Install Go toolchain stack` prompt defaults to yes. To change the choice,
  run `chezmoi init --prompt` or edit `[data.stacks].go`, then apply.
  Opting out prunes owned Go completions and keeps installed Go versions,
  binaries, and existing Windows user `Path` entries. See the
  [manual cleanup steps](docs/01-onboarding.md#go-toolchain-stack).

### Changed

- Upgrade existing machines with `chezmoi update --init`. A plain
  `chezmoi update` pulls the source, then fails with a `chezmoi init` message
  before managed-target writes or repository hooks if `stacks.go` is missing.
- Completion manifest entries accept an optional tab-separated stack column.
  Rows with one column are core. Both uninstallers still enumerate every owned
  completion.
- Hooks that hashed the mise template now hash its rendered configuration.
  The first apply after upgrade reruns the affected runtime, ecosystem,
  completion, and check hooks. Go-only inputs affect their hashes only while
  Go is enabled. The Windows completion fingerprint also uses the rendered
  configuration.
- Document how and when to re-record the README demo GIF in the
  [maintenance guide](docs/03-maintenance.md#readme-demo).

## [0.5.1] - 2026-11-27

### Changed

- Redesign the README around a shorter first run: a logo, a terminal demo, a
  feature overview, collapsible per-platform install steps, and a
  "Safe to try" section on preview, backup, and uninstall. Platform edge cases
  stay in the [onboarding guide](docs/01-onboarding.md), which now holds the
  Windows and WSL choice table. The README now links the `XDG_CONFIG_HOME`
  migration note to the 0.3.0 entry instead of the empty `[Unreleased]`
  section. These documentation changes add no change-triggered hook reruns.

- Reorder the onboarding guide around the first apply and move optional Windows
  developer setup to [a separate page](docs/05-windows-dev-setup.md). These
  documentation changes add no change-triggered hook reruns.

## [0.5.0] - 2026-11-25

### Added

- Document Git's SSH client selection on Windows, project-specific native
  build prerequisites, optional Dev Drive caches, and when to use WSL.
  These documentation changes add no change-triggered hook reruns.

### Changed

- On Windows only, the managed global Git configuration sets
  `core.autocrlf = input` and `core.longpaths = true` before the local Git
  include; Unix configuration is unchanged. Override either setting in the
  local Git include. Applying this change does not rewrite existing worktrees,
  and `core.longpaths` applies to Git built-in commands only (not external
  tools or Windows path policy). This change adds no change-triggered hook
  reruns.

## [0.4.1] - 2026-11-24

### Fixed

- Preserve Unicode status glyphs and diagnostic text on Windows console stderr
  at any console code page. The next apply reruns the enabled Windows hooks 20
  (system packages), 22 (desktop assets), 30 (mise), 40 (runtimes), and 50
  (ecosystem tools) because their helper hash changed. Hook 55 uses the new
  hash to refresh eligible PowerShell completions.
- Accept OneDrive cloud-file placeholders, and other Windows reparse points
  that are not links, as regular files. Previously, hook 15, the environment
  check, and `uninstall.ps1 -Apply` failed with "Unsupported reparse point" when
  the PowerShell profile sat in a OneDrive folder with Files On-Demand. Symbolic
  links and junctions are still followed; a link whose final target is such a
  placeholder now resolves to that file instead of failing. This fix adds no
  change-triggered hook reruns.

## [0.4.0] - 2026-11-24

### Breaking

- Remove the Unix `NO_EMOJI` switch. Bootstrap status messages show glyphs
  and color on eligible terminal streams and plain labels on redirected
  streams. Child commands such as installers control their own output.
- Any non-empty `NO_COLOR` selects plain status labels and an uncolored banner
  on Unix and Windows. On Unix, the previous `NO_COLOR=1` setting disabled
  banner color. A non-empty `CI` also selects plain labels and hides the banner.
- Update log parsers for the new output. The environment check summary adds a
  core tool count, for example `All checks passed. (10 core tools)`. In plain
  mode, Unix uninstall previews print `[would] remove`, `[would] skip`, and
  `[would] reset` instead of `[would-remove]`, `[would-skip]`, and
  `[would-reset]`.

### Added

- Warn when the Windows user `Path` contains direct mise tool installation
  directories. The environment check suggests removing the entries and using
  the managed shims.
- Run the Windows apply round trip on native ARM64 in CI.

### Changed

- Bootstrap output uses the same plain labels and terminal glyphs on Unix and
  Windows. The startup banner uses shared ASCII art on both platforms. On
  Windows it replaces the PowerShell version line and is hidden when stdout is
  redirected or `NO_LOGO=1` is set. On Unix, `TERM=dumb` now allows an
  uncolored banner on a terminal.
- Windows install hooks stream native installer output as it runs and keep
  the native exit code on failure. The runtime hook no longer prints a
  separate `mise list`; the final check reports versions.
- When upgrading from v0.3.0, the next apply reruns the enabled
  change-triggered hooks because their rendered contents changed. The Windows
  completion hook also refreshes eligible generated PowerShell completions.
  The next apply also reruns bootstrap hook 10 once on existing machines
  because its body changed. If managed files already exist, hook 10 creates
  one extra first-run backup directory and prints the backup warning.
- On native Windows, the managed PowerShell profile sets PSReadLine to Emacs
  line editing and binds Tab to a completion menu, matching the Unix Oh My Zsh
  baseline.
  PSReadLine previously used its Windows edit mode. Override either setting in
  `profile.local.ps1`.
- Windows CI installs chezmoi through WinGet and checks the binary
  architecture. The Bash smoke suite checks direct status output in bootstrap
  scripts. The Windows smoke suite enforces the `Write-Host` rule with
  exemptions for the renderer, tests, and the profile probe.

### Fixed

- Sync Go tools with the Go executable selected by mise on Unix and Windows.
  The installer ignores a stale `GOROOT` from the parent shell, and the Windows
  post-install check does the same when it reads Go tool versions.
- The Unix environment check reports failed version probes and prints success
  only after they pass. A failed `mise current` now fails the check.

## [0.3.0] - 2026-11-23

### Breaking

- Manage mise, Ghostty, and Fontconfig through the main `dot_config/` source at
  `~/.config`. Remove the nested source and hook 35. Leave `XDG_CONFIG_HOME`
  unset or set it to exactly `$HOME/.config`. Apply and `check.sh` reject all
  other values, including empty and relative values. Managed shells warn once
  and use `$HOME/.config`. `XDG_DATA_HOME` behavior is unchanged.
- The main source now manages `~/.config` as 0755. The old nested helper created
  that root as 0700 when absent and left existing root permissions alone.
  Config files remain 0644. The next apply can change the root's permissions.
- The next apply reruns bootstrap hook 10 and every onchange hook that renders for
  the installation, because their contents changed. Hook 10 can write a new first-run backup of existing
  managed files.

Before the next apply, migrate manually:

1. Remove the old nested state file at
   `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi/oh-my-devenv-xdg.boltdb`.
   Use the state root that the old installation's `bootstrap.env` selected.
2. If you used a custom config root, move its managed `mise/config.toml`,
   `ghostty/config.ghostty`, and
   `fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf` files to the matching
   paths under `~/.config`. Move your `oh-my-devenv/`, mise, and Ghostty overlays
   there too. Preserve and merge any existing files at the destination. If you
   configured the Git identity-guard hook, rerun only its `git config` commands from
   `docs/local-overlay-examples/README.md`, because the overlay stores the old
   absolute hook path.
3. Move the active `chezmoi/chezmoi.toml` from the custom root to
   `~/.config/chezmoi/chezmoi.toml` if you used the default config selection.
4. Remove the custom `XDG_CONFIG_HOME` export from shell or session setup, and
   run `unset XDG_CONFIG_HOME` in the current shell. Review `chezmoi diff ~/.config`
   before applying. No automatic migration runs.

### Added

- Support native Windows as a fourth platform with PowerShell 7.6 or later. See
  the [Windows quick start](README.md#native-windows-quick-start), the
  [Windows onboarding notes](docs/01-onboarding.md#native-windows), and the
  [design](docs/design/02-native-windows.en.md). WSL keeps the Linux path.
  - Install the quick-start prerequisites first: `pwsh`, Git, OpenSSH, chezmoi,
    and WinGet on `PATH`. If you already use chezmoi, run `chezmoi init` before
    the next apply to pick up the Windows hook interpreter. If device policy
    blocks a hook, the `winget` source, or an installer, contact the device
    administrator.
  - Apply deploys the shared Git and mise configuration and a Windows OpenSSH
    configuration without connection multiplexing. The first apply backs up
    existing files at managed targets.
  - Apply keeps your existing PowerShell profile and adds a line that loads the
    managed profile. The managed profile activates mise and initializes the
    robbyrussell Oh My Posh theme before it loads your optional
    `profile.local.ps1`. In a new interactive `pwsh` terminal, the first prompt
    uses the theme unless your overlay overrides it.
  - Apply imports Git, GitHub CLI, ripgrep, jq, and Oh My Posh from the `winget`
    source at user scope and leaves installed versions in place. Update a package
    separately, for example with `winget upgrade --id Git.Git`. The
    desktop option is on by default and requires Windows Terminal on `PATH`. It
    adds PowerToys, Maple Mono NF CN for the current user, and a Windows Terminal
    profile fragment. Setting `desktopBaseline = false` and applying removes the
    fragment and keeps the installed packages and fonts.
  - Apply installs mise with WinGet when it is missing. The WinGet mise package
    needs the matching Microsoft Visual C++ 2015+ Redistributable at machine
    scope. Apply then installs the shared runtimes and the Go and uv tools. It
    also adds any missing mise shims, `~/.local/bin`, and Go binary directories
    to the user `Path`. When the mise Go targets Windows ARM64, Delve builds with
    its experimental `exp.winarm64` tag.
  - Apply installs PowerShell completions for inventory commands found on
    `PATH`. A new interactive `pwsh` terminal with profile loading enabled
    loads them. Known issue: the current mise completer offers file names after
    `mise ` plus Tab; type part of a subcommand first
    ([jdx/usage#1671](https://github.com/jdx/usage/issues/1671)).
  - Apply ends with `bootstrap/windows/check.ps1` and prints `All checks passed.`
    on success. Run the script on demand to recheck.
    `bootstrap/windows/uninstall.ps1` previews by default. With `-Apply`, it
    backs up files before removal and removes the managed configuration, the
    managed profile line, and the `Path` entries, completions, and fonts that
    this baseline added. It keeps user overlays, the first-run backups, and
    installed packages and tools.
  - Windows hooks do not read `bootstrap.env`. If public Python package files
    are blocked, set the uv index in `%APPDATA%\uv\uv.toml` to a mirror that
    serves both the index and the package files. uv does not read `pip.ini`.
  - When platform checks run, `ci-gate` also requires the Windows smoke and
    apply jobs.
- Fail the environment check when PATH selects an executable for a Go or uv
  manifest entry other than the one owned by its installer.

### Changed

- Speed up CI. Apply jobs reuse the Go build cache, except in the weekly run.
  ShellCheck runs once and now lints the Bash templates for every platform arm.
  Pull requests that change only listed prose paths skip the smoke and apply
  jobs. Every commit on `main` gets a complete run, and a newer run no longer
  cancels a pending one.
- Detect native shell completions per command and shell. Generate only missing
  assets and prune marked files superseded by native assets. The completion
  manifest now lists one command per line. Keep Debian `batcat` wrappers as `bat`.
- Run CI from one workflow, `ci.yml`, with one required check, `ci-gate`. Pull
  requests run each job at most once, a new push cancels the previous run, apply
  jobs run in parallel with the smoke jobs, and a weekly run catches upstream
  drift.
- Every macOS and Linux apply job now runs a clean-machine round trip through
  `bootstrap/scripts/ci-apply.sh`: apply, an unchanged reapply that must not
  rerun the final check hook, `uninstall.sh --confirm` with empty chezmoi state
  buckets afterward, and a restoring apply.

### Fixed

- Make the shell completion `list` command fail on a failed write instead of
  printing a shortened inventory. On Bash 3.2, a write could fail with `EINTR`
  under load. `uninstall.sh` could then leave a completion file behind, the
  installer could remove a current file, and `smoke-tests-macos` failed once for
  this reason.
- Make the shell completion `install` and `check` commands fail when the
  completion inventory fails. They previously ignored the failure, so `check.sh`
  could pass without checking every completion file.
- Rebuild uv tool environments when their Python version differs from the
  global mise-selected Python, and use that interpreter for every uv tool install.
  The standalone environment check now reports this mismatch.
- Derive Go tool binary names correctly for module paths with a major-version
  suffix such as `/v2`.
- Check and summarize the mise toolchain from the global mise configuration, so
  running the environment check from a project directory no longer reports the
  project's missing tools or prints its versions.

## [0.2.0] - 2026-10-26

### Added

- Add `bash bootstrap/scripts/check.sh` for on-demand environment validation
  without applying or installing changes. The final bootstrap hook uses the
  same check.
- Full `chezmoi apply` CI with the desktop baseline on Ubuntu 26.04, Arch
  Linux, and macOS, in addition to the non-desktop Ubuntu apply. Each job also
  runs the standalone environment check, and every job is required to merge.

### Changed

- **Breaking:** `uninstall.sh --confirm` no longer deletes the chezmoi source
  checkout. Remove it manually if you no longer need it.
- The README describes the baseline as declarative instead of reproducible.
  Only the runtime and tool layers pin versions; system packages, mise, and
  oh-my-zsh track upstream.
- Document WSL as a runtime environment rather than a separate platform. Keep
  the `microsoft`-kernel exclusion from the desktop baseline, including when
  WSLg sets `DISPLAY`.
- The desktop hook's warning on an unsupported platform now states that no
  desktop assets were installed and points to `docs/02-reference.md` for the
  supported platforms instead of restating the support rule.
- Install every Go tool each time the ecosystem hook runs instead of skipping
  tools that report the pinned version, so a Go upgrade rebuilds them.
  `DOTFILES_FORCE_REINSTALL` now applies only to uv tools.
- Rerun a bootstrap hook when an installer script it runs changes, not only
  when its manifest changes.
- Rerun every `run_onchange_` bootstrap hook when the shared bootstrap code in
  `bootstrap/scripts/common.sh` or `dot_local/share/oh-my-devenv/xdg.sh`
  changes. The mise hook now also reruns on these changes.
- `uninstall.sh --confirm` now clears the main chezmoi `scriptState` and
  `entryState` buckets after removal, so the next `chezmoi apply` reruns the
  bootstrap hooks and restores removed assets. The dry run lists both resets.
- On macOS, bootstrap hooks that run mise-managed tools now find a
  Homebrew-installed mise even when Homebrew is not on the parent `PATH`.

### Fixed

- `uninstall.sh` removes only generated shell completion files that carry the
  ownership marker. It no longer deletes a user file at a current completion
  path, and it rechecks ownership immediately before deletion.
- `uninstall.sh` now includes dangling symlinks in its pre-delete backup.
- A first-run backup failure now prints the bootstrap diagnostic hints.

## [0.1.0] - 2026-10-10

### Changed

- **Breaking:** Install oh-my-zsh and its plugins only in `~/.oh-my-zsh`. The
  installer, the managed `~/.zshrc`, the environment check, and `uninstall.sh`
  now ignore inherited `ZSH` and `ZSH_CUSTOM` values. Move an installation from
  a custom location, or let bootstrap install a new copy in `~/.oh-my-zsh`.
- **Breaking:** Shell overlays must call `path_reorder_front` to order `PATH`.
  The `path_prepend` and `path_remove` helpers are removed without aliases;
  update local `env.sh` overlays that call them.
- Move the Go toolchain off the unsupported 1.25 line to Go 1.27.1, with
  gopls 0.23.0, Delve 1.27.2, and golangci-lint 2.14.0. The selected tools
  support Go 1.27; Go 1.26 remains a supported alternative, but the shared
  development baseline follows the current toolchain. Go 1.27 requires macOS
  13 or later. See the [Go support
  policy](https://go.dev/doc/devel/release#policy),
  [gopls release notes](https://go.dev/gopls/release/v0.23.0), and
  [golangci-lint changelog](https://golangci-lint.run/docs/product/changelog/).
- Update Node.js within the existing LTS line to 24.21.0 and Python within the
  existing branch to
  [3.13.16](https://www.python.org/downloads/release/python-31316/),
  including its security fixes. Retain Python 3.13 for broader compatibility:
  the October 5, 2026 package review found Python 3.14 wheels for NumPy, SciPy,
  pandas, and PyTorch, but not for stable
  [TensorFlow 2.21.0](https://pypi.org/project/tensorflow/2.21.0/#files).
  This is a compatibility choice, not a claim about overall usage share;
  Python 3.13 now moves into security-only support and needs continued review.
- Update uv to 0.11.33 and Ruff to 0.15.22 within their existing release lines.
  Defer [uv 0.12](https://github.com/astral-sh/uv/releases/tag/0.12.0) project
  discovery, initialization, and resolver changes, and
  [Ruff 0.16](https://github.com/astral-sh/ruff/releases/tag/0.16.0)
  default-rule
  expansion and Markdown formatting, to separately validated migrations.
  These deferrals do not imply LTS or guaranteed backports: reassess them at
  the next baseline review or sooner for a relevant security fix.
- Update basedpyright to 1.40.2, pre-commit to 4.6.2, and usage to 6.12.0 for
  maintained tooling and fixes. basedpyright now requires Python 3.10 or later;
  usage completion fixes take effect after completion regeneration and a new
  shell.
- Document monthly baseline reviews with ecosystem-specific version selection
  and validation,
  including timely security, support-lifecycle, and blocking fixes.

### Added

- Add the repository skill `refresh-devenv-baseline` for baseline maintenance.
  Keep its files in Git and exclude them from chezmoi deployment.
- One-command bootstrap for macOS, Debian/Ubuntu, Arch Linux, and WSL through
  ordered chezmoi hooks: system packages (Homebrew, apt, or pacman), oh-my-zsh
  assets, mise runtimes, Go and uv tools, shell completions, and a final
  environment check.
- A first-run backup of every pre-existing managed file, prompted once for the
  Git identity and the desktop-baseline choice.
- Opt-in, all-or-nothing desktop baseline for macOS, non-WSL Arch Linux, and
  Ubuntu 26.04+: Ghostty, Maple Mono NF CN, managed Ghostty defaults, a
  Ghostty-specific Fontconfig rule on Ubuntu, and OrbStack on macOS.
- `XDG_CONFIG_HOME` as the single root for managed mise, Ghostty, and Fontconfig
  files, applied through a dedicated chezmoi subsource.
- Declarative manifests for every layer, including `completions.txt` for
  generated Bash and Zsh completions with ownership markers and pruning, and
  `local-overlays.tsv` for the user-owned overlay slots that uninstall protects.
- Local overlays for persistent shell environment (`env.sh`), bootstrap-only
  settings (`bootstrap.env`), interactive secrets, shell, Git, SSH, npm, mise,
  and Ghostty.
- An environment check that validates the same manifests the installers consume.
- `uninstall.sh`, a dry-run-by-default teardown for disposable environments.
- Smoke, apply, and secret-scan CI on Linux, macOS, and Arch Linux, plus
  Dependabot for GitHub Actions.
- English and Chinese landing pages, onboarding, reference, maintenance, and
  design documentation.

### Fixed

- Rebuild uv tools whose environment no longer runs on the Python it was built
  on, such as after a mise Python upgrade. The ecosystem tool hook now runs
  again when the mise configuration changes, and the environment check reports
  stale uv tool environments.

[Unreleased]: https://github.com/kangmingxuan/oh-my-devenv/compare/v1.0.1...HEAD
[1.0.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.21.0...v1.0.0
[0.21.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.20.2...v0.21.0
[0.20.2]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.20.1...v0.20.2
[0.20.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.20.0...v0.20.1
[0.20.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.19.0...v0.20.0
[0.19.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.5...v0.19.0
[0.18.5]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.4...v0.18.5
[0.18.4]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.3...v0.18.4
[0.18.3]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.2...v0.18.3
[0.18.2]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.1...v0.18.2
[0.18.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.18.0...v0.18.1
[0.18.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.17.0...v0.18.0
[0.17.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.16.0...v0.17.0
[0.16.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.15.0...v0.16.0
[0.15.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.12.1...v0.13.0
[0.12.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.12.0...v0.12.1
[0.12.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.11.0...v0.12.0
[0.11.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.9.3...v0.10.0
[0.9.3]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.9.2...v0.9.3
[0.9.2]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.9.1...v0.9.2
[0.9.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.9.0...v0.9.1
[0.9.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.5.1...v0.6.0
[0.5.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/kangmingxuan/oh-my-devenv/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/kangmingxuan/oh-my-devenv/releases/tag/v0.1.0
