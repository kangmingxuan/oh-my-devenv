#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 3 ]]; then
  printf '[error] %s [chezmoi-config-file] [enabled-stacks] [desktop-baseline: true|false]\n\n' "$0" >&2
  exit 2
fi
config_file="${1:-}"

# Check the inherited value before common.sh resolves XDG paths or reads bootstrap.env.
if [[ "${XDG_CONFIG_HOME+x}" == x && "${XDG_CONFIG_HOME-}" != "$HOME/.config" ]]; then
  printf "[error] unsupported XDG_CONFIG_HOME='%s'; unset it or set it to %s\n\n" \
    "$XDG_CONFIG_HOME" "$HOME/.config" >&2
  exit 1
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
scripts_dir="$script_dir"
manifests_dir="$repo_root/bootstrap/manifests"

# shellcheck disable=SC1091
source "$scripts_dir/common.sh"
# shellcheck disable=SC1091
source "$scripts_dir/stack-selection.sh"
# shellcheck disable=SC1091
source "$scripts_dir/uv-tools.sh"
install_error_trap "$0"

inherited_path="$PATH"
export_tool_path

# Hooks use the running chezmoi binary; manual and CI callers use PATH.
chezmoi_bin="${CHEZMOI_EXECUTABLE:-chezmoi}"
if ! command -v "$chezmoi_bin" >/dev/null 2>&1; then
  log_error "chezmoi is required to check the environment."
  exit 1
fi

chezmoi_config_args=()
if [[ -n "$config_file" ]]; then
  if [[ ! -f "$config_file" ]]; then
    log_error "chezmoi configuration is missing. Run 'chezmoi init' first."
    exit 1
  fi
  chezmoi_config_args=(--config="$config_file")
fi

if [[ $# -ge 2 ]]; then
  enabled_stacks="$2"
else
  enabled_stacks="$(capture_probe read_configured_stacks "$chezmoi_bin" "$repo_root" "$config_file")" || {
    probe_status=$?
    log_error "Could not read the chezmoi stack configuration." "$enabled_stacks"
    exit "$probe_status"
  }
fi
validate_enabled_stacks "$enabled_stacks"

# Use the effective desktop choice from apply, or the saved choice for direct checks.
desktop_probe='{{ if hasKey . "desktopBaseline" }}{{ .desktopBaseline }}{{ end }}'
if [[ $# -eq 3 ]]; then
  case "$3" in
    true | false) desktop_probe="$3" ;;
    *)
      log_error "Invalid desktop baseline choice: $3. Expected true or false."
      exit 2
      ;;
  esac
fi
platform_facts="$(
  # shellcheck disable=SC2016
  capture_probe "$chezmoi_bin" ${chezmoi_config_args[@]+"${chezmoi_config_args[@]}"} --source="$repo_root" execute-template \
    '{{ includeTemplate "system-package-manager" . }}|{{ includeTemplate "desktop-platform-supported" . }}|'"$desktop_probe"'|{{ .chezmoi.os }}|{{ .chezmoi.configFile }}'
)" || {
  probe_status=$?
  log_error "Could not read the chezmoi configuration." "$platform_facts"
  exit "$probe_status"
}
IFS='|' read -r package_manager desktop_platform_supported desktop_baseline platform config_file <<<"$platform_facts"
if [[ -z "$desktop_baseline" ]]; then
  log_error "chezmoi configuration lacks desktopBaseline. Run 'chezmoi init' first."
  exit 1
fi
if [[ " $enabled_stacks " == *" go "* ]]; then
  setup_go_env
  PATH="$inherited_path"
  export_tool_path "$GOBIN"
fi

log_phase "Running environment checks..."

errors=0
ghostty_bin=""

check_cmd() {
  if command -v "$1" >/dev/null 2>&1; then
    log_ok "$1"
  else
    log_missing "$1"
    errors=$((errors + 1))
  fi
}

check_path() {
  local path="$1"
  local name="$2"

  if [[ -e "$path" ]]; then
    log_ok "$name"
  else
    log_missing "$name"
    errors=$((errors + 1))
  fi
}

