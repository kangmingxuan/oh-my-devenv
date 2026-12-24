# Documentation Guide

This repository's docs are split by reader journey. Start with the page that matches what you are trying to do — you do not need to read everything in order.

The repository is a single-maintainer, best-effort, opinionated baseline published for people who want the same choices. These docs help you get productive fast, look things up when something changes, and understand its boundaries.

## Start here — find your path

| I want to… | Start here | Then |
| --- | --- | --- |
| **Set up a new machine** | [`README.md`](../README.md) → Quick Start | [`01-onboarding.md`](01-onboarding.md) for prompts, hook order, success signals, and troubleshooting |
| **Update an existing installation** | [Upgrade checklist](03-maintenance.md#upgrade-checklist) | [Release notes](../CHANGELOG.md) for the releases since your installed version |
| **Diagnose a problem** | [`omd check` and `omd doctor`](02-reference.md#day-to-day-commands) | [macOS and Linux troubleshooting](01-onboarding.md#troubleshoot-on-macos-and-linux) or [Windows checks](01-onboarding.md#check-and-uninstall) |
| **Add private machine facts** without publishing them | [`local-overlay-examples/README.md`](local-overlay-examples/README.md) | [`02-reference.md`](02-reference.md) to look up the flag or overlay slot you need |
| **Look up** a flag, command, or what gets installed | [`02-reference.md`](02-reference.md) | The manifest it links to for package names and any version pins |
| **Understand how and why** it is built | [`design/README.md`](design/README.md) | [`design/00-cross-platform-bootstrap.en.md`](design/00-cross-platform-bootstrap.en.md) for the layered model |
| **Maintain or contribute** to the baseline | [`03-maintenance.md`](03-maintenance.md) | [`CONTRIBUTING.md`](../CONTRIBUTING.md), and [`04-macos-preflight.md`](04-macos-preflight.md) for concrete macOS concerns that hosted CI cannot cover |

## Document map

### Get started and use

- [`README.md`](../README.md): landing page and the self-contained first-run quick start. A Chinese translation lives in [`README.zh.md`](../README.zh.md).
- [`01-onboarding.md`](01-onboarding.md): the first-run walkthrough — prompts, hook order, success signals, and troubleshooting.
- [`05-windows-dev-setup.md`](05-windows-dev-setup.md): optional native Windows developer setup.
- [`02-reference.md`](02-reference.md): quick reference for the bootstrap hooks, what gets installed, day-to-day commands, and common environment variables and flags.
- Use [devenv-doctor](../.agents/skills/devenv-doctor/SKILL.md) to review [structured checks](02-reference.md#structured-environment-check) with an agent. Run `omd doctor` to print the workflow.
- [`forking.md`](forking.md) helps you choose between an overlay pack and a fork. It lists the checkout and ownership changes for a fork.
- [`local-overlay-examples/README.md`](local-overlay-examples/README.md): copyable templates for private and machine-local facts that must not enter the public baseline.

### Understand the design

- [`design/README.md`](design/README.md): index of the long-form rationale and architectural decisions.
- [`design/00-cross-platform-bootstrap.en.md`](design/00-cross-platform-bootstrap.en.md) ([中文](design/00-cross-platform-bootstrap.zh.md)): the layered bootstrap model (system / runtime / ecosystem) and why chezmoi.
- [`design/01-release-and-versioning.en.md`](design/01-release-and-versioning.en.md): release, changelog, and tag policy.
- [`design/02-native-windows.en.md`](design/02-native-windows.en.md) ([中文](design/02-native-windows.zh.md)): design for native Windows as a fourth platform. See [`design/README.md`](design/README.md) for status.
- [`design/03-optional-stacks.en.md`](design/03-optional-stacks.en.md) ([中文](design/03-optional-stacks.zh.md)): design for optional toolchain stacks.
- [`design/04-omd-cli-and-bootstrap.en.md`](design/04-omd-cli-and-bootstrap.en.md) ([中文](design/04-omd-cli-and-bootstrap.zh.md)): launcher, overlay, restore, and bootstrap decisions.
- [`design/05-restricted-networks-and-overlay-packs.en.md`](design/05-restricted-networks-and-overlay-packs.en.md) ([中文](design/05-restricted-networks-and-overlay-packs.zh.md)): bootstrap settings, mirrors, and overlay packs.
- [`design/06-agent-diagnostics.en.md`](design/06-agent-diagnostics.en.md) ([中文](design/06-agent-diagnostics.zh.md)): structured checks and the agent troubleshooting workflow.

### Maintain and contribute

- [`03-maintenance.md`](03-maintenance.md): day-to-day maintainer workflow, CI expectations, dependency bumps, removals, and release hygiene.
- [`04-macos-preflight.md`](04-macos-preflight.md): the manual checklist for macOS concerns that hosted CI cannot cover.
- [`CONTRIBUTING.md`](../CONTRIBUTING.md): contributor workflow, scope rules, and secret hygiene.
- [`CHANGELOG.md`](../CHANGELOG.md): user-visible changes by milestone.

## Which page owns what?

- Keep the minimum successful first-run path in [`README.md`](../README.md).
- Put extended first-run context, prompts, expectations, and troubleshooting in [`01-onboarding.md`](01-onboarding.md).
- Put optional native Windows developer setup in [`05-windows-dev-setup.md`](05-windows-dev-setup.md).
- Put lookups — hooks, installed tools, commands, and environment variables / flags — in [`02-reference.md`](02-reference.md).
- Put copyable local examples in [`local-overlay-examples/`](local-overlay-examples/README.md), not in the root docs.
- Put maintainer workflow, validation, and release process in [`03-maintenance.md`](03-maintenance.md).
- Put rationale and trade-offs in [`design/`](design/README.md), not in the operational guides.
- Keep [`README.md`](../README.md) readable as a landing page. If a section starts feeling like a handbook chapter, move it into `docs/` and link to it.

## When in doubt

If you are adding or editing docs:

1. Choose one page as the canonical home.
2. Keep other pages short and link back to that home instead of duplicating long instructions.
3. Update [`README.md`](../README.md) or this page if the reader entry points changed.
