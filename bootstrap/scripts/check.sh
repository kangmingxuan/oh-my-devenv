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
source "$scripts_dir/desktop-font.sh"
# shellcheck disable=SC1091
source "$scripts_dir/git-version.sh"
# shellcheck disable=SC1091
source "$scripts_dir/go-tools.sh"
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
desktop_probe='{{ if kindIs "bool" (index . "desktopBaseline") }}{{ .desktopBaseline }}{{ end }}'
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
  log_error "chezmoi configuration requires a boolean desktopBaseline. Run 'chezmoi init' first."
  exit 1
fi
include_desktop=false
if [[ "$desktop_baseline" == true && "$desktop_platform_supported" == true ]]; then include_desktop=true; fi
go_executable=""
go_bin_dir=""
if [[ " $enabled_stacks " == *" go "* ]] &&
  go_executable="$(resolve_mise_go)" && go_bin_dir="$(resolve_go_bin_dir "$go_executable")"; then
  mkdir -p "$go_bin_dir"
  PATH="$inherited_path"
  export_tool_path "$go_bin_dir"
fi

log_phase "Running environment checks..."

errors=0
ghostty_bin=""

check_cmd() {
  local name="$1" owned_bin_dir="$2" selected_path=""

  if ! selected_path="$(command -v "$name")"; then
    log_missing "$name"
    errors=$((errors + 1))
    return 1
  fi
  log_ok "$name"
  # -ef follows symlinks and compares file identity on macOS and Linux.
  if [[ -n "$owned_bin_dir" && ! "$selected_path" -ef "$owned_bin_dir/$name" ]]; then
    log_warn "$name is shadowed: PATH selects $selected_path; expected $owned_bin_dir/$name"
    errors=$((errors + 1))
    return 1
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

check_go_tools() {
  local manifest="$1" go_executable="$2" go_bin_dir="$3" entries="" repair=""
  local tool_spec="" name="" expected_path="" expected_version=""
  local build_info="" metadata="" actual_path="" actual_version="" problem=""

  if ! entries="$(manifest_entries "$manifest")"; then
    errors=$((errors + 1))
    return 0
  fi
  [[ -n "$entries" ]] || return 0
  printf -v repair 'bash %q %q' "$scripts_dir/install-go-tools.sh" "$manifest"

  while IFS= read -r tool_spec; do
    name="$(go_tool_binary_name "$tool_spec")"
    if [[ -z "$name" ]]; then
      log_warn "Skipping invalid manifest entry: $tool_spec"
      errors=$((errors + 1))
      continue
    fi
    check_cmd "$name" "$go_bin_dir" || continue
    if ! expected_version="$(go_tool_version "$tool_spec")"; then
      errors=$((errors + 1))
      continue
    fi
    expected_path="${tool_spec%%@*}"

    # Use the resolved toolchain and the default text build-info format.
    if ! build_info="$(
      unset GOFLAGS GOROOT
      GOTOOLCHAIN=local capture_probe "$go_executable" version -m "$go_bin_dir/$name"
    )"; then
      log_error "Go tool $name: could not read build info. Run \`$repair\` to reinstall it." "$build_info"
      errors=$((errors + 1))
      continue
    fi
    if ! metadata="$(awk -F '\t' '
      /^\tpath\t/ { paths++; path = $3 }
      /^\tmod\t/ { modules++; version = $4 }
      END {
        if (paths != 1 || modules != 1 || path == "" || version == "") exit 1
        print path "\t" version
      }
    ' <<<"$build_info")"; then
      log_error "Go tool $name: could not read build info (expected one command path and one module version). Run \`$repair\` to reinstall it." "$build_info"
      errors=$((errors + 1))
      continue
    fi

    IFS=$'\t' read -r actual_path actual_version <<<"$metadata"
    problem=""
    if [[ "$actual_path" != "$expected_path" ]]; then
      problem="command path '$actual_path', expected '$expected_path'"
    elif [[ "$actual_version" != "$expected_version" ]]; then
      problem="module version '$actual_version', expected '$expected_version'"
    fi
    [[ -n "$problem" ]] || continue
    log_error "Go tool $name: $problem. Run \`$repair\` to reinstall it."
    errors=$((errors + 1))
  done <<<"$entries"
}

