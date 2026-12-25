# Restricted networks and overlay packs

Status: implemented in v0.16.0.

The maintainer approved the six-wave roadmap on 2026-12-12 and finalized
E1–E4 on 2026-12-14. The delegated design lead adopted the mirror scope
described below after design review. This record describes the shipped design.

## Goals and current state

Support reviewed, non-secret bootstrap settings on Unix and Windows. Support
partial GitHub mirroring and reuse of reviewed local customization without a
fork. Keep first checkout and secret provisioning explicit.

The [overlay inventory](../../bootstrap/manifests/local-overlays.tsv) declares
`bootstrap_env` for both platforms. The Unix [common helper](../../bootstrap/scripts/common.sh)
resolves the path from that inventory and parses the file as data. The
[XDG helper](../../dot_local/share/oh-my-devenv/xdg.sh) provides separate shell
overlay loading. The [Windows loader](../../bootstrap/windows/bootstrap-env.ps1)
uses the same data contract. The [Unix](../../bootstrap/install.sh) and
[Windows](../../bootstrap/install.ps1) installers run `chezmoi apply` for an
existing configuration and `chezmoi init --apply` for first-time setup.

The Unix [Zsh asset installer](../../bootstrap/scripts/install-oh-my-zsh-assets.sh)
and [font installer](../../bootstrap/scripts/install-maple-mono-font.sh) use
the mirror and exact URL rules below. The [Windows font adapter](../../bootstrap/windows/desktop.ps1)
uses the same font URL rules and checks the archive digest. The
[Unix](../../bootstrap/scripts/omd.sh) and [Windows](../../bootstrap/windows/omd.ps1)
dispatchers provide overlay list, init, and import, plus a separate restore operation.

At design base `ad78ec3`, the overlay was Unix-only and loaded as shell code.
The entry installers could re-init an existing configuration.

## Decided contracts

### Bootstrap settings and mirrors

- E1 defines one data-only `bootstrap.env` for both platforms.
- [`bootstrap-env.tsv`](../../bootstrap/manifests/bootstrap-env.tsv) owns the
  allowed keys, kinds, and platforms. The parsers validate the manifest and
  each value by kind.
- Accept strict literal `KEY=VALUE` data. Reject unknown keys, quotes,
  `export`, and expansion. Never source or evaluate the file. Validate the
  complete file before applying any values.
- A declared file value wins over the process value. Tool defaults apply when
  neither supplies a value. Reject unsupported or malformed state, preserve it,
  and identify the path and recovery step. Do not expose values in diagnostics.
- The [v0.16.0 changelog](../../CHANGELOG.md#0160---2026-12-14) records the manual migration
  from shell-style assignments such as `export KEY='value'`.
- The delegated design lead kept the Windows loader separate from
  `bootstrap/windows/common.ps1` and the deployed
  `dot_config/oh-my-devenv/powershell/environment.ps1`. The loader applies
  settings around the relevant hook action and restores the previous process
  values afterward.
- `DOTFILES_GITHUB_BASE_URL` covers repository-owned, post-checkout GitHub
  assets: Oh My Zsh core and plugins and the Maple Mono release. Exact
  `DOTFILES_OH_MY_ZSH_GIT_URL` and `DOTFILES_MAPLE_MONO_URL` overrides take
  precedence over the base. Otherwise use the original URL.
- Windows also accepts `DOTFILES_MAPLE_MONO_URL`. Preserve archive integrity
  checks. This contract does not promise offline installation or mirror
  unrelated vendors and package managers.
- Initial checkout uses the explicit `--repo` or `-Repo` input. The GitHub
  asset base does not select the source checkout.
- E4 amends [D6](04-omd-cli-and-bootstrap.en.md#owner-decisions) for an existing chezmoi configuration. Both entry
  installers run `chezmoi apply` without re-init in that case. Only a first
  install runs init. A preset remains a first-init choice. A manual re-init
  drops hand-added `scriptEnv`.

### Overlay import

- E2 accepts a local directory or an HTTPS Git repository. Preview is the
  default. Apply fills missing targets only and never overwrites conflicts.
- Remote apply requires `--commit <full SHA>` equal to the HEAD shown in the
  preview. A changed HEAD requires a new preview. A commit identifies content;
  it does not authenticate its author.
- E3 uses slot IDs as pack names. A file at the root uses an exact slot ID.
  A glob slot is a directory named for its ID and contains leaf files. There
  is no pack manifest. Resolve destinations from the installed checkout's
  `bootstrap/manifests/local-overlays.tsv`.
- Reject secret slots. Validate pack structure and destination safety before
  writing. Preserve conflicting or unsupported state and tell the operator
  how to inspect it. See the [overlay pack contract](../local-overlay-examples/README.md#import-an-overlay-pack)
  for validation and publication behavior. The contract applies to each
  destination and gives no batch atomicity guarantee.
- Imported overlays may contain executable configuration. Review the local
  files or the pinned remote commit before apply. A valid slot is not a trust
  boundary. Import does not authorize execution of imported code.

### Forking

PR 5.2 added the [forking guide](../forking.md) and an executable checkout
owner guard. The guide explains when overlays suffice and what a fork owner
must update. The guard derives the expected owner from the checkout input.
Its tests exercise stale references and fork changes with a synthetic owner.

## Failure, ownership, and reruns

P1 requires one current input contract. Reject invalid data before its use or
mutation. Do not auto-convert old shell files or overwrite existing overlays.
P2 assigns allowed environment keys to the bootstrap settings manifest. The
overlay inventory owns slot membership. Existing owners and adapters supply
URL components. Consumers and tests must follow those owners.

The [Unix shared hash partial](../../.chezmoitemplates/common-bootstrap-hashes)
and the [Windows bootstrap settings hash partial](../../.chezmoitemplates/windows-bootstrap-env-hashes)
include the source files that their loaders use. The templates under
[`.chezmoiscripts`](../../.chezmoiscripts) include those hashes in the applicable
hooks, so a source change can rerun selected installers. For a change to the
user-owned data file, follow the [installer rerun steps](../local-overlay-examples/README.md#bootstrap-settings).

## Verification and sequence

| Step | Scope and acceptance |
| --- | --- |
| FU-1 | The maintainer chose a separate first PR for the existing Unix input safety issue. Verify unsafe file types fail before use. |
| PR 5.1 | Implement E1, mirror scope, Windows font override, and E4. Test both parsers, invalid input, precedence, platform selection, safe diagnostics, installer existing-config behavior, and relevant hook reruns. |
| PR 5.2 | Implement E2–E3, forking guidance, and the guard. Test local and pinned remote input, moved HEAD, secret rejection, unsafe paths, conflict preservation, preview without destination writes, and publication failures. |

Use synthetic inputs and fixtures for failure cases. Run Bash 3.2 smoke and
Windows tests for the affected implementation. Verify actual Windows loading
and the specified CI checks on the target platform. The maintainer's decision
R1 scheduled v0.16.0 after the restricted-network and overlay work. The release
procedure calls for a release PR, annotated tag, and stable fast-forward.

## Alternatives

The maintainer selected an allowlist instead of accepting arbitrary environment
keys, file precedence instead of process precedence, pinned remote import in
addition to local input, and rejection of secret slots. The delegated design
lead adopted post-checkout-only mirroring. The alternative derived the initial
checkout from the mirror base. These choices limit implicit inputs and preserve an explicit
review boundary. The maintainer selected slot IDs instead of a pack manifest.
The maintainer also selected apply without re-init for existing configuration;
automatic re-init risks losing hand-added `scriptEnv`.
