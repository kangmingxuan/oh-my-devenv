# macOS Preflight Checklist

The `smoke-tests-macos` GitHub Actions job runs source-level checks on a hosted
Intel Mac with the system `/bin/bash` (Bash 3.2). The `apply-macos` job runs a
full apply with the desktop baseline and the Go, Node.js, and Python tools
stacks enabled on `macos-latest`. It does not run on pull requests. It enables
the agents stack on the weekly schedule and on manual dispatch. It installs
and checks the system and desktop Brewfiles, mise runtimes, Go/uv tools,
Ghostty, and Maple Mono NF CN. It runs `bootstrap/scripts/check.sh` directly
after the apply.

Use this manual checklist only for a concrete concern that the hosted runner
cannot cover. Examples include specific hardware, a different macOS or Xcode CLT
version, and existing-machine state or overlays. Require the relevant CI jobs to
pass at the reviewed SHA before manual preflight. Paste the signoff into the
review description.

> Authorization: this checklist applies the review source to the real home
> directory and may change the installed toolchain. Run it only with explicit
> authorization for those live mutations. Source edits, targeted review, smoke
> tests, and other authorized diagnosis should continue while this signoff is
> pending; record the preflight as not run and hold merge readiness rather than
> broadening the authorized scope.

## When You Need To Run This