check_uv_tools() {
  local entries="$1" uv_bin="$2" uv_bin_dir="$3" repair="$4"
  local snapshot="" snapshot_status=0 tool_spec="" name="" installed="" expected="" problem=""

  [[ -n "$entries" ]] || return 0
  snapshot="$(capture_probe "$uv_bin" tool list)" || snapshot_status=$?
  if (( snapshot_status )); then
    log_error "could not list installed uv tools (exit $snapshot_status)." "$snapshot"
    errors=$((errors + 1))
  fi

  while IFS= read -r tool_spec; do
    name="$(uv_tool_binary_name "$tool_spec")"
    check_cmd "$name" "$uv_bin_dir" || continue
    (( snapshot_status == 0 )) || continue

    # uv lists normalized package names as '<name> v<version>'.
    if ! installed="$(LC_ALL=C awk -v name="$name" '
      BEGIN { name = tolower(name); gsub(/[._-]+/, "-", name) }
      /^[^[:space:]]/ && $1 == name && $2 ~ /^v./ { print substr($2, 2); exit }
    ' <<<"$snapshot" 2>&1)"; then
      log_error "uv tool $name: could not parse uv tool list." "$installed"
      errors=$((errors + 1))
      continue
    fi
    problem=""
    if [[ -z "$installed" ]]; then
      problem="not listed by uv tool list"
    elif [[ "$tool_spec" == *==* ]]; then
      expected="${tool_spec#*==}"
      if [[ "$installed" != "$expected" ]]; then
        problem="installed version '$installed', expected '$expected'"
      fi
    fi
    [[ -n "$problem" ]] || continue
    log_error "uv tool $name: $problem. Run \`$repair\` to rebuild it."
    errors=$((errors + 1))
  done <<<"$entries"
}

# An installed uv tool must match its recorded and mise-selected Python versions.
check_uv_tool_envs() {
  local entries="$1" uv_bin="$2" repair="$3"
  local tool_dir=""
  local tool_spec=""
  local name=""
  local problem=""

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
    # The executable and inventory checks report missing tools.
    [[ -d "$tool_dir/$name" ]] || continue
    if ! problem="$(uv_tool_env_healthy "$tool_dir" "$name" "$MISE_PYTHON_VERSION")"; then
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
  if [[ -n "$go_bin_dir" ]]; then
    check_go_tools "$manifests_dir/ecosystem/go-tools.txt" "$go_executable" "$go_bin_dir"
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
  printf -v uv_repair 'bash %q --config %q %q %q' \
    "$scripts_dir/install-uv-tools.sh" "$config_file" "$uv_manifest" "$enabled_stacks"
  check_uv_tools "$uv_tools" "$uv_bin" "$uv_bin_dir" "$uv_repair"
  check_uv_tool_envs "$uv_tools" "$uv_bin" "$uv_repair"
else
  errors=$((errors + 1))
fi

if [[ " $enabled_stacks " == *" agents "* ]]; then
  # shellcheck source=bootstrap/scripts/install-agent-clis.sh
  source "$scripts_dir/install-agent-clis.sh"
  agent_manifest="$manifests_dir/ecosystem/agent-clis.txt"
  if agent_rows="$(read_agent_manifest "$agent_manifest")"; then
    while IFS=$'\t' read -r agent_name _ _ agent_scope; do
      [[ -n "$agent_name" ]] || continue
      agent_row_selected "$agent_name" "$agent_scope" "$include_desktop" || continue
      if ! agent_path="$(find_agent_cli "$agent_name")"; then
        log_missing "$agent_name"
        printf -v agent_repair 'bash %q %q %q' "$scripts_dir/install-agent-clis.sh" "$agent_manifest" "$include_desktop"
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

if [[ "$include_desktop" == true ]]; then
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
if git_version="$(confirm_git_version)"; then
  log_ok git "$git_version"
  core_tools=$((core_tools + 1))
else
  errors=$((errors + 1))
fi
print_version_line mise
print_mise_toolchain
if [[ "$include_desktop" == true ]]; then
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
