#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$script_dir/common.sh"
# shellcheck disable=SC1091
source "$script_dir/stack-selection.sh"
# shellcheck disable=SC1091
source "$script_dir/uv-tools.sh"

config_file=""
if [[ "${1:-}" == --config && $# -ge 2 ]]; then
  config_file="$2"
  shift 2
fi
manifest="${1:-}"

if [[ -z "$manifest" || $# -gt 2 ]]; then
  log_error "$0 [--config <chezmoi-config-file>] <manifest-path> [enabled-stacks]"
  exit 2
fi

if [[ $# -eq 2 ]]; then
  enabled_stacks="$2"
else
  source_dir="$(cd "$script_dir/../.." && pwd)"
  enabled_stacks="$(read_configured_stacks "${CHEZMOI_EXECUTABLE:-chezmoi}" "$source_dir" "$config_file")"
fi
validate_enabled_stacks "$enabled_stacks"
# Capture the parser status before installing any of its output.
tools="$(read_uv_tool_requirements "$manifest" "$enabled_stacks")" || exit 1

if [[ -z "$tools" ]]; then
  log_skip "No uv tools to install."
  exit 0
fi

if ! command -v uv >/dev/null 2>&1; then
  log_error "uv not found in PATH"
  exit 1
fi

# When DOTFILES_FORCE_REINSTALL=1 the script skips the idempotency probe and
# rebuilds every installed tool. Useful for recovering from a partially broken
# tool directory.
force_reinstall="${DOTFILES_FORCE_REINSTALL:-0}"

if ! resolve_mise_python; then
  exit 1
fi

log_info "Syncing uv tools from $manifest"

# Snapshot the current `uv tool list` once. Output format is stable as
# "<package> v<version>" lines followed by indented binary entries.
installed_snapshot="$(capture_probe uv tool list)" || {
  probe_status=$?
  log_error "could not list installed uv tools (exit $probe_status)." "$installed_snapshot"
  exit "$probe_status"
}

installed_version_for() {
  local name="$1"
  awk -v name="$name" '
    $0 ~ "^"name" v" {
      v=$2
      sub(/^v/, "", v)
      print v
      exit
    }
  ' <<<"$installed_snapshot"
}

requirement_version_spec() {
  local spec="$1"
  local exact_pin='^[^=~!<>@;]+==[ ]*([^ =,;()]+)$'

  if [[ "$spec" =~ $exact_pin ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  fi
}

tool_dir="$(capture_probe uv tool dir)" || {
  probe_status=$?
  log_error "could not resolve the uv tool directory (exit $probe_status)." "$tool_dir"
  exit "$probe_status"
}

# `uv tool install --reinstall` keeps the environment's pyvenv.cfg, so an
# environment built on another Python must be removed and created again.
rebuild_tool() {
  uv tool uninstall "$1"
  uv tool install --python "$MISE_PYTHON" "$2"
}

while IFS= read -r tool; do
  name="$(uv_tool_binary_name "$tool")"
  wanted="$(requirement_version_spec "$tool")"
  current=""

  if [[ -n "$installed_snapshot" ]]; then
    current="$(installed_version_for "$name")"
  fi

  if [[ -n "$current" ]]; then
    if [[ "$force_reinstall" == "1" ]]; then
      log_info "Installing $tool (force reinstall)"
      rebuild_tool "$name" "$tool"
      continue
    fi
    if ! problem="$(uv_tool_env_healthy "$tool_dir" "$name" "$MISE_PYTHON_VERSION")"; then
      log_info "Installing $tool (rebuilding: $problem)"
      rebuild_tool "$name" "$tool"
      continue
    fi
    if [[ -n "$wanted" && "$current" == "$wanted" ]]; then
      log_skip "$tool (already at $current, skipping)"
      continue
    fi
  fi

  log_info "Installing $tool"
  uv tool install --python "$MISE_PYTHON" "$tool"
done <<<"$tools"

log_ok uv "Tools synced."
