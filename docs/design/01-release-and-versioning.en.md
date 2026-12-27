# Technical Design: Release and Versioning Policy

## 1. Goals

Document how this repository tracks releases so the changelog and tags stay the
authoritative record of what shipped.

Requirements:

- keep release history understandable from the repository alone
- make `CHANGELOG.md` and Git tags the source of truth for what each version contains
- keep the release process lightweight enough for a single maintainer to run

## 2. Versioning Policy

Use Semantic Versioning 2.0 for the baseline.

In `0.x`, minor releases (`v0.<M>.0`) ship a coherent slice of improvements,
and patch releases (`v0.<M>.<N>`) ship focused fixes.

### 1.x Public API

Starting with `1.0.0`, the following contracts are public and frozen for `1.x`:

- The prompt texts and `[data]` keys in `.chezmoi.toml.tmpl`: `name`, `email`,
  `desktopBaseline`, and `stacks.<id>` for each ID in
  [`stacks.txt`](../../bootstrap/manifests/stacks.txt). The frozen prompt texts
  include each stack prompt in column 2 of that manifest.
- The `omd` subcommands `help`, `where`, `update`, `check`, `doctor`,
  `overlay`, `uninstall`, and `restore`, the global `--config` flag, and
  the documented flags for each subcommand.
  Windows does not support `uninstall --no-backup`. See the
  [command reference](../02-reference.md#day-to-day-commands).
- The [structured check contract](../02-reference.md#structured-environment-check)
  for `omd check --format json` and the direct checkers in JSON mode. It covers
  the envelope keys `schemaVersion` (currently `1`) and `checks`, the record
  keys `id`, `layer`, `owner`, `status`, `detail`, and `repair`, the
  status, layer, and owner vocabularies, check IDs, stdout and stderr
  separation, and exit codes. Consumers use the platform-specific IDs in the
  checkout's [check catalog](../../bootstrap/manifests/checks.tsv).
- The slot IDs, target paths, and match, platform, and sensitivity classes in
  [`local-overlays.tsv`](../../bootstrap/manifests/local-overlays.tsv), and
  the documented `omd overlay list`, `init`, and `import` behavior.
- The keys in [`bootstrap-env.tsv`](../../bootstrap/manifests/bootstrap-env.tsv)
  and the preset names `workstation`, `server`, and `minimal` in
  [`presets.tsv`](../../bootstrap/manifests/presets.tsv).
- The documented flags and checkout defaults of `bootstrap/install.sh` and
  `bootstrap/install.ps1`: `branch=stable` and this repository as `repo`. The
  [Unix installer](../../bootstrap/install.sh) owns the default repository URL.

The public API also includes the documented invocations and options for these
user entry points under `bootstrap/`:

- `install.sh` and `install.ps1`, the entry installers.
- `scripts/check.sh`, `windows/check.ps1`, `scripts/uninstall.sh`, and
  `windows/uninstall.ps1`.
- `scripts/omd.sh restore` and `windows/omd.ps1 restore` from a retained
  checkout.
- `scripts/install-agent-clis.sh`, `windows/install-agent-clis.ps1`,
  `scripts/install-uv-tools.sh`, and `scripts/install-oh-my-zsh-assets.sh`
  for direct repair. See [Bootstrap settings](../local-overlay-examples/README.md#bootstrap-settings)
  for the Oh My Zsh recovery command.

The freeze covers documented path settings `OH_MY_DEVENV_WINDOWS_BACKUP_ROOT`,
`OH_MY_DEVENV_WINDOWS_PROFILE_PATH`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`,
`XDG_STATE_HOME`, `MISE_DATA_DIR`, and `MISE_SHIMS_DIR`. It also covers all
settings documented under [Output](../02-reference.md#output). See the
[reference](../02-reference.md#environment-variables-and-flags) and the
[maintenance guide](../03-maintenance.md#restore-first-run-backups) for their
platform and invocation requirements. Upstream tool settings such as
`HOMEBREW_PREFIX` are outside the freeze unless this policy explicitly
includes them.

The strict exit-code contract of `0` for success, `1` for operational
failure, and `2` for usage errors governs statuses produced directly by `omd`,
the entry installers, and the checkers. `omd update`, `omd check`, and
`omd uninstall` forward delegated exit statuses, and the Unix entry installer
and text-mode checkers can also return delegated failure statuses; those
forwarded upstream exit codes belong to the delegated tool rather than the
frozen `0` / `1` / `2` set. For direct uninstall and repair helpers, `0` means
success and any nonzero status means failure unless the helper documents
specific codes.

Help and usage wording, text-mode output, log messages, and the wording of
`detail` and `repair` values can change within `1.x`. A non-null `repair`
value still contains a runnable command.

Other maintainer workflow examples in the [maintenance guide](../03-maintenance.md)
and [macOS preflight](../04-macos-preflight.md) are outside the freeze. The
entry points and settings listed above remain public wherever the docs describe
them. Excluded maintainer examples include `docs/assets/demo/record.sh`,
`bootstrap/scripts/run-smoke-tests.sh`, `bootstrap/scripts/ci-*.sh`,
`bootstrap/scripts/install-shell-completions.sh`, and sourcing any
`bootstrap/scripts/` helper. Undocumented direct script calls are internal.

### 1.x Compatibility and Version Bumps

P1 remains in force in `1.x`. Contract stability does not require compatibility
layers, aliases, or deprecation shims. An incompatible contract change ships
directly in a major release, such as `2.0.0`. Unsupported saved state fails
closed under P1; preserve it and provide manual recovery steps in
`CHANGELOG.md`. The P1 shell startup and uninstaller exceptions still apply.
Here, valid means valid under the documented contract, not merely accepted by
an earlier lenient parser.

- **Major (`X.0.0`):** Remove or rename a frozen public API item; change exit
  code semantics, any prompt text, or `schemaVersion`; add or remove fields in
  the JSON check envelope or check records; add, rename, or remove a required
  stack in `stacks.txt`; raise a documented platform or tool minimum; or make
  previously valid saved config or state fail. Adding or removing JSON fields
  also requires a new integer `schemaVersion`, because strict validators can
  reject unexpected fields. `omd update` does not re-init, and `stack-enabled`
  fails closed when a required stack key is missing.
- **Minor (`X.Y.0`):** Make compatible additions, such as optional `omd`
  subcommands or flags, check IDs, overlay slots, bootstrap environment keys,
  or presets. Changing answers in `presets.tsv` or interactive prompt defaults
  is a minor change when preset names and prompt texts stay fixed, because
  these answers and defaults seed first-time `init` and leave saved
  configurations valid. Routine monthly baseline refreshes also use a minor
  release when they update pinned runtime or tool versions or add or remove
  system or desktop packages without breaking contracts.
- **Patch (`X.Y.Z`):** Ship compatible bug fixes, safety or parser hardening
  that preserves valid contracts, and documentation or test updates.

## 3. Changelog Discipline

`CHANGELOG.md` is the release ledger.

- Every user-visible change updates the `Unreleased` section in the same PR that ships it.
- Write entries for the reader of a future version, not as commit notes.

## 4. Release Channels

- `stable` points to the latest annotated release tag on `main`. Advance it
  only by fast-forward. Do not backport or cherry-pick changes onto `stable`.
  There are no parallel LTS branches. A major tag such as `v2.0.0` advances
  `stable` and reaches users of `omd update`.
- `main` is the edge branch for development and testing.

Review `CHANGELOG.md` before updating across a major release. To stay on a
reviewed tag, users can check it out in detached HEAD state. `omd update`
requires an attached branch with an upstream.

Create the `stable` branch on `origin` before users initialize with
`--branch stable`.

## 5. Release Procedure

The release procedure stays lightweight:

1. Merge the intended PRs into `main`.
2. Move the shipped entries from `Unreleased` under a new version heading in
   `CHANGELOG.md` and merge that change into `main`.
3. Verify green `main` CI and a green `workflow_dispatch` run that exercises
   real agent installs on the candidate commit SHA. A green scheduled run that
   exercises real agent installs on that SHA can replace the manual run. See
   the `changes` job in [CI](../../.github/workflows/ci.yml) for run selection.
4. Create an annotated tag from that candidate commit on `main` (`v<version>`).
5. Push the tag.
6. Advance `stable` to the tagged commit:

   ```bash
   git push origin 'v<version>^{commit}:refs/heads/stable'
   ```

   Replace `<version>` with the release version. Single quotes protect `^`
   and `{}` in shells such as zsh and PowerShell. `^{commit}` dereferences
   the annotated tag to its commit. Omitting `+` makes the push fast-forward
   only.

## 6. Follow-Up Automation

Once the manual process is stable, optional accelerators include:

- GitHub release drafting
- tag validation in CI
- changelog policy checks for PRs that claim user-visible changes

These are optional, not prerequisites for the policy itself.
