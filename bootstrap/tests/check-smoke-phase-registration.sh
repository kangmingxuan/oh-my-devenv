#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
runner=bootstrap/scripts/run-smoke-tests.sh
phase_dir=bootstrap/tests/smoke

# Reject nested scripts before checking the flat list of phases.
nested_phases="$(find "$phase_dir" -mindepth 2 -name '*.sh' \( -type f -o -type l \) -print)"
if [[ -n "$nested_phases" ]]; then
  printf 'Smoke phases must be directly under %s:\n%s\n' "$phase_dir" "$nested_phases" >&2
  exit 1
fi

# A phase is registered when the directive and following source command agree.
directive_prefix="# shellcheck source=../tests/smoke/"
source_prefix="source \"\$bootstrap_dir/tests/smoke/"
registered_phases=''
while IFS= read -r line || [[ -n "$line" ]]; do
  case "$line" in
    "$directive_prefix"*.sh)
      phase_name="${line#"$directive_prefix"}"
      IFS= read -r source_line || :
      if [[ "$source_line" != "$source_prefix$phase_name\"" ]]; then
        printf 'ShellCheck directive for %s does not match the next line in %s:\n  %s\n' \
          "$phase_dir/$phase_name" "$runner" "$source_line" >&2
        exit 1
      fi
      if [[ "$phase_name" == */* || ! -f "$phase_dir/$phase_name" ]]; then
        printf '%s does not name a smoke phase in %s\n' "$phase_dir/$phase_name" "$runner" >&2
        exit 1
      fi
      registered_phases+="$phase_name"$'\n'
      ;;
    "$source_prefix"*'.sh"')
      printf 'Missing ShellCheck directive in %s before:\n  %s\n' "$runner" "$line" >&2
      exit 1
      ;;
  esac
done <"$runner"

status=0
for phase in "$phase_dir"/*.sh; do
  [[ -f "$phase" ]] || continue
  if ! grep -Fxq -- "${phase##*/}" <<<"$registered_phases"; then
    printf 'Smoke phase is not sourced by %s: %s\n' "$runner" "$phase" >&2
    status=1
  fi
done
exit "$status"
