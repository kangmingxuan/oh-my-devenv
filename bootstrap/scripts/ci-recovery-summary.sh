#!/usr/bin/env bash
set -euo pipefail

# Consume only this run's step outputs. A failed round trip can leave gaps.
row="| $1 |"
status=0
for phase in HEALTHY UNINSTALL DIAGNOSIS PREVIEW RESTORE REAPPLY FINAL; do
  if [[ "${!phase:-}" == pass ]]; then
    row+=" pass |"
  else
    row+=" missing |"
    status=1
  fi
done
{
  printf '%s\n' '| Job | Healthy JSON | Uninstall | Expected errors | Preview | Restore bytes | Reapply | Final JSON |'
  printf '%s\n' '| --- | --- | --- | --- | --- | --- | --- | --- |' "$row"
} >>"${GITHUB_STEP_SUMMARY:?}"
exit "$status"
