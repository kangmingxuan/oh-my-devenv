# Technical Design: Optional Toolchain Stacks

Status: accepted. Phase 1 (the Go stack) shipped in v0.6.0. Phase 2 (section 10) shipped in v0.7.0. Phase 3 is deferred. See section 6. Phase 4 (section 11, the agents stack) shipped in v0.9.0.

## Decisions and Ownership

User proposals and feedback on 2026-11-29:

| Decision | Note |
| --- | --- |
| Let users skip a language toolchain they do not need | The user proposed this, with Go as the example. |
| Deliver in small steps | Go first, then the other stacks, then install profiles. |
| Python and uv are core | The user said Python and uv could be core. The design puts them in core. |
| Phase 1 plan | Claude proposed one Go switch, on by default, with no uninstall on disable. The user said they had no objection to that phase 1 plan. |
| Phase 2 plan | Claude summarized the section 10 decisions to the user. The user agreed with them. |
| Defer phase 3 | Claude recommended deferring install profiles until a concrete need appears. The user agreed. |

Claude made the remaining decisions (D2–D11 and section 5) within that scope, after design reviews by Codex `gpt-6-astra`, Codex `gpt-6.2-astra`, and agy Gemini 4 Neon.

## 1. Problem

The baseline declares the same runtimes and ecosystem tools on every supported platform, and has no switch for a language toolchain. A user who never writes Go still gets Go, `golangci-lint`, `gopls`, and `dlv`, completions for `golangci-lint` and `dlv`, and a managed shell environment that sets `GOPATH` and `GOBIN` and adds `GOBIN` to `PATH`.

A local mise setting such as `disable_tools` can remove a tool from mise's effective inventory. It does not reach the separate Go tool installer, the environment setup, or the completions, so it is not a toolchain switch (see section 5).

## 2. Goals and Non-Goals

Goals:

- Let each machine opt out of a language toolchain as one unit.
- Keep the full install as the default. An existing machine keeps it after one `chezmoi init` (see D3).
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
| `agents` | Codex CLI, Claude Code, Antigravity CLI, and Herdr TUI from `agent-clis.txt` | 4 |

## 4. Decisions

### D1. The unit is a stack

One switch covers a whole toolchain. Per-tool switches would multiply prompts, test states, and contract surface without a concrete need. A user who wants Go without `dlv` can still add or pin tools through the existing overlays.

### D2. Data model: `[data.stacks]`

Store one boolean per stack under `[data.stacks]` in the chezmoi configuration:

```toml
[data.stacks]
    go = true
```

`.chezmoi.toml.tmpl` asks once with `promptBoolOnce . "stacks.go" ...`, with the prompt default `true`. Tests with chezmoi v2.73.2 confirm that this dotted path keeps a stored `true` or `false`. A stored value wins over a `--promptBool` answer unless `--prompt` forces the once prompts.

chezmoi also has `promptMultichoiceOnce`. Phase 1 has one stack, so a yes/no prompt is the direct fit, and a boolean per stack keeps each value independent. Phase 2 revisits the prompt shape.

Users change the selection in one of these ways:

- Run `chezmoi init --prompt` and answer again.
- Edit `stacks.go` in the chezmoi configuration file, then apply.

For an unattended first init, pass `--promptBool '<prompt text>=false'` together with answers for the other prompts. The prompt text is part of this interface, so it stays stable after release.

### D3. A missing key is an error, not a default

A configuration without `stacks.go` fails with a message that says to run `chezmoi init`. The repository rule against fallback loaders favors this. A runtime default would also let an existing machine apply without answering the new question until its configuration is next regenerated.

The precedent is partial. `check.sh` already fails on a missing `desktopBaseline` with this message. The Windows branch of `.chezmoiignore`, Windows hooks 00 and 60, and `check.ps1` treat a missing `desktopBaseline` as `false`. This design does not change `desktopBaseline`.

Put the lookup in one shared partial under `.chezmoitemplates/`. The partial fails on a missing key and on a non-boolean value, and prints `true` or `false`. Callers compare its output with the literal `"true"`, because the string `"false"` is truthy in a template conditional.

