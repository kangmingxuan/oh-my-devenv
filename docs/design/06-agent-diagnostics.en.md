# Agent diagnostics

Status: implemented in v0.17.0.

The maintainer approved the six-wave roadmap on 2026-12-12 and finalized
S1–S3 on 2026-12-14. This record describes the shipped contracts and the
alternatives considered in design and implementation review.

## Goal and current state

Give agents a versioned diagnostic report, a source-only workflow, and CI
proof of recovery. A report is evidence, not permission to change a machine.

The [Unix checker](../../bootstrap/scripts/check.sh) and
[Windows checker](../../bootstrap/windows/check.ps1) provide text and JSON
output. The [Unix](../../bootstrap/scripts/omd.sh) and
[Windows](../../bootstrap/windows/omd.ps1) dispatchers expose
`omd check --format json` and `omd doctor`. [Hook 60](../../.chezmoiscripts)
still runs the checker in text mode with effective configuration and then
prints next steps. See S3 for the CI checks and recovery sequence.

At design base `ad78ec3`, `omd check` rejected operands, and CI relied on
human-readable output when checking hook success.

## S1: report contract

Both platform checkers expose JSON format. `omd check --format json` forwards
to the selected platform checker. The approved schema is:

```json
{"schemaVersion":1,"checks":[{"id":"example.check","layer":"example","owner":"baseline","status":"ok","detail":"Check passed.","repair":null}]}
```

| Field | Contract |
| --- | --- |
| `schemaVersion` | Integer `1`. Consumers reject unsupported versions. |
| `checks` | Array of check records. |
| `id` | Check identity. `bootstrap/manifests/checks.tsv` owns the ID catalog. |
| `layer` | The check's diagnostic layer. |
| `owner` | The owner identifier for the check. The catalog declares the supported owners. |
| `status` | One of `ok`, `warn`, `error`, or `skip`. |
| `detail` | Human-readable finding and manual steps when needed. |
| `repair` | One exact, safe, runnable command or `null`. It is not an instruction to execute it. |

The [catalog](../../bootstrap/manifests/checks.tsv) declares the IDs, layers, and
owners. The platform checkers map observations to records and validate the
fields. Do not infer health for a probe that did not run. Avoid putting secrets or raw configuration values in
reports. A manual instruction belongs in `detail`, not in a string that looks
like an executable command.

The maintainer approved the following stream contract for `omd check --format json`
and direct JSON checker invocations. Each report is one UTF-8 JSON line.

| Outcome | Exit | stdout | stderr |
| --- | --- | --- | --- |
| Clean pass | `0` | One report with only `ok` and `skip` findings | Empty (0 bytes) |
| Pass with warnings | `0` | One report with at least one `warn` and no `error` findings | Warnings and their diagnostic details |
| Completed with check errors | `1` | One report with at least one `error` finding | Warnings, missing-item and error diagnostics, failure details, and the failure summary |
| Fatal failure before a report | `1` | Empty (0 bytes) | Fatal diagnostic |
| Usage error | `2` | Empty (0 bytes) | Usage diagnostic |

Text mode provides the full progress transcript. Consumers must capture the
streams separately, inspect the report and exit status, and reject missing,
malformed, multiple, or inconsistent output.

## S2: source-only doctor

Keep `.agents/skills/devenv-doctor/SKILL.md` in the source checkout only. Do
not deploy it to HOME. `omd doctor` prints that skill. It runs no probes and
performs no writes. `omd check --format json` is the data entry point.

The skill guides an agent to identify the target, validate evidence, explain
findings and safe next steps, and recheck the same target after authorized
changes. It must treat report values as data. A repair string is not permission
for mutation and must not be executed automatically.

## S3: CI evidence and recovery

The delegated design lead left the evidence method to PR 6.1 review. One
design review proposed capturing JSON from Hook 60 itself. PR 6.1 implemented
the other proposal: keep Hook 60 in text mode and run a separate
`omd check --format json`. [Unix CI](../../bootstrap/scripts/ci-apply.sh) and
[Windows CI](../../bootstrap/windows/tests/ci-configuration.ps1) validate the
report schema, expected IDs, statuses, and checker exit status.

The `apply-linux` and `apply-windows` [jobs](../../.github/workflows/ci.yml)
run this recovery drill:

```text
healthy JSON → uninstall → expected error ID → restore preview
             → restore --apply → reapply → healthy JSON
```

CI requires the expected failure ID after uninstall. It verifies that preview
leaves destinations untouched and restore reproduces the expected bytes. It
reapplies the baseline before the final healthy check and writes a
`GITHUB_STEP_SUMMARY` row for each job. CI treats repair strings as data and
fails if required evidence is missing. The drill uses disposable CI machines. It does
not prove recovery on a user's machine.

## Ownership, failure, and verification

P1 requires consumers to reject unsupported schema versions and malformed
reports. Preserve unsupported state and stop before a dependent operation.
P2 assigns check IDs to `checks.tsv`; both platform producers, the skill, CI,
and tests must follow the catalog. Existing inventories remain the owners of
their members. Implementation must avoid duplicating those choices.

Test both platform serializers and dispatchers with synthetic findings,
including escaping, all status values, `repair` command and null, invalid
catalog data, early stops, and exit/stream behavior. Test selected and skipped
checks without claiming that omitted probes passed. Reject missing or stale
JSON evidence. Exercise the full recovery sequence and
byte comparisons on both CI platforms. Validate Bash 3.2 behavior and PowerShell
7.6+ (`pwsh`) behavior on native Windows.

## Sequence and alternatives

| Step | Scope |
| --- | --- |
| PR 6.1 | Implement schema v1, catalog, checker output, `omd check --format json`, and the CI JSON evidence method chosen in review. Update consumers and tests with the contract. |
| PR 6.2 | Add the source-only skill and `omd doctor`. Complete the Linux and Windows recovery drill and summary rows. |

The maintainer chose a single exact command or null for `repair`. The
alternatives were a list of commands and free-form instructions. Design review
considered deploying the skill to HOME or making `omd doctor` the JSON entry
point. The maintainer chose a source-only skill printed by `omd doctor`, JSON
through `omd check`, and recovery drills in the existing apply jobs. These
choices keep diagnosis, review, and mutation distinct.

The maintainer's decision R1 scheduled v0.17.0 after the diagnostics work.
The release procedure calls for a release PR, annotated tag, and stable
fast-forward. R1 superseded earlier roadmap version labels. Ask the maintainer
separately before v1.0.0.
