#!/usr/bin/env bash
set -euo pipefail

test_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
runner="$test_dir/../scripts/run-smoke-tests.sh"
status=0

# Match the runner's literal source commands. Comments do not register phases.
for phase in "$test_dir"/smoke/*.sh; do
  [[ -f "$phase" ]] || continue
  phase_path="bootstrap/tests/smoke/${phase##*/}"
  if ! grep -Fxq -- "source \"\$bootstrap_dir/tests/smoke/${phase##*/}\"" "$runner"; then
    printf 'Smoke phase is not sourced by bootstrap/scripts/run-smoke-tests.sh: %s\n' "$phase_path" >&2
    status=1
  fi
done
exit "$status"
