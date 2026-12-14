# Restricted networks and overlay packs

Status: accepted design; implementation pending.

The owner approved the six-wave roadmap on 2026-12-12 and locked E1–E4 on
2026-12-14. The Tech Lead adopted the mirror scope described below. The design
consultations supplied input, not decisions. This record describes the target;
current behavior remains authoritative until the implementation ships.

## Goals and current state

Support reviewed, non-secret bootstrap settings on Unix and Windows. Support
partial GitHub mirroring and reuse of reviewed local customization without a
fork. Keep first checkout and secret provisioning explicit.

At base `ad78ec3`, [the overlay inventory](../../bootstrap/manifests/local-overlays.tsv)
declares `bootstrap_env` for Unix only. [Unix common](../../bootstrap/scripts/common.sh)
resolves it and [the XDG helper](../../dot_local/share/oh-my-devenv/xdg.sh)
sources it as shell code. Both [Unix](../../bootstrap/install.sh) and
[Windows](../../bootstrap/install.ps1) installers call `chezmoi init --apply`,
including when a configuration already exists unless a preset is requested.
The Unix [Zsh asset installer](../../bootstrap/scripts/install-oh-my-zsh-assets.sh)
has an exact core URL override and constructs plugin URLs from GitHub.
The [Unix font installer](../../bootstrap/scripts/install-maple-mono-font.sh)
accepts an exact URL override. The [Windows font adapter](../../bootstrap/windows/desktop.ps1)
constructs its URL from the font manifest and checks the archive digest.
The [Unix dispatcher](../../bootstrap/scripts/omd.sh) and
[Windows dispatcher](../../bootstrap/windows/omd.ps1) provide overlay list and
init and a separate restore operation.

## Decided contracts

### Bootstrap settings and mirrors

- E1 defines one data-only `bootstrap.env` for both platforms. Change the
  `bootstrap_env` inventory row to `both`.
- A new `bootstrap/manifests/bootstrap-env.tsv` owns the allowed keys, kinds,
  and platforms. Validate the manifest and each value by kind. The
  implementation defines the concrete entries and kind grammar.
- Accept strict literal `KEY=VALUE` data. Reject unknown keys, quotes,
  `export`, and expansion. Never source or evaluate the file. Validate the
  complete file before applying any values.
- A declared file value wins over the process value. Tool defaults apply when
  neither supplies a value. Reject unsupported or malformed state, preserve it,
  and identify the path and recovery step. Do not expose values in diagnostics.
- Existing shell-style `export KEY='value'` files require manual migration.
  Document the upgrade in `CHANGELOG.md` when the behavior ships.
- Windows loads the same data for the relevant processes. The Tech Lead
  adopted the constraint that the loader does not edit
  `bootstrap/windows/common.ps1` or
  `dot_config/oh-my-devenv/powershell/environment.ps1`. The implementation
  determines the loader placement and process-lifetime handling.
- `DOTFILES_GITHUB_BASE_URL` covers repository-owned, post-checkout GitHub
  assets: Oh My Zsh core and plugins and the Maple Mono release. Exact
  `DOTFILES_OH_MY_ZSH_GIT_URL` and `DOTFILES_MAPLE_MONO_URL` overrides take
  precedence over the base. Otherwise use the original URL.
- Windows also accepts `DOTFILES_MAPLE_MONO_URL`. Preserve archive integrity
  checks. This contract does not promise offline installation or mirror
  unrelated vendors and package managers.
- Initial checkout uses the explicit `--repo` or `-Repo` input. The GitHub
  asset base does not select the source checkout.
- E4 amends Wave 4 D6 for an existing chezmoi configuration. Both entry
  installers run `chezmoi apply` without re-init in that case. Only a first
  install runs init. A preset remains a first-init choice. Document that a
  manual re-init drops hand-added `scriptEnv`.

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
  how to inspect it. The implementation defines detailed validation and
  publication mechanics; it must not promise atomic batch recovery without
  evidence.
- Imported overlays may contain executable configuration. Review the local
  files or the pinned remote commit before apply. A valid slot is not a trust
  boundary. Import does not authorize execution of imported code.

### Forking

PR 5.2 adds `docs/forking.md` and an executable owner-string guard. Explain
when overlays suffice and what a fork owner must update. Derive the guard's
expected checkout owner from the repository's owning input. Exercise stale
references and fork changes without requiring a fixed owner string. The
implementation defines the exact scan boundary.

## Failure, ownership, and reruns

P1 requires one current input contract. Reject invalid data before its use or
mutation. Do not auto-convert old shell files or overwrite existing overlays.
P2 assigns allowed environment keys to the new manifest, overlay membership
to the existing inventory, and URL components to their existing owners and
adapters. Consumers and tests must follow those owners.

At the base, [the Unix shared hash partial](../../.chezmoitemplates/common-bootstrap-hashes)
includes common code and the overlay inventory. Hooks 20, 22, 25, 30, 40, 50,
and 51 include that partial, subject to their platform and selection guards
(see their templates under [`.chezmoiscripts`](../../.chezmoiscripts)). Shared
changes can therefore rerun selected installers. The Windows Hook 20, 22, 30,
40, 50, and 51 templates also hash their common and environment helpers. Keep those Windows
helpers unchanged. The implementation must declare and test the loader's
actual hash dependencies. Editing a user-owned data file alone must not be
assumed to rerun a successful onchange hook; document direct recovery and
rerun steps.

## Verification and sequence

| Step | Scope and acceptance |
| --- | --- |
| FU-1 | The owner chose a separate first PR for the existing Unix input safety issue. Verify unsafe file types fail before use. |
| PR 5.1 | Implement E1, mirror scope, Windows font override, and E4. Test both parsers, invalid input, precedence, platform selection, safe diagnostics, installer existing-config behavior, and relevant hook reruns. |
| PR 5.2 | Implement E2–E3, forking guidance, and the guard. Test local and pinned remote input, moved HEAD, secret rejection, unsafe paths, conflict preservation, preview without destination writes, and publication failures. |

Use synthetic inputs and fixtures for failure cases. Run Bash 3.2 smoke and
Windows tests for the affected implementation. Verify actual Windows loading
and the specified CI checks on the target platform. Release v0.16.0 after Wave 5
under owner decision R1; a release PR, annotated tag, and stable fast-forward
remain separate release actions.

## Alternatives

The owner selected an allowlist instead of accepting arbitrary environment
keys, file precedence instead of process precedence, pinned remote import in
addition to local input, and rejection of secret slots. The Tech Lead adopted
post-checkout-only mirror scope instead of deriving the initial checkout from
the mirror base. These choices limit implicit inputs and preserve an explicit
review boundary. The owner selected slot IDs instead of a pack manifest.
The owner also selected apply without re-init for existing configuration;
automatic re-init risks losing hand-added `scriptEnv`.