# Every package declared in an apt manifest must be installed according to dpkg.
check_apt_packages() {
  local manifest="$1"
  local entries=""
  local package=""
  local status=""

  if ! entries="$(manifest_entries "$manifest")"; then
    errors=$((errors + 1))
    return 0
  fi

  while IFS= read -r package; do
    if [[ -z "$package" ]]; then
      continue
    fi
    status="$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true)"
    if [[ "$status" == *"install ok installed"* ]]; then
      log_ok "$package"
    else
      log_missing "$package"
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

check_pacman_packages() {
  local manifest="$1" entries="" package=""
  if ! entries="$(manifest_entries "$manifest")"; then
    errors=$((errors + 1))
    return 0
  fi
  while read -r package; do
    [[ -n "$package" ]] || continue
    if pacman -Q "$package" >/dev/null 2>&1; then
      log_ok "$package"
    else
      log_missing "$package"
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

# Homebrew validates a Brewfile natively; presence is checked, upgrades are not.
check_brewfile() {
  local brewfile="$1"
  local brew_bin=""
  local output=""

  if ! brew_bin="$(brew_command)"; then
    errors=$((errors + 1))
    return 0
  fi

  if output="$("$brew_bin" bundle check --file="$brewfile" --no-upgrade --verbose 2>&1)"; then
    log_ok "${brewfile#"$manifests_dir/"}"
  else
    log_missing "${brewfile#"$manifests_dir/"}" "Homebrew bundle is not satisfied."
    log_detail "$output"
    errors=$((errors + 1))
  fi
}

# mise reports which tools its configuration declares but has not installed.
check_mise_toolchain() {
  local missing=""
  local tool=""
  local version=""

  if ! command -v mise >/dev/null 2>&1; then
    log_missing "mise"
    errors=$((errors + 1))
    return 0
  fi
  log_ok "mise"
  check_path "$XDG_CONFIG_HOME/mise/config.toml" "mise config"

  # Only stdout contains the list of missing tools.
  if ! missing="$(cd / 2>&1 && capture_probe mise ls --current --missing --no-header)"; then
    log_warn "mise could not inspect the configured toolchain"
    [[ -z "$missing" ]] || log_detail "$missing"
    errors=$((errors + 1))
    return 0
  fi

  if [[ -n "$missing" ]]; then
    while read -r tool version _; do
      if [[ -n "$tool" ]]; then
        log_missing "$tool" "$version"
      fi
    done <<<"$missing"
    errors=$((errors + 1))
    return 0
  fi

  log_ok "mise toolchain"
}

resolve_ghostty_bin() {
  local candidate=""

  if command -v ghostty >/dev/null 2>&1; then
    command -v ghostty
    return 0
  fi

  for candidate in \
    "/Applications/Ghostty.app/Contents/MacOS/ghostty" \
    "$HOME/Applications/Ghostty.app/Contents/MacOS/ghostty"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

check_ghostty_config() {
  local executable="$1"

  if [[ -z "$executable" ]]; then
    log_missing "ghostty"
    errors=$((errors + 1))
    return 0
  fi

  log_ok "ghostty"
  local output
  if output="$("$executable" +validate-config 2>&1)"; then
    log_ok "ghostty config"
  else
    log_missing "ghostty config" "Could not load the managed configuration."
    [[ -z "$output" ]] || log_detail "$output"
    errors=$((errors + 1))
  fi
}

# Linux: verify the declared faces are available. Ghostty selects its font in
# its own configuration; the system monospace preference belongs to the user.
check_desktop_font_fontconfig() {
  local installed_names=""
  local postscript_name=""

  if ! command -v fc-list >/dev/null 2>&1; then
    log_missing "fontconfig"
    errors=$((errors + 1))
    return 0
  fi

  installed_names="$(fc-list -f '%{postscriptname}\n' ":family=$MAPLE_MONO_FAMILY")"
  for postscript_name in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    if ! grep -Fxq "$postscript_name" <<<"$installed_names"; then
      log_missing "$postscript_name"
      errors=$((errors + 1))
      return 0
    fi
  done

  log_ok "$MAPLE_MONO_FAMILY"
}

# macOS: the Homebrew cask installs one file per declared face in the user font directory.
check_desktop_font_macos() {
  local font_dir="$HOME/Library/Fonts"
  local postscript_name=""

  for postscript_name in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    if [[ ! -f "$font_dir/$postscript_name.ttf" ]]; then
      log_missing "$postscript_name.ttf"
      errors=$((errors + 1))
      return 0
    fi
  done

  log_ok "$MAPLE_MONO_FAMILY"
}

check_manifest_cmds() {
  local entries="$1"
  local command_name_parser="$2"
  local owned_bin_dir="$3"
  local tool_spec=""
  local command_name=""
  local selected_path=""
  local expected_path=""

  while IFS= read -r tool_spec; do
    if [[ -z "$tool_spec" ]]; then
      continue
    fi
    command_name="$($command_name_parser "$tool_spec")"

    if [[ -z "$command_name" ]]; then
      log_warn "Skipping invalid manifest entry: $tool_spec"
      errors=$((errors + 1))
      continue
    fi

    check_cmd "$command_name"
    # -ef follows symlinks and compares file identity on macOS and Linux.
    # Missing commands are reported only by check_cmd above.
    if [[ -n "$owned_bin_dir" ]] && selected_path="$(command -v "$command_name")"; then
      expected_path="$owned_bin_dir/$command_name"
      if [[ ! "$selected_path" -ef "$expected_path" ]]; then
        log_warn "$command_name is shadowed: PATH selects $selected_path; expected $expected_path"
        errors=$((errors + 1))
      fi
    fi
  done <<<"$entries"
}

# An installed uv tool must match its recorded and mise-selected Python versions.
check_uv_tool_envs() {
  local manifest="$1"
  local entries="$2"
  local uv_bin="$3"
  local tool_dir=""
  local tool_spec=""
  local name=""
  local problem="" repair=""

  [[ -n "$entries" ]] || return 0
  if ! resolve_mise_python; then
    errors=$((errors + 1))
    return 0
  fi

  if ! tool_dir="$(capture_probe "$uv_bin" tool dir)"; then
    log_warn "could not resolve the uv tool directory"
    [[ -z "$tool_dir" ]] || log_detail "$tool_dir"
    errors=$((errors + 1))
    return 0
  fi

  while IFS= read -r tool_spec; do
    [[ -n "$tool_spec" ]] || continue
    name="$(uv_tool_binary_name "$tool_spec")"
    # check_manifest_cmds reports a tool that is not installed.
    [[ -d "$tool_dir/$name" ]] || continue
    if ! problem="$(uv_tool_env_healthy "$tool_dir" "$name" "$MISE_PYTHON_VERSION")"; then
      printf -v repair 'bash %q --config %q %q %q' \
        "$scripts_dir/install-uv-tools.sh" "$config_file" "$manifest" "$enabled_stacks"
      log_warn "uv tool $name: $problem. Run \`$repair\` to rebuild it."
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

check_oh_my_zsh_plugins() {
  local manifest="$1"
  local zsh_custom_dir="$2"
  local entries=""
  local plugin_entry=""
  local plugin_repo=""
  local plugin_path=""
  local extra_field=""

  if ! entries="$(manifest_entries "$manifest")"; then
    errors=$((errors + 1))
    return 0
  fi

  while IFS= read -r plugin_entry; do
    if [[ -z "$plugin_entry" ]]; then
      continue
    fi
    read -r plugin_repo plugin_path extra_field <<<"$plugin_entry"

    if [[ -z "$plugin_repo" || -z "$plugin_path" || -n "$extra_field" ]]; then
      log_warn "Skipping invalid oh-my-zsh plugin entry in $manifest: $plugin_entry"
      errors=$((errors + 1))
      continue
    fi

    check_path "$zsh_custom_dir/$plugin_path" "${plugin_path##*/}"
  done <<<"$entries"
}

# System packages
case "$package_manager" in
  pacman) check_pacman_packages "$manifests_dir/system/pacman-packages.txt" ;;
  apt) check_apt_packages "$manifests_dir/system/apt-packages.txt" ;;
  brew) check_brewfile "$manifests_dir/system/Brewfile" ;;
  *)
    log_warn "Unsupported system package manager: $package_manager"
    errors=$((errors + 1))
    ;;