chezmoi applies entries one at a time and renders each entry when it applies it, so a failure in a later template can follow earlier writes and `run_before` hooks. To fail before repository `run_*` scripts and managed-target writes, `.chezmoiignore` calls the partial. chezmoi renders `.chezmoiignore` while it reads the source state. A test with chezmoi v2.73.2 confirmed that a `fail` there stops apply before a `run_before` script runs and before any managed file is written. The guarantee does not cover chezmoi's own command hooks or its persistent state.

Commands that evaluate `.chezmoiignore`, including `apply` and `managed`, run this guard. `chezmoi execute-template` skips `.chezmoiignore`; a probe reaches the check only when its template calls the partial. `uninstall.sh` and `uninstall.ps1` call `chezmoi managed`, so they also fail until the active configuration supplies a valid `stacks.go` boolean. `chezmoi init` is one way to restore it.

This paragraph describes the phase 1 guard. Phase 2 requires all three stack
values to be booleans. See [P7](#p7-upgrade).

The upgrade path for an existing machine is one command: `chezmoi update --init`. It pulls the new source, regenerates the configuration (the prompt defaults to keeping Go), and applies. A plain `chezmoi update` updates the source checkout first, then fails with the `chezmoi init` message before it changes any destination file. Phase 1 documents this step in the CHANGELOG and the maintenance doc. Phase 2 adds keys and repeats this step once.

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

> On 2026-12-04, Claude revised the shell PATH decision within the user's PR C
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

> On 2026-12-02, Claude updated the hook 55 design within the user's approved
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

`check.sh` already reads `desktopBaseline` through one `chezmoi execute-template` probe. Extend that probe to read `stacks.go` through the D3 partial.

`check.ps1` has two entry points, and both must work:

- Hook 60 passes the flag explicitly.
- A direct run (documented in the onboarding doc) passes nothing. `check.ps1` then reads `stacks.go` through the D3 partial with `chezmoi execute-template`, like `check.sh`.

`check.ps1` first sets up the core executable search path, so it can find `chezmoi`. It then resolves and validates the flag, before the Go environment setup and the profile, `Path`, ecosystem, and completion checks. An explicitly bound value wins over the stored one. The existing late `desktopBaseline` lookup and its silent `false` for a missing key are outside this change.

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
- **A `bootstrap.env` variable**: only the Unix bootstrap scripts read that file. Templates, shell startup, the Windows hooks, and the PowerShell profile do not. The flag must reach templates, so chezmoi data is the right home.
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
- `docs/03-maintenance.md`: the `chezmoi update --init` upgrade step.
- `docs/04-macos-preflight.md`: the preflight asks a fixed set of prompt answers and runs every Go tool. Add the Go prompt and declare Go on as a prerequisite for the full-stack signoff.
- `docs/02-reference.md` and the README where they list installed tools.
- `CHANGELOG.md`: the new option and the upgrade step.

## 9. Open Questions

- Should CI add one Linux apply job with `stacks.go = false`? The transition tests planned in section 7 cover the hook behavior with stubs. The Go build cache step checks only the event type today, so an off job would also need a stack-aware cache condition.

## 10. Phase 2 Design

Phase 2 adds the `node` and `python-tools` stacks and reuses the phase 1 mechanism. The user asked on 2026-11-29 to continue in the agreed order. Claude proposed the decisions below and summarized them to the user, who agreed with them on 2026-11-29. Codex `gpt-6.2-astra` and agy Gemini 4 Carbon reviewed the first draft. Codex `gpt-6.2-sol` and agy Gemini 4 Neon fact-checked the revision. This version includes their findings, except where an item says otherwise.

### P1. Keys and prompts

- Add `stacks.node` and `stacks.python-tools` beside `stacks.go`. Each gets its own `promptBoolOnce` with the prompt default `true`. The prompt texts are `Install Node.js toolchain stack` and `Install Python tools stack`. They are stable `--promptBool` keys and contain no commas.
- Keep independent once-prompts and the existing boolean table. A later prompt redesign, such as a multichoice prompt, must keep this storage. A test with chezmoi v2.73.2 confirmed that a saved `stacks.go = false` survives an init that adds the two new keys.
- Go templates cannot write `.stacks.python-tools`, because the name contains a hyphen. Every reader goes through the P2 partial, which uses `index`.

### P2. One generic partial and one stack list

- Keep the known stack names in `bootstrap/manifests/stacks.txt`, one name per line. Templates, Bash, and PowerShell all validate owner names, so one list avoids three copies. The list holds names only. Prompts stay in `.chezmoi.toml.tmpl`, and membership stays with each inventory. Carbon proposed an inline list in the partial instead. Claude kept the file, as Astra recommended, because the Bash and PowerShell manifest parsers also need the names.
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
- After the Codex `gpt-6.2-astra` review, Claude narrowed the first-column grammar within the approved phase 2 scope. Accept a bare name or `name==version` with a literal normalized pin. Reject extras, URLs, markers, ranges, wildcard pins, and internal whitespace. See the [manifest grammar](../03-maintenance.md#uv-tool-requirements).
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

- The mise idiomatic version file setting for `python` is not part of phase 2. Claude proposed it as a separate PR. The user said on 2026-11-29 that their uv projects use whatever Python version each project needs. Claude implemented it in PR #96.
- Install profiles stay in phase 3. Independent saved booleans let phase 3 supply first-init defaults.

## 11. Agents Stack Design

Status: accepted on 2026-11-30. Shipped in v0.9.0. See B11 for hosted CI results.

Phase 4 adds an `agents` stack for Herdr and the AI agent CLIs that the user uses most. The stack reuses the phase 1 and phase 2 selection mechanism. Its members are installed by the vendors' official installers, not by mise.

### Decisions and Ownership

User decisions on 2026-11-30:

| Decision | Note |
| --- | --- |
| Manage Herdr and the user's agent CLIs | The user proposed managing Herdr, which they use heavily. The user then asked whether to install their agent CLIs as well. Claude proposed one stack for both, and the user chose the members. |
| Members | The user chose Herdr (TUI), Codex CLI (`codex`), Claude Code (`claude`), and Antigravity CLI (`agy`). Kimi Code and the Herdr GUI are not members. |
| Default | The user chose the full set on by default, with no per-tool selection. |
| Platforms | The user requires native Windows support. The user said they use Herdr on Windows and Linux machines as well as macOS. |
| Install route | Claude first drafted a mise route with `latest` versions, and the user chose `latest` with upgrades on demand. The user then said they leaned toward the official installers. After the round 1 review (B13), Claude recommended the official installers for all four tools, and the user chose that route. The on-demand upgrade choice no longer applies; see B6. |

Claude made all other decisions in this section within that scope, including the rejected routes in B13 and the test and documentation scope. Claude dispatched Codex `gpt-6.2-astra` as the reviewer of rounds 1 and 2, and agy Gemini 4 Neon as a shadow on the same brief. Codex `gpt-6.2-sol` fact-checked round 3, with Neon as a shadow. Claude adopted the round 2 findings except where an item says otherwise.

### B1. Stack and prompt

- Add `agents` to `bootstrap/manifests/stacks.txt`. Add `stacks.agents` with `promptBoolOnce`, the prompt default `true`, and the stable prompt text `Install AI agent CLI stack`.
- Section 3 includes toolchains and tool sets that a machine turns off as a unit.
- The stack owns one manifest, one installer helper per platform, a dedicated hook 51, and one check. It owns no mise entries, uv tools, completions, environment variables, or `PATH` entries.

### B2. Manifest

- Add `bootstrap/manifests/ecosystem/agent-clis.txt`. The whole file belongs to the `agents` stack, like `go-tools.txt`.
- Each row has three TAB-separated columns: the command name, the official Unix installer URL, and the official Windows installer URL.
- The URLs on 2026-11-30, from each vendor's README:

  | Command | Unix | Windows |
  | --- | --- | --- |
  | `codex` | `https://chatgpt.com/codex/install.sh` | `https://chatgpt.com/codex/install.ps1` |
  | `claude` | `https://claude.ai/install.sh` | `https://claude.ai/install.ps1` |
  | `agy` | `https://antigravity.google/cli/install.sh` | `https://antigravity.google/cli/install.ps1` |
  | `herdr` | `https://herdr.dev/install.sh` | `https://herdr.dev/install.ps1` |

- The parser validates the whole file before any install: exactly three columns, `https://` URLs, and no duplicate commands. The command column uses the portable command-name grammar and the case-insensitive duplicate rule of `completions.txt` (`.chezmoitemplates/selected-manifest-rows`). Comments and blank lines follow the other manifests.
- One reader per platform serves the installer, the direct check, and the hook check.
- Tests use fixture manifests. They do not copy these rows (`AGENTS.md`, Design Principles).

### B3. Install: run the official installer only when the command is missing

Unix and Windows hook 51 run the agent helper when the stack is on. The helper takes the manifest path only, like `install-go-tools.{sh,ps1}`, because the whole file belongs to the stack. For each row:

1. Resolve the command with the shared lookup (B5). On Windows, first run the agent `Path` refresh (B12). It merges the process, machine, and user `Path`, with the managed entries for the effective Go flag. If an eligible launcher resolves, skip the row, whatever installed it.
2. Download the installer to a unique temporary file, with a `.ps1` extension on Windows. Do not pipe it into a shell. Remove the file on success and on failure.
3. Run it non-interactively: `bash <file>` on Unix, and `pwsh -NoProfile -File <file>` on Windows. Redirect stdin and close it. The Windows runner needs its own process start, because `Invoke-NativeCommand` (`bootstrap/windows/common.ps1`) redirects only stdout and stderr. Set `CODEX_NON_INTERACTIVE=1` in the installer child only. The Codex installers then decline their prompts. On Windows, the Codex installer fails if it needs confirmation to replace an older standalone bin directory.
   Keep the effective execution policy. Under `AllSigned`, apply can fail before the helper starts, because the repository hooks are unsigned. If the helper starts and PowerShell refuses a vendor script, step 4 fails the hook. Only the captured Codex installer has a signature block. Under `RemoteSigned`, an Internet zone mark on the downloaded file can trigger the signature requirement. The onboarding guide already says to stop and contact the device administrator when policy blocks a hook or an installer.
4. Fail the hook on a download error or a nonzero exit code.
5. Resolve the command again. On Windows, run the same agent `Path` refresh first. Fail if the command is still missing.

Per-member exceptions in the helper, not in the manifest:

- **`agy` on Unix.** After a new copy, the wrapper runs `agy install` and ignores its errors. On macOS, that native setup appended a `PATH` export to `.bashrc`, `.bash_profile`, `.profile`, `.zshrc`, and `.zprofile` even with `~/.local/bin` on `PATH`, and removed a matching alias. chezmoi owns all five files. The wrapper accepts only `--dir` and `--help`, so it cannot forward `--skip-path` or `--skip-aliases`. Run it with a disposable `HOME`, with `ZDOTDIR` and `XDG_CONFIG_HOME` unset or pointed into that home, and with `--dir` set to the real home's absolute `.local/bin`. Astra ran the unmodified wrapper with a disposable setup home and a separate fixture destination: all five seeded profiles kept their bytes, and the installed `agy` ran. That report does not record `ZDOTDIR` or `XDG_CONFIG_HOME`. Neon ran `agy install --dir` from an existing binary in a disposable home: no profile changed.
  If a regular file already exists at the destination, the wrapper exits 0 before setup. Step 5 still fails if that file does not resolve as a command.
- **`agy` on Windows.** If `agy.exe` already exists in `%LOCALAPPDATA%\agy\bin`, the wrapper returns success before `agy.exe install` runs. After a new copy it runs `agy.exe install`, which registers the user `Path`, and returns success even if that setup fails. The helper passes `--skip-aliases` to preserve user aliases while allowing the Path setup. In both cases, if the refreshed lookup cannot resolve `agy`, step 5 fails and the error links Google's Windows `Path` repair.

Rationale:

- Skipping a present command keeps the user's existing copies, from any installer, untouched.
- Hook 30 already runs a remote installer (`curl -fsSL https://mise.run | sh`), so remote installers are not new to this repository. The vendor wrappers verify their downloads: `codex` and `herdr` with SHA-256, and `agy` with SHA-512. The `claude` wrappers verify the bootstrap executable with SHA-256, then run its native installer. The wrapper URLs can serve different script contents over time.
- The installers are unpinned. Each first install gets the vendor's selected release.

### B4. Hook triggers

- Hook 51 hashes the agent manifest and platform helper when agents is on. The disabled stack renders an empty hook.
- chezmoi runs a nonempty hook 51 when its render differs from the last successful render. It retries a failed render under the same condition. A disable followed by a re-enable with identical inputs can reuse the earlier successful state.
- Hooks 40, 50, and 55 have no agents inputs in the current manifests. Hooks 50 and 55 use the selection derived in P3. Windows hook 55 still runs on every apply.
- Hook 60 on both platforms receives the full effective stack selection and runs on every apply. When agents is on, it checks the agent manifest and prints the repair command for a missing launcher.
- A vendor release leaves the rendered inputs unchanged.
- On rollout from the previous hook layout, hook 50 reruns on Unix and Windows and rebuilds Go tools once when Go is on. Unix hook 55 reruns. Windows hook 55 refreshes completions when its fingerprint changes. The new hook 51 runs on agents-on machines and skips available launchers.

### B5. Lookup and check

- Lookup: one function per platform resolves a manifest command to a launcher path. The installer, `check.sh`, and `check.ps1` use it.
  - Unix: resolve an executable file on the hook or checker `PATH`. Shell functions, aliases, and builtins do not qualify; `command -v` alone can return a function name.
  - Windows: `Get-Command -CommandType Application`, which includes `.exe` and `.cmd` launchers covered by `PATHEXT`. A PowerShell script shim does not qualify. The helper runs the vendor installer only if no eligible launcher resolves. This application-only lookup can differ from normal PowerShell command resolution, which the profile probe uses before it checks the type.
- The lookup runs in the hook or checker environment. The Unix hook `PATH` puts `~/.local/bin` first. Managed Bash and Zsh put the mise shims first by default, and overlays can change the order. So an interactive shell can pick a different copy. B12 checks a fresh managed shell.
- `check.sh` and `check.ps1` check each manifest command when the stack is on: the command resolves, and running the resolved launcher with the literal argument `--version` exits 0. They do not check versions or the install method.
- A missing command fails the check. The hint prints the helper command with the source checkout and the manifest path. The checker uses the effective stack selection to decide whether to print the hint. The helper takes only the manifest path. Claude chose to cover the hint with the general check fixture and to omit the separate saved-off, rendered-on repair case proposed in round 2.
- A present command whose `--version` fails also fails the check. The message shows the resolved path and the exit status. Rerunning the helper does not fix it, because the helper skips present commands. The user repairs that copy with its own installer.
- Evidence: on macOS ARM64, Astra ran Codex 0.172.0, Claude Code 2.1.332, agy 1.5.20, and Herdr 0.9.5 by absolute path in empty homes, with stdin at EOF, no TTY, and network access denied. All four `--version` runs exited 0. Linux and Windows launches are acceptance items for B12. B11 adds the Windows checks.

### B6. Updates belong to the vendors

- The repository never upgrades a member.
- Documented behavior on 2026-11-30, for the official installs:
  - `claude`: native installs update in the background unless disabled. The default channel (`autoUpdatesChannel`) is `latest`. The Windows installer passes an explicit channel, which can replace an existing user setting.
  - `agy`: updates in the background. `AGY_CLI_DISABLE_AUTO_UPDATE=true` turns this off.
  - `codex`: a standalone `latest` install writes `auto-update-version` under `packages/standalone` in the Codex home (default `~/.codex`). A specific-release install removes it.
  - `herdr`: the TUI notifies, and `herdr update` follows the selected channel. The Unix wrapper reads the stable manifest. The Windows wrapper reads the stable or preview manifest that applies.
- A copy from another installer, such as Homebrew or npm, keeps that installer's update behavior.
- The repository sets no update policy. The vendor installers can write their own channel or marker state. Machines can run different versions.
- The local AI tool maintenance workflow remains the place to inventory and verify versions.

### B7. Side effects outside the command

Unix:

- All four installers use `~/.local/bin` by default, and the hook `PATH` contains it. Codex and Herdr accept install-directory overrides; B3 sets the `agy` destination explicitly.
- `codex` keeps releases under the Codex home and, on macOS, links `codex-code-mode-host` when the release contains it. It edits a shell profile only when its install directory is not on `PATH` or it detects another package manager's copy. B3 runs it only after the lookup misses `codex`.
- `claude` installs the binary under `~/.local/share/claude` and writes `~/.claude.json` and directories under `~/.claude`. In a clean disposable home it left all five shell profiles unchanged.
- `claude install` also migrates a legacy installation. In Astra's macOS fixture, it removed the seeded `~/.claude/local`, removed matching absolute shell aliases, and called `npm uninstall -g @anthropic-ai/claude-code`. A literal-tilde alias survived. Static inspection of the Windows binary found npm and alias cleanup too. This can happen when such a copy exists but `claude` does not resolve. Claude chose to document this vendor migration in the onboarding guide and to leave detection out of the helper.
- `herdr` installs one executable and prints guidance when its destination is not on `PATH`.

Windows:

| Member | Default install location | User `Path` |
| --- | --- | --- |
| `codex` | Releases under `%USERPROFILE%\.codex\packages\standalone`; a junction at `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin` | Prepends the junction directory when it is absent, or to put it ahead of a detected conflicting copy |
| `claude` | `%USERPROFILE%\.local\bin\claude.exe` and a version store | No change; hook 15 already adds `%USERPROFILE%\.local\bin` |
| `agy` | `%LOCALAPPDATA%\agy\bin\agy.exe` | `agy.exe install` tries to add the directory after a new copy; B11 verifies the entry |
| `herdr` | Releases under `%USERPROFILE%\.herdr\packages\standalone`, with `current` and visible `bin` junctions; x64 build on both architectures | Prepends the versioned release directory, and removes older release paths and the junction paths |

- By default, `claude.ps1` passes `latest` to `claude install`. The native installer saves that channel, which can replace an existing user setting.
- Hook 15 adds and records only the managed entries, `uninstall.ps1` removes only recorded entries, and the managed profile keeps inherited entries. The vendor-only directories of `codex`, `agy`, and `herdr` therefore survive apply and uninstall. `%USERPROFILE%\.local\bin` is a managed entry that `claude` also uses. When hook 15 recorded it, `uninstall.ps1` removes one exact occurrence. `claude.exe` stays on disk, and leaves the user `Path` unless another entry still exposes it. The uninstall docs state this.

### B8. Turning the stack off

As D6: the hook stops installing, and the check stops requiring the members. Installed copies stay. The onboarding guide shows how to list matching commands and their precedence (`type -a` or `Get-Command -All`). The user identifies the installation method of the selected copy before following that vendor's uninstall instructions. Account and configuration data stay by default.

### B9. Out of scope

- Sign-in. The onboarding guide lists the first-run sign-in for `codex`, `claude`, and `agy`. Herdr needs no account.
- Agent configuration files, such as `~/.codex/`, `~/.claude/`, and `~/.config/herdr/config.toml`.
- Uninstall of members by `uninstall.sh` or `uninstall.ps1`. The repository does not own the vendor installs.

### B10. Upgrade

- When upgrading from v0.8.0 or earlier to v0.9.0 or later, run `chezmoi update --init` once. It keeps existing stack choices and asks the new prompt, which defaults to yes.
- A plain `chezmoi update` pulls the source and then stops in `.chezmoiignore`. Until the configuration holds a valid `stacks.agents`, `chezmoi managed`, `uninstall.sh`, and `uninstall.ps1` also stop. Recover with `chezmoi init`, then `chezmoi apply`.

### B11. Windows execution acceptance

Both reviewers read the Windows scripts and repository code but did not run Windows installers. The Windows x64 and Windows ARM64 apply jobs must cover the following checks.

- Each vendor installer actually runs under `pwsh -NoProfile -File` with stdin closed, for every member on both architectures. When hook 51 skips a member because the runner already provides it, run that installer separately in a disposable user profile, verify that the target is cold there, and capture its execution.
- The user `Path` readback after install, and the command in a fresh session that starts from the current machine and user `Path`, as the profile probe does.
- Verify that `agy.exe install` with `--skip-aliases` preserves the current-user PowerShell profiles, including the managed `$PROFILE.CurrentUserAllHosts`. The vendor wrapper forwards the flag.
- An unchanged reapply, and an uninstall that keeps vendor entries.
- Herdr's x64 build under emulation on ARM64.

#### Hosted CI results for PR #105

- All six apply jobs passed in both runs. Hook 51 ran the four vendor installers after each launcher lookup missed on Ubuntu host, Ubuntu desktop, Arch, macOS, Windows x64, and Windows ARM64. [Run 46399223927 (`34372fa`)](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46399223927), [run 46402099820 (`f663d23`)](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820).
- Each runner reported Codex CLI 0.172.0, Claude Code 2.1.332, Antigravity CLI 1.5.20, and Herdr 0.9.5 in its fresh-shell `--version` probes.
- Both Windows architectures recorded the user `Path` after installation and confirmed that PowerShell profile state was preserved. On Windows ARM64, the Herdr x64 binary reported its version under emulation. [Windows x64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970395), [Windows ARM64 job](https://github.com/kangmingxuan/oh-my-devenv/actions/runs/46402099820/job/141790970369).

### B12. CI

- Run the agent stub and render tests with the stack on and off. Agent smoke tests use stub downloaders and installers, so they never contact the agent vendors' installer URLs. Windows smoke already redirects user `Path` writes to a fixture registry. The agent `Path` refresh used in B3 reads the user `Path` from the fixture registry when `OH_MY_DEVENV_WINDOWS_PATH_REGISTRY` redirects it, and from the real user environment otherwise. `Update-HookPath` cannot serve as that refresh unchanged, because its `Get-HookPath` reads the real user environment. If the reader stays outside `common.ps1` (B4), call it through an agent-specific refresh.
- The workflow passes a separate agents selection into `ci-apply.sh` and `ci-configuration.ps1`.
- Real installs run in the full apply matrix (Ubuntu host, Ubuntu desktop, Arch, macOS, Windows x64, Windows ARM64):
  - on the implementing pull request;
  - on the weekly schedule and manual dispatch;
  - on pull requests that change the agent manifest or helpers, hooks 50, 51, or 60, the checks, stack selection, the managed shell or profile `PATH`, or the CI fixtures.
- Other pull requests and pushes to `main` set `agents = false`. Claude chose `false` for `main` pushes so their apply jobs do not depend on the vendor installers. The weekly run exercises vendor drift.
- A real-install job records, for each member, whether the hook 51 lookup resolved it, whether the hook ran or skipped the installer, and the resolved path. A skip leaves the cold-install item open on that runner, and the report says so. Claude decided that only Windows skips get the B11 fallback run; a Unix skip stays recorded as open.
- It runs `--version` in a fresh managed shell without credentials, and records the reported version, the runner architecture, and the binary architecture. Claude decided not to deny network access in CI for this step; the macOS offline evidence in B5 stands, and Linux and Windows offline launch stay unverified.

### B13. Rejected: mise with aqua backends

The round 1 draft installed the members as mise entries with `latest`. The reviewers found:

- Windows `check.ps1` passes each active managed mise key to `mise which` (`bootstrap/windows/mise.ps1`), and the Windows smoke stub uses the raw keys as file names. On macOS with mise 2026.10.12, `mise which aqua:herdrdev/herdr` failed while `mise which herdr` succeeded.
- In a cold, offline fixture with Herdr requested as `latest`, mise 2026.10.12 returned 0 and empty stdout from `mise ls --current --missing --no-header`, with warnings on stderr. A direct check can miss that unresolved tool. The first `mise install` failed visibly.
- The updater behavior depends on the member and layout. In the tested macOS aqua layout, `agy update` replaced the executable inside the mise versioned directory, and `codex update` failed with "Could not detect the Codex installation method". The `herdr update` guard against mise installs missed the tested aqua path, and its source check excludes Windows `herdr.exe`. The tested `claude` copy recognized mise on the standard path and deferred updates to it; a custom install root can miss its path-based detection.

Each issue has a workaround, but together they mean working against each vendor's design. Claude also rejected Homebrew, WinGet, and npm as common routes, because none covers all four tools on all three platform families. Anthropic's README marks installation via npm as deprecated.

### Tests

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

### Docs to update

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

Claude decided, within the user's approval for PR B, to move the stack prompt
texts into `bootstrap/manifests/stacks.txt`. Init reads the stack names and
prompt texts from that inventory under P2.
