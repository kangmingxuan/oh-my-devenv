# Technical Design: Optional Toolchain Stacks

Status: accepted. Phase 1 (the Go stack) shipped in v0.6.0. Phase 2 (section 10) shipped in v0.7.0. Phase 3 is deferred. See section 6. The agents stack first shipped in v0.9.0. Section 11 records the 2026-12-05 core and GUI design.

## Decisions and Ownership

The maintainer provided these proposals and feedback on 2026-11-29.

| Decision | Note |
| --- | --- |
| Let users skip a language toolchain they do not need | The maintainer proposed this, with Go as the example. |
| Deliver in small steps | Go first, then the other stacks, then install profiles. |
| Python and uv are core | The maintainer said Python and uv could be core. The design puts them in core. |
| Phase 1 plan | The design author proposed one Go switch, on by default, with no uninstall on disable. The maintainer raised no objection to the phase 1 plan. |
| Phase 2 plan | The design author summarized the section 10 decisions. The maintainer agreed with them. |
| Defer phase 3 | The design author recommended deferring install profiles until a concrete need appears. The maintainer agreed. |

The design author made the remaining decisions (D2–D11 and section 5) within that scope after three design reviews.

On 2026-12-26, the maintainer decided to keep the four stacks in
[`stacks.txt`](../../bootstrap/manifests/stacks.txt) for `1.x` (`go`, `node`,
`python-tools`, and `agents`). Keep extra language toolchains, such as Rust and
.NET, outside the built-in stacks. Adding, renaming, or removing a required
stack is a [major change](01-release-and-versioning.en.md#1x-compatibility-and-version-bumps).
Stack IDs and prompt texts are frozen public API. Saved configurations can
lack a key for an added or renamed stack. `stack-enabled` fails closed on a
missing required key, and `omd update` does not re-initialize the configuration.
Use project configuration, the
[machine-local `config.local.toml` overlay](../local-overlay-examples/README.md#mise-machine-local-configuration),
or native tools such as `rustup`, a vendor SDK installer, or WinGet.

On 2026-12-27, the maintainer made `go` opt-in by default for interactive init
and every bootstrap preset. Existing machines keep their saved selections.

## 1. Problem

Before optional stacks, the baseline declared the same runtimes and ecosystem tools on every supported platform. A user who never wrote Go still got Go, `golangci-lint`, `gopls`, and `dlv`, completions for `golangci-lint` and `dlv`, and a managed shell environment that set `GOPATH` and `GOBIN` and added `GOBIN` to `PATH`.

A local mise setting such as `disable_tools` can remove a tool from mise's effective inventory. It does not reach the separate Go tool installer, the environment setup, or the completions, so it is not a toolchain switch (see section 5).

## 2. Goals and Non-Goals

Goals:

- Let each machine opt out of a language toolchain as one unit.
- Enable `node` and `python-tools` by default in interactive init. Keep `go` and `agents` off by default in interactive init and every [bootstrap preset](../../bootstrap/manifests/presets.tsv). Reinitialization keeps saved answers through `promptBoolOnce` in [the init template](../../.chezmoi.toml.tmpl) (see D2).
- Keep configuration files and manifests as the single source of truth.
- Cover macOS, Ubuntu/Debian, Arch Linux, and native Windows with the same model.

Non-goals:

- Switches for individual tools.
- Uninstalling a stack when the user turns it off.
- Install profiles such as `minimal` or `dev`. Phase 3 designs them on top of stacks.
- Changing which Python manages uv tools. Python stays in the core layer.

## 3. Terms

- **Core**: always installed. Core contains the shell setup, Git, mise, Python, uv, and `pre-commit`. This repository's own workflow needs `pre-commit`, so it is core.
- **Stack**: one toolchain or tool set that a machine can turn off as a unit. A stack owns its applicable baseline mise entries, ecosystem tools, completions, environment variables, `PATH` entries, and checks.
- **Desktop baseline**: the existing persisted `desktopBaseline` choice. Its default depends on the platform. This design does not change it.

Planned stacks:

| Stack | Members | Phase |
| --- | --- | --- |
| `go` | mise `go` and `golangci-lint`; `go-tools.txt` (`gopls`, `dlv`); completions for `golangci-lint` and `dlv`; `GOPATH`, `GOBIN`, the `GOBIN` directory, and the `GOBIN` `PATH` entry; their checks | 1 |
| `node` | mise `node` | 2 |
| `python-tools` | `ruff` and `basedpyright` from `uv-tools.txt`, and the `ruff` completion | 2 |
| `agents` | Codex CLI, Claude Code, Antigravity CLI, and `herdr-core` where supported. `herdr-app` also requires the effective desktop selection. See the [ordered manifest](../../bootstrap/manifests/ecosystem/agent-clis.txt). | 4 |

## 4. Decisions

### D1. The unit is a stack

One switch covers a whole toolchain. Per-tool switches would multiply prompts, test states, and contract surface without a concrete need. A user who wants Go without `dlv` can still add or pin tools through the existing overlays.

### D2. Data model: `[data.stacks]`

Store one boolean per stack under `[data.stacks]` in the chezmoi configuration:

```toml
[data.stacks]
    go = true
```

`.chezmoi.toml.tmpl` asks once with `promptBoolOnce` for `stacks.go`. The prompt default is `false`. Tests with chezmoi v2.73.2 confirm that this dotted path keeps a stored `true` or `false`. A stored value wins over a `--promptBool` answer unless `--prompt` forces the once prompts.

chezmoi also has `promptMultichoiceOnce`. Phase 1 has one stack, so a yes/no prompt is the direct fit, and a boolean per stack keeps each value independent. Phase 2 revisits the prompt shape.

Users change the selection in one of these ways:

- Run `chezmoi init --prompt` and answer again.
- Edit `stacks.go` in the chezmoi configuration file, then apply.

To enable Go in an unattended first init, pass `--promptBool 'Install Go toolchain stack=true'` together with answers for the other prompts. The prompt text is part of this interface, so it stays stable after release.

### D3. A missing key is an error, not a default

> **Historical phase 1 procedure.** The [maintenance guide](../03-maintenance.md#release--rollout) supersedes the upgrade and recovery instructions below.
> For routine updates, run `omd update` or plain `chezmoi update`. If a required boolean is missing or invalid, correct it with `chezmoi edit-config` first, then run `chezmoi apply`.

A configuration without `stacks.go` fails with a message that says to run `chezmoi init`. The repository rule against fallback loaders favors this. A runtime default would also let an existing machine apply without answering the new question until its configuration is next regenerated.

When reading saved configuration, `check.sh` and `check.ps1` both reject a missing or non-boolean `desktopBaseline` and direct the operator to `chezmoi init`. `.chezmoiignore` and templates that read `desktopBaseline` call the shared `desktop-baseline` partial, which rejects a present non-boolean value before managed writes or hooks run regardless of `stacks.agents`. An omitted desktop key renders `false` so `chezmoi managed` can list targets. An explicit desktop argument to the checker takes precedence over its saved value.

The shared `stack-enabled` partial validates the keys under `stacks`, while `desktop-baseline` validates `desktopBaseline`. Both print `true` or `false`. Template conditionals must compare the output explicitly with `"true"` or `"false"`, because the string `"false"` is truthy in a template conditional; argument and switch sites render the output text directly. `stack-enabled` fails on a missing key or non-boolean value; `desktop-baseline` fails on a present non-boolean value and leaves missing saved-choice rejection to the platform checkers.

chezmoi applies entries one at a time and renders each entry when it applies it, so a failure in a later template can follow earlier writes and `run_before` hooks. To reject invalid stack choices before repository `run_*` scripts and managed-target writes, `.chezmoiignore` calls `enabled-stacks`, which calls `stack-enabled` for each inventory key. chezmoi renders `.chezmoiignore` while it reads the source state. A test with chezmoi v2.73.2 confirmed that a `fail` there stops apply before a `run_before` script runs and before any managed file is written. The guarantee does not cover chezmoi's own command hooks or its persistent state.

Commands that evaluate `.chezmoiignore`, including `apply` and `managed`, run this guard. `chezmoi execute-template` skips `.chezmoiignore`; a probe reaches the check only when its template calls the partial. `uninstall.sh` and `uninstall.ps1` call `chezmoi managed`, so they also fail until the active configuration supplies a valid `stacks.go` boolean. `chezmoi init` is one way to restore it.

This paragraph describes the phase 1 guard. Phase 2 requires all three stack
values to be booleans. See [P7](#p7-upgrade).

**Historical upgrade.** The upgrade path for an existing machine is one command: `chezmoi update --init`. It pulls the new source, regenerates the configuration (the prompt defaults to keeping Go), and applies. A plain `chezmoi update` updates the source checkout first, then fails with the `chezmoi init` message before it changes any destination file. Phase 1 documents this step in the CHANGELOG and the maintenance doc. Phase 2 adds keys and repeats this step once.

### D4. Declare membership where each item lives

| Item | How it declares Go membership |
| --- | --- |
| `dot_config/mise/config.toml.tmpl` | `go` and `golangci-lint` sit inside a stack conditional. |
| `bootstrap/manifests/ecosystem/go-tools.txt` | The whole file belongs to the Go stack. Hook 50 and check skip it when the stack is off. |
| `bootstrap/manifests/shell/completions.txt` | A second, optional column names the owning stack, for example `dlv<TAB>go`. A line without the column is core. |
| `dot_zsh/env.zsh.tmpl`, `dot_bash/env.bash.tmpl` | `GOPATH`, `GOBIN`, and the `GOBIN` `PATH` entry sit inside a stack conditional. |
| Unix hooks 50 and 55, `check.sh` | They call `setup_go_env` and add `GOBIN` to `PATH` only when the stack is on. `setup_go_env` creates the `GOBIN` directory, so an off machine must not call it. `check.sh` sets up the core `PATH` first, reads the flag, and then sets up Go if needed. |
| Windows PowerShell helpers | See D10. |

> 2026-12-04 decision: Unix drops the environment defaults recorded in this table. Go-aware bootstrap steps query Go for its install directory, and shell startup derives a PATH entry from the inherited or overlay environment. The Go stack disables mise's `GOBIN` injection on Unix.

> 2026-12-04 decision. Windows applies the same Go defaults. See the
> [Windows environment design](02-native-windows.en.md#environment-in-hooks).

> On 2026-12-04, the design author revised the shell PATH decision within the maintainer's PR C
> approval. Shell startup derives the Go PATH entry only from inherited values.
> If you set `GOBIN` or `GOPATH` in `env.sh`, add the Go binary directory to PATH
> in that file. This supersedes the earlier startup rule above.

The completions column changes a manifest format. Update every consumer of that contract in the same change:

- `install-shell-completions.sh` and the Windows `completions.ps1` reader validate the whole manifest before any change: column count, duplicates, and unknown stack names.
- `install` and `check` take the enabled stacks from their caller, through an explicit argument. They select the target entries before they probe for executables. A Go command that still sits on `PATH` after opt-out must not keep or regenerate its completion.
- `list` stays unfiltered. It enumerates every owned completion file in every stack state, so `uninstall.sh` and `uninstall.ps1` still remove orphaned Go completions.
- Pruning stays one pass over the enabled target set. This is the existing ownership contract.
- Callers that pass the enabled stacks: Unix hooks 55 and 60 through `check.sh`, Windows hooks 55 and 60.

A split inventory (one core file plus one file per stack) would also work with one prune pass. One file with an owner column keeps one parser schema and one inventory to read, so this design keeps one file.

### D5. Hook reruns follow the rendered state

> On 2026-12-02, the design author updated the hook 55 design within the maintainer-approved
> completion fix. On each apply, hook 55 reconciles selected completion
> targets from their current sources. It writes a managed file only if the
> target is missing or its bytes differ. This supersedes this document's
> earlier hook 55 hash and fingerprint rules.

Stack choices affect the rendered mise configuration. Hash the render so the trigger follows the effective configuration.

Rules:

- Hash the rendered mise configuration. Hook 40 hashes the full render. Hook 50 hashes the rendered configuration with the Node entry omitted. A Go version bump leaves these hashes unchanged on a Go-off machine.
- Hash Go-only inputs (`go-tools.txt`, `go-tools.sh`, `install-go-tools.sh`, `install-go-tools.ps1`) only when the stack is on.
- A stack that does not change the mise tool table, such as phase 2 `python-tools`, must change each affected hook through the inputs that hook consumes or through an explicit rendered flag.
- A Go toggle changes hooks 40 and 50 on both platforms. Hook 55 receives the effective stack selection on each apply. A Go toggle also changes hook 51 when agents is enabled because launcher lookup uses the Go-dependent path. Hook 60 receives the full effective stack selection on both platforms.
- Hooks 55 and 60 are `run_after` hooks on both platforms and run on every apply. Hook 55 reconciles selected completion targets from current sources, writes only missing or changed bytes, and prunes obsolete owned files.

### D6. Turning a stack off stops management; it does not uninstall

After the user sets `stacks.go = false` and applies:

- Managed shell and PowerShell configuration stops setting `GOPATH`, `GOBIN`, and the `GOBIN` `PATH` entry.
- The managed mise configuration no longer lists `go` or `golangci-lint`. Installed versions stay in place. The user can remove them with `mise uninstall`; `mise prune` removes only versions that no tracked configuration still uses.
- Hook 50 skips `go-tools.txt`. Binaries in `GOBIN` stay.
- The completion installer prunes its own marked Go completion files. Unowned files stay.
- Check no longer requires the baseline Go members or the Go ecosystem tools.
- On Windows, hook 15 stops adding `GOBIN` to the user `Path`. An entry that an earlier apply added stays, and so does its ownership record, so `uninstall.ps1` can still remove that exact entry.

Phase 1 adds the manual cleanup commands to the onboarding guide. Automatic uninstall risks deleting user-owned binaries in `GOBIN` and is not needed now.

### D7. A user-selected Go outside the stack is user-owned

A user can still select Go through `config.local.toml` while `stacks.go` is off. The managed configuration then does not set `GOPATH` or `GOBIN` and does not add a Go directory to `PATH`. A user who needs custom Go values sets them in the `env.sh` or `profile.local.ps1` overlay, and adds a custom Go bin directory to `PATH` there. Turning the stack on is the supported way to get the managed Go setup.

The general mise checks keep reading the merged configuration. They still report a missing or installed overlay Go. The checks get no name-based exclusions.

### D8. Keep mise idiomatic version files for Go off in the managed configuration

mise reads idiomatic version files only for tools listed in `idiomatic_version_file_enable_tools`; the default is `[]`. For `go`, the files include `go.mod` and `go.work`. If the managed configuration enabled them, an eligible file that selects a missing Go version could make mise install Go when auto-install is on, and bypass `stacks.go = false`. Keep `go` out of that list in the managed configuration. User overlays and project configuration stay user-owned under D7. PR #96 added `python` because Python is core.

### D9. Check reads the same flag as apply

`check.sh` reads saved stack choices through chezmoi. Its platform probe reads the saved desktop boolean unless the caller supplies the desktop argument.

`check.ps1` has two entry points, and both must work:

- Hook 60 passes the flag explicitly.
- A direct run (documented in the onboarding doc) passes nothing. `check.ps1` then reads `stacks.go` through the D3 partial with `chezmoi execute-template`, like `check.sh`.

`check.ps1` first sets up the core executable search path so it can find `chezmoi`. It resolves the stack and desktop selections before the profile, `Path`, ecosystem, and completion checks. An explicitly bound choice wins over its saved value. D3 defines the saved desktop validation.

### D10. Windows helpers take the flag as an explicit parameter

`dot_config/oh-my-devenv/powershell/environment.ps1` has two kinds of consumers. The deployed profile loads the deployed copy. Bootstrap code (`common.ps1`), the profile probe, and the Pester tests dot-source the source-tree file directly. A `.tmpl` rename would break the direct loads.

Rules:

- Keep `environment.ps1` and `profile.ps1` as plain PowerShell files.
- `Get-ManagedProfilePathEntry` and the hook-time `GOPATH`/`GOBIN` setup in `Update-HookPath` take an explicit Go parameter. They emit or set the Go entries only when it is on. Core-only callers request only the mise shims and `~/.local/bin`. The Go tool installer sets up the Go environment at its own entry point.
- Pass the flag through every consumer. The phase 1 call-site inventory:
  - Hook 15 (user `Path`).
  - Hook 30, which calls `Update-HookPath -Managed` itself, and the WinGet branch of `Install-Mise`, which calls it again. Both are core-only.
  - The completion wrapper `install-shell-completions.ps1` and its helper.
  - Hook 40, which calls `Update-HookPath -Managed`.
  - Hook 50, which calls `Update-HookPath -Managed` and then calls `Install-GoTool` directly from the dot-sourced installer. The installer's standalone setup does not run on dot-source, and `Install-GoTool` reads `GOBIN`. With Go on, hook 50 sets up the Go environment before it calls `Install-GoTool`.
  - The standalone entry points of the Go and uv tool installers.
  - `check.ps1`, the managed-profile check, the profile probe path, and `profile-probe.ps1`.
  - Both passes of the deployed profile, before and after it loads the local overlay.
- The deployed profile reads the flag from one small rendered data file next to it, under `dot_config/oh-my-devenv/powershell/`. A missing or malformed file is an error. The implementation may pick another route only if it keeps both files plain and gives the profile and the probe the same value.

### D11. Test fixtures render the mise template

`bootstrap/windows/tests/ci-configuration.ps1` reads the mise tool inventory with `include "dot_config/mise/config.toml.tmpl" | fromToml`. A template conditional breaks that parse on every Windows CI job, because the probe runs before the smoke and apply split. Change it to `includeTemplate`.

That probe passes `--config` for a fixture file that is not written yet, so it sees no `stacks` key. Give the probe the fixture's stack data at the call site, or write the fixture configuration before the probe. Seed `stacks.go` in every fixture that passes chezmoi data: the smoke suite's `--override-data` and `check_config` fixtures and the Windows fixture's active configuration.

## 5. Rejected Alternatives

- **mise `disable_tools`**: hides tools from mise only. It leaves the Go tool installer, completions, environment, and checks in place, so the switch would be partial.
- **A `bootstrap.env` variable**: Unix bootstrap scripts and Windows bootstrap consumers read this file. Stack selection must reach chezmoi templates, so it belongs in chezmoi data.
- **Treat a missing key as `true`**: smoother on upgrade, but an existing machine would apply without answering the question until its configuration is next regenerated. D3 explains the choice.
- **Profiles first**: a profile is a set of stack defaults. Without stacks there is nothing to group.
- **Uninstall on disable**: see D6.

## 6. Phases

1. **Go stack**: D2–D11 for Go on every platform, with tests and docs. This phase also proves the stack mechanism.
2. **`node` and `python-tools` stacks**: reuse the phase 1 mechanism. `uv-tools.txt` mixes core `pre-commit` with optional tools, so it needs per-entry ownership like `completions.txt`, not a whole-file skip. Decide separately whether to enable mise idiomatic version files for `python`.
3. **Install profiles**: named sets of stack and desktop defaults. `promptBoolOnce` keeps a stored answer, so a profile can seed a new configuration but cannot change a saved one through an ordinary prompt. Phase 3 decides how a user switches profile on an existing machine.
   - Status: deferred. The four stack choices and `desktopBaseline` each have a default and are simple to answer at first init. `chezmoi init --prompt` or an edit of the saved values in the chezmoi configuration changes them later. The profile switch on an existing machine would cost more than the prompts it avoids.
   - Revisit when the user sets up several machines with the same opt-outs, or when the number of choices grows enough that one-by-one answers become a burden. Then design the profiles from the actual machine types.
4. **`agents` stack**: Herdr and the agent CLIs, installed by the vendors' official installers. See section 11. Status: implemented.

## 7. Validation for Phase 1

Assert effects, not words. Hash comments may still name Go inputs.

- **Rendering**: the smoke suite renders every affected template on each platform branch with `stacks.go` on, off, missing, and malformed. Off renders a mise tool table without `go` and `golangci-lint`, and shell env files without `GOPATH`, `GOBIN`, or the `GOBIN` `PATH` entry. Missing and malformed fail with the `chezmoi init` message.
- **Hook triggers**: each D5 `run_onchange` hook renders differently between on and off.
- **Missing key**: a configuration without `stacks.go` fails in `.chezmoiignore` with the `chezmoi init` message, before any repository `run_*` script runs and before any managed file is written.
- **Transitions**: one disposable home with persistent state goes through on → off → off (unchanged) → on, with stubbed installers. Assert:
  - Go installer calls happen only when on.
  - uv tools and core completions stay available in every state. Where a hook reruns on a transition, its core operations still run. On the unchanged off reapply, the `run_onchange` installers skip, and valid completions stay.
  - Off creates no `GOBIN` directory on a clean home and keeps existing `GOBIN` binaries.
  - Owned Go completions are pruned when off, also when a Go command is still on `PATH`, and recreated when on. An unowned neighbor file stays.
  - On Windows, the recorded user `Path` entry and its ownership record stay when off.
- **Check**: `check.sh` and `check.ps1`, run directly and from hook 60, pass with on and with off, and fail with the `chezmoi init` message when the key is missing. An overlay-selected Go with the stack off is still checked by the general mise check.
- **Completions contract**: an unknown stack name, an extra column, and a duplicate fail before any change. `list` returns owned Go completions in both states. `uninstall.sh` and `uninstall.ps1` work with the new column and with Go on or off.
- **Windows**: Pester covers the profile data file, `Get-ManagedProfilePathEntry` with Go on and off, and the profile probe. PSScriptAnalyzer still passes.
- `pre-commit run --all-files` and CI pass. The existing CI apply jobs keep the stack on.

## 8. Docs to Update

- `docs/01-onboarding.md`: the new prompt, how to change it, and the manual cleanup after opt-out.
- `docs/03-maintenance.md`: the historical `chezmoi update --init` upgrade step.
- `docs/04-macos-preflight.md`: the preflight asks a fixed set of prompt answers and runs every Go tool. Add the Go prompt and declare Go on as a prerequisite for the full-stack signoff.
- `docs/02-reference.md` and the README where they list installed tools.
- `CHANGELOG.md`: the new option and the upgrade step.

## 9. Open Questions

- Resolved by `apply-linux-minimal`. It runs the Ubuntu round trip with all
  stacks and the desktop baseline disabled. It initializes through the public
  prompt options and omits the Go build cache step.

## 10. Phase 2 Design

Phase 2 adds the `node` and `python-tools` stacks and reuses the phase 1 mechanism. On 2026-11-29, the maintainer asked to continue in the agreed order and agreed with the design author's proposals below. Two design reviews covered the first draft and two fact-checks covered the revision. The design author incorporated their findings except where an item says otherwise.

### P1. Keys and prompts

- Add `stacks.node` and `stacks.python-tools` beside `stacks.go`. Each gets its own `promptBoolOnce` with the prompt default `true`. The prompt texts are `Install Node.js toolchain stack` and `Install Python tools stack`. They are stable `--promptBool` keys and contain no commas.
- Keep independent once-prompts and the existing boolean table. A later prompt redesign, such as a multichoice prompt, must keep this storage. A test with chezmoi v2.73.2 confirmed that a saved `stacks.go = false` survives an init that adds the two new keys.
- Go templates cannot write `.stacks.python-tools`, because the name contains a hyphen. Every reader goes through the P2 partial, which uses `index`.

### P2. One generic partial and one stack list

- Keep the known stack names in `bootstrap/manifests/stacks.txt`, one name per line. Templates, Bash, and PowerShell all validate owner names, so one list avoids three copies. The list holds names only. At this stage, prompts stayed in `.chezmoi.toml.tmpl`. Stack membership stays with each inventory. One design review proposed an inline list in the partial. The design author followed the other review's recommendation to keep the file, because the Bash and PowerShell manifest parsers also need the names.
- Replace `.chezmoitemplates/stack-go` with `stack-enabled`. Call it with a map: `includeTemplate "stack-enabled" (dict "data" . "name" "node")`. It fails on an unknown name, a missing value, or a non-boolean value, and prints `true` or `false`.
- `.chezmoiignore` loops over `stacks.txt` and calls the partial for each name. A configuration that lacks any key then fails before hooks and writes, as in D3.
- `check.sh` and `check.ps1` probe with `execute-template`, which skips `.chezmoiignore`. Their probes validate every listed stack, not only the ones they use.

### P3. Selection reaches every installer and checker

A changed hash schedules a hook, but the command it runs still needs the selection.

- Pass the enabled set as a space-separated argument in Bash and as `[string[]]$EnabledStacks` in PowerShell. A supplied empty string or empty array is a valid selection with no relevant stacks enabled. Omission must never mean "all tools" or "core only".
- Only the standalone uv installers and the direct environment checkers resolve an omitted set from the active chezmoi configuration. They probe with the source checkout that contains the script (`--source`), as `check.sh` does, and honor the selected config separately.
- Completions: replace the single `go` value in `install-shell-completions.sh` and the `-Go` switch in `install-shell-completions.ps1` and `Invoke-PowerShellCompletion` with the enabled set. `install` and `check` require an explicit set, as D4 requires today. Filter by exact membership before executable lookup. `list` takes no set, reads no stack values, and stays unfiltered for the uninstallers.
- For hooks 50 and 55, derive each installer's enabled stack argument from the owner columns of its selected manifest rows. Windows hook 55 also passes the effective Go option for Path setup.
- uv tools:
  - Unix: hook 50 passes its rendered set to `install-uv-tools.sh`. A standalone run without it resolves the set with `execute-template` and honors `--config`.
  - Windows: hook 50 dot-sources `install-uv-tools.ps1` and calls `Install-UvTool`, so `Install-UvTool` takes `-EnabledStacks`. The script entry point resolves an omitted set from its source checkout and honors `-Config`. `Confirm-EcosystemTool` also takes `-EnabledStacks`.
  - The `check.sh` uv repair hint for a version mismatch or an unhealthy environment carries the active config and the checker's effective set, including an explicit empty set.
- Checkers:
  - Unix hook 60 passes its rendered set to `check.sh`. Hooks 50, 55, and 60 derive their selections from the same effective data, even when `--override-data` differs from the saved data. A direct `check.sh` run resolves the set from the configuration.
  - When Go is enabled, `check.sh` verifies the selected binaries' command paths and module versions with `go version -m` using the global mise-selected Go.
  - The uv checks use the selected rows. `check.sh` resolves uv once by running `mise which uv` from `/`. It checks binary ownership with `uv tool dir --bin`, installed versions with one `uv tool list`, and interpreter health in the environments under `uv tool dir`. An unpinned row only requires a listing in the inventory check.
  - Windows hook 60 passes the set to `check.ps1`. A direct run resolves it. `check.ps1` filters the uv and completion checks before it builds the profile probe expectations.
- Go-specific consumers keep a Go flag derived from the enabled set: `Update-HookPath`, `Get-ManagedProfilePathEntry`, `Get-ProfileProbePath`, `Confirm-ManagedProfile`, and `profile-probe.ps1`.

### P4. Node stack

- Members: the mise `node` entry only. No core tool needs Node: pre-commit runs gitleaks and shellcheck, and no bootstrap script calls `npm` or `npx`. The pinned `basedpyright` declares and uses `nodejs-wheel-binaries`, so Node off with Python tools on is valid.
- The `npmrc` overlay stays user-owned and is not part of the stack. The general mise checks still cover an overlay-selected Node, as in D7.
- A Node toggle changes the mise tool table and reruns hook 40 on both platforms. The current Go, uv, and completion inputs do not depend on Node. Hooks 55 and 60 on both platforms run on every apply.

### P5. Python tools stack and the uv manifest

- Members: `ruff` and `basedpyright` in `uv-tools.txt`, and the `ruff` completion. `pre-commit`, uv, and Python stay core.
- `uv-tools.txt` takes the same optional owner column as `completions.txt`: `<requirement><TAB><stack>`. A line without the column is core.
- After design review, the design author narrowed the first-column grammar within the approved phase 2 scope. Accept a bare name or `name==version` with a literal normalized pin. Reject extras, URLs, markers, ranges, wildcard pins, and internal whitespace. See the [manifest grammar](../03-maintenance.md#uv-tool-requirements).
- Parser rules:
  - Skip whitespace-only lines and strip comments that start with `#`. Split each remaining row on a literal TAB before trimming its columns.
  - Validate every row before filtering or installing. Reject invalid requirements, empty or unknown owners, extra columns, and duplicate tool names across owners.
  - Pass only the requirement to uv and to version extraction.
  - In Bash, check that the manifest can be read before parsing it. Check the parser's exit status before using the selected requirements.
- Parser homes:
  - Unix: add a side-effect-free sourced helper, for example `bootstrap/scripts/uv-tools.sh`, that reads and selects uv rows. `install-uv-tools.sh` and `check.sh` source it. Hook 50 hashes it. Do not put the reader in `install-uv-tools.sh`, which validates arguments and installs at top level.
  - Windows: keep the parser in `ecosystem.ps1`, where `Read-UvToolManifest` lives today.
  - Do not change `common.sh` or `common.ps1` for this. The rendered `run_onchange` hooks from 20 onward hash them on each platform. With the desktop baseline off, Unix hook 22 renders an empty body, and Windows omits hook 22 from the managed source state. In v0.6.0, Windows hook 55 also included `common.ps1` in its completion fingerprint. On each v0.6.0 machine, the next supported full apply after such a change would rerun the system package hook 20 and the downstream hooks whose rendered inputs changed.
- Turning the stack off skips those entries in install and check. Installed tools stay, as in D6. The user removes them with `uv tool uninstall`. The completion installer prunes the owned `ruff` completion.

### P6. Hook triggers for a stack outside the mise tool table

A `python-tools` toggle does not change the mise tool table. Hook 50 hashes only the enabled rows of `uv-tools.txt` through a template partial. Hook 55 selects completion rows on each apply.

- The partial validates the whole manifest before it emits selected rows, and fails on a malformed row. Both manifests share the owner-column rules. Each validates its first column and duplicate keys by its own contract: the bare name or literal pin grammar from P5 for `uv-tools.txt`, and a command name with case-insensitive duplicates across all owners for `completions.txt`. A malformed disabled row then stops apply, even though the selected rows did not change.
- Use the partial in both platforms' hook 50 for uv manifest inputs and hook 55 for completion selection. Use selected rows to derive the installer arguments in P3.
- A toggle changes hook 50 on both platforms. Hooks 55 and 60 receive the effective stack selection on each apply. Hook 40 stays unchanged.
- A version bump of a disabled tool does not change the hook 50 trigger, which keeps the D5 rule.
- Hook 55 prunes the owned `ruff` completion when the stack is disabled.
- The smoke suite's manifest-hash contract check learns the new partial.

### P7. Upgrade

> **Historical phase 2 procedure.** The [maintenance guide](../03-maintenance.md#release--rollout) supersedes the upgrade and recovery instructions below.
> For routine updates, run `omd update` or plain `chezmoi update`. If a required boolean is missing or invalid, correct it with `chezmoi edit-config` first, then run `chezmoi apply`.

- Existing v0.6.0 machines run `chezmoi update --init` once more. It keeps the saved `stacks.go` and asks the two new prompts, which default to yes.
- A plain `chezmoi update` pulls the source and stops in `.chezmoiignore`. Until the active config holds all three booleans, `chezmoi managed` and the uninstallers stop too. Recover with `chezmoi init`, then `chezmoi apply`.
- State this in the CHANGELOG, the maintenance guide, and both README command tables.

### P8. Tests

- Seed all three booleans in every fixture that passes chezmoi data. Isolated template sources copy the partial and `stacks.txt`. Each negative fixture removes or corrupts exactly one key and asserts its name.
- Migrate the direct and stub callers to the new contracts: the Unix uv repair tests and `run_uv_installer` in `run-smoke-tests.sh`, the completion test wrapper that passes literal `go`, `Phase4.Tests.ps1`, `Phase5.Tests.ps1`, and the direct calls in `ci-configuration.ps1`. Give stub tests explicit selections. Give standalone repair cases a disposable config. Derive full-stack expectations from fixture data and manifests.
- Cover a Python-tools-only transition with Go and Node held fixed: clean off, enable, disable, unchanged off, re-enable. Record the selected uv requirements, hook 40 calls, and the owned `ruff` completion. Check core `pre-commit` in every state, retained binaries after disable, a clean direct check, and an untouched neighbor file. Test the Node toggle separately.
- Cover an unchanged-off apply after a valid disabled pin bump: no additional change-triggered hook runs, and completion files with unchanged bytes stay untouched.
- Cover a malformed disabled uv row and a malformed disabled completion row separately. Each makes apply fail.
- Cover an apply whose `--override-data` selection differs from the saved one, and assert that the install and check agree.
- Cover the all-off selection with saved data that differs from the supplied empty set.
- Cover the completion installers with Go alone, Python tools alone, both, and neither, with `ruff` still on `PATH`.
- Cover the uv parser with a valid first row followed by an invalid disabled row, and assert zero installs or rebuilds.
- Cover the documented uv repair command with Python tools on and off, with saved and effective selections that differ, and from a checkout that differs from the default chezmoi source.
- Add the new uv helper to the standalone checker fixture's script copy. Route the existing uv manifest smoke probe through the shared reader.
- Include a v0.6.0 configuration with `stacks.go = false` in the upgrade test.

### P9. Docs to update

- `docs/01-onboarding.md`: the prompts, core versus optional uv tools, and cleanup with `uv tool uninstall` and `mise uninstall node`.
- `docs/03-maintenance.md`: the upgrade step, recovery for all three keys including `chezmoi managed` and the uninstallers, and the uv repair command.
- `docs/04-macos-preflight.md`: the prompt count, all three stacks on for the full-stack signoff, and the shared uv row reader in the manifest example.
- `docs/02-reference.md`: the tool inventories.
- `README.md`, `README.zh.md`: the first-run prompt descriptions, the tool inventories, and the upgrade command.
- `bootstrap/manifests/shell/completions.txt`: the contract comment, which now names Go as the only owner. Point it at `stacks.txt`.
- `bootstrap/scripts/ci-apply.sh`, `docs/assets/demo/Dockerfile`: the full-stack answers.
- `CHANGELOG.md`: the new options, the upgrade step, the manifest column, and the hook reruns.
- `docs/design/03-optional-stacks.zh.md`: sync this section after review. Update the status lines of both files when the phase status changes.

### P10. Out of scope

- The mise idiomatic version file setting for `python` is not part of phase 2. The design author proposed it as a separate PR. On 2026-11-29, the maintainer said that their uv projects use whichever Python version each project needs. The design author implemented it in PR #96.
- Install profiles stay in phase 3. Independent saved booleans let phase 3 supply first-init defaults.

## 11. Agents Stack Design

The `agents` stack installs coding agents and the Herdr terminal runtime. On a supported desktop, selecting the desktop baseline as well adds the Herdr GUI. The existing stack prompt controls both server and workstation installations.

### Decisions and Ownership

| Owner on 2026-12-05 | Decision |
| --- | --- |
| Maintainer | Replace the Herdr TUI with `herdr-core` and `herdr-app` so colleagues can use multiple agents after setup. Gate the core on `agents` and the GUI on both `agents` and `desktopBaseline`. Keep Ghostty in the desktop baseline. Report explicit skips for both Herdr tools on Windows ARM64 and for the GUI on Intel Macs. |
| Delegated implementation decision within the maintainer's approved scope | Use an isolated worktree on `feat/migrate-herdr-gui`. Run the official `releases.herdr.dev` installers in hook 51. Leave TUI cleanup to the operator and document it in the changelog. Assign design and code review and the documentation fact-check separately from drafting and implementation. |

#### Historical decisions for v0.9.0 (2026-11-30)

| Decision | Note |
| --- | --- |
| Manage Herdr and the maintainer's agent CLIs | The maintainer proposed managing Herdr, which they use heavily, and asked whether to install their agent CLIs as well. The design author proposed one stack for both. The maintainer chose the members. |
| Members | The maintainer chose Herdr (TUI), Codex CLI (`codex`), Claude Code (`claude`), and Antigravity CLI (`agy`). The v0.9.0 inventory excluded a fourth agent CLI and the Herdr GUI. |
| Original default | The maintainer chose the full set on by default, with no per-tool selection. The maintainer made the stack opt-in on 2026-12-24. |
| Platforms | The maintainer requires native Windows support and uses Herdr on Windows and Linux machines as well as macOS. |
| Install route | The design author first drafted a mise route with `latest` versions. The maintainer chose `latest` with upgrades on demand, then expressed a preference for the official installers. After the round 1 review (B13), the design author recommended the official installers for all four tools. The maintainer chose that route. The on-demand upgrade choice no longer applies; see B6. |

The design author made the other v0.9.0 decisions within that scope, including the rejected routes in B13 and the test and documentation scope. Rounds 1 and 2 each had two reviews of the same scope. Round 3 had two fact-checks. The design author adopted the round 2 findings. For the v0.9.0 repair hint, the design author chose the general checker fixture over a separate case with a saved disabled choice and a rendered enabled choice.

### B1. Stack and prompt

- The [stack inventory](../../bootstrap/manifests/stacks.txt) owns the `Install AI agent CLI stack` prompt. The [init template](../../.chezmoi.toml.tmpl) uses `promptBoolOnce` to save `stacks.agents`. Interactive init and every [bootstrap preset](../../bootstrap/manifests/presets.tsv) default this stack to `false`. Reinitialization keeps a saved answer unless the operator uses `--prompt`. Ghostty, fonts, and platform desktop packages stay with hook 22, independently of `agents`.
- Section 3 includes toolchains and tool sets that a machine turns off as a unit.
- The stack owns one manifest, one installer helper per platform, a dedicated hook 51, and one check. It owns no mise entries, uv tools, completions, environment variables, or `PATH` entries.

### B2. Manifest

- The [agent manifest](../../bootstrap/manifests/ecosystem/agent-clis.txt) owns membership, install order, both installer URLs, and scope. Each row has exactly four TAB-separated fields in order: portable command name, Unix HTTPS installer URL, Windows HTTPS installer URL, and `always` or `desktop`. Both readers validate all rows before lookup or installation, including inactive rows. They reject duplicate command names case-insensitively and ignore comments and blank lines.
- With agents enabled, `always` selects a row on its supported architectures. `desktop` also requires `desktopBaseline` on Windows. On Unix it requires both `desktopBaseline` and the [desktop platform predicate](../../.chezmoitemplates/desktop-platform-supported). That predicate accepts macOS and, outside WSL, Arch-family systems using pacman and Ubuntu 26.04 or later. A graphical session affects the initial Linux prompt default. Subsequent applies use the saved choice.
- The manifest puts `herdr-core` (`always`) before `herdr-app` (`desktop`). Both app installers can try to install a missing core. Hook 51 verifies the core launcher before continuing to the GUI row.
- One reader per platform serves the installer, the direct check, and the hook check.
- Tests use fixture manifests. They do not copy these rows (`AGENTS.md`, Design Principles).

### B3. Install: run the official installer only when the command is missing

With agents enabled, hook 51 passes the manifest and the effective desktop boolean to the platform helper. An inactive desktop row is silent. For a selected row, the helper checks architecture before launcher lookup. On native Windows ARM64 it skips both Herdr tools, including under an emulated shell. On Intel macOS it skips only `herdr-app`. An x86_64 process on Apple Silicon remains eligible when either `hw.optional.arm64` or `sysctl.proc_translated` reports `1`. Installation and checking each emit `Agent CLI <name>: skipped (unsupported architecture: <reason>).` The reasons are `Windows ARM64` and `macOS Intel x86_64`.

For each eligible row:

1. Resolve the command with the shared lookup in B5. On Windows, refresh `Path` first. The refresh combines managed entries, the process and machine paths, and the persisted user path. It reads the redirected registry value in fixtures. Hook 51 seeds the managed entries for its effective Go choice. Skip the row if an eligible launcher resolves.
2. Download the installer to a unique temporary file, with a `.ps1` extension on Windows. Do not pipe it into a shell. Remove the file on success and on failure.
3. Run it non-interactively: `bash <file>` on Unix, and `pwsh -NoProfile -File <file>` on Windows. Redirect stdin and close it. The Windows runner needs its own process start, because `Invoke-NativeCommand` (`bootstrap/windows/common.ps1`) redirects only stdout and stderr. Set `CODEX_NON_INTERACTIVE=1` in the installer child only. The Codex installers then decline their prompts. On Windows, the Codex installer fails if it needs confirmation to replace an older standalone bin directory.
   Keep the effective execution policy. Under `AllSigned`, apply can fail before the helper starts, because the repository hooks are unsigned. If the helper starts and PowerShell refuses a vendor script, step 4 fails the hook. Only the captured Codex installer has a signature block. Under `RemoteSigned`, an Internet zone mark on the downloaded file can trigger the signature requirement. The onboarding guide already says to stop and contact the device administrator when policy blocks a hook or an installer.
4. Fail the hook on a download error or a nonzero exit code.
5. Resolve the command again. On Windows, run the same agent `Path` refresh first. Fail if the command is still missing.

Per-member exceptions in the helper, not in the manifest:

- **`agy` on Unix.** After a new copy, the wrapper runs `agy install` and ignores its errors. On macOS, that native setup appended a `PATH` export to `.bashrc`, `.bash_profile`, `.profile`, `.zshrc`, and `.zprofile` even with `~/.local/bin` on `PATH`, and removed a matching alias. chezmoi owns all five files. The wrapper accepts only `--dir` and `--help`, so it cannot forward `--skip-path` or `--skip-aliases`. Run it with a disposable `HOME`, with `ZDOTDIR` and `XDG_CONFIG_HOME` unset or pointed into that home, and with `--dir` set to the real home's absolute `.local/bin`. An installer probe ran the unmodified wrapper with a disposable setup home and a separate fixture destination: all five seeded profiles kept their bytes, and the installed `agy` ran. That report does not record `ZDOTDIR` or `XDG_CONFIG_HOME`. A separate probe ran `agy install --dir` from an existing binary in a disposable home: no profile changed.
  If a regular file already exists at the destination, the wrapper exits 0 before setup. Step 5 still fails if that file does not resolve as a command.
- **`agy` on Windows.** If `agy.exe` already exists in `%LOCALAPPDATA%\agy\bin`, the wrapper returns success before `agy.exe install` runs. After a new copy it runs `agy.exe install`, which registers the user `Path`, and returns success even if that setup fails. The helper passes `--skip-aliases` to preserve user aliases while allowing the Path setup. In both cases, if the refreshed lookup cannot resolve `agy`, step 5 fails and the error links Google's Windows `Path` repair.

Rationale:

- Skipping a present command keeps the user's existing copies, from any installer, untouched.
- The captured Herdr installers verify downloaded archives against SHA-256 values in their release metadata. The Codex and Claude wrappers use SHA-256, and the Antigravity wrapper uses SHA-512. The wrapper URLs can serve different scripts over time.
- The installers are unpinned. Each first install gets the vendor's selected release.

### B4. Hook triggers

- Hook 51 hashes the agent manifest and platform helper when agents is on. The disabled stack renders an empty hook.
- chezmoi runs a nonempty hook 51 when its render differs from the last successful render. If the script fails, the same rendered body remains due on the next apply. A disable followed by a re-enable with identical inputs can reuse the earlier successful state.
- Hooks 40, 50, and 55 have no agents inputs in the current manifests. Hooks 50 and 55 use the selection derived in P3. Windows hook 55 still runs on every apply.
- Hook 60 on both platforms receives the full effective stack selection and runs on every apply. When agents is on, it checks the agent manifest and prints the repair command for a missing launcher.
- A vendor release leaves the rendered inputs unchanged.
- With agents on, toggling `desktopBaseline` changes the hook 51 render. On Unix the render records the requested choice even when the platform rule keeps the effective argument false. Windows renders the explicit switch value. See B10 for the migration rerun.

### B5. Lookup and check

- Lookup: one function per platform resolves a manifest command to a launcher path. The installer, `check.sh`, and `check.ps1` use it.
  - Unix: resolve an executable file on the hook or checker `PATH`. Shell functions, aliases, and builtins do not qualify; `command -v` alone can return a function name.
  - Windows: `Get-Command -CommandType Application`, which includes `.exe` and `.cmd` launchers covered by `PATHEXT`. A PowerShell script shim does not qualify. The helper runs the vendor installer only if no eligible launcher resolves. This application-only lookup can differ from normal PowerShell command resolution, which the profile probe uses before it checks the type.
- The lookup runs in the hook or checker environment. The Unix hook `PATH` puts `~/.local/bin` first. Managed Bash and Zsh put the mise shims first by default, and overlays can change the order. So an interactive shell can pick a different copy. B12 checks a fresh managed shell.
- Both checkers use the same row selection as installation. Each eligible command must resolve by its manifest name and its resolved launcher must exit 0 with `--version`. Core lookup uses `herdr-core` even when another program owns the short name `hc`.
- A missing launcher fails the check. The repair hint quotes both paths and carries the effective desktop selection. On Unix the signature is `bash <helper> <manifest> <true|false>`. On Windows use `& '<helper>' -ManifestPath '<manifest>' -IncludeDesktop:$true` or the same call with `-IncludeDesktop:$false`.
- A present command whose `--version` fails also fails the check. The message shows the resolved path and the exit status. Rerunning the helper does not fix it, because the helper skips present commands. The user repairs that copy with its own installer.

### B6. Updates belong to the vendors

- Hook 51 skips an eligible launcher already on PATH. The vendor or the package manager that owns the copy controls its updates.
- Documented behavior on 2026-11-30, for the official installs:
  - `claude`: native installs update in the background unless disabled. The default channel (`autoUpdatesChannel`) is `latest`. The Windows installer passes an explicit channel, which can replace an existing user setting.
  - `agy`: updates in the background. `AGY_CLI_DISABLE_AUTO_UPDATE=true` turns this off.
  - `codex`: a standalone `latest` install writes `auto-update-version` under `packages/standalone` in the Codex home (default `~/.codex`). A specific-release install removes it.
- For an official standalone core install, `herdr-core update` updates the core. Released GUI builds check for updates in the background. The app can also offer to install or update a core it cannot use.
- A copy from another installer, such as Homebrew or npm, keeps that installer's update behavior.
- The repository sets no update policy. The vendor installers can write their own channel or marker state. Machines can run different versions.
- In human-readable mode, `omd check` shows the standard output of each successful `--version` probe for an eligible launcher. The JSON report gives the status and detail of each check. It omits the version string.

### B7. Side effects outside the command

Unix:

- The Unix hook `PATH` contains `~/.local/bin`. `HC_INSTALL_DIR` can override the core launcher directory. The GUI installer links `herdr-app` in `~/.local/bin` independently. B3 sets the `agy` destination explicitly.
- `codex` keeps releases under the Codex home and, on macOS, links `codex-code-mode-host` when the release contains it. It edits a shell profile only when its install directory is not on `PATH` or it detects another package manager's copy. B3 runs it only after the lookup misses `codex`.
- `claude` installs the binary under `~/.local/share/claude` and writes `~/.claude.json` and directories under `~/.claude`. In a clean disposable home it left all five shell profiles unchanged.
- `claude install` also migrates a legacy installation. In the macOS installer fixture, it removed the seeded `~/.claude/local`, removed matching absolute shell aliases, and called `npm uninstall -g @anthropic-ai/claude-code`. A literal-tilde alias survived. Static inspection of the Windows binary found npm and alias cleanup too. This can happen when such a copy exists but `claude` does not resolve. The design author chose to document this vendor migration in the onboarding guide and to leave detection out of the helper.
- The core installer exposes `herdr-core` and creates the short `hc` link when available. Per-user macOS installs can use a signed core bundle. The GUI installer puts `Herdr.app` in `~/Applications` on macOS. On Linux it installs under `${XDG_DATA_HOME:-$HOME/.local/share}/herdr-app` and adds a desktop entry and icon. A missing PATH launcher can cause the vendor installer to replace an app already present at its destination.

Windows:

| Member | Default install location | User `Path` |
| --- | --- | --- |
| `codex` | Releases under `%USERPROFILE%\.codex\packages\standalone`; a junction at `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin` | Prepends the junction directory when it is absent, or to put it ahead of a detected conflicting copy |
| `claude` | `%USERPROFILE%\.local\bin\claude.exe` and a version store | No change; hook 15 already adds `%USERPROFILE%\.local\bin` |
| `agy` | `%LOCALAPPDATA%\agy\bin\agy.exe` | After a new copy, `agy.exe install` tries to add the directory. B11 verifies launcher resolution in a fresh session. |
| `herdr-core` | `%LOCALAPPDATA%\Programs\herdr-core`, overridable by `HC_INSTALL_DIR`. Includes the executable and ConPTY. | Adds the installation directory if needed. |
| `herdr-app` | `%LOCALAPPDATA%\Programs\herdr-app` and a user Start menu shortcut. Reinstallation can replace the app directory. | Adds the application directory if needed. |

- By default, `claude.ps1` passes `latest` to `claude install`. The native installer saves that channel, which can replace an existing user setting.
- Hook 15 records managed entries. `uninstall.ps1` removes only recorded entries, leaving vendor-only directories on the user `Path`. When hook 15 recorded `%USERPROFILE%\.local\bin`, uninstall removes one exact occurrence. A `claude.exe` there stays on disk and requires another entry to remain discoverable.

### B8. Turning the stack off

Turning off `agents` stops installation and checking for the entire manifest. With agents on, turning off `desktopBaseline` stops those operations for desktop rows only. Installed copies and their data stay. The [onboarding guide](../01-onboarding.md#ai-agent-cli-stack) explains how to identify a launcher's owner before manual removal.

### B9. Out of scope

- Sign-in. The onboarding guide lists the first-run sign-in for `codex`, `claude`, and `agy`. Herdr needs no account.
- Agent configuration files, Herdr settings, and user worktrees.
- Uninstall of members by `uninstall.sh` or `uninstall.ps1`. The repository does not own the vendor installs.

### B10. Upgrade

The core and GUI migration keeps the public prompt keys. A machine with valid saved choices can run `chezmoi update` without reinitializing. With the same settings, Unix machines do not retrigger hooks 10–50; of the change-triggered Unix hooks, this migration reruns only hook 51 when `stacks.agents = true`. On Windows, updating `bootstrap/windows/common.ps1` retriggers change-triggered hooks 20, 30, 40, and 50, plus hook 22 when `desktopBaseline = true` and hook 51 when `stacks.agents = true`. After those hooks succeed, later applies with identical inputs skip them. Every-apply hooks retain their cadence. The [changelog](../../CHANGELOG.md#manual-removal-of-the-legacy-herdr-tui) gives the operator-run TUI cleanup steps.

### B11. Windows execution acceptance

Both Windows apply jobs select the desktop baseline. Agent-enabled runs require a successful hook 60 check and fresh-profile `--version` for every eligible row. The jobs check PowerShell profile bytes, log the persisted user `Path`, and verify unchanged reapply. They also verify that uninstall preserves the recorded launcher files and unowned Path entries. Windows x64 rejects all architecture skips. Windows ARM64 requires the exact `Windows ARM64` notice in both hook 51 and hook 60 for each architecture exclusion. Excluded rows receive no version probe or cold install.

When an eligible launcher is preinstalled, the fixture masks its machine `Path` entries and checks that the target is absent in a disposable account. It creates the Start menu `Programs` directory. Only a cold `herdr-app` with no visible core needs a prerequisite: install the eligible `herdr-core` row, refresh the masked `Path`, verify the core, then verify the app is absent. Install the target and refresh `Path` again. Other agent rows are independent.

#### Historical hosted CI results for v0.9.0 (PR #105, TUI)

- All six apply jobs passed in both runs. Hook 51 ran the four vendor installers after each launcher lookup missed on Ubuntu host, Ubuntu desktop, Arch, macOS, Windows x64, and Windows ARM64. [Run 46399223927 (`34372fa`)](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46399223927), [run 46402099820 (`f663d23`)](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820).
- Each runner reported Codex CLI 0.172.0, Claude Code 2.1.332, Antigravity CLI 1.5.20, and Herdr 0.9.5 in its fresh-shell `--version` probes.
- Both Windows architectures recorded the user `Path` after installation and confirmed that PowerShell profile state was preserved. On Windows ARM64, the Herdr x64 binary reported its version under emulation. [Windows x64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970395), [Windows ARM64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970369).
- In a separate macOS ARM64 fixture, a validation probe ran those four versions by absolute path in empty homes, with stdin at EOF, no TTY, and network access denied. All four version probes exited 0.

### B12. CI

- Smoke tests use stub installers and synthetic selection and architecture cases. Windows fixtures redirect user `Path` writes to their own registry key.
- The [CI classifier](../../bootstrap/scripts/ci-needs-agents.sh) selects agent acceptance for PRs that touch its inputs, including hook 22, desktop manifests, and their Unix package installers. The weekly and manual full-apply runs enable agents. Other PRs and pushes to `main` disable agents during full apply.
- Both harnesses read the manifest and check separate install and checker log phases. Desktop-enabled jobs reject a `desktop-off` decision. The Ubuntu host job has desktop off. Linux, native Apple Silicon, and Windows x64 runners reject any architecture skip. For an allowed exclusion, both hooks must log the skip, with no successful version probe for that row. B11 specifies Windows cold acceptance.
- Eligible rows need install or already-present evidence, a successful checker result, and a fresh managed shell that records the version, resolved launcher path, runner architecture, and launcher type or architecture. Unix strips inherited managed paths, including `HC_INSTALL_DIR` and its aliases, for the fresh-shell probe. A preinstalled eligible Unix launcher leaves cold installation unverified on that runner.

### B13. Rejected v0.9.0 alternative: mise with aqua backends

The round 1 draft installed the members as mise entries with `latest`. The reviewers found:

- Windows `check.ps1` passes each active managed mise key to `mise which` (`bootstrap/windows/mise.ps1`), and the Windows smoke stub uses the raw keys as file names. On macOS with mise 2026.10.12, `mise which aqua:herdrdev/herdr` failed while `mise which herdr` succeeded.
- In a cold, offline fixture with Herdr requested as `latest`, mise 2026.10.12 returned 0 and empty stdout from `mise ls --current --missing --no-header`, with warnings on stderr. A direct check can miss that unresolved tool. The first `mise install` failed visibly.
- The updater behavior depends on the member and layout. In the tested macOS aqua layout, `agy update` replaced the executable inside the mise versioned directory, and `codex update` failed with "Could not detect the Codex installation method". The `herdr update` guard against mise installs missed the tested aqua path, and its source check excludes Windows `herdr.exe`. The tested `claude` copy recognized mise on the standard path and deferred updates to it; a custom install root can miss its path-based detection.

Each issue has a workaround, but together they mean working against each vendor's design. The design author also rejected Homebrew, WinGet, and npm as common routes, because none covers all four tools on all three platform families. Anthropic's README marks installation via npm as deprecated.

### Historical v0.9.0 test plan

- Seed `stacks.agents` in every fixture that passes chezmoi data. Negative fixtures stay invalid in exactly one key. Known places:
  - `bootstrap/scripts/run-smoke-tests.sh`: ordinary selections, the explicit all-off overrides, the checker and repair data, and the desktop, backup, and uninstall configurations.
  - `bootstrap/scripts/ci-apply.sh`.
  - `bootstrap/windows/tests/ci-configuration.ps1`: the fixture configuration and its separate all-on analyzer render.
  - `docs/assets/demo/Dockerfile`: set `false`, so the demo recording does not change.
- Replace the hard-coded stack loops in `bootstrap/scripts/run-smoke-tests.sh` with reads of `stacks.txt`, as `ci-configuration.ps1` already does.
- Add the agent helper and a fixture manifest to the smoke fixtures that copy helper lists or stub hook 51 children: the phase source, the stack transition source, and the standalone checker fixture. The checker fixture creates stub commands that exit 0 on `--version`.
- Init and upgrade: the default and an unattended explicit `false` with the exact prompt text. Keep the v0.6.0 case. Add a v0.7.0 configuration (v0.8.0 adds no stack key) with all three old booleans, including saved `false` values, and no `agents` key. Assert that the guard names `stacks.agents`, that re-init keeps the three choices, and that `managed` works after recovery.
- Manifest parser: an extra column, a duplicate command (case-insensitive), a non-`https` URL, and an invalid command name each fail before any install.
- Installer helper, with a stub downloader and stub installers: a present command skips its installer; a missing command runs it once; a nonzero exit fails; an installer that exits 0 but leaves the command missing fails; a later failing row leaves an earlier installed row in place; stdin is closed; `CODEX_NON_INTERACTIVE=1` reaches only the child; the temporary file is removed on success and on failure.
- `agy` on Unix: seed the five profiles and a user alias, and run the first apply with `XDG_CONFIG_HOME` unset or set to `$HOME/.config`, because hook 00 rejects other values. Use a stub `agy` installer that edits the profiles under `HOME`, and compare bytes right after the first apply. Test non-default `ZDOTDIR` and `XDG_CONFIG_HOME` separately at the helper boundary, and check that the caller's profile and config files keep their bytes.
- Unix lookup: a shell function named like a member does not count as installed.
- An agent manifest or helper edit changes hook 51 on both platforms when the stack is on. With Go enabled, edit the Go manifest. In a separate case, change a selected uv tool requirement. Verify that each edit changes only hooks 50 and 55. Hook 60 runs on every apply. A failing `--version` makes apply fail when the stack is on.
- Transitions with the other stacks held fixed: off, on, unchanged on, off. Assert installation on the first enable, launcher retention on disable, and unchanged hooks 40, 50, and 55. Compare the Windows renders in Pester and run Unix apply transitions with stub installers.
- Check: passes when every command resolves and its `--version` exits 0; a missing command fails with the repair hint; a broken copy fails with its path and exit status; a Windows `.cmd` launcher qualifies and a PowerShell script shim does not; off ignores the manifest.
- Windows smoke: stub installers write to the redirected registry. Assert that an entry present only in the fixture registry becomes visible after the agent `Path` refresh, and that an unowned `Path` entry survives uninstall.

### Historical v0.9.0 documentation plan

- `docs/01-onboarding.md`: the prompt, sign-in for `codex`, `claude`, and `agy`, how to find the owner of a copy, vendor uninstall links, the Claude legacy migration, and cleanup after opt-out.
- `docs/03-maintenance.md`: the upgrade step and recovery, the Windows uninstall effect on `%USERPROFILE%\.local\bin` (B7), and the dependency policy. State that the agent CLIs are unpinned and vendor-updated, and point the baseline refresh workflow at that rule.
- `.agents/skills/refresh-devenv-baseline/SKILL.md`: follow the maintenance rule above.
- `CONTRIBUTING.md`: add `agent-clis.txt` and its consumers to the manifest contracts.
- `docs/02-reference.md`, `README.md`, `README.zh.md`: the tool inventories, the prompt, and the upgrade command.
- `docs/04-macos-preflight.md`: the prompt count and the full-stack answers.
- `docs/design/README.md` and the status lines of both design files.
- `CHANGELOG.md`: the new option, the hook 51 and 60 changes and the rollout reruns, and the upgrade step.
- `docs/design/03-optional-stacks.zh.md`: sync this section after review.

## 2026-12-03 stack inventory decision

The design author decided, within the maintainer's approval for PR B, to move the stack prompt
texts into `bootstrap/manifests/stacks.txt`. Init reads the stack names and
prompt texts from that inventory under P2.