esac

# Runtimes and binary-distributed tools
check_mise_toolchain

# Ecosystem tools
if [[ " $enabled_stacks " == *" go "* ]]; then
  if go_tools="$(manifest_entries "$manifests_dir/ecosystem/go-tools.txt")"; then
    check_manifest_cmds "$go_tools" go_tool_binary_name "$GOBIN"
  else
    errors=$((errors + 1))
  fi
fi
uv_manifest="$manifests_dir/ecosystem/uv-tools.txt"
if uv_tools="$(read_uv_tool_requirements "$uv_manifest" "$enabled_stacks")" && uv_bin="$(resolve_mise_uv)"; then
  uv_bin_dir=""
  if ! uv_bin_dir="$(capture_probe "$uv_bin" tool dir --bin)"; then
    log_warn "could not resolve the uv tool binary directory"
    [[ -z "$uv_bin_dir" ]] || log_detail "$uv_bin_dir"
    uv_bin_dir=""
    errors=$((errors + 1))
  fi
  check_manifest_cmds "$uv_tools" uv_tool_binary_name "$uv_bin_dir"
  check_uv_tool_envs "$uv_manifest" "$uv_tools" "$uv_bin"
else
  errors=$((errors + 1))
fi

if [[ " $enabled_stacks " == *" agents "* ]]; then
  # shellcheck source=bootstrap/scripts/install-agent-clis.sh
  source "$scripts_dir/install-agent-clis.sh"
  agent_manifest="$manifests_dir/ecosystem/agent-clis.txt"
  if agent_rows="$(read_agent_manifest "$agent_manifest")"; then
    while IFS=$'\t' read -r agent_name _; do
      [[ -n "$agent_name" ]] || continue
      if ! agent_path="$(find_agent_cli "$agent_name")"; then
        log_missing "$agent_name"
        printf -v agent_repair 'bash %q %q' "$scripts_dir/install-agent-clis.sh" "$agent_manifest"
        log_next "Run \`$agent_repair\` to install missing agent CLIs."
        errors=$((errors + 1))
      elif agent_version="$(capture_probe "$agent_path" --version </dev/null)"; then
        log_ok "$agent_name" "$agent_version"
      else
        agent_status=$?
        log_error "'$agent_path --version' failed with exit $agent_status. Repair that copy with its installer." "$agent_version"
        errors=$((errors + 1))
      fi
    done <<<"$agent_rows"
  else
    errors=$((errors + 1))
  fi