Use the canonical [`CONTRIBUTING.md` validation
policy](../CONTRIBUTING.md#local-validation) to select checks. Identify the
concern that `apply-macos` cannot cover before running the full checklist.

For changes to macOS installation behavior, run
`gh workflow run ci.yml --ref <branch>` because pull requests skip `apply-macos`.
Before merging, verify that `apply-macos` passed at the reviewed SHA and record
the SHA and result in the pull request. This applies to Homebrew manifests,
installers, runtimes, activation, post-install checks, shared version pins, and
ecosystem sync hooks that affect macOS installation. If the hosted job covers
the change, no manual preflight is required.

Pure prose, links, comments, and render-only configuration changes use the
lighter checks in the policy even when they mention or target macOS. If the
full preflight is not required, use the short signoff template.

## Prerequisites

A reasonably clean Mac is ideal but not required. The checklist tolerates an
already-bootstrapped machine. On a second apply, the banner, shell-completion sync, and final check run
again. Change-triggered installers rerun when their rendered inputs change.

```bash
xcode-select --install   # if not already installed
command -v brew          # should print /opt/homebrew/bin/brew (Apple Silicon) or /usr/local/bin/brew (Intel)
command -v chezmoi       # should print a path; if missing: brew install chezmoi
```

## 1. Check Out The Review Branch

Point chezmoi at the review working tree so the preflight measures exactly what is under review, not an older `main`.

```bash
# Run from the review checkout. Pass `--source` on each chezmoi command
# that checks or applies this checkout.
git fetch origin
git checkout <review-source-branch>
git rev-parse HEAD   # record this SHA -- goes into the signoff
```

## 2. Run chezmoi init --apply

This is the same command every macOS contributor runs for a fresh bootstrap. The
preflight deliberately uses the interactive form so you exercise the prompt
path end-to-end.

```bash
chezmoi init --prompt --apply --source="$(pwd)"
```

Enter the Git author name and email address you use on this machine. Select
the desktop baseline to exercise Ghostty and Maple Mono NF CN.
For full-stack signoff, answer yes to `Install Go toolchain stack`,
`Install Node.js toolchain stack`, `Install Python tools stack`, and
`Install AI agent CLI stack`.
The `--prompt` option asks all seven questions again on an existing setup.

Run the shared check directly after initialization to verify the standalone
entry point. Hook 60 also runs it on every apply.

```bash
bash bootstrap/scripts/check.sh
```

Expected outcome: `bootstrap/scripts/check.sh` reports `All checks passed.` The
script checks both selected Brewfiles with verbose `brew bundle check` output.
It also runs `ghostty +validate-config`. If initialization or the check fails,
capture the failure and hold the signoff and merge. Continue authorized
diagnosis, source repair, and safe retesting. Do not treat the failure as
authorization for additional live mutations.

## 3. Hand-Validate mise Runtime State

`bootstrap/scripts/check.sh` already asks mise natively which configured tools
are not installed (`mise ls --current --missing`) and fails when any are
reported. On a Mac, mise itself is installed via Homebrew rather than
`https://mise.run`. The commands below record the underlying diagnostics for the
signoff and validate
the deployed managed baseline separately from mise's effective configuration,
which may also include the supported machine-local overlay and project
configuration:

```bash
chezmoi --source="$(pwd)" status ~/.config  # empty means managed files match this checkout
mise config ls   # active managed, local-overlay, and project config sources
mise current     # effective tool selection in this directory
mise list        # installed versions, per tool
mise doctor      # mise's own self-check; warnings are usually cosmetic, errors are not
```

Expected outcome: `chezmoi --source="$(pwd)" status ~/.config` prints nothing, confirming that the
managed baseline deployed from this checkout is current. `mise config ls`
identifies the sources that contribute to the effective configuration, and
`mise current` reports the expected effective selection for those sources.
Machine-local or project configuration may add tools or override baseline
versions, so exact equality with
[`dot_config/mise/config.toml.tmpl`](../dot_config/mise/config.toml.tmpl) is not
required. Record the active sources, selected versions, and any unexplained
deviation. This is evidence for the effective overlay-enabled setup; it does
not prove that every baseline-only version was installed. When baseline-only
runtime coverage is required, use an explicitly authorized isolated environment
without user overlays. Do not disable or delete overlays on the contributor's
machine for this check.

## 4. Hand-Validate go / uv Tool State

`bootstrap/scripts/check.sh` already checks the selected commands declared in
[`bootstrap/manifests/ecosystem/go-tools.txt`](../bootstrap/manifests/ecosystem/go-tools.txt)
and
[`bootstrap/manifests/ecosystem/uv-tools.txt`](../bootstrap/manifests/ecosystem/uv-tools.txt)
are on `PATH`. It checks Go entries when the Go stack is enabled and uv entries
selected by the enabled stacks. It reports uv tool environments that no longer run on the
Python they were built on. It does not execute the tools. Run each selected
tool once from the repository root so a corrupt, wrong-architecture, or crashing
binary cannot pass the preflight:

```bash
/bin/bash -c '
  set -euo pipefail
  source bootstrap/scripts/common.sh
  source bootstrap/scripts/go-tools.sh
  source bootstrap/scripts/stack-selection.sh
  source bootstrap/scripts/uv-tools.sh
  enabled_stacks="$(read_configured_stacks chezmoi "$PWD" "")" || exit 1
  go_entries=""
  if [[ " $enabled_stacks " == *" go "* ]]; then
    go_entries="$(read_go_tool_manifest bootstrap/manifests/ecosystem/go-tools.txt)" || exit 1
    setup_go_tool_path || exit 1
  else
    export_tool_path
  fi
  uv_entries="$(read_uv_tool_requirements bootstrap/manifests/ecosystem/uv-tools.txt "$enabled_stacks")" || exit 1
  failed=0
  for kind in go uv; do
    case "$kind" in
      go) entries="$go_entries" ;;
      uv) entries="$uv_entries" ;;
    esac
    while IFS= read -r entry; do
      [[ -n "$entry" ]] || continue
      tool="$("${kind}_tool_binary_name" "$entry")"
      if ! command -v "$tool" >/dev/null 2>&1; then
        printf "[missing] %s\n" "$tool" >&2
        failed=1
      elif "$tool" --help >/dev/null 2>&1; then
        printf "[ok] %s\n" "$tool"
      else
        printf "[failed] %s\n" "$tool" >&2
        failed=1
      fi
    done <<<"$entries"
  done
  exit "$failed"
'
```

Expected outcome: step 2 reported `All checks passed.`, and this probe prints
`[ok]` for every selected tool and exits 0. For a missing command, inspect the
apply log and `PATH` to diagnose the cause. A
`[failed]` tool was found but did not start; run it by hand to see the
error. Capture the log and hold the signoff and merge while authorized
diagnosis, source repair, and safe retesting continue.

## 5. Confirm The Local Smoke Suite

Run the smoke suite to catch macOS host differences, such as system `/bin/bash`
3.2 or BSD tools. Linux CI already renders and ShellChecks Darwin template arms:

```bash
bash bootstrap/scripts/run-smoke-tests.sh
```

If a newer Bash is first on `PATH`, use the
[system Bash check in `CONTRIBUTING.md`](../CONTRIBUTING.md#templates-and-rendering)
to verify Bash 3.2 compatibility.

Expected outcome: `Smoke tests passed.` You may reuse a passing local Mac result
for the same reviewed source and relevant check environment, or the
`smoke-tests-macos` result at the same SHA when it covers the concern. Record
which result supplied the evidence. Run it again only if the source or relevant
environment changed, a prior check failed, or an unresolved concern requires
more evidence. A Linux-only result cannot substitute for this step. If the
suite fails on a Mac but passes in Linux CI, you have found a macOS-specific
regression.

## 6. Paste The Signoff Into The Review

Copy the template below verbatim into the review description (append to the existing validation section) and fill in each field. The wall of `[x]` entries is the point: reviewers can scan it in five seconds to know the change is macOS-safe.

```markdown
## macOS Preflight Signoff

- [ ] MR SHA validated: `<git rev-parse HEAD output>`
- [ ] Hardware / OS: `<arm64 | x86_64>` — macOS `<version>`
- [ ] `chezmoi init --apply` completed; `bootstrap/scripts/check.sh` reported `All checks passed.`
- [ ] The desktop baseline and all four stacks were enabled for the full-stack checks.
- [ ] Managed XDG status is clean; active mise config sources and effective versions recorded
- [ ] The ecosystem tool probe printed `[ok]` for every selected tool
- [ ] macOS smoke passed: `<local Mac | smoke-tests-macos CI run>`
- [ ] macOS full-apply CI passed at the reviewed SHA: `<run URL>`
- Deviations / notes: `<free-form, or "none">`
- Preflight run by: `@<your-handle>` on `<YYYY-MM-DD>`
```

If the validation policy does not require the full macOS preflight, paste this
shorter line instead:

```markdown
## macOS Preflight Signoff

- Not required under the local validation policy: `<reason; lighter checks used>`
```

## Coverage Boundary

The `apply-macos` job covers a clean hosted macOS installation with the complete
desktop baseline. It validates packages, runtimes, ecosystem tools, Ghostty
configuration, fonts, and the shared environment check.

The hosted job does not cover every hardware model, macOS or Xcode CLT version,
or existing-machine state. Use this checklist only when one of those boundaries
leaves a concrete concern.

## Related Documents

- [`README.md`](../README.md) — user-facing bootstrap instructions.
- [`docs/03-maintenance.md`](03-maintenance.md) — day-to-day maintenance model and CI job list.
