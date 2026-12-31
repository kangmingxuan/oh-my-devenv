#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
runner=bootstrap/scripts/run-smoke-tests.sh
phase_dir=bootstrap/tests/smoke

nested_phases="$(find "$phase_dir" -mindepth 2 -name '*.sh' \( -type f -o -type l \) -print)"
if [[ -n "$nested_phases" ]]; then
  printf 'Smoke phases must be directly under %s:\n%s\n' "$phase_dir" "$nested_phases" >&2
  exit 1
fi

registered_phases="$(bash "$runner" --list-phases)"
seen=''
status=0
while IFS= read -r name; do
  if [[ -z "$name" || "$name" == common || "$name" == */* || ! -f "$phase_dir/$name.sh" ]]; then
    printf 'Invalid smoke phase in %s: %s\n' "$runner" "$name" >&2
    status=1
  elif [[ "$seen" == *$'\n'"$name"$'\n'* ]]; then
    printf 'Duplicate smoke phase in %s: %s\n' "$runner" "$name" >&2
    status=1
  fi
  seen+=$'\n'"$name"$'\n'
done <<<"$registered_phases"

for phase in "$phase_dir"/*.sh; do
  [[ -f "$phase" || -L "$phase" ]] || continue
  name="${phase##*/}"
  [[ "$name" != common.sh ]] || continue
  if [[ "$seen" != *$'\n'"${name%.sh}"$'\n'* ]]; then
    printf 'Smoke phase is not registered in %s: %s\n' "$runner" "$phase" >&2
    status=1
  fi
done
exit "$status"