fi

# Shell assets
oh_my_zsh_dir="$(oh_my_devenv_oh_my_zsh_dir)"
check_path "$oh_my_zsh_dir/oh-my-zsh.sh" "oh-my-zsh"
check_oh_my_zsh_plugins "$manifests_dir/shell/oh-my-zsh-plugins.txt" "$oh_my_zsh_dir/custom"
if ! bash "$scripts_dir/install-shell-completions.sh" check "$platform" "$manifests_dir/shell/completions.txt" "$enabled_stacks"; then
  errors=$((errors + 1))
fi

if [[ "$desktop_baseline" == "true" && "$desktop_platform_supported" == "true" ]]; then
  # Desktop baseline
  desktop_font_manifest_load "$manifests_dir/desktop/maple-mono-nf-cn.env"
  case "$package_manager" in
    brew) check_brewfile "$manifests_dir/desktop/Brewfile" ;;
    pacman) check_pacman_packages "$manifests_dir/desktop/pacman-packages.txt" ;;
    apt) check_apt_packages "$manifests_dir/desktop/apt-packages.txt" ;;
  esac
  check_path "$XDG_CONFIG_HOME/ghostty/config.ghostty" "ghostty config file"
  ghostty_bin="$(resolve_ghostty_bin || true)"
  check_ghostty_config "$ghostty_bin"
  if [[ "$platform" == "darwin" ]]; then
    check_desktop_font_macos
  else
    check_desktop_font_fontconfig
  fi
fi

core_tools=0
print_version_line() {
  local name="$1" output="" executable="$1" version=""
  case "$name" in
    chezmoi) executable="$chezmoi_bin" ;;
    ghostty) executable="$ghostty_bin" ;;
  esac
  [[ -n "$executable" ]] && command -v "$executable" >/dev/null 2>&1 || return 0

  if output="$(capture_probe "$executable" --version)"; then
    case "$name" in
      chezmoi) version="$(awk 'NR==1 {gsub(/,/, "", $3); print $3}' <<<"$output")" ;;
      git)     version="$(awk 'NR==1 {print $3}' <<<"$output")" ;;
      mise)    version="$(awk 'NR==1 {print $1}' <<<"$output")" ;;
      ghostty) version="$(awk 'NR==1 {print $2}' <<<"$output")" ;;
    esac
    log_ok "$name" "${version:-installed}"
    core_tools=$((core_tools + 1))
  else
    log_missing "$name" "Version probe failed."
    [[ -z "$output" ]] || log_detail "$output"
    errors=$((errors + 1))
  fi
}

# mise prints one `<tool> <version>` line per tool in its current configuration.
print_mise_toolchain() {
  local listing="" tool="" version=""
  command -v mise >/dev/null 2>&1 || return 0

  if ! listing="$(cd / 2>&1 && capture_probe mise current)"; then
    log_missing "mise toolchain" "Version probe failed."
    [[ -z "$listing" ]] || log_detail "$listing"
    errors=$((errors + 1))
    return 0
  fi
  while read -r tool version _; do
    if [[ -n "$tool" ]]; then
      log_ok "$tool" "$version"
      core_tools=$((core_tools + 1))
    fi
  done <<<"$listing"
}

log_info "Core tools in this environment:"
print_version_line chezmoi
print_version_line git
print_version_line mise
print_mise_toolchain
if [[ "$desktop_baseline" == "true" && "$desktop_platform_supported" == "true" ]]; then
  print_version_line ghostty
fi

log_phase_done
if (( errors > 0 )); then
  if (( errors == 1 )); then
    log_summary_failed "Checks failed." "1 failed check"
  else
    log_summary_failed "Checks failed." "$errors failed checks"
  fi
  log_detail "$(diagnostic_hints)"
  log_next "Review the failed checks and re-run the environment check."
  exit 1
fi
log_summary "All checks passed." "$core_tools core tools"
