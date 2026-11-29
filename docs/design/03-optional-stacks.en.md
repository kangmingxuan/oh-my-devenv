# Technical Design: Optional Toolchain Stacks

Status: accepted. Phase 1 (the Go stack) shipped in v0.6.0. Phases 2 and 3 are not started.

## Decisions and Ownership

User proposals and feedback on 2026-11-29:

| Decision | Note |
| --- | --- |
| Let users skip a language toolchain they do not need | The user proposed this, with Go as the example. |
| Deliver in small steps | Go first, then the other stacks, then install profiles. |
| Python and uv are core | The user said Python and uv could be core. The design puts them in core. |
| Phase 1 plan | Claude proposed one Go switch, on by default, with no uninstall on disable. The user said they had no objection to that phase 1 plan. |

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
- **Stack**: one language toolchain that a machine can turn off as a unit. A stack owns its baseline mise entries, ecosystem tools, completions, environment variables, `PATH` entries, and checks.
- **Desktop baseline**: the existing persisted `desktopBaseline` choice. Its default depends on the platform. This design does not change it.

Planned stacks:

| Stack | Members | Phase |
| --- | --- | --- |
| `go` | mise `go` and `golangci-lint`; `go-tools.txt` (`gopls`, `dlv`); completions for `golangci-lint` and `dlv`; `GOPATH`, `GOBIN`, the `GOBIN` directory, and the `GOBIN` `PATH` entry; their checks | 1 |
| `node` | mise `node` | 2 |
| `python-tools` | `ruff` and `basedpyright` from `uv-tools.txt`, and the `ruff` completion | 2 |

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

The completions column changes a manifest format. Update every consumer of that contract in the same change:

- `install-shell-completions.sh` and the Windows `completions.ps1` reader validate the whole manifest before any change: column count, duplicates, and unknown stack names.
- `install` and `check` take the enabled stacks from their caller, through an explicit argument. They select the target entries before they probe for executables. A Go command that still sits on `PATH` after opt-out must not keep or regenerate its completion.
- `list` stays unfiltered. It enumerates every owned completion file in every stack state, so `uninstall.sh` and `uninstall.ps1` still remove orphaned Go completions.
- Pruning stays one pass over the enabled target set. This is the existing ownership contract.
- Callers that pass the enabled stacks: Unix hooks 55 and 60 through `check.sh`, Windows hooks 55 and 60.

A split inventory (one core file plus one file per stack) would also work with one prune pass. One file with an owner column keeps one parser schema and one inventory to read, so this design keeps one file.

### D5. Hook reruns follow the rendered state

The `run_onchange` hooks hash raw source files today. The raw mise config template does not change when a user flips `stacks.go`, so hook 40 would not rerun and `mise install` would not fetch Go.

Rules:

- Hash the rendered mise configuration with `includeTemplate "dot_config/mise/config.toml.tmpl" .` instead of `include`. The hooks that hash it then change when a stack toggle changes the mise tool table, and a Go version bump does not rerun hooks on a Go-off machine.
- Hash Go-only inputs (`go-tools.txt`, `install-go-tools.sh`, `install-go-tools.ps1`) only when the stack is on, like the desktop inputs in hook 60.
- A stack that does not change the mise tool table, such as phase 2 `python-tools`, must change each affected hook through the inputs that hook consumes or through an explicit rendered flag.
- The `run_onchange` hooks affected in phase 1 are Unix 40, 50, 55, and 60, and Windows 40 and 50. Each already hashes the mise template, so the rendered hash changes each of them on a Go toggle.
- Windows 55 and 60 are `run_after` hooks and run on every apply. They receive the flag as an argument. Windows 55 adds each available target before it tests that target's stored fingerprint, and prunes after it collects all targets. Filter membership before that loop. Membership filtering and pruning then work with an unchanged fingerprint. The D5 input-hash changes can still change the fingerprint on a toggle. The transition test covers this.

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

mise reads idiomatic version files only for tools listed in `idiomatic_version_file_enable_tools`; the default is `[]`. For `go`, the files include `go.mod` and `go.work`. If the managed configuration enabled them, an eligible file that selects a missing Go version could make mise install Go when auto-install is on, and bypass `stacks.go = false`. Keep `go` out of that list in the managed configuration. User overlays and project configuration stay user-owned under D7. Phase 2 may add `python`, because Python is core.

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
