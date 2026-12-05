#!/bin/bash
# Source after common.sh to share the reader and lookup with the checker.

read_agent_manifest() {
  local manifest="$1" rows
  if ! rows="$(LC_ALL=C awk -F '\t' '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    {
      sub(/#.*$/, "")
      for (i = 1; i <= NF; i++) {
        sub(/^ +/, "", $i)
        sub(/[ \r]+$/, "", $i)
      }
      if (NF != 4 || $1 !~ /^[A-Za-z0-9][A-Za-z0-9_.+-]*$/ ||
          $2 !~ /^https:\/\/[^[:space:][:cntrl:]]+$/ || $3 !~ /^https:\/\/[^[:space:][:cntrl:]]+$/ ||
          ($4 != "always" && $4 != "desktop")) {
        print "line " NR ": expected four TAB-separated fields: command, two HTTPS URLs, and always or desktop"
        exit 1
      }
      if (seen[tolower($1)]++) {
        print "line " NR ": duplicate command " $1
        exit 1
      }
      print $1 "\t" $2 "\t" $3 "\t" $4
    }
  ' "$manifest" 2>&1)"; then
    log_error "Invalid agent manifest '$manifest': ${rows##*$'\n'}"
    return 1
  fi
  printf '%s\n' "$rows"
}

agent_row_decision() {
  local name="$1" scope="$2" include_desktop="$3" sysctl_bin
  if [[ "$scope" == desktop && "$include_desktop" == false ]]; then
    printf 'desktop-off\n'
    return
  fi
  if [[ "$name" == herdr-app && "$(uname -s)" == Darwin ]]; then
    case "$(uname -m)" in
      x86_64|amd64)
        sysctl_bin="$(command -v sysctl 2>/dev/null || true)"
        if [[ -z "$sysctl_bin" && -x /usr/sbin/sysctl ]]; then sysctl_bin=/usr/sbin/sysctl; fi
        if [[ -z "$sysctl_bin" ]] ||
          [[ "$("$sysctl_bin" -n hw.optional.arm64 2>/dev/null || true)" != 1 &&
             "$("$sysctl_bin" -n sysctl.proc_translated 2>/dev/null || true)" != 1 ]]; then
          printf 'macOS Intel x86_64\n'
          return
        fi
        ;;
    esac
  fi
  printf 'eligible\n'
}

agent_row_selected() {
  local decision
  decision="$(agent_row_decision "$@")"
  case "$decision" in
    eligible) return 0 ;;
    desktop-off) ;;
    *) log_skip "Agent CLI $1: skipped (unsupported architecture: $decision)." ;;
  esac
  return 1
}

find_agent_cli() {
  local launcher
  launcher="$(type -P -- "$1")" || return 1
  [[ -f "$launcher" && -x "$launcher" ]] || return 1
  printf '%s\n' "$launcher"
}

run_agent_installer() (
  # The subshell isolates these variables and keeps the temp path in scope for EXIT.
  name="$1"
  url="$2"
  status=0
  temp_dir="$(mktemp -d)" || exit 1
  trap 'rm -rf "$temp_dir"' EXIT
  installer="$temp_dir/install.sh"
  if ! curl -fsSL --proto '=https' -o "$installer" "$url"; then
    log_error "Could not download the $name installer from $url."
    exit 1
  fi
  child_path="$PATH"
  if [[ "$(uname -s)" == Darwin && -d /usr/sbin && ":$PATH:" != *:/usr/sbin:* ]]; then
    child_path="$PATH:/usr/sbin"
  fi
  if [[ "$name" == agy ]]; then
    # Keep the wrapper's native setup away from the user's profiles and config.
    mkdir -p "$HOME/.local/bin" "$temp_dir/home" || exit 1
    install_dir="$(cd "$HOME/.local/bin" && pwd -P)" || exit 1
    unset ZDOTDIR XDG_CONFIG_HOME
    PATH="$child_path" HOME="$temp_dir/home" CODEX_NON_INTERACTIVE=1 bash "$installer" --dir "$install_dir" </dev/null || status=$?
  else
    PATH="$child_path" CODEX_NON_INTERACTIVE=1 bash "$installer" </dev/null || status=$?
  fi
  if (( status != 0 )); then
    log_error "The $name installer failed with exit $status."
    exit "$status"
  fi
)

install_agent_clis() {
  local manifest="$1" include_desktop="$2" rows name url scope launcher
  rows="$(read_agent_manifest "$manifest")" || return 1
  while IFS=$'\t' read -r name url _ scope; do
    [[ -n "$name" ]] || continue
    agent_row_selected "$name" "$scope" "$include_desktop" || continue
    if launcher="$(find_agent_cli "$name")"; then
      log_info "Agent CLI $name: skipped installer; launcher $launcher"
      continue
    fi
    log_info "Agent CLI $name: running installer (launcher missing)."
    run_agent_installer "$name" "$url" || return $?
    if ! launcher="$(find_agent_cli "$name")"; then
      log_error "The installer did not put $name on PATH."
      return 1
    fi
    log_ok "Agent CLI $name: installed; launcher $launcher"
  done <<<"$rows"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  # shellcheck source=bootstrap/scripts/common.sh
  source "${BASH_SOURCE[0]%/*}/common.sh"
  if [[ $# -ne 2 || ( "$2" != true && "$2" != false ) ]]; then
    log_error "Usage: bash $0 <agent-manifest> <include-desktop: true|false>"
    exit 2
  fi
  # shellcheck disable=SC2119
  export_tool_path
  install_agent_clis "$1" "$2"
fi
