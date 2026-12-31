#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

phases=(
  docs
  output
  bootstrap-env
  render
  shell-env
  ci-recovery
  stacks-completions
  checker
  installers-desktop
  lifecycle
  omd
  render-contracts
  installers-mise
  render-init
  installers
  contracts
)

usage_error() {
  printf '%s\n' "$1" >&2
  printf 'Usage: %s [--docs | --phase NAME ...] [-j N | --jobs N]\n       %s --list-phases\n' "${0##*/}" "${0##*/}" >&2
  exit 2
}

if [[ $# == 1 && "$1" == --list-phases ]]; then
  printf '%s\n' "${phases[@]}"
  exit 0
fi

requested=' '
docs_only=false
jobs=1
while [[ $# != 0 ]]; do
  case "$1" in
    --docs)
      docs_only=true
      shift
      ;;
    --phase)
      [[ $# -ge 2 ]] || usage_error '--phase requires a name'
      [[ " ${phases[*]} " == *" $2 "* && "$2" != *' '* && -n "$2" ]] \
        || usage_error "Unknown smoke phase: $2"
      requested+="$2 "
      shift 2
      ;;
    -j | --jobs)
      [[ $# -ge 2 && "$2" =~ ^[0-9]+$ && "$2" == *[1-9]* ]] \
        || usage_error "$1 requires a positive integer"
      jobs="${2#"${2%%[!0]*}"}"
      shift 2
      ;;
    *) usage_error "Unknown option: $1" ;;
  esac
done

if [[ "$docs_only" == true ]]; then
  [[ "$requested" == ' ' ]] || usage_error '--docs and --phase cannot be combined'
  requested=' docs '
fi
selected=()
for phase in "${phases[@]}"; do
  if [[ "$requested" == ' ' || "$requested" == *" $phase "* ]]; then
    selected+=("$phase")
  fi
done
# Cap the limit before doing arithmetic, including for very large inputs.
phase_count=${#selected[@]}
if ((${#jobs} > ${#phase_count})) || ((jobs > phase_count)); then
  jobs=$phase_count
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bootstrap_dir="$(cd "$script_dir/.." && pwd)"
repo_root="$(cd "$bootstrap_dir/.." && pwd)"
# shellcheck source=../tests/smoke/common.sh
source "$bootstrap_dir/tests/smoke/common.sh" runner
bash "$bootstrap_dir/tests/check-smoke-phase-registration.sh"

has_tty=false
if { : </dev/tty; } 2>/dev/null; then
  has_tty=true
  if ps_pgrp="$(ps -o pgid= -o tpgid= -p "$$" 2>/dev/null)"; then
    read -r runner_pgid tty_pgid <<<"$ps_pgrp"
    if [[ "$runner_pgid" =~ ^[0-9]+$ && "$tty_pgid" =~ ^[0-9]+$ && "$tty_pgid" -gt 0 && "$runner_pgid" != "$tty_pgid" ]]; then
      printf 'Cannot run smoke tests as a background job of a controlling terminal; run in the foreground or detach from /dev/tty.\n' >&2
      exit 1
    fi
  fi
fi

tmp_dir="$(mktemp -d)"
pids=()
interrupted=()
next=0
printed=0
interrupt_status=0

print_phase_log() {
  local index="$1" name="${selected[$1]}"
  if [[ -f "$tmp_dir/$name.log" ]]; then
    # Keep a terminal interrupt from cutting off a log already being printed.
    (
      trap '' INT TERM
      cat "$tmp_dir/$name.log"
    ) || return 1
  fi
  if [[ -n "${interrupted[index]+x}" ]]; then
    printf '\n[interrupted] phase %s\n' "$name"
  fi
}

terminal_process_tree() {
  if ! ps -A -o pid=,ppid= | awk -v roots="$*" '
    { children[$2] = children[$2] " " $1 }
    END {
      count = split(roots, pending, " ")
      for (i = 1; i <= count; i++) {
        pid = pending[i]
        if (pid in seen) continue
        seen[pid] = 1
        printf "%s ", pid
        nchildren = split(children[pid], branch, " ")
        for (j = 1; j <= nchildren; j++) pending[++count] = branch[j]
      }
      print ""
    }
  '; then
    printf 'Could not list descendants of active smoke phases.\n' >&2
    return 1
  fi
}

stop_active_phases() {
  local index target process_tree refresh_tree=false
  local targets=()

  for index in "${!pids[@]}"; do
    target="${pids[index]}"
    if [[ "$has_tty" == false ]]; then target="-$target"; fi
    if kill -0 -- "$target" 2>/dev/null; then
      targets+=("$target")
      interrupted[index]=1
    fi
  done
  ((${#targets[@]} > 0)) || return 0

  if [[ "$has_tty" == true ]] && process_tree="$(terminal_process_tree "${targets[@]}")"; then
    IFS=' ' read -r -a targets <<<"$process_tree"
    refresh_tree=true
  fi
  kill -TERM -- "${targets[@]}" 2>/dev/null || :
  sleep 0.4
  # Keep previously found PIDs in case their parents exited during the grace
  # period. Include any new descendants of processes that are still running.
  if [[ "$refresh_tree" == true ]] && process_tree="$(terminal_process_tree "${targets[@]}")"; then
    IFS=' ' read -r -a targets <<<"$process_tree"
  fi
  kill -KILL -- "${targets[@]}" 2>/dev/null || :
}

cleanup() {
  trap '' INT TERM
  local exit_status="$1" index
  if ((interrupt_status != 0)); then exit_status=$interrupt_status; fi

  stop_active_phases
  for index in "${!pids[@]}"; do
    wait "${pids[index]}" 2>/dev/null || :
  done
  while ((printed < next)); do
    print_phase_log "$printed" || :
    printed=$((printed + 1))
  done
  if [[ -d "$tmp_dir/bootstrap-source" ]]; then
    chmod -R u+w "$tmp_dir/bootstrap-source" || :
  fi
  if ! rm -rf "$tmp_dir" && ((exit_status == 0)); then exit_status=1; fi
  exit "$exit_status"
}

record_interrupt() {
  trap '' INT TERM
  # Defer exit until the scheduler has recorded any phase it just launched.
  interrupt_status="$1"
}

exit_if_interrupted() {
  if ((interrupt_status != 0)); then exit "$interrupt_status"; fi
}

trap 'cleanup "$?"' EXIT
trap 'record_interrupt 130' INT
trap 'record_interrupt 143' TERM
export SMOKE_REAL_HOME
SMOKE_REAL_HOME="$(cd "$HOME" && pwd -P)"
export SMOKE_RUN_DIR="$tmp_dir"
export SMOKE_SOURCE="$repo_root"
if [[ "${selected[*]}" != docs ]]; then
  # Prepare one shared source. Phases that alter files copy them first.
  SMOKE_SOURCE="$tmp_dir/bootstrap-source"
  mkdir -p "$SMOKE_SOURCE"
  cp -R "$repo_root"/{.chezmoi.toml.tmpl,.chezmoiignore,.chezmoiscripts,.chezmoitemplates,AppData,bootstrap,dot_*,private_dot_*} \
    "$SMOKE_SOURCE/"
  resolver=dot_local/share/oh-my-devenv/xdg.sh
  map_smoke_brew_prefixes "$repo_root/$resolver" "$SMOKE_SOURCE" >"$SMOKE_SOURCE/$resolver"
  chmod -R a-w "$SMOKE_SOURCE"
fi

run_phase() {
  # Keep the phase shell and its commands in the group assigned by the runner.
  set +m
  local name="$1" started=$SECONDS status=0
  printf '==> Smoke phase %s\n' "$name"
  bash "$bootstrap_dir/tests/smoke/$name.sh" || status=$?
  if ((status == 0)); then
    printf '[done] phase %s in %ss\n' "$name" "$((SECONDS - started))"
  else
    printf '[error] phase %s failed in %ss (exit %s)\n' "$name" "$((SECONDS - started))" "$status" >&2
  fi
  return "$status"
}

# Bash 3.2 can wait for a PID. Poll the active PIDs before reaping so a short
# phase can free a slot even when an earlier phase is still running.
failed_phases=()
running=0
status=0
set +m
while ((next < phase_count || running > 0)); do
  while ((interrupt_status == 0 && next < phase_count && running < jobs)); do
    phase="${selected[next]}"
    # Interactive shell probes need to stay in the terminal's foreground
    # group. Without a terminal, use one process group per phase.
    if [[ "$has_tty" == false ]]; then set -m; fi
    run_phase "$phase" </dev/null >"$tmp_dir/$phase.log" 2>&1 &
    pids[next]=$!
    if [[ "$has_tty" == false ]]; then set +m; fi
    next=$((next + 1))
    running=$((running + 1))
  done
  exit_if_interrupted
  for index in "${!pids[@]}"; do
    if ! kill -0 "${pids[index]}" 2>/dev/null; then
      if ! wait "${pids[index]}"; then
        failed_phases[index]="${selected[index]}"
        status=1
      fi
      unset 'pids[index]'
      running=$((running - 1))
    fi
  done
  # Flush only a contiguous prefix so concurrent output stays in phase order.
  while ((interrupt_status == 0 && printed < next)) && [[ -z "${pids[printed]+x}" ]]; do
    print_phase_log "$printed"
    printed=$((printed + 1))
  done
  exit_if_interrupted
  if ((running == jobs || (running > 0 && next == phase_count))); then sleep 0.1; fi
done

exit_if_interrupted
if ((status != 0)); then
  printf 'Smoke tests failed: %s\n' "${failed_phases[*]}" >&2
  exit "$status"
fi
if [[ "${selected[*]}" == docs ]]; then
  printf 'Documentation smoke tests passed.\n'
else
  printf 'Smoke tests passed.\n'
fi
