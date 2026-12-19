# Design Docs

This folder holds long-form **technical design** documents for this repository. Design docs explain *why* the current shape exists — decisions, trade-offs, and alternatives considered — and are written to outlive any single milestone.

Everything else under `docs/` (`01-onboarding.md`, `02-reference.md`, `03-maintenance.md`, `04-macos-preflight.md`, `05-windows-dev-setup.md`, `local-overlay-examples/`) is **operational**: it tells a reader what to do today. Design docs tell the next maintainer *why the "what to do today" looks the way it does*.

Need the broader docs map first? Start at [`docs/README.md`](../README.md).

## Current design docs

| Doc | When to read |
|-----|--------------|
| [`00-cross-platform-bootstrap.en.md`](00-cross-platform-bootstrap.en.md) | You need the authoritative rationale for the layered bootstrap model (system / runtime / ecosystem), the choice of chezmoi over alternatives, and how macOS and supported Linux distributions share one source of truth. English. |
| [`00-cross-platform-bootstrap.zh.md`](00-cross-platform-bootstrap.zh.md) | Same document in Chinese. The two files are kept in sync by hand; if they diverge, treat the English version as the source of truth unless the commit message says otherwise. |
| [`01-release-and-versioning.en.md`](01-release-and-versioning.en.md) | You need the repository's release, changelog, and tagging policy. English. |
| [`02-native-windows.en.md`](02-native-windows.en.md) | You need the design for native Windows as a fourth platform: scope, layout, hook mapping, shared data, and phases. Status: accepted; phases 2–5 implemented; live validation passed on a Windows ARM64 client and two Windows x64 clients, including a first apply on a clean client; standard-user accounts are out of scope. English. |
| [`02-native-windows.zh.md`](02-native-windows.zh.md) | Same document in Chinese. Treat the English version as the source of truth when they diverge. |
| [`03-optional-stacks.en.md`](03-optional-stacks.en.md) | You need the design for optional toolchain stacks: per-machine opt-out of a toolchain or tool set, starting with Go, and the later stack and profile phases. Accepted. Phases 1 and 2 shipped in v0.6.0 and v0.7.0. Phase 3 is deferred. Phase 4 shipped the agents stack in v0.9.0. English. |
| [`03-optional-stacks.zh.md`](03-optional-stacks.zh.md) | Same document in Chinese. Treat the English version as the source of truth when they diverge. |
| [`04-omd-cli-and-bootstrap.en.md`](04-omd-cli-and-bootstrap.en.md) | You need the launcher, overlay, restore, and bootstrap decisions for Wave 4. English. |
| [`04-omd-cli-and-bootstrap.zh.md`](04-omd-cli-and-bootstrap.zh.md) | Same document in Chinese. Treat the English version as the source of truth when they diverge. |
| [`05-restricted-networks-and-overlay-packs.en.md`](05-restricted-networks-and-overlay-packs.en.md) | You need the accepted Wave 5 design for bootstrap settings, mirrors, and overlay packs. Implemented in v0.16.0. English. |
| [`05-restricted-networks-and-overlay-packs.zh.md`](05-restricted-networks-and-overlay-packs.zh.md) | Same document in Chinese. Treat the English version as the source of truth when they diverge. |
| [`06-agent-diagnostics.en.md`](06-agent-diagnostics.en.md) | You need the accepted Wave 6 design for structured checks, the doctor skill, and recovery evidence. Implemented in v0.17.0. English. |
| [`06-agent-diagnostics.zh.md`](06-agent-diagnostics.zh.md) | Same document in Chinese. Treat the English version as the source of truth when they diverge. |

## When to add a design doc here

Add a new design doc when any of the following is true:

- A decision will be referenced across multiple MRs (so it needs a single home, not a commit message).
- The decision has multiple plausible alternatives that were considered and rejected; the rationale must survive once the people in the room have moved on.
- The decision creates a load-bearing convention that future contributors will have to respect (layout, naming, ownership boundaries).

Keep operational how-tos (onboarding, maintenance, troubleshooting) out of this folder — they belong one level up under `docs/`.
