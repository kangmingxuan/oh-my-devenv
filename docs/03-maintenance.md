# Maintenance Guide

This document describes how this repository is maintained day to day. It
complements `CONTRIBUTING.md`, which covers the contributor-facing workflow.

The repository is maintained on a **best-effort** basis by a single maintainer.
The goal is a coherent, opinionated personal environment with cheap validation,
published for anyone who wants the same choices; it is not a platform-grade
environment product.

## Principles

1. **Single opinionated baseline.** This repository ships the maintainer's
   current preferred design. There is no `personal` vs. `work` mode and no
   attempt to satisfy every workflow.
2. **Current design only.** Replace superseded paths and behavior directly. Do
   not retain compatibility aliases, fallback loaders, or legacy branches.
3. **No private data.** No personal emails, usernames, internal IP ranges, or
   credentials. Host-specific corporate or private infrastructure details stay
   in overlays or user-owned config.
4. **Reproducible bootstrap.** Changes to executable bootstrap behavior must
   keep the appropriate checks in the canonical [`CONTRIBUTING.md` validation
   policy](../CONTRIBUTING.md#local-validation) passing and keep a clean-machine
   bootstrap working on macOS, Ubuntu/Debian, Arch Linux, and native Windows.
5. **Validate behavior, not duplicated facts.** Tests enforce parsing,
   rendering, syntax, permissions, boundaries, and behavior. They do not restate
   literal configuration values that already have a canonical source file.

## Roles

- **Maintainers**: merge merge requests, cut releases, own the CI and governance
  files.
- **Contributors**: open review changes that follow `CONTRIBUTING.md` and the
  repository's current review workflow.

For now this repository does not require a formal maintainer rotation. The
maintainer is whoever currently owns the baseline. If ownership later splits
across areas (bootstrap vs docs vs CI, or the owner becomes a group), update the
repository's ownership metadata and this note together.

## Documentation Boundaries

Keep the doc set opinionated and non-overlapping:

- `README.md`: landing page, quick start, concise repository tour, and the first
  links a new reader sees on the repository host.
- `docs/README.md`: the documentation index and "which page should I read?"
  router.
- `docs/01-onboarding.md`: the ordered first-run journey from a clean machine to
  a working baseline.
- `docs/02-reference.md`: lookup tables for bootstrap hooks, installed tools,
  day-to-day commands, and environment variables / flags.
- `docs/05-windows-dev-setup.md`: optional native Windows developer setup:
  Git SSH, native build prerequisites, and Dev Drive caches.
- `docs/local-overlay-examples/`: copyable machine-local templates that
  deliberately do not deploy through `chezmoi`.
- `docs/04-macos-preflight.md`: manual review steps for macOS concerns that
  hosted CI cannot cover.
- `docs/design/`: rationale and technical design, not operational steps.
- `docs/03-maintenance.md`: maintainer workflow, validation expectations,
  dependency hygiene, and release discipline.

When adding new documentation, pick one canonical home and make other pages link
to it instead of copying long instructions in multiple places.

## Branching Model

- `main` is the development branch and must remain in a deployable state.
- `stable` is the release branch and advances only to tagged `main` commits.
- All work happens on short-lived feature branches branched from `main`.
- Changes into `main` go through the repository's normal review workflow with a
  green CI pipeline.
- Force pushes to `main` are not allowed. Rewrites live only on feature branches
  before review.

## Review Expectations

A reviewable change is ready to merge when all of the following hold:

- The CI pipeline is green. `ci-gate` is the only required status check on
  `main`. It passes only when every applicable job succeeds. See [CI](#ci).
- Pull requests skip `apply-macos`. For changes to macOS installation behavior,
  run `gh workflow run ci.yml --ref <branch>` as required by the
  [validation policy](../CONTRIBUTING.md#local-validation). Before merging,
  verify that `apply-macos` passed at the reviewed SHA. Record the SHA and
  result in the pull request. Use the [manual macOS preflight](04-macos-preflight.md)
  only for concrete concerns that the hosted runner cannot cover.
- At least one maintainer has approved the change.
- The review description follows the repository's normal template and the change
  is in scope for the baseline.
- No unresolved review threads remain.

## Release / Rollout

Follow the [upgrade checklist](#upgrade-checklist) before updating an existing
installation.
Keep the same source and config for the update and each recovery command.
For nondefault paths, pass `--source <checkout> --config <path>` before the
chezmoi subcommand.

After the pull, a changed config template can produce a warning. If apply
succeeds, check the release notes for settings that need a manual update.
If a required boolean is missing or invalid, apply stops before hooks or
managed writes. The guard also stops `chezmoi managed`. See
[`CHANGELOG.md`](../CHANGELOG.md) for release-specific upgrade notes.

1. Run `chezmoi edit-config`. Set the reported key to the boolean `true` or
   `false`. In TOML, put `desktopBaseline` under `[data]` and the stack
   choices under `[data.stacks]`. Each entry in the
   [stack manifest](../bootstrap/manifests/stacks.txt) requires a choice.
2. Run `chezmoi apply` with the corrected config.

To regenerate the config from the current template, use these steps instead.

1. Save a private copy of the selected config outside the source checkout.
2. Run `chezmoi init` as a separate command. Answer any new prompts.
3. Compare the generated config with the private copy. Keep the required
   choices and restore your hand-written settings, including top-level
   `sourceDir`, `[scriptEnv]`, and any other custom tables.
4. Run `chezmoi apply`. Use `omd where` (or `omd --config <path> where`)
   to verify the selected source, config, and first-run backup root.

If the same validation error stops managed-file enumeration, both uninstallers
warn and enumerate targets using the current repository inventory. They retry
only for a single boolean error on `desktopBaseline` or a known stack. They
leave the saved config in place and print the commands to restore the baseline.

Users on `stable` receive tagged releases. The maintainer and testers can use
`main` as the edge branch. Prefer:

- Small, reviewable merge requests.
- Direct replacement of superseded behavior, with no compatibility path left
  behind.
- A note in the merge request description when a change is expected to be
  user-visible.

Releases use annotated tags (`v<version>`). Follow the
[1.x compatibility and version bump rules](design/01-release-and-versioning.en.md#1x-compatibility-and-version-bumps).
After the release checks pass, the maintainer creates and pushes the tag
manually. Replace `<candidate-sha>` with the verified candidate commit SHA and
`<version>` with the release version:

```bash
git tag -a v<version> <candidate-sha> -m "Release v<version>"
git push origin v<version>
```

After pushing the annotated tag, advance `stable` to its commit:

```bash
git push origin 'v<version>^{commit}:refs/heads/stable'
```

Replace `<version>` with the release version. See the
[channel policy](design/01-release-and-versioning.en.md#4-release-channels)
and [release procedure](design/01-release-and-versioning.en.md#5-release-procedure)
for the push details.

### Upgrade checklist

1. Run `omd where` to check the current revision, branch, and config path.
   If `omd` is unavailable, inspect the checkout with
   `git -C "$(chezmoi source-path)" describe --always --dirty --match 'v[0-9]*'`
   and `git -C "$(chezmoi source-path)" symbolic-ref --quiet --short HEAD`
   (step 2 prints the config path).
2. Save a private copy of the selected chezmoi config outside the checkout.
   If `omd` is unavailable, find the config path with
   `chezmoi execute-template '{{ .chezmoi.configFile }}'`.
3. Review the [release notes](../CHANGELOG.md) for upgrade instructions,
   breaking changes, and manual cleanup steps since your installed version.
   Confirm that the checkout tracks the upstream you want to update from. To
   switch channels, follow the [release channel steps](02-reference.md#release-channels).
4. If you maintain `bootstrap.env`, confirm it contains only literal
   `KEY=VALUE` entries with keys for your platform from the
   [bootstrap settings inventory](../bootstrap/manifests/bootstrap-env.tsv)
   and any blank or comment lines allowed by the
   [file format](local-overlay-examples/README.md#bootstrap-settings).
5. Run `omd update`. Use plain `chezmoi update` if `omd` is unavailable or
   the release notes call for it across a release boundary. Where older release
   notes call for `chezmoi init` or `chezmoi update --init`, keep the saved
   config, run plain `chezmoi update`, and use step 6 instead.
6. If apply reports a missing or invalid `desktopBaseline` or `stacks.*`
   boolean, run `chezmoi edit-config` to set the reported choices to `true`
   or `false`. In TOML, use `[data]` for `desktopBaseline` and
   `[data.stacks]` for the choices in the
   [stack manifest](../bootstrap/manifests/stacks.txt). Edit the existing
   config to preserve `[scriptEnv]`, then run `chezmoi apply`.
7. Run `omd check` or use `omd check --format json` for a
   [structured report](02-reference.md#structured-environment-check).
   Confirm exit `0` and review any warnings on stderr.

## README Demo

`docs/assets/demo.gif` is the terminal recording at the top of `README.md` and
`README.zh.md`. Re-record it from the repository root:

```bash
bash docs/assets/demo/record.sh
```

- Run it from a Git checkout on a machine with Bash, Git, and a local Docker
  engine that runs Linux containers and can bind-mount the checkout for
  writing. A fresh build needs network access to GitHub Container Registry,
  the Debian package mirrors, GitHub Releases, `raw.githubusercontent.com`,
  `get.chezmoi.io`, and every source that apply downloads from. Docker caches
  layers for later runs.
- The script copies the files that Git tracks, with their working-tree
  contents, into a disposable container. Run `git add` on new input files and
  stage intended deletions before you record. Untracked files are left out.
- The container pre-warms the baseline with the repository's default headless
  prompt answers (`chezmoi init --no-tty --promptDefaults`), resets managed
  files with `uninstall.sh --confirm --no-backup`, maps the repository HTTPS
  URL to the local `stable` snapshot via `/etc/gitconfig` (with a
  container-only `/usr/local/bin/git` wrapper so `bootstrap/install.sh`
  checkout verification sees the raw origin URL), renders
  `docs/assets/demo/demo.tape.tmpl` from `bootstrap/manifests/stacks.txt`, and
  runs it with VHS to record the README Unix one-command bootstrap install
  followed by a fresh Zsh session. The baseline is
  applied only inside the container. On the host, the script prepares the build
  context in a temporary directory that it removes on exit, and writes
  `docs/assets/demo.gif` in the checkout.
- Leave free disk space for the demo image, the VHS base image, and the build
  cache. When you are done, run this command from the checkout root to remove
  the images.

  ```bash
  docker rmi oh-my-devenv-demo "$(awk '$1 == "FROM" { print $2; exit }' docs/assets/demo/Dockerfile)"
  ```

  `docker builder prune` also frees the build cache, but it applies to the
  whole builder, including other projects' cache.
- Watch the new GIF before you commit it.

Re-record the demo in the same change when one of these changes:

- `demo.tape.tmpl`, the demo `Dockerfile`, or another recording input that
  changes what the GIF shows, such as the Maple Mono font manifest.
- Interactive prompts in `.chezmoi.toml.tmpl` or `bootstrap/manifests/stacks.txt`.
- The startup banner, the first-run backup notice, or the Zsh prompt, theme, or
  plugins.
- The environment check output or Hook 60 summary that the GIF shows.

Re-record when a runtime major version moves. The GIF shows the versions that
Hook 60 and the fresh Zsh runtime checks printed at recording time.

## Dependencies

Third-party dependencies pulled in by this repository fall into these
categories:

- **System packages** (`apt`, `pacman`, Homebrew, WinGet): bump the manifest files
  (`bootstrap/manifests/system/apt-packages.txt`,
  `bootstrap/manifests/system/pacman-packages.txt`,
  `bootstrap/manifests/system/Brewfile`,
  `bootstrap/manifests/system/winget-packages.json`). Prefer stable distro names over
  version pins.
- **Desktop assets**: keep the explicit, all-or-nothing platform bundle in
  `bootstrap/manifests/desktop/`. The macOS Brewfile owns Ghostty and its font
  cask; the Ubuntu 26.04+ apt manifest and Arch pacman manifest
  own Ghostty and Fontconfig; `winget-packages.json` declares Windows desktop
  packages. `maple-mono-nf-cn.env` supplies the font family to the managed
  desktop templates and the required faces to the desktop checks. The Linux and
  Windows installers build the archive URL from `MAPLE_MONO_RELEASES_URL`,
  `MAPLE_MONO_VERSION`, and `MAPLE_MONO_ARCHIVE`. They verify the archive
  against the pinned SHA-256 digest. Use an HTTPS release base with a hostname
  and optional path. Omit the port and trailing slash. macOS installs
  the font through the Brewfile cask. Other GUI apps outside hook 51 and
  personal CLIs stay outside this repository's bootstrap contract.
- **Shell assets** (oh-my-zsh and plugins): managed by explicit Git
  clone/update. The upstream repository is captured in
  `bootstrap/manifests/shell/oh-my-zsh-plugins.txt`. That manifest uses a strict
  two-field, order-sensitive contract shared by five readers (`dot_zshrc.tmpl`,
  `install-oh-my-zsh-assets.sh`, `bootstrap/scripts/check.sh`,
  `bootstrap/tests/smoke/render-contracts.sh`, and `bootstrap/tests/smoke/checker.sh`).
  Update all five when adding a field or special case.
- **Shell completions**: In `bootstrap/manifests/shell/completions.txt`, use
  `<command>` or `<command><TAB><stack>`, with a stack from
  `bootstrap/manifests/stacks.txt`. Keep generator adapters in
  `bootstrap/scripts/install-shell-completions.sh` and
  `bootstrap/windows/completions.ps1`. Add an adapter only when no existing one
  fits the new command. If installation refuses an unowned target, inspect the
  reported path, move the item aside, and rerun `chezmoi apply`. Keep
  `zsh-completions` last in `fpath` as a fallback. See the
  [shell completion contract](02-reference.md#shell-completion-contract).
- **Runtimes** (mise): pinned to complete versions in
  `dot_config/mise/config.toml.tmpl`. Bump intentionally.
- **Binary-distributed tools** (for example `golangci-lint` and `uv`): pinned
  via mise alongside the runtimes. Ownership follows the manifest that declares
  a tool; nothing else polices the split.
- **Go tools** (`bootstrap/manifests/ecosystem/go-tools.txt`): every entry pins
  an exact `module@vX.Y.Z` version so clean installs and existing machines
  converge; the installer rejects anything else.
- **Agent CLIs and Herdr GUI** (`bootstrap/manifests/ecosystem/agent-clis.txt`):
  unpinned. With the agents stack enabled, hook 51 installs a missing, eligible
  launcher from its official installer, including the `herdr-app` desktop GUI.
  Each manifest row declares `always` or `desktop`. Desktop rows also require
  the platform's effective desktop selection. See the manifest for exact
  membership and installer URLs. The installer and checker report architecture
  exclusions for selected rows. The vendor or the package manager that owns an
  existing copy controls its updates. The baseline refresh skips agent version
  bumps. In human-readable mode, `omd check` shows the standard output of each
  successful `--version` probe for an eligible launcher.

### uv tool requirements

Use `name` or `name==version` in `bootstrap/manifests/ecosystem/uv-tools.txt`.
Prefer an exact pin for each tool. Add a literal TAB and an owner from
`bootstrap/manifests/stacks.txt` to limit the row to a stack. A single-column
row is core. A `#` starts a comment. Readers ignore whitespace-only lines
and validate every row before selecting tools.

- Names match `^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$`.
- Versions use dot-separated release numbers. They can start with a positive
  epoch followed by `!`. They can end with these optional parts in order:
  `aN`, `bN`, or `rcN`, then `.postN`, then `.devN`, then `+local`.
  Each number matches `0|[1-9][0-9]*`. Local labels use dot-separated groups
  of lowercase letters and digits. A digits-only group follows the same
  number rule. For example, `tool==2!1.2rc1.post2.dev3+build.4` is valid.
- The manifest rejects extras, URLs, markers, version ranges, wildcard pins,
  and spaces inside the requirement.

`bootstrap/scripts/check.sh` validates the same declared inventories the
installers consumed instead of a second tool list: apt manifests through
`dpkg-query`, pacman manifests through `pacman -Q`, Brewfiles through
`brew bundle check`, the mise configuration through `mise ls --current --missing`, the
ecosystem manifests through the checks below, the completion manifest through the
installer's `check` action, and the font manifest's family and faces through
Fontconfig on Linux or the user font directory on macOS. Adding an ordinary
manifest entry therefore extends the check without editing it. Hook 60 calls
this script on every apply and passes the effective desktop and stack choices.

Run `bash bootstrap/scripts/check.sh [config-file]` to check an existing
installation on demand. The optional argument selects the chezmoi config that
contains the persisted desktop and stack choices. Omit it to use the normal chezmoi config.
The check fails when PATH selects an executable for a Go or uv manifest entry
other than the one its installer owns. It evaluates the hook PATH built by `check.sh`: user-local bin
(`$HOME/.local/bin`), mise shims, Homebrew's executable directory on macOS, then
the Go install directory when the Go stack is enabled. These directories
precede the inherited PATH.
For selected Go tools, the checker compares the command path and module version
in `go version -m` output with the manifest. The checker and installer each
resolve the Go executable once from `/` with `mise which go` and ask that
executable for its install directory. On Unix, Go's defaults apply and the
managed mise config disables its `GOBIN` injection for the Go stack. When
`go env GOBIN` succeeds with an empty value, the checker and installer use
the first entry of `go env GOPATH` plus `/bin`.
Shell startup uses inherited Go variables to select its baseline PATH entry.
If you customize `GOBIN` or `GOPATH` in `env.sh` or with `go env -w`, add
the Go binary directory to PATH in `env.sh` with `path_reorder_front`.
For selected uv tools, the checker reads `uv tool list` once using the global
mise-selected uv executable. A pinned row requires the listed version to
match its pin. An unpinned row only requires a listing.
It also reports installed uv environments for manifest entries with a missing
interpreter or a Python version that differs from the recorded or global
mise-selected version.
The uv installer and health check resolve `mise which python` from `/` to use
the global selection, including the user's `config.local.toml` overlay,
independently of project configuration in the caller's directory.
The uv installer rebuilds unhealthy environments and uses `--python` with that
interpreter. A change to the repository's active Python or uv pin reruns
hook 50. Its mise hash covers the rendered configuration with the Node entry
omitted. If you change Python only in `config.local.toml`, install the new
Python and rebuild the uv tools manually.

```bash
(cd / && mise install python)
source_dir="$(chezmoi source-path)"
bash "$source_dir/bootstrap/scripts/install-uv-tools.sh" \
  "$source_dir/bootstrap/manifests/ecosystem/uv-tools.txt"
```

The standalone installer reads stack choices from the active chezmoi config
using the source checkout that contains the script. If you use a different
config, pass `--config /path/to/chezmoi.toml` before the manifest argument.
For an ecosystem version mismatch, use the repair command printed by
`check.sh`. The uv repair command also covers unhealthy uv environments. It
passes the active config and the check's effective stack selection, including
an explicit empty selection when all stacks are off.

Related low-risk dependency updates may share a merge request when they use the
same validation path and remain easy to review and roll back. Keep major,
breaking, or independently risky upgrades isolated, and explain the grouping
and validation in the merge request description.

If you touch the install flow itself, keep the change scoped and review the
relevant entrypoint under `bootstrap/scripts/install-*.sh` before merging.

### Baseline Refresh

Review the baseline monthly, during the first weekend of each month. A review
does not require changing every pin or adopting every new major release. Handle
relevant security fixes, approaching end of support, and defects that block
normal use without waiting for a routine refresh. Reassess the cadence if
upstream activity or validation cost changes substantially. This document
defines the maintenance policy; it does not create a scheduled job.

Apply the [agent CLI dependency rule](#dependencies) during baseline refresh.
Review their installer integration if needed and leave release selection with
the vendors.

Follow each ecosystem's established version-selection practice rather than
uniformly choosing the newest release. Select a supported release line first,
then normally take its latest compatible patch. Use upstream recommendations,
support policies, and relevant ecosystem compatibility evidence; a release
listing alone does not establish community adoption. When adoption evidence is
unclear, retain the supported baseline unless there is a concrete reason to
change it. Record that uncertainty rather than calling a version mainstream.

- **Node.js**: Follow the [LTS
  recommendation](https://nodejs.org/en/about/previous-releases). Prefer Active
  LTS for the shared baseline; retain a supported Maintenance LTS line when
  ecosystem compatibility warrants it. A new LTS designation alone does not
  require a branch change.
- **Go**: Choose within the [supported stable
  lines](https://go.dev/doc/devel/release#policy), considering ecosystem
  adoption and support from gopls, Delve, and golangci-lint together. Do not
  invent an LTS policy or require the newest line.
- **Python**: Prefer a mature, broadly supported branch with [upstream
  maintenance](https://devguide.python.org/versions/), normally in bugfix
  support. Check relevant libraries and tooling before changing branches;
  neither the newest release nor a fixed one-version lag is the rule.
- **Development CLIs and validation tools**: Follow each project's recommended
  stable channel or maintained major line and its runtime requirements. Check
  release notes for breaking changes and known regressions, including minor
  releases of tools still at version 0.x; do not assume every latest release is
  suitable.
- **System packages and desktop assets**: Keep package-manager ownership.
  Check separately pinned assets against upstream releases. For a Maple Mono
  bump, update `MAPLE_MONO_VERSION` and `MAPLE_MONO_SHA256` with the new version
  and verified archive digest. Change `MAPLE_MONO_ARCHIVE` only if upstream
  renamed the asset. Change `MAPLE_MONO_RELEASES_URL` only if the release
  location moved.

#### Run the Review

Use the repository skill
[`refresh-devenv-baseline`](../.agents/skills/refresh-devenv-baseline/SKILL.md)
for the execution workflow. It covers the starting point, version decisions,
validation, authorized delivery, and result reporting.

Invoke it from a chat working in this repository:

```text
Use $refresh-devenv-baseline to review and refresh this repository's baseline.
```

Keep the execution host, schedule, notification destination, and standing
permissions in the task configuration. Have the task invoke this skill.
Run it manually before enabling recurring execution. Verify both the checks
and delivery to the intended destination. Creating the skill does not create
a schedule or authorize commits, pushes, PRs, merges, or live installation.

The skill files are repository metadata. Git includes them through a narrow
exception in `.gitignore`. `.chezmoiignore` keeps them out of the home
directory.

## Removing Things

Removing a default is as significant as adding one. Before removing:

- Confirm the default is not used by bootstrap scripts or smoke tests.

## Validating Local Environment Boundaries

`$XDG_CONFIG_HOME/oh-my-devenv/env.sh` holds persistent non-secret shell
environment such as `GOPRIVATE`, `GONOSUMDB`, and `GONOPROXY`. Bash and Zsh read
it; bootstrap does not. `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env` holds
bootstrap-only controls such as `GOPROXY` or `DOTFILES_FORCE_REINSTALL`. Neither
file may change
`XDG_CONFIG_HOME` or `XDG_DATA_HOME`. Configuration uses only `$HOME/.config`.
Leave `XDG_CONFIG_HOME` unset or set it to exactly that path. Apply, direct
bootstrap installers, `check.sh`, and `uninstall.sh` reject other values.
Shells warn once and use the fixed root. Export a custom
absolute `XDG_DATA_HOME` before the shell or chezmoi starts.

To validate the consumer boundary:

1. Create the file from
   [`docs/local-overlay-examples/env.sh.example`](local-overlay-examples/env.sh.example)
   and add a test export such as `export GOPRIVATE='<private-module-prefixes>'`.
2. Open a fresh Zsh and confirm it is visible:

   ```bash
   zsh -lc 'source "$HOME/.zsh/env.zsh"; printf "%s\n" "${GOPRIVATE:-<unset>}"'
   ```

3. Open a fresh Bash and confirm it is visible:

   ```bash
   bash -lc 'source "$HOME/.bash/env.bash"; printf "%s\n" "${GOPRIVATE:-<unset>}"'
   ```

4. Create `bootstrap.env` from its example, add a test entry such as
   `GOPROXY=https://goproxy.example.invalid`, and confirm bootstrap
   sees it:

   ```bash
   bash -lc 'source bootstrap/scripts/common.sh; printf "%s\n" "${GOPROXY:-<unset>}"'
   ```

The shell checks should agree with each other; the bootstrap check should
reflect
`bootstrap.env` independently.

## Security

- `gitleaks` scans staged diffs on every commit via `pre-commit`. Bootstrap
  smoke tests run in CI only (see CI section below), not as a pre-commit hook.
- Secrets and credentials never live in this repository. They stay in local
  overlays or user-owned stores (`$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh`,
  `$XDG_CONFIG_HOME/oh-my-devenv/git/config`,
  `$XDG_CONFIG_HOME/oh-my-devenv/git/hooks/*`, `~/.ssh/config.d/*.conf`, `uv
  auth`, `~/.npmrc`).
- `bootstrap/scripts/common.sh` deliberately reads only
  `$XDG_CONFIG_HOME/oh-my-devenv/bootstrap.env`, never `env.sh` or `secrets.sh`.
  If Codex, Claude Code, or another automation needs tokens, launch it from a
  shell that explicitly sourced `secrets.sh` or use that tool's own secret/env
  injection.
- The baseline's managed `mise` config turns GitHub Artifact Attestations
  verification off. This is a reliability tradeoff for shared egress
  environments (local Linux VMs, shared CI runners, corp NAT) where anonymous
  GitHub API rate limits can otherwise break a clean install before the
  toolchain is usable.
- The Linux font installer accepts a resumable alternate download URL on
  supported Arch and Ubuntu desktops, but always verifies the repository-pinned
  SHA-256 digest and required PostScript names before replacing a baseline-owned
  font directory.
- To validate or dogfood the stricter path, opt back in explicitly with
  `MISE_GITHUB_ATTESTATIONS=true MISE_AQUA_GITHUB_ATTESTATIONS=true chezmoi
  apply`.
- Report suspected exposed secrets privately to the maintainer; do not open a
  public issue or MR.

## CI

`.github/workflows/ci.yml` is the only workflow. It runs on every pull
request, on every push to `main`, once a week, and on manual dispatch. The
weekly run catches upstream drift in unpinned layers when nobody pushes. A new
push to a pull request cancels the previous run. Runs on `main` are never
cancelled by a newer run, so every commit gets a complete run.

`ci-gate` is the only required status check on `main`. It requires success from
each job selected by the scope and a skipped result from each excluded job.
Add a new job to its `needs` list. Renaming
`ci-gate` requires the same change in the branch protection rule. Do not add a
workflow-level `paths` filter: a filtered workflow leaves `ci-gate` pending, and
the pull request cannot merge.

- `changes` lists the paths that a pull request changes and runs
  `bootstrap/scripts/ci-needs-checks.sh` to select a scope:
  - `none` skips documentation and platform jobs for changelog and design prose.
  - `docs` runs `docs-checks` for allowlisted prose. The job runs
    `bash bootstrap/scripts/run-smoke-tests.sh --docs` on `ubuntu-latest`.
  - `full` runs Unix smoke tests, Windows Pester tests, and apply jobs, except
    that a pull request skips `apply-macos`. It covers paths outside the allowlist,
    including documents read by other tests. An empty path list also selects
    `full`.

  The Unix `smoke` job runs all phases with
  `bash bootstrap/scripts/run-smoke-tests.sh --jobs 4` on Ubuntu, Arch, and macOS.
  The Ubuntu leg runs ShellCheck for all rendered Bash platform variants.

  A pull request that changes paths from several scopes uses the broadest
  scope. Pushes to `main`, weekly runs, and manual runs use `full`.
  `bootstrap/scripts/ci-needs-agents.sh` selects real agent installs for pull
  requests touching the integration, including hook 22, desktop manifests,
  and their apt, pacman, or Homebrew installers. Scheduled and manual runs enable agents.
  On macOS, only those two run real agent installs.
  Other pull requests and pushes to `main` disable them for full apply.
  Smoke tests use fixture installers regardless of the event.
- `secret-scan` runs `gitleaks` over the repository tree in every scope to catch
  committed secrets.
- `smoke-tests-linux`, `smoke-tests-macos`, and `smoke-tests-arch` run
  `run-smoke-tests.sh` on `ubuntu-latest`, on a hosted Intel Mac with the system
  `/bin/bash` (Bash 3.2), and in an `archlinux:base` container. The suite does
  not depend on the Mac architecture, and hosted Apple Silicon runners are
  scarce, so only `apply-macos` uses one. The suite
  renders and syntax-checks the baseline, validates contracts and deployment
  boundaries, and exercises selected behavior with stubs and temporary roots.
  The runner sources the phases in `bootstrap/tests/smoke/` in order, including
  the documentation checks.
  Only `smoke-tests-linux` runs ShellCheck. The suite renders each Bash template
  for every platform arm, so one host lints all of them.
  The Linux job also runs the pinned shfmt, actionlint, and zizmor hooks from
  `.pre-commit-config.yaml`. actionlint and zizmor check the workflow. zizmor
  requires each action to be pinned to a full commit SHA. Dependabot updates
  the SHA and its version comment together. [`.github/dependabot.yml`](../.github/dependabot.yml)
  sets a cooldown for `github-actions` version updates.
- `apply-macos` runs on `main`, weekly, and manual runs, but not on pull
  requests. Hosted Apple Silicon runners are scarce, and GitHub cancels a job
  that gets none. For changes to macOS installation behavior, push the branch
  to this repository and follow the [pre-merge checks](#review-expectations).
  When the job on `main` is cancelled without a runner, rerun it.
- `apply-linux`, `apply-ubuntu-desktop`, `apply-arch`, and `apply-macos` run in
  parallel with the smoke jobs. Each runs `bootstrap/scripts/ci-apply.sh` on a
  clean runner. Each tries to restore the Go build cache and saves it after a
  miss. The weekly run does neither, to prove a clean build. The Go module
  download cache is never restored, so every run proves that the pinned modules
  remain installable:
  - `apply-linux` uses `ubuntu-latest` without the desktop baseline.
    All apply jobs use the fixed `$HOME/.config` root.
  - `apply-ubuntu-desktop` uses an `ubuntu:26.04` container,
    `apply-arch` uses an `archlinux:base` container, and `apply-macos` uses
    `macos-latest`. These three enable the desktop baseline.
- `apply-linux-minimal` uses `ubuntu-latest`. It starts with the public
  unattended init options and sets the desktop baseline and every stack to
  `false`. It runs the same round trip without a Go build cache.
- `apply-linux-installer` runs `bootstrap/install.sh` in a bare Ubuntu
  container with no Git, curl, chezmoi, or CA certificates installed. It uses a
  local Git mirror of the checked-out commit. It checks the dry run, unattended
  installation with the `minimal` preset, checkout and environment health,
  refusal to select a preset again, and reapply. It runs
  `omd uninstall --confirm --no-backup`, verifies launcher removal, and checks
  that `omd check` reports the missing managed files, launcher, and mise
  toolchain.
- `unit-tests-windows` runs `bootstrap/windows/tests/Invoke-Tests.ps1 -CI` with
  parallel Pester jobs in isolated processes. The worker count is set in
  [the CI workflow](../.github/workflows/ci.yml). The job lints the PowerShell
  helpers, profile, and rendered hooks.
  Pester includes a stubbed full apply to a temporary destination with an
  isolated profile, backup root, and User Path registry key.
- `apply-windows` applies, reapplies, uninstalls, and restores the configuration
  under the hosted runner user's home. It uses native OpenSSH and checks rejection
  of unsafe ACLs on a managed config and a local drop-in. Both Windows apply jobs
  use the Go build cache under the same rules as the Unix apply jobs.
- `apply-arm64-windows` runs the same round trip on the native ARM64
  `windows-11-arm` runner. A prior step provisions WinGet and the ARM64 Visual
  C++ runtime, and registers Windows Terminal again for the runner user.
- All Windows jobs install chezmoi with WinGet, as the README does, and check
  that the resolved chezmoi matches the runner architecture.
- All Windows jobs log the PowerShell version and effective execution policy.
  The hosted apply jobs also log rendered home paths and the Git include origin.

`ci-apply.sh` runs the following round trip on macOS and Linux.

1. Seed pre-existing user files. The minimal job creates the configuration
   with `chezmoi init --no-tty` and closed stdin. The other jobs render the
   chezmoi config at its default location.
2. Require a successful apply, then validate standalone
   `omd check --format json` against the same config. Check its exit code,
   schema version, required IDs, and statuses. When the job selects the desktop baseline,
   require evidence that hook 22 entered the desktop installation branch
   on the first apply and on restore. Confirm the first-run backup contains the
   seeded Zsh and mise files.
3. Apply again without changes. Hooks 50 and 51
   must stay skipped. Hook 55 runs on every apply. The standalone check must
   still pass.
4. Run `uninstall.sh --confirm --no-backup`. The main chezmoi `scriptState` and
   `entryState` buckets must be empty, and the check must fail.
5. Apply again. The final hook must rerun, and the check must pass.

The script refuses to run unless `CI=true`, because it uninstalls from `$HOME`.

On Windows, the apply fixture also validates the standalone JSON report after
each successful apply. Hook 60 retains text output on both platforms.

Agent-enabled full apply jobs require hook 51 install or already-present
evidence, a standalone agent check record, and a fresh-shell `--version` for each eligible row.
The fresh shell records the version, resolved launcher path, runner
architecture, and launcher type or architecture. The Ubuntu
host job excludes desktop rows. Desktop-enabled jobs reject a `desktop-off`
decision. Linux, native Apple Silicon, and Windows x64 jobs reject any
architecture skip. For an allowed skip, both hook 51 and the standalone check must report
it. Intel Macs skip the GUI. Windows ARM64 skips both selected Herdr tools.
An excluded row receives no version probe or cold install.

A preinstalled eligible Unix launcher leaves cold installation unverified on
that runner. Windows tests each such launcher in a disposable user profile
with the target absent. For a cold `herdr-app`, the fixture first installs
`herdr-core` only if missing and refreshes Path before installing the GUI.
The fixture logs the persisted user Path, checks PowerShell profile bytes, and
verifies that the resolved launcher is inside the disposable profile and passes
`--version`.

The smoke suite is scoped to source-level bootstrap behavior and safe fixture
operations. The [validation policy](../CONTRIBUTING.md#local-validation)
identifies the documentation fixtures that are part of that contract; other
documentation prose remains governed by targeted review. Hosted full-apply jobs
do not cover every hardware model, OS version, or existing-machine state.

Use [`docs/04-macos-preflight.md`](04-macos-preflight.md) when a concrete macOS
concern falls outside the hosted runner coverage. Record the result in the
review description.

## Disposable environment reset

Run `omd uninstall` to preview baseline removal on Unix or native Windows.
Review the candidate paths, then run `omd uninstall --confirm` to remove them.
A successful removal deletes the deployed `omd` launcher files. To run another
preview after removal, use the uninstaller directly from the retained checkout.

On Unix, use the default configuration selected by chezmoi for your home
directory. On Windows, put `--config <path>` before the subcommand to select a
specific config that targets your home directory. For another destination, run
`bootstrap/windows/uninstall.ps1` with `-Destination` and `-ProfilePath`.
With `-Apply`, also pass the apply configuration with `-Config` and a backup
directory with `-BackupRoot`. Reuse the fixture's registry and state file with
`-RegistryPath` and `-StatePath`. Windows requires a verified profile backup and
rejects `--no-backup`.

Run `bootstrap/scripts/uninstall.sh` directly on Unix when you need to tear down only what
this baseline's `chezmoi apply` put on disk — for example a throwaway Linux
container, a CI scratch image, or a VM you are about to re-image. The script is
intentionally narrow: it does **not** remove apt/Homebrew packages, mise shims,
or language runtimes the bootstrap installed; it only reverses chezmoi-managed
destination files, including files under `~/.config`, the completion
assets enumerated by `install-shell-completions.sh list`, and the marker-owned
Maple Mono user-font directory. The source checkout stays in place. The
`chezmoi managed` call requests plain line output with `--format=`. Uninstall
retries enumeration on a selection validation error and stops if enumeration
still fails. Like the bootstrap hooks, the script
sources `bootstrap/scripts/common.sh`, so it resolves the XDG directories and
loads `bootstrap.env` before it computes any path.

The Unix uninstaller keeps `chezmoi-first-run-backup` in place. Set the same
`XDG_STATE_HOME` as the original apply when invoking the uninstaller. First-run
backups also stay in place when you pass `--no-backup`.

Uninstall preserves the Oh My Zsh directory because bootstrap can reuse it and
it can contain custom plugins and themes. To remove Oh My Zsh, back up your custom
files and use the removal command from the uninstall preview.

On Windows, uninstall keeps agent binaries and vendor-specific `Path` entries.
If the baseline added and recorded `%USERPROFILE%\.local\bin`, uninstall
keeps the user `Path` entry and its ownership record when files remain in the
directory after the removal. Uninstall removes one exact occurrence when the
directory is empty or absent. Pass `-RemoveNonEmptyBinPath` to the direct
Windows uninstaller to remove the recorded entry even when the directory is
non-empty.

### Restore first-run backups

Run `omd restore [<timestamp>]` to preview the first-run backup. With several
snapshots, the command lists their timestamps and file counts. Pass the
timestamp you want to preview. Add `--apply` after reviewing the per-file
actions. Apply fills missing files. It leaves identical files and conflicts
in place. Review conflicting contents before merging them manually.

After confirmed uninstall, use the recovery command it prints. Replace
the example path with the retained source checkout.

```bash
bash "/path/to/source/bootstrap/scripts/omd.sh" restore
```

```powershell
pwsh -NoProfile -File "C:\path\to\source\bootstrap\windows\omd.ps1" restore
```

Use the same backup root as the first apply. Restore reads `XDG_STATE_HOME`
on Unix or `OH_MY_DEVENV_WINDOWS_BACKUP_ROOT` on Windows from the selected
chezmoi configuration's `scriptEnv`. Pass `--config <path>` before `restore`
if the first apply used a nondefault configuration. On Unix, restore bypasses
`bootstrap.env` so it works while that file needs repair.

Restore checks the entire selected snapshot before it writes. A link,
unsafe ancestor, overlay at a target or parent path, or file required as a
directory stops recovery. Windows allows the exact local profile path
selected by Hook 15 outside HOME. The default is the current user's
all-hosts profile. If Hook 15 used `OH_MY_DEVENV_WINDOWS_PROFILE_PATH`,
set the same value in the shell that runs restore.

After a confirmed uninstall and restore, the next `chezmoi apply` replaces
restored files at managed paths with the baseline versions. Hook 10 first
saves those files in a new first-run backup. Review the snapshot path that
Hook 10 prints. Merge any settings you need into your local overlays.
Run `omd where` with the same configuration to find the `backup_root` again.

### Defaults and flags

- **Dry-run by default.** Running the script with no flags prints
  preview lines and exits `0` without deleting files or clearing state.
  In plain mode, look for `[would] remove` and `[would] skip`. The
  `[would] reset` lines name the main chezmoi `scriptState` and `entryState`
  buckets. Read the preview before you add `--confirm`.
- **`--confirm`** archives the removal candidates under
  `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-uninstall-backup/<UTC-timestamp>/`
  before deleting them. Pass `--no-backup` to skip the archives in a
  disposable environment. The file archive includes dangling symlinks. After
  removal succeeds, the script clears the main chezmoi `scriptState` and
  `entryState` buckets using the same source and default configuration as its
  managed-file inventory. This permits `run_once_` and `run_onchange_` hooks to
  run again on a later `chezmoi apply` or `chezmoi init --apply`. Other state
  buckets remain unchanged.
- **`--no-backup`** only makes sense together with `--confirm`; it skips the
  pre-delete archive.

### Overlays are never deleted

The script reads
[`bootstrap/manifests/local-overlays.tsv`](../bootstrap/manifests/local-overlays.tsv)
and logs `[would] skip overlay-protected` in a plain preview for each matching
user-owned path. A match protects the path even if it appears in chezmoi's
managed-file list.

Completion candidates must carry the installer's ownership marker at both
current and obsolete targets. The script rechecks ownership immediately before
deletion. It preserves unmarked files and symlinks in the completion directories.

### Chezmoi `--source` checkouts

Uninstall preserves the source checkout at every location, including
`~/.local/share/chezmoi`. Remove it manually if needed. To restore from a retained
checkout, run `chezmoi --source=/absolute/path/to/retained-checkout apply`.

### CI Coverage

The smoke suite exercises the dry run, `--confirm`, and `--confirm --no-backup`
under isolated HOME and XDG roots (on Bash 3.2 in the macOS job). Each confirmed
run has a guard that rejects the real home directory. Tests inspect backup
archives, verify both script-state resets, and check that overlays, unowned
completions, unrelated files, and the source checkout survive. Inspect the dry
run before using `--confirm` on a real machine.

## Related Documents

- `docs/README.md` — documentation index and reader routing.
- `README.md` — user-facing bootstrap instructions and repository tour.
- `docs/01-onboarding.md` — five-minute first-run walkthrough (ordered steps
  from clean laptop to baseline).
- `docs/02-reference.md` — bootstrap hooks, installed tools, day-to-day
  commands, and common environment variables and flags.
- `CONTRIBUTING.md` — contributor workflow and scope rules.
- `docs/design/01-release-and-versioning.en.md` — release and versioning policy.
- `CHANGELOG.md` — human-readable release history. Every PR that ships a
  user-visible change updates its `[Unreleased]` section.
