# omd CLI and bootstrap

Status: accepted.

The repository owner approved D1–D6 for Wave 4. PRs 4.1 and 4.2 established the
overlay and CLI contracts. PR 4.3 adds first-run recovery. PR 4.4 owns the preset
inventory and Day-0 bootstrap entry points.

## Architecture

```mermaid
flowchart LR
    Launch[Deployed omd launcher] --> Source[chezmoi source-path]
    Source --> CLI[Retained source dispatcher]
    Direct[Direct command after uninstall] --> CLI
    CLI --> Commands[where · update · check · overlay · uninstall]
    CLI --> Restore[restore preview or apply]
    Hook[First-run backup hooks] --> Snapshot[Timestamped snapshot]
    Snapshot --> Restore
    Manifest[Local overlay inventory] --> Restore
```

The deployed launchers resolve the checkout and forward arguments. The source
dispatchers implement the CLI. chezmoi owns configuration and hook execution.
Uninstall retains the source and the first-run snapshots. The direct recovery
command reaches the same dispatcher after the deployed launchers are removed.

## Owner decisions

| ID | Approved contract | Rejected alternatives and rationale |
| --- | --- | --- |
| D1 | Deploy `omd.ps1` and `omd.cmd` together in the Windows user bin directory. PowerShell can invoke the script directly. The batch shim supports command prompt and process callers and preserves the dispatcher exit code when uninstall removes it. Unix deploys one executable launcher. | A PowerShell-only script limits other process callers. A native executable adds a release and installation obligation and is deferred. |
| D2 | Plain launchers resolve the current checkout with `chezmoi [--config=…] source-path`. Require the overlay inventory and platform dispatcher as regular files. | A rendered launcher pins the source and config at apply time. Dynamic lookup preserves relocation and lets linters check the deployed launchers as plain source. |
| D3 | [The overlay inventory](../../bootstrap/manifests/local-overlays.tsv) requires `unix`, `windows`, or `both` in column five, and `standard` or `secret` in column six. Init and audit select their platform. Uninstall and restore protect the union. Init accepts explicit `--name` for `ssh_config` and `git_hooks`. | Rejecting all glob IDs requires manual setup. Guessing a default filename makes placement implicit. |
| D4 | Restore fills missing files. Matching bytes produce `unchanged`. Different bytes and occupied non-file paths produce `conflict`. Multiple snapshots require an explicit selection for apply. Windows uninstall keeps the verified profile rollback backup. Unix supports `--no-backup` for the pre-delete archive. | Overwriting with a third rollback tree adds another recovery dependency. Modification times cannot determine user intent. A Windows backup bypass would remove the verified profile rollback. |
| D5 | Load the Windows secrets overlay before the local profile in real interactive sessions with unredirected input and output. Skip loading during prompt probes. Warn on active placeholders with path and line only. Fail the environment check for unsafe overlay types or secrets permissions. | Manual dot-sourcing loses automatic loading in interactive sessions. Failing on every placeholder can stop apply for user-owned text that resembles a placeholder. |
| D6 | PR 4.4 owns `bootstrap/manifests/presets.tsv` and `bootstrap/install.{sh,ps1}`. Workstation enables the desktop baseline, Go, Node, and Python tools. Server disables the desktop baseline and `agents`. It enables Go, Node, and Python tools. Minimal disables all choices. On 2026-12-24, the maintainer reversed the original D6 defaults, which enabled `agents` in `workstation` and `server`. The `workstation`, `server`, and `minimal` presets now seed `agents=false`. This keeps vendor AI installers an explicit opt-in before the v1.0.0 freeze. Presets seed init prompts and require a fresh config. Installers preview without writes, install only missing bootstrap prerequisites, and delegate the baseline to `chezmoi init --apply`. The completion inventory includes verified native adapters for `gh` and `codex`. | The original D6 prioritized including the headless agents stack in the server preset. The 2026-12-24 decision required users to opt in before running the vendor installers. Prerequisite instructions alone omit the one-command setup. Static token lists for `claude`, `agy`, and `herdr-core` can drift from their CLI syntax. |

## Overlay symlinks

On Unix and Windows, `omd check` and `omd overlay list` accept symlinks to
readable regular files for user-owned `standard` overlays other than
`bootstrap.env`. Both commands reject symlinks for `secret` overlays,
`bootstrap.env`, and overlay parent directories. Init and import reject linked
destinations. Restore and uninstall protect all overlay paths, including symlinks.

## Restore safety

1. Check the argument vector and any explicit chezmoi destination. Unix also
   enforces the fixed `XDG_CONFIG_HOME` contract.
2. Resolve the backup root with the platform hook helper. Reject a linked root
   or snapshot. Select a snapshot named by the current producer format.
3. Inspect the complete selected snapshot. Decode files from absolute paths on
   Unix or from `drives/<drive>/...` on Windows. Reject links, malformed
   entries, empty snapshots, and unsafe target ancestors.
4. Require targets strictly inside HOME. Windows also permits the exact local
   profile path selected by Hook 15. The profile resolver uses the current-user
   all-hosts profile by default and honors `OH_MY_DEVENV_WINDOWS_PROFILE_PATH`.
   Reject targets in the backup root. Reject a target or parent that matches
   an overlay. Reject any path that the plan requires as both a file and a
   directory.
5. Classify each file. Preview prints the plan. Apply creates missing parent
   directories, checks them again, and publishes complete files exclusively.
   Unix stages bytes and ordinary mode bits before linking the file into place.
   Windows stages with `CreateNew`, verifies SHA-256 and length, then publishes
   without replacing an existing target.

Pass 1 completes before any restore write. Apply can stop after a filesystem
failure. A new preview identifies files completed by an earlier apply.
Conflicts remain in place. Valid files with missing targets can still be
restored. The apply exit status is `1` if any conflicts remain.

## Design principles

- P1 gives each producer one snapshot format. A bad snapshot stays in place
  for inspection. Recovery supports the current format and the two-pass
  containment rules.
- P2 assigns the root to the platform hook helpers and overlay membership to
  the six-column inventory. Both read-only commands on each platform use the
  platform overlay helper to decide which entries may be symlinks.
  The snapshot writers own the filename formats.
  The dispatchers enforce those formats at the restore interface. The
  integration checks exercise the actual writers and retained source.

## Verification matrix

| Boundary | Evidence |
| --- | --- |
| Unix dispatcher and retained source | Bash 3.2 smoke checks arguments, a preview without writes, file modes, conflicts, snapshot selection, overlays, unsafe paths, and uninstall followed by retained-source recovery. |
| Windows dispatcher | Pester checks synthetic snapshots, redirected profile containment, overlay union, junction refusal, and current timestamp parsing. PSScriptAnalyzer checks Windows script conventions. |
| Windows hosted apply | The native Windows configuration job backs up existing bytes, uninstalls through the launcher, previews from retained source, restores with apply, and compares the restored and backup bytes. |
| User workflow | [Command reference](../02-reference.md#day-to-day-commands) and [recovery after uninstall](../03-maintenance.md#restore-first-run-backups). |
