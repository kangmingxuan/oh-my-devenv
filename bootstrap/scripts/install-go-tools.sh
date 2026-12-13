#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$script_dir/common.sh"
# shellcheck disable=SC1091
source "$script_dir/go-tools.sh"

go_tool_build_target_matches() {
  awk -v go_os="$1" -v go_arch="$2" '
    /^\tbuild\tGOOS=/ { os_count++; os_matches = ($0 == "\tbuild\tGOOS=" go_os) }
    /^\tbuild\tGOARCH=/ { arch_count++; arch_matches = ($0 == "\tbuild\tGOARCH=" go_arch) }
    END { exit !(os_count == 1 && arch_count == 1 && os_matches && arch_matches) }
  '
}

MANIFEST="${1:-}"

if [[ -z "$MANIFEST" ]]; then
  log_error "$0 <manifest-path>"
  exit 1
fi

if [[ ! -f "$MANIFEST" ]]; then
  log_error "$MANIFEST not found"
  exit 1
fi

go_executable="$(resolve_mise_go)"
go_bin_dir="$(resolve_go_bin_dir "$go_executable")"

tools=()
while IFS= read -r tool; do
  tools+=("$tool")
done < <(manifest_entries "$MANIFEST")

if [[ ${#tools[@]} -eq 0 ]]; then
  log_skip "No Go tools to install."
  exit 0
fi

# Every entry must pin an exact module version before anything is installed.
for tool in "${tools[@]}"; do
  go_tool_version "$tool" >/dev/null
done

go_version="$(resolve_go_env_var "$go_executable" GOVERSION)"
go_os="$(resolve_go_env_var "$go_executable" GOOS)"
go_arch="$(resolve_go_env_var "$go_executable" GOARCH)"
mkdir -p "$go_bin_dir"
log_info "Syncing Go tools from $MANIFEST"
log_info "Using Go install directory $go_bin_dir"

# Let the resolved executable derive GOROOT from its own toolchain.
unset GOROOT

# Reuse a tool only when its build matches the pin, toolchain, and target.
for tool in "${tools[@]}"; do
  binary="$go_bin_dir/$(go_tool_binary_name "$tool")"
  import_path="${tool%@*}"
  module_version="$(go_tool_version "$tool")"
  if [[ "$tool" == "$import_path@$module_version" && -f "$binary" && -x "$binary" ]] &&
    build_info="$(read_go_tool_build_info "$go_executable" "$binary")" &&
    [[ "${build_info%%$'\n'*}" == *": $go_version" ]] &&
    metadata="$(go_tool_build_metadata <<<"$build_info")" &&
    [[ "$metadata" == "$import_path"$'\t'"$module_version" ]] &&
    go_tool_build_target_matches "$go_os" "$go_arch" <<<"$build_info"; then
    log_skip "$tool is already up to date ($go_version)"
    continue
  fi
  log_info "Installing $tool"
  "$go_executable" install "$tool"
done

log_ok Go "Tools synced."
