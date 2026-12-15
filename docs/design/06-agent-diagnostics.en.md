# Agent diagnostics

Status: accepted design; implementation pending.

The owner approved the six-wave roadmap on 2026-12-12 and locked S1–S3 on
2026-12-14. Design consultations supplied input, not decisions. This document
distinguishes the approved contract from implementation choices still to be
resolved.

## Goal and current state

Give agents a versioned diagnostic report, a source-only workflow, and CI
proof of recovery. A report is evidence, not permission to change a machine.

At base `ad78ec3`, the [Unix checker](../../bootstrap/scripts/check.sh) and
[Windows checker](../../bootstrap/windows/check.ps1) provide human-oriented
checks. The [Unix](../../bootstrap/scripts/omd.sh) and
[Windows](../../bootstrap/windows/omd.ps1) dispatchers reject operands to
`omd check`. The Unix and Windows [Hook 60 templates](../../.chezmoiscripts)
invoke their checker with effective configuration and then print next steps.
[Unix CI](../../bootstrap/scripts/ci-apply.sh) checks human text for hook
success and performs an uninstall and reapply. The
[Windows CI configuration](../../bootstrap/windows/tests/ci-configuration.ps1)
also asserts human output and exercises restore. The actual jobs are defined in
[CI](../../.github/workflows/ci.yml).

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
| `owner` | The owner identifier for the check. The implementation defines its vocabulary. |
| `status` | One of `ok`, `warn`, `error`, or `skip`. |
| `detail` | Human-readable finding and manual steps when needed. |
| `repair` | One exact, safe, runnable command or `null`. It is not an instruction to execute it. |

The implementation defines the ID rows, layer and owner vocabulary, field
validation, and how observations map to records. Do not infer health for a
probe that did not run. Avoid putting secrets or raw configuration values in
reports. A manual instruction belongs in `detail`, not in a string that looks
like an executable command.

The owner approved the following stream contract for `omd check --format json`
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

S3 does not lock how CI obtains the healthy-state JSON. The Tech Lead left
this choice to PR 6.1 review. The primary consultation proposed capturing
structured evidence from the actual Hook 60 invocation. The shadow consultation
proposed keeping Hook 60 in text mode and running a standalone
`check --format json`. Whichever method PR 6.1 adopts, CI validates the JSON
schema, expected IDs, statuses, and process result.

In the existing `apply-linux` and `apply-windows` jobs, run this recovery drill:

```text
healthy JSON → uninstall → expected error ID → restore preview
             → restore --apply → reapply → healthy JSON
```

Require the expected failure ID after uninstall. Check that preview does not
write destinations and that restoration preserves the expected bytes. Reapply
the baseline before the final healthy check. Add a `GITHUB_STEP_SUMMARY` row
for each job. Do not execute repair strings. CI must fail if a required phase
or its evidence is missing. The drill uses disposable CI machines and does not
prove recovery on a user's machine.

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

The owner chose a single exact command or null for `repair`, instead of a list
of commands or prose. The owner chose a source-only skill printed by `omd doctor`, alongside JSON
through `omd check`. The consultation considered deploying the skill to HOME
and using doctor as the JSON entry point. The owner chose recovery drills inside
the existing `apply-linux` and `apply-windows` jobs. These choices keep diagnosis, review, and mutation distinct.

Under owner decision R1, release v0.17.0 after Wave 6 with a release PR,
annotated tag, and stable fast-forward. Ask the owner separately before
v1.0.0. Earlier roadmap version labels are superseded by R1.
