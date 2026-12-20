# Repository Guidelines

## Project Structure & Module Organization

The source targets macOS, Ubuntu/Debian, Arch Linux, and native Windows. Root `dot_*`, `private_dot_*`, and `dot_config/` paths map into `$HOME`. Go templates use `.tmpl`; shared partials are in `.chezmoitemplates/`. Ordered hooks are in `.chezmoiscripts/`, reusable Bash in `bootstrap/scripts/`, and inventories in `bootstrap/manifests/`. Documentation is in `docs/`; CI is in `.github/workflows/`.

Follow `CONTRIBUTING.md` for contribution scope, workflow, and secret hygiene. Keep machine-specific values in the extension points documented by `docs/local-overlay-examples/README.md`. List repository-only metadata in `.chezmoiignore` so it is not deployed into `$HOME`.

## Build, Test, and Development Commands

There is no build step. The primary checks are:

```bash
bash bootstrap/scripts/run-smoke-tests.sh
pre-commit run --all-files
```

The smoke suite renders templates, checks behavior and contracts, exercises selected installers with stubs, applies main-source configuration under temporary homes, and runs ShellCheck. Its existing fixture-only operations are allowed by the canonical [local validation policy](CONTRIBUTING.md#local-validation). Do not run `chezmoi apply`, `chezmoi update`, `chezmoi init --apply`, or bootstrap installers against the live home directory or installed toolchain unless the user explicitly requests that mutation.

`bootstrap/scripts/check.sh` is the Unix environment checker. `bootstrap/windows/check.ps1` is the Windows environment checker. Keep environment validation logic in the platform checker. Hook 60 delegates to the platform checker and prints apply-time next steps. Do not use a standalone checker as a substitute for source-level smoke tests.

## Coding Style & Naming Conventions

Write Bash with `set -euo pipefail`, quoted expansions, and `snake_case` functions and variables. [`.editorconfig`](.editorconfig) owns the shell formatting rules and selects the sources that shfmt checks. Follow [Shell formatting](CONTRIBUTING.md#shell-formatting) to format and check those sources. All repository Bash code, including Linux-only scripts and managed Bash dotfiles, must be compatible with Bash 3.2, the macOS `/bin/bash`. Keep cross-hook bootstrap behavior in `bootstrap/scripts/common.sh`. Keep helpers tied to an installer or hook in its own file. Preserve chezmoi naming (`dot_zshrc.tmpl`, `private_dot_ssh/`) and numbered hook ordering such as `run_onchange_after_40-install-runtimes.sh.tmpl`. Match existing Markdown and YAML formatting. ShellCheck is the enforced shell linter.

Require PowerShell 7.6 or later for Windows hooks, helpers, and the managed profile. Use strict mode and stop on errors. Check each native command's exit code. Keep Windows bootstrap helpers under `bootstrap/windows/` and lint them with PSScriptAnalyzer.

## Design Principles

Check every diff against both principles. In a review, answer the check question of each principle that the diff touches.

### P1. No Compatibility Layers

- Keep one current contract for each name, path, format, ownership marker, and interface.
- Treat the text of each prompt in `.chezmoi.toml.tmpl` as a public input key for its `--promptBool` or `--promptString` option.
- When a contract changes, update every repository-owned producer, consumer, test, and doc in the same change.
- Do not keep compatibility aliases, fallback loaders, migration branches, dual-format readers, parallel legacy configuration, or tests that require retired behavior to succeed.
- Do not accept more than the current contract. For example, match an ownership marker exactly, not as a prefix.
- Deployed machines keep state from earlier releases. Reconcile that state automatically only when it meets the current contract.
- Validate state at current interfaces and targets. Do not add code that recognizes a retired format or probes a retired path.
- When state fails the current contract, preserve it and do not load it. Stop apply, installers, checkers, and uninstallers before they use or change that state. Name the path, key, or setting, and give the recovery step.
- Shell startup may skip such state, or warn and use the current value, so that login still works.
- If a required `stacks.*` or `desktopBaseline` boolean is missing or invalid, uninstallers may use the current repository inventory to list baseline-owned targets. Warn before you retry. Keep the saved configuration unchanged. Stop if you cannot read or parse the configuration or if enumeration fails again. Keep all other validation and ownership checks in force. After successful removal with this exception, tell the user to run `chezmoi init` before `chezmoi apply`.
- Record user-visible upgrade effects and manual cleanup steps in `CHANGELOG.md`. Keep rejected alternatives, review history, and validation history in `docs/design/`.
- Describe only the current design in code, comments, tests, and other docs. Exercise rejection and explicit recovery with synthetic invalid or partial inputs, not with fixtures modeled on past releases. A regression comment may explain the origin of a case.
- Check: "Does any code accept input outside its current contract, convert unsupported state automatically, or change that state before the operator asks for recovery? Does any test require retired behavior to succeed?" Both answers must be no.

### P2. Configuration Owns Choices

- Give each repository choice one owner. A choice is a mutable value, membership, order, or resolution rule, such as a package list, a version, a default, stack membership, an overlay path, a shared shell setting, or the Homebrew lookup order.
- Use the file that owns the choice. Examples are a manifest under `bootstrap/manifests/`, `.chezmoi.toml.tmpl`, `dot_config/mise/config.toml.tmpl`, `.chezmoiignore`, a template partial, a config or asset file, and one shared helper.
- Read or render each choice from its owner in hooks, deployed files, scripts, checkers, CI, executable doc assets, runnable doc commands, and tests.
- Derive values that an owner implies. Do not store a derived value next to its source.
- Keep volatile inventory names out of prompt text and other interface keys.
- Keep upstream facts, such as a tool's completion arguments, a build tag, or an OS identifier, as literals in one adapter per platform for that tool.
- Run a positive probe of a feature only when the feature is selected and available. Make a CI job that promises to exercise a feature verify that the feature ran.
- Keep an enforced policy value, such as the PowerShell minimum, in one executable owner. `AGENTS.md` states the policy; code does not parse `AGENTS.md`.
- When a runnable doc command depends on mutable inventory or installed state, read the owner, query the target, or use a placeholder. A command that demonstrates a public interface may use its literal keys. Overview prose may name members when it points to the owner for exact entries and versions.
- Keep a literal copy of a fixed path or policy value only when reading the owner would parse a manifest at shell startup, turn a plain linted file into a template, run before shared helpers load, sit in a static CI workflow field, replace a copyable setup path in docs, or require new parsing code solely to read that value. Standalone installers and copyable setup commands may also repeat the bootstrap defaults for `branch` and `repo` before a checkout exists. Back each literal copy with a required smoke or CI check that compares the consumer's rendered, executed, or documented value with the owner. Do not use this exception for lists, membership, other defaults, or dependency version pins.
- In tests, use synthetic manifests for member-specific behavior. Build full-inventory fixtures from the real inventory. Do not assume that the real inventory contains a specific member, default, or subset. A test of a public interface may use literal caller input.
- Check: "Does each shared choice have one owner? After an ordinary edit at the owner, does every consumer follow the new value, or does a required check fail for an allowed literal copy?" Both answers must be yes. A tool with new upstream syntax can need a new adapter.

## Testing Guidelines

Follow the [local validation policy](CONTRIBUTING.md#local-validation). Finish the requested source edits, documentation, and appropriate safe checks even when a separate live-install signoff is pending. Register new templates in the applicable render phase under `bootstrap/tests/smoke/` so relevant OS branches are rendered and syntax-checked. Report the exact checks run and any environment limitations.

## Commit & Pull Request Guidelines

Do not stage, commit, push, or open a pull request unless requested. When asked, write each commit subject and pull request title as a Conventional Commit, `<type>(<optional scope>): <summary>`. Follow the [commit style](CONTRIBUTING.md#commit-style) for the allowed types and the remaining rules. Use the pull-request template. Update the `Unreleased` section of `CHANGELOG.md` in the same pull request for every user-visible change, as the [changelog discipline](docs/design/01-release-and-versioning.en.md#3-changelog-discipline) requires. Report smoke-suite and pre-commit results explicitly, and update durable documentation for user-visible behavior.
