# Contributing

This repository is a public, opinionated development environment managed by [chezmoi](https://www.chezmoi.io/). Personal taste is part of the product: changes should strengthen one coherent current design rather than approximate a neutral default for everyone. Tracking machines render the managed targets for their platform and choices. Each change must remain reproducible, safe to publish, and free of private identities, credentials, infrastructure, and machine state.

## Scope

Changes that belong in this repository:

- System packages selected as part of the maintained environment (editors, `git`, `curl`, formatting and diagnostic tools).
- The explicitly selected, platform-specific desktop baseline on supported workstations.
- Baseline shell, Git, SSH, and runtime templates for macOS, Ubuntu/Debian, Arch Linux, and native Windows.
- Source-only bootstrap scripts and their smoke-test coverage.
- Documentation describing the baseline and its maintenance.

Changes that do **not** belong in this repository:

- Personal identifiers (real names, personal emails, personal domains).
- Personal SSH hosts, internal IP ranges, or private infrastructure hostnames that are not safe in a public repository.
- Team- or project-specific tooling that only a subset of users need.
- Anything that requires a private credential or private network to validate.

Use the documented local extension points for machine-specific or team-specific
values. The complete paths, consumers, lifecycles, and copyable examples live
in [`docs/local-overlay-examples/README.md`](docs/local-overlay-examples/README.md);
[`bootstrap/manifests/local-overlays.tsv`](bootstrap/manifests/local-overlays.tsv)
is the canonical inventory enforced by smoke tests and uninstall protection.

Follow the [design principles](AGENTS.md#design-principles). Use backups and Git
history for recovery. Consult the release entry in `CHANGELOG.md` for manual
steps.

## Development Workflow

1. Create a feature branch from `main`.
2. Make focused changes. Prefer one topic per pull request.
3. Select and run the checks in [Local Validation](#local-validation).
4. Record each check as passed, failed, not run, or not applicable, with a reason
   for anything other than passed.
5. Open a pull request against `main` using the repository's review template when one is provided.

## Local Validation

Use this table as the canonical local validation policy. Select checks from the
behavior changed, not from the operating system named in prose. Once the
appropriate checks pass, do not repeat them unless the source changes, a check
fails, or an unresolved concern needs more evidence.

| Change | Required local validation |
| --- | --- |
| Prose, links, or comments only in paths that [`ci-needs-checks.sh`](bootstrap/scripts/ci-needs-checks.sh) classifies as `none` or `docs`, excluding changes to documentation contracts | Review the text, links, and formatting. For `docs` paths, we recommend `bash bootstrap/scripts/run-smoke-tests.sh --docs` to match CI's `docs-checks` job. You may report smoke tests as not applicable for `none` paths such as `CHANGELOG.md` and design prose under `docs/design/`. You may report `pre-commit` as not applicable for prose, links, or comments alone. |
| Bootstrap scripts, chezmoi templates, manifests, deployment or ignore boundaries, [documentation contracts checked by the smoke suite](bootstrap/tests/smoke/docs.sh), or files in `docs/local-overlay-examples/` that smoke or Pester tests read, including comment-only edits | Run `bash bootstrap/scripts/run-smoke-tests.sh`. The suite renders and syntax-checks templates, checks contracts and deployment boundaries, exercises the shared checker and selected installers with stubs, tests local font archives and rollback behavior, applies main-source configuration under temporary homes, and runs ShellCheck. It does not install system packages or runtimes, run a complete bootstrap, or apply to the real home directory. |
| Executable or configuration behavior, including workflow, pre-commit, or scan configuration | Run `pre-commit run --all-files`. shfmt checks shell formatting. ShellCheck lints bootstrap scripts and tests. actionlint and zizmor check GitHub Actions workflows. The gitleaks hook scans staged changes only, so a pass before staging does not cover the unstaged diff. CI performs the separate repository-wide secret scan. Also run smoke tests when the change falls in the preceding row. |
| Changes to macOS installation behavior, including Homebrew manifests, installers, runtimes, activation, or post-install checks | Pull requests skip `apply-macos`. Complete the applicable checks above. Push the review branch to this repository. For a pull request from a fork, a maintainer pushes the branch. Then run `gh workflow run ci.yml --ref <branch>`. Before merging, verify that `apply-macos` passed at the reviewed SHA and record the SHA and result in the pull request. |
| A concrete macOS installation concern that `apply-macos` cannot cover, such as specific hardware, another macOS or Xcode CLT version, or existing-machine state and overlays | Complete the applicable checks above and require the relevant CI jobs to pass at the reviewed SHA. Then follow the manual [macOS preflight](docs/04-macos-preflight.md). Only these concerns require manual preflight. Prose about macOS alone does not require a real installation. |

The smoke suite is source verification and is safe to run locally: its write
operations use temporary fixture directories and stub commands. A real
`chezmoi apply`, bootstrap installer, or full macOS preflight can change the
user's home directory or installed toolchain and therefore requires explicit
authorization. If that authorization is pending, finish the requested source
changes and safe checks, record the manual signoff as not run, and hold merge
readiness until the signoff is available.

List and select Unix smoke phases from the repository root:

```bash
bash bootstrap/scripts/run-smoke-tests.sh --list-phases
bash bootstrap/scripts/run-smoke-tests.sh --phase docs --phase checker
bash bootstrap/scripts/run-smoke-tests.sh --jobs 4
```

Use `--phase <name>` once per phase to check. `--docs` selects the `docs`
phase. Omit the selection to run every phase. Use `--jobs N` or `-j N`
to run up to N isolated phases at a time. The default is one job. The runner
runs all selected phases even if one fails and prints each phase's log and
elapsed time in registration order.

Run PowerShell lint and Pester on native Windows when you change
`bootstrap/windows/`, `dot_config/oh-my-devenv/powershell/`, or
`.chezmoiscripts/*.ps1.tmpl`. Run the command from the repository root.

```powershell
./bootstrap/windows/tests/Invoke-Tests.ps1
```

The `unit-tests-windows` CI job runs this check for contributors on other hosts.

Install the PSScriptAnalyzer and Pester versions listed in the Windows job in
[`.github/workflows/ci.yml`](.github/workflows/ci.yml). Put Git and chezmoi
on `PATH`. The runner uses a temporary chezmoi configuration, state, and
destination for hook rendering. Pester uses disposable filesystem fixtures.
Registry tests create and clean up randomly named test keys under
`HKCU\Software`.

Use `-Jobs <N>` to run up to N test files in parallel, each in an isolated
process. The default is one job with live output. Parallel runs print each
file's log when it finishes. Use `-Path` to select files or directories. Use
`-SkipLint` to run only Pester or `-SkipPester` to run only lint. For example:

```powershell
./bootstrap/windows/tests/Invoke-Tests.ps1 -SkipLint -Path bootstrap/windows/tests/StackSelection.Tests.ps1
```

## Shell Formatting

[`.editorconfig`](.editorconfig) owns the shfmt style and file selection.
It covers plain Bash and POSIX shell sources. Go templates and Zsh files
are outside the formatter scope.

Format a changed shell file with `shfmt --write --apply-ignore -- path/to/script.sh`.
Omit style flags so shfmt reads the repository settings. Use the same shfmt
version as the [pinned hook](.pre-commit-config.yaml) if the version on your
`PATH` produces a different diff.

Pass explicit file paths. Directory arguments skip formatting because
the allowlist prunes directory walks. To format the whole repository, run
this command from the checkout root.

```bash
git ls-files -z | xargs -0 shfmt --write --apply-ignore --
```

Run `pre-commit run shfmt --all-files` for a read-only check of all tracked
shell sources. Pre-commit installs the pinned formatter in its hook environment.
The Linux smoke job runs the same hook.

## Commit Style

- Write each subject as a [Conventional Commit](https://www.conventionalcommits.org/en/v1.0.0/): `<type>(<optional scope>): <summary>`, for example `fix(shell): ...` or `docs: ...`.
- Use one of these types: `feat`, `fix`, `docs`, `refactor`, `test`, `ci`, `chore`, or `revert`.
- Write the summary in the imperative mood. Start it with a lowercase letter, and end it without a period.
- Describe each breaking change in a `BREAKING CHANGE:` footer. You can also put `!` immediately before the colon in the subject.
- Keep the subject line under 72 characters.
- Use the Conventional Commit subject format for the pull request title. When you squash a pull request with multiple commits, GitHub bases the default subject on the pull request title. When you squash a pull request with one commit, GitHub bases the default subject on that commit's subject. You can edit the subject before merging.
- Explain the "why" in the body when the change is not obvious from the diff.
- Group related changes into a single commit when it helps review; split unrelated changes.

## Templates And Rendering

All repository Bash code, including rendered `.chezmoiscripts/` hooks, Linux-only
scripts, and managed Bash dotfiles, must be compatible with Bash 3.2, the macOS
`/bin/bash`. Do not use Bash 4+ features; under `set -u`, expand potentially
empty arrays with `${arr[@]+"${arr[@]}"}`. The `smoke-tests-macos` job puts a
`bash` symlink to `/bin/bash` first on `PATH`, so the suite and every script it
executes run on Bash 3.2. For code the suite does not execute, it runs `bash -n`
and rejects Bash 4+ builtins and expansions such as `mapfile` and associative
arrays. The Linux and Arch smoke jobs use distribution Bash (5.x).

To check locally on a Mac with a newer Bash first on `PATH`:

```bash
mkdir -p /tmp/system-bash && ln -sf /bin/bash /tmp/system-bash/bash
PATH="/tmp/system-bash:$PATH" bash bootstrap/scripts/run-smoke-tests.sh
```

The font archive fixtures require `zip` and `unzip`. Smoke CI installs both on
Ubuntu and Arch. The output fixtures use `script` from `util-linux` on Linux.
macOS provides all three tools.

- Shell and application templates (`dot_*.tmpl`, `dot_*/env.*.tmpl`, and `dot_config/**/*.tmpl`) must render on macOS and Linux, with and without optional integrations.
- The smoke suite renders templates with `chezmoi execute-template`, syntax-checks the output with the corresponding shell, and exercises selected behavior in temporary fixture directories.
- The Bash smoke suite renders hooks for their applicable synthetic platforms and syntax-checks the Bash output. Windows CI analyzes rendered PowerShell hooks with PSScriptAnalyzer. When you add another template, register it in the applicable render phase under `bootstrap/tests/smoke/` so rendering and syntax checks are enforced on every change.
- Follow [P2](AGENTS.md#p2-configuration-owns-choices) when writing tests. Verify parsing, rendering, syntax, permissions, management boundaries, and user-visible behavior.

Send user-facing bootstrap output through the renderer helpers in
`bootstrap/scripts/common.sh` and `bootstrap/windows/common.ps1`. The smoke
suite and `PSScriptAnalyzer` enforce this rule for Bash and PowerShell
bootstrap scripts.

Keep helpers specific to a bootstrap phase in the file that owns them. Unix
`run_onchange` hooks must hash the scripts they run or source, including files
those scripts source. Use `common-bootstrap-hashes` for `common.sh` and its XDG
dependency. Keep each phase-specific hash in the branch that uses the helper.

## Manifest Contracts

Installers, templates, checkers, and uninstallers read the applicable manifests under [`bootstrap/manifests/`](bootstrap/manifests/). [`dot_config/mise/config.toml.tmpl`](dot_config/mise/config.toml.tmpl) supplies the deployed runtime configuration. The runtime hooks and platform checkers use mise to install and check the tools declared by that configuration. Follow the [design principles](AGENTS.md#design-principles) to keep producers and consumers in sync.

For consumer details, see the [shell completion contract](docs/02-reference.md#shell-completion-contract), the WinGet [system package](docs/design/02-native-windows.en.md#10-system-packages) and [desktop baseline](docs/design/02-native-windows.en.md#11-desktop-baseline) design, and the [agent-enabled full-apply checks](docs/03-maintenance.md#ci).

When an entry changes:

- Verify the change in each applicable consumer, including installation, checking, and removal where relevant.
- Add a generator adapter on each supported platform where the tool requires a new invocation.
- Run the smoke suite. An ordinary entry change must pass without test edits.

## Secret Hygiene

- Never commit real credentials, tokens, or keys.
- [gitleaks](https://github.com/gitleaks/gitleaks) runs through `pre-commit` to catch the common patterns.
- If you intentionally add a non-secret fixture that trips gitleaks, prefer moving it out of the repo or using an obvious placeholder. Use a narrowly scoped `gitleaks:allow` comment only as a last resort.

## CI

The repository CI runs on GitHub Actions. [`docs/03-maintenance.md`](docs/03-maintenance.md#ci) describes the triggers, the required jobs, and the clean-machine round trip. Do not merge a change while the pipeline is failing.

## Reporting Issues

When reporting a bug, include:

- OS and architecture (for example, `macOS 15 arm64` or `Ubuntu 24.04 amd64`).
- chezmoi version (`chezmoi --version`).
- The exact command you ran and the observed output.
- Whether the issue reproduces with a clean `$HOME` or only on an existing machine.
