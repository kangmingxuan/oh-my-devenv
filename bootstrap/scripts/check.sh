#!/usr/bin/env bash
record_repair() {
  local command="$1" existing=""
  [[ -n "$command" ]] || return 0
  for existing in ${repair_commands[@]+"${repair_commands[@]}"}; do
    [[ "$existing" != "$command" ]] || return 0
  done
  repair_commands+=("$command")
}

check_cmd() {
  local name="$1" owned_bin_dir="$2" repair="$3" selected_path=""

  if ! selected_path="$(command -v "$name")"; then
    log_missing "$name"
    record_repair "$repair"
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
  local repair="${3:-$apply_repair}"

  if [[ -e "$path" ]]; then
    log_ok "$name"
  else
    log_missing "$name"
    record_repair "$repair"
    errors=$((errors + 1))
  fi
}

# Linux: verify the declared faces are available. Ghostty selects its font in
# its own configuration; the system monospace preference belongs to the user.
check_desktop_font_fontconfig() {
  local installed_names=""
  local postscript_name=""
  local probe_status=0

  if ! command -v fc-list >/dev/null 2>&1; then
    log_missing "fontconfig"
    record_repair "$desktop_packages_repair"
    errors=$((errors + 1))
    return 0
  fi

  installed_names="$(capture_probe fc-list -f '%{postscriptname}\n' ":family=$MAPLE_MONO_FAMILY")" || {
    probe_status=$?
    log_error 'Could not list registered font faces.' "$installed_names"
    return "$probe_status"
  }
  for postscript_name in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    if ! grep -Fxq "$postscript_name" <<<"$installed_names"; then
      log_missing "$postscript_name"
      record_repair "$font_repair"
      errors=$((errors + 1))
      return 0
    fi
  done

  log_ok "$MAPLE_MONO_FAMILY"
}

# Permit isolated tests to load the check helpers without running the checker.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

set -euo pipefail

check_usage() {
  printf '[error] %s [--format json] [chezmoi-config-file] [enabled-stacks] [desktop-baseline: true|false]\n\n' "$0" >&2
  exit 2
}

check_format=text
if [[ "${1:-}" == --format ]]; then
  [[ $# -ge 2 && "$2" == json ]] || check_usage
  check_format=json
  shift 2
fi
[[ $# -le 3 && "${1:-}" != --* ]] || check_usage
config_file="${1:-}"
if [[ "$check_format" == json && $# -eq 3 && "$3" != true && "$3" != false ]]; then check_usage; fi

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

# shellcheck source=bootstrap/scripts/check-report.sh
source "$scripts_dir/check-report.sh"
if [[ "$check_format" == json ]]; then
  exec 3>&1 >/dev/null
  check_complete=false
  check_has_error=false
  check_records=()
  trap 'finish_check_report "$?"' EXIT
  # Close the saved report descriptor whenever a probe can launch a child.
  check_catalog="$(read_check_catalog "$manifests_dir/checks.tsv" 3>&-)" || {
    printf 'Invalid check catalog: %s\n' "$manifests_dir/checks.tsv" >&2
    exit 1
  }
fi

inherited_data_home="${XDG_DATA_HOME:-}"
bootstrap_env_path=""
bootstrap_status=0
# shellcheck disable=SC1091
source "$scripts_dir/common.sh" 3>&- || bootstrap_status=$?
# Only load_bootstrap_env runs after common.sh resolves the overlay path.
if ((bootstrap_status != 0)) && [[ -z "${bootstrap_env_path:-}" ]]; then
  exit "$bootstrap_status"
fi
if [[ -n "$inherited_data_home" && "$inherited_data_home" != "$XDG_DATA_HOME" ]]; then
  report_check config.xdg warn 'Ignored relative XDG_DATA_HOME. Unset it or export an absolute path.'
fi
# shellcheck disable=SC1091
source "$scripts_dir/desktop-font.sh" 3>&-
# shellcheck disable=SC1091
source "$scripts_dir/git-version.sh" 3>&-
# shellcheck disable=SC1091
source "$scripts_dir/go-tools.sh" 3>&-
# shellcheck disable=SC1091
source "$scripts_dir/stack-selection.sh" 3>&-
# shellcheck disable=SC1091
source "$scripts_dir/uv-tools.sh" 3>&-
install_error_trap "$0"

repair_commands=()

installer_command() {
  local installer="$1"
  shift
  printf 'bash'
  printf ' %q' "$scripts_dir/$installer" "$@"
}

print_repairs() {
  local command="" number=0
  if [[ ${repair_commands[0]+set} ]]; then
    log_next 'Repair commands for failed checks'
    for command in "${repair_commands[@]}"; do
      number=$((number + 1))
      log_next "$number. $command"
    done
  fi
  log_next 'Re-run the environment check after repairing.'
}

report_result() {
  local id="$1" before="$2" subject="$3" repair="${4:-}"
  if ((errors == before)); then
    report_check "$id" ok "$subject: verified."
  else
    report_check "$id" error "$subject: check failed. See diagnostics." "$repair"
  fi
}

overlay_leaf_subject() {
  local LC_ALL=C leaf="$1" character index byte
  for ((index = 0; index < ${#leaf}; index++)); do
    character="${leaf:index:1}"
    case "$character" in
      [A-Za-z0-9._~-]) printf '%s' "$character" ;;
      *)
        # Bash 3.2 sign-extends bytes above 0x7F; keep one octet.
        printf -v byte '%d' "'$character"
        printf '%%%02X' "$((byte & 255))"
        ;;
    esac
  done
}

check_overlay_file() {
  local id="$1" path="$2" sensitivity="$3" subject="$4" mode="" expected_mode="" lines="" line_number="" repair=""

  [[ -L "$path" || -e "$path" ]] || return 0
  overlay_probe_ran=true
  if [[ ! -f "$path" ]] || { [[ -L "$path" ]] && ! local_overlay_allows_symlink "$id" "$sensitivity"; }; then
    report_check overlay.audit error "$subject: move the entry aside. Expected a regular file."
    log_error "overlay $id: expected a regular file at '$path'. Move it aside before retrying."
    errors=$((errors + 1))
    return 0
  fi
  if [[ "$sensitivity" == secret ]]; then
    expected_mode="$(oh_my_devenv_required_secret_mode)"
    if ! mode="$(oh_my_devenv_regular_file_mode "$path")"; then
      report_check overlay.audit error "$subject: could not read file mode."
      log_error "overlay $id: could not read file mode for '$path'."
      errors=$((errors + 1))
      return 0
    fi
    if [[ "$mode" != "$expected_mode" ]]; then
      log_error "overlay $id: '$path' has mode $mode. Expected $expected_mode."
      printf -v repair 'chmod %s %q' "$expected_mode" "$path"
      report_check overlay.audit error "$subject: expected file mode $expected_mode." "$repair"
      record_repair "$repair"
      errors=$((errors + 1))
      return 0
    fi
    secrets_overlay_state=present
  fi
  # Capture line numbers only. Discard diagnostics from the file reader.
  if ! lines="$(local_overlay_placeholder_line_numbers "$path" 2>/dev/null)"; then
    report_check overlay.audit error "$subject: could not read the file."
    log_error "overlay $id: could not read '$path'."
    errors=$((errors + 1))
    return 0
  fi
  while IFS= read -r line_number; do
    [[ -n "$line_number" ]] || continue
    log_warn "overlay $id: unresolved placeholder in '$path' on line $line_number."
    report_check overlay.audit warn "$subject: unresolved placeholder on line $line_number."
  done <<<"$lines"
  if [[ -z "$lines" ]]; then report_check overlay.audit ok "$subject: verified."; fi
}

check_local_overlay_parents() {
  local id="$1" parent="" detail="" diagnostic=""

  parent="$(local_overlay_first_unsafe_parent "$2")" || return 0
  overlay_probe_ran=true
  if [[ -L "$parent" || ! -d "$parent" ]]; then
    detail='expected a regular directory.'
    diagnostic="expected a directory at '$parent'. Move it aside before retrying."
  else
    detail='could not access the directory.'
    diagnostic="could not access '$parent'. Check directory search permissions."
  fi
  report_check overlay.audit error "Overlay $id: $detail"
  if [[ "$id" != bootstrap_env || "$bootstrap_status" == 0 ]]; then
    log_error "overlay $id: $diagnostic"
  fi
  errors=$((errors + 1))
  return 1
}

check_local_overlays() {
  local row="" id="" location="" match="" platform="" sensitivity="" path="" directory="" candidate=""

  for row in "${OH_MY_DEVENV_LOCAL_OVERLAY_ROWS[@]}"; do
    IFS=$'\t' read -r id _ location match platform sensitivity <<<"$row"
    local_overlay_platform_matches "$platform" unix || continue
    # Treat the directory literally. Only the last path component is a glob.
    path="$(local_overlay_expand "$location" exact)"
    directory="${path%/*}"
    check_local_overlay_parents "$id" "$path" || continue
    if ((bootstrap_status != 0)) && [[ "$path" == "$bootstrap_env_path" ]]; then
      # The loader already logged the specific failure. Do not read the file again.
      overlay_probe_ran=true
      report_check overlay.audit error "Overlay $id: check bootstrap.env permissions and syntax or move it aside. See diagnostics."
      errors=$((errors + 1))
      continue
    fi
    if [[ "$match" == exact ]]; then
      check_overlay_file "$id" "$path" "$sensitivity" "Overlay $id"
      continue
    fi
    if [[ -d "$directory" ]]; then
      if [[ ! -r "$directory" || ! -x "$directory" ]]; then
        report_check overlay.audit error "Overlay $id: could not list the directory."
        overlay_probe_ran=true
        log_error "overlay $id: could not list '$directory'."
        errors=$((errors + 1))
        continue
      fi
      for candidate in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
        # shellcheck disable=SC2053
        [[ "${candidate##*/}" == ${path##*/} ]] || continue
        [[ -e "$candidate" || -L "$candidate" ]] || continue
        check_overlay_file "$id" "$candidate" "$sensitivity" "Overlay $id/$(overlay_leaf_subject "${candidate##*/}")"
      done
    fi
  done
}

errors=0
overlay_probe_ran=false
secrets_overlay_state=absent
log_phase "Running environment checks..."
check_local_overlays 3>&-
if [[ "$overlay_probe_ran" == false ]]; then report_check overlay.audit skip 'No local overlay files to audit.'; fi
if ((errors > 0)); then
  check_complete=true
  if ((errors == 1)); then
    log_summary_failed "Checks failed." "1 failed overlay check"
  else
    log_summary_failed "Checks failed." "$errors failed overlay checks"
  fi
  print_repairs
  exit 1
fi
((bootstrap_status == 0)) || exit "$bootstrap_status"

inherited_path="$PATH"
export_tool_path 3>&-

# Hooks use the running chezmoi binary; manual and CI callers use PATH.
chezmoi_bin="${CHEZMOI_EXECUTABLE:-chezmoi}"
if ! chezmoi_bin="$(command -v "$chezmoi_bin")"; then
  log_error "chezmoi is required to check the environment."
  log_next 'Install chezmoi and put its executable on PATH. Re-run the environment check.'
  exit 1
fi
if [[ "$chezmoi_bin" != /* ]]; then chezmoi_bin="$PWD/$chezmoi_bin"; fi

chezmoi_config_args=()
if [[ -n "$config_file" ]]; then
  chezmoi_config_args=(--config="$config_file")
fi
printf -v chezmoi_target_args ' %q' "--source=$repo_root" ${chezmoi_config_args[@]+"${chezmoi_config_args[@]}"}
printf -v chezmoi_repair_bin '%q' "$chezmoi_bin"
init_repair="$chezmoi_repair_bin init$chezmoi_target_args"
apply_repair="$chezmoi_repair_bin apply$chezmoi_target_args"

if [[ -z "$config_file" && ("$check_format" == json || $# -lt 3) ]]; then
  config_file="$(capture_probe "$chezmoi_bin" execute-template '{{ .chezmoi.configFile }}' 3>&-)" || {
    log_error 'Could not resolve the chezmoi configuration.' "$config_file"
    exit 1
  }
fi
if [[ -n "$config_file" && ! -f "$config_file" ]]; then
  log_error "chezmoi configuration is missing. Run 'chezmoi init' first."
  record_repair "$init_repair"
  print_repairs
  exit 1
fi

print_selection_recovery() {
  log_next 'For a reported boolean, set it with the first command, then apply with the second.'
  log_next "$chezmoi_repair_bin edit-config$chezmoi_target_args"
  log_next "$apply_repair"
  log_next "Save a private config copy before using 'chezmoi init' as described in docs/03-maintenance.md#release--rollout."
  log_next 'Re-run the environment check after repairing.'
}

has_explicit_selection=false
if [[ $# -ge 2 ]]; then
  has_explicit_selection=true
  enabled_stacks="$2"
  # An invalid inventory is fatal even when the caller supplies a selection.
  read_known_stacks >/dev/null 3>&- || exit 1
else
  enabled_stacks="$(capture_probe read_configured_stacks "$chezmoi_bin" "$repo_root" "$config_file" 3>&-)" || {
    probe_status=$?
    log_error "Could not read the chezmoi stack configuration." "$enabled_stacks"
    print_selection_recovery
    exit "$probe_status"
  }
fi
if ! validate_enabled_stacks "$enabled_stacks" 3>&-; then
  if [[ "$has_explicit_selection" == true ]]; then
    # The JSON exit trap handles reports, so bypass it for a usage error.
    if [[ "$check_format" == json ]]; then trap - EXIT; fi
    exit 2
  fi
  exit 1
fi

# Read the saved desktop choice too so explicit overrides can be detected.
desktop_override=""
if [[ $# -eq 3 ]]; then
  case "$3" in
    true | false) desktop_override="$3" ;;
    *)
      log_error "Invalid desktop baseline choice: $3. Expected true or false."
      exit 2
      ;;
  esac
fi
platform_facts="$(
  # shellcheck disable=SC2016
  capture_probe "$chezmoi_bin" ${chezmoi_config_args[@]+"${chezmoi_config_args[@]}"} --source="$repo_root" execute-template \
    '{{ includeTemplate "system-package-manager" . }}|{{ includeTemplate "desktop-platform-supported" . }}|{{ if kindIs "bool" (index . "desktopBaseline") }}{{ .desktopBaseline }}{{ end }}|{{ .chezmoi.os }}|{{ .chezmoi.configFile }}' 3>&-
)" || {
  probe_status=$?
  log_error "Could not read the chezmoi configuration." "$platform_facts"
  log_next 'Correct the reported configuration error and re-run the environment check.'
  exit "$probe_status"
}
IFS='|' read -r package_manager desktop_platform_supported saved_desktop platform config_file <<<"$platform_facts"
if [[ -n "$desktop_override" ]]; then
  desktop_baseline="$desktop_override"
else
  desktop_baseline="$saved_desktop"
fi
if [[ -z "$desktop_baseline" ]]; then
  log_error "chezmoi configuration requires a boolean desktopBaseline."
  print_selection_recovery
  exit 1
fi
include_desktop=false
if [[ "$desktop_baseline" == true && "$desktop_platform_supported" == true ]]; then include_desktop=true; fi
report_check config.selection ok 'Enabled stacks and desktop selection verified.'

managed_selection_override_json() {
  local target_desktop="$1" target_stacks="$2" known stack selected stack_json=''
  known="$(read_known_stacks)" || return 1
  while IFS= read -r stack; do
    [[ -n "$stack" ]] || continue
    selected=false
    if [[ " $target_stacks " == *" $stack "* ]]; then selected=true; fi
    stack_json+="${stack_json:+,}\"$stack\":$selected"
  done <<<"$known"
  printf '{"desktopBaseline":%s,"stacks":{%s}}\n' "$target_desktop" "$stack_json"
}

managed_override_json=''
managed_override_error=''
selection_differs_from_saved=false
if ! managed_override_json="$(capture_probe managed_selection_override_json "$desktop_baseline" "$enabled_stacks" 3>&-)"; then
  managed_override_error="$managed_override_json"
  managed_override_json=''
  if [[ "$has_explicit_selection" == true ]]; then apply_repair=''; fi
elif [[ "$has_explicit_selection" == true ]]; then
  if [[ "$saved_desktop" != true && "$saved_desktop" != false ]]; then
    selection_differs_from_saved=true
  elif ! saved_stacks="$(capture_probe read_configured_stacks "$chezmoi_bin" "$repo_root" "$config_file" 3>&-)"; then
    selection_differs_from_saved=true
  elif ! saved_override_json="$(capture_probe managed_selection_override_json "$saved_desktop" "$saved_stacks" 3>&-)"; then
    selection_differs_from_saved=true
  elif [[ "$managed_override_json" != "$saved_override_json" ]]; then
    selection_differs_from_saved=true
  fi
  if [[ "$selection_differs_from_saved" == true ]]; then
    printf -v apply_repair '%s %q' "$apply_repair" "--override-data=$managed_override_json"
  fi
fi
go_executable=""
go_bin_dir=""
if [[ " $enabled_stacks " == *" go "* ]] \
  && go_executable="$(resolve_mise_go 3>&-)" && go_bin_dir="$(resolve_go_bin_dir "$go_executable" 3>&-)"; then
  PATH="$inherited_path"
  export_tool_path "$go_bin_dir" 3>&-
fi

# These installers resolve their tools through PATH, as the checker does.
printf -v repair_path 'PATH=%q' "$PATH"
printf -v mise_install_hook '%q' "$repo_root/.chezmoiscripts/run_onchange_after_30-install-mise.sh.tmpl"
mise_repair="(set -o pipefail; $chezmoi_repair_bin$chezmoi_target_args execute-template --file $mise_install_hook | bash)"
mise_bin="$(command -v mise || true)"
if [[ -n "$mise_bin" ]]; then
  if [[ "$mise_bin" != /* ]]; then mise_bin="$PWD/$mise_bin"; fi
  printf -v mise_tools_repair '(cd / && %q install)' "$mise_bin"
fi

ghostty_bin=""

managed_config_conflicts() {
  [[ -L "$1" || (-e "$1" && ! -f "$1") ]]
}

list_managed_files() (
  local override_json="$1" listing_state target
  local -a args listing_cmd targets=()

  # Hook 60 runs while apply holds the normal state lock.
  listing_state="$(mktemp -d)" || return 1
  trap 'rm -rf -- "$listing_state"' EXIT
  args=(--source="$repo_root" --destination="$HOME" --override-data="$override_json")
  if [[ -n "$config_file" ]]; then args+=(--config="$config_file"); fi
  listing_cmd=("$chezmoi_bin" "${args[@]}" --persistent-state="$listing_state/chezmoistate.boltdb")
  "${listing_cmd[@]}" managed --include=files --path-style=absolute --format= \
    >"$listing_state/paths" || return 1
  while IFS= read -r target; do
    [[ -n "$target" ]] || continue
    targets+=("$target")
  done <"$listing_state/paths"
  [[ ${targets[0]+set} ]] || return 0

  # managed includes targets rendered empty for removal. The target state
  # omits those entries but retains intentional empty files. Emit names only.
  # shellcheck disable=SC2016
  "${listing_cmd[@]}" dump --include=files --format=json "${targets[@]}" \
    | "$chezmoi_bin" "${args[@]}" --persistent-state="$listing_state/parser.boltdb" execute-template --with-stdin \
      '{{ range $path, $_ := mustFromJson .chezmoi.stdin }}{{ printf "%s\n" $path }}{{ end }}'
)

check_managed_files() {
  local listing relative target problem='' repair=''
  if [[ -z "$managed_override_json" ]]; then
    problem='Could not list managed files. Check the source and configuration.'
    log_error "$problem" "$managed_override_error"
    report_check managed.files error "$problem"
    errors=$((errors + 1))
    return 0
  fi
  if ! listing="$(capture_probe list_managed_files "$managed_override_json")"; then
    problem='Could not list managed files. Check the source and configuration.'
  elif [[ -z "$listing" ]]; then
    problem='No managed files found. Check the source and configuration.'
    repair="$apply_repair"
    record_repair "$apply_repair"
  fi
  if [[ -n "$problem" ]]; then
    log_error "$problem" "$listing"
    report_check managed.files error "$problem" "$repair"
    errors=$((errors + 1))
    return 0
  fi
  while IFS= read -r relative; do
    target="$HOME/$relative"
    if [[ -f "$target" && ! -L "$target" ]]; then
      log_ok "$relative"
      report_check managed.files ok "Managed file $relative: verified."
    else
      if [[ ! -e "$target" && ! -L "$target" ]]; then
        if [[ "$selection_differs_from_saved" == true ]]; then
          problem="Missing managed file '$relative'. Apply the selected baseline configuration with the reported command."
        else
          problem="Missing managed file '$relative'. Run chezmoi apply."
        fi
        log_error "$problem"
        report_check managed.files error "$problem" "$apply_repair"
        record_repair "$apply_repair"
      else
        problem="Managed file '$relative' is not a regular file. Move any conflicting entry aside before applying."
        log_error "$problem"
        report_check managed.files error "$problem"
      fi
      errors=$((errors + 1))
    fi
  done <<<"$listing"
}

# Every package declared in an apt manifest must be installed according to dpkg.
check_apt_packages() {
  local manifest="$1"
  local repair="$2"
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
      record_repair "$repair"
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

check_pacman_packages() {
  local manifest="$1" repair="$2" entries="" package=""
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
      record_repair "$repair"
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

# Homebrew validates a Brewfile natively; presence is checked, upgrades are not.
check_brewfile() {
  local brewfile="$1"
  local repair="$2"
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
    record_repair "$repair"
    log_detail "$output"
    errors=$((errors + 1))
  fi
}

# mise reports which tools its configuration declares but has not installed.
check_mise_toolchain() {
  local missing=""
  local tool=""
  local version=""
  local before="$errors"

  if [[ -z "$mise_bin" ]]; then
    log_missing "mise"
    record_repair "$mise_repair"
    report_check runtime.mise error 'mise toolchain: mise is unavailable.' "$mise_repair"
    errors=$((errors + 1))
    return 0
  fi
  log_ok "mise"
  if managed_config_conflicts "$XDG_CONFIG_HOME/mise/config.toml"; then
    log_error "Expected a regular file at '$XDG_CONFIG_HOME/mise/config.toml'. Move the conflicting entry aside."
    report_check runtime.mise error 'mise toolchain: move the conflicting mise config aside before applying.'
    errors=$((errors + 1))
    return 0
  fi
  check_path "$XDG_CONFIG_HOME/mise/config.toml" "mise config"
  if ((errors != before)); then
    report_check runtime.mise error 'mise toolchain: managed mise config is missing.' "$apply_repair"
    return 0
  fi

  # Only stdout contains the list of missing tools.
  if ! missing="$(cd / 2>&1 && capture_probe "$mise_bin" ls --current --missing --no-header)"; then
    log_warn "mise could not inspect the configured toolchain"
    [[ -z "$missing" ]] || log_detail "$missing"
    report_check runtime.mise error 'mise toolchain: could not inspect the configured toolchain.'
    errors=$((errors + 1))
    return 0
  fi

  if [[ -n "$missing" ]]; then
    while read -r tool version _; do
      if [[ -n "$tool" ]]; then
        log_missing "$tool" "$version"
      fi
    done <<<"$missing"
    record_repair "$mise_tools_repair"
    report_check runtime.mise error 'mise toolchain: configured tools are missing.' "$mise_tools_repair"
    errors=$((errors + 1))
    return 0
  fi

  log_ok "mise toolchain"
  report_check runtime.mise ok 'mise toolchain: verified.'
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
    record_repair "$desktop_packages_repair"
    errors=$((errors + 1))
    return 0
  fi

  log_ok "ghostty"
  local output
  if output="$("$executable" +validate-config 2>&1)"; then
    log_ok "ghostty config"
  else
    log_missing "ghostty config" "Could not load the managed configuration."
    record_repair "$apply_repair"
    [[ -z "$output" ]] || log_detail "$output"
    errors=$((errors + 1))
  fi
}

# macOS: the Homebrew cask installs one file per declared face in the user font directory.
check_desktop_font_macos() {
  local font_dir="$HOME/Library/Fonts"
  local postscript_name=""

  for postscript_name in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    if [[ ! -f "$font_dir/$postscript_name.ttf" ]]; then
      log_missing "$postscript_name.ttf"
      record_repair "$desktop_packages_repair"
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

  if ! entries="$(read_go_tool_manifest "$manifest")"; then
    errors=$((errors + 1))
    return 0
  fi
  [[ -n "$entries" ]] || return 0
  repair="$repair_path $(installer_command install-go-tools.sh "$manifest")"

  while IFS= read -r tool_spec; do
    name="$(go_tool_binary_name "$tool_spec")"
    if [[ -z "$name" ]]; then
      log_warn "Skipping invalid manifest entry: $tool_spec"
      errors=$((errors + 1))
      continue
    fi
    check_cmd "$name" "$go_bin_dir" "$repair" || continue
    expected_version="${tool_spec#*@}"
    expected_path="${tool_spec%%@*}"

    if ! build_info="$(read_go_tool_build_info "$go_executable" "$go_bin_dir/$name")"; then
      log_error "Go tool $name: could not read build info. Run \`$repair\` to reinstall it." "$build_info"
      record_repair "$repair"
      errors=$((errors + 1))
      continue
    fi
    if ! metadata="$(go_tool_build_metadata <<<"$build_info")"; then
      log_error "Go tool $name: could not read build info (expected one command path and one module version). Run \`$repair\` to reinstall it." "$build_info"
      record_repair "$repair"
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
    record_repair "$repair"
    errors=$((errors + 1))
  done <<<"$entries"
}

check_uv_tools() {
  local entries="$1" uv_bin="$2" uv_bin_dir="$3" repair="$4"
  local snapshot="" snapshot_status=0 tool_spec="" name="" installed="" expected="" problem=""

  [[ -n "$entries" ]] || return 0
  snapshot="$(capture_probe "$uv_bin" tool list)" || snapshot_status=$?
  if ((snapshot_status)); then
    log_error "could not list installed uv tools (exit $snapshot_status)." "$snapshot"
    errors=$((errors + 1))
  fi

  while IFS= read -r tool_spec; do
    name="$(uv_tool_binary_name "$tool_spec")"
    check_cmd "$name" "$uv_bin_dir" "$repair" || continue
    ((snapshot_status == 0)) || continue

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
    record_repair "$repair"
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
    record_repair "$mise_tools_repair"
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
      record_repair "$repair"
      errors=$((errors + 1))
    fi
  done <<<"$entries"
}

check_oh_my_zsh_plugins() {
  local manifest="$1"
  local zsh_custom_dir="$2"
  local repair="$3"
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

    check_path "$zsh_custom_dir/$plugin_path" "${plugin_path##*/}" "$repair"
  done <<<"$entries"
}

# System packages
before="$errors"
case "$package_manager" in
  pacman)
    check_packages=check_pacman_packages
    package_file=pacman-packages.txt
    package_installer=install-pacman-packages.sh
    ;;
  apt)
    check_packages=check_apt_packages
    package_file=apt-packages.txt
    package_installer=install-apt-packages.sh
    ;;
  brew)
    check_packages=check_brewfile
    package_file=Brewfile
    package_installer=install-brew-packages.sh
    ;;
  *)
    check_packages=""
    log_warn "Unsupported system package manager: $package_manager"
    errors=$((errors + 1))
    ;;
esac
if [[ -n "$check_packages" ]]; then
  system_package_manifest="$manifests_dir/system/$package_file"
  system_package_repair="$(installer_command "$package_installer" "$system_package_manifest")"
  "$check_packages" "$system_package_manifest" "$system_package_repair" 3>&-
  report_result system.packages "$before" 'System package manifest' "$system_package_repair"
else
  report_result system.packages "$before" 'System package manager'
fi

# Managed files and launcher
check_managed_files 3>&-
before="$errors"
omd_path="$HOME/.local/bin/omd"
omd_conflict=false
if [[ -L "$omd_path" || (-e "$omd_path" && ! -f "$omd_path") ]]; then
  log_error "Expected an executable regular file for omd launcher at '$omd_path'. Move any conflicting entry aside before applying."
  omd_conflict=true
  errors=$((errors + 1))
elif [[ ! -f "$omd_path" || ! -x "$omd_path" ]]; then
  log_error "Expected an executable omd launcher at '$omd_path'."
  record_repair "$apply_repair"
  errors=$((errors + 1))
else
  check_cmd omd "${omd_path%/*}" "$apply_repair" || true
fi
if [[ "$omd_conflict" == true ]]; then
  report_check managed.omd error 'Managed omd launcher: move the conflicting entry aside before applying.'
else
  report_result managed.omd "$before" 'Managed omd launcher' "$apply_repair"
fi
check_mise_toolchain 3>&-

# Ecosystem tools
before="$errors"
if [[ " $enabled_stacks " == *" go "* ]]; then
  if [[ -n "$go_bin_dir" ]]; then
    check_go_tools "$manifests_dir/ecosystem/go-tools.txt" "$go_executable" "$go_bin_dir" 3>&-
  else
    if [[ -z "$go_executable" && -n "$mise_bin" ]]; then
      record_repair "$mise_tools_repair"
    fi
    errors=$((errors + 1))
  fi
  report_result ecosystem.go "$before" 'Configured Go tools'
else
  report_check ecosystem.go skip 'The Go stack is disabled.'
fi
before="$errors"
uv_manifest="$manifests_dir/ecosystem/uv-tools.txt"
if ! uv_tools="$(read_uv_tool_requirements "$uv_manifest" "$enabled_stacks" 3>&-)"; then
  errors=$((errors + 1))
elif ! uv_bin="$(resolve_mise_uv 3>&-)"; then
  if [[ -n "$mise_bin" ]]; then record_repair "$mise_tools_repair"; fi
  errors=$((errors + 1))
else
  uv_bin_dir=""
  if ! uv_bin_dir="$(capture_probe "$uv_bin" tool dir --bin 3>&-)"; then
    log_warn "could not resolve the uv tool binary directory"
    [[ -z "$uv_bin_dir" ]] || log_detail "$uv_bin_dir"
    uv_bin_dir=""
    errors=$((errors + 1))
  fi
  uv_repair="$repair_path DOTFILES_FORCE_REINSTALL=1 $(installer_command install-uv-tools.sh \
    --config "$config_file" "$uv_manifest" "$enabled_stacks")"
  check_uv_tools "$uv_tools" "$uv_bin" "$uv_bin_dir" "$uv_repair" 3>&-
  check_uv_tool_envs "$uv_tools" "$uv_bin" "$uv_repair" 3>&-
fi
if [[ -z "${uv_tools:-}" && "$errors" == "$before" ]]; then
  report_check ecosystem.uv skip 'No uv tools are selected.'
else
  report_result ecosystem.uv "$before" 'Configured uv tools'
fi

if [[ " $enabled_stacks " == *" agents "* ]]; then
  errors_before_agents="$errors"
  agent_installer=install-agent-clis.sh
  # shellcheck source=bootstrap/scripts/install-agent-clis.sh
  source "$scripts_dir/$agent_installer" 3>&-
  agent_manifest="$manifests_dir/ecosystem/agent-clis.txt"
  agent_repair="$(installer_command "$agent_installer" "$agent_manifest" "$include_desktop")"
  if agent_rows="$(read_agent_manifest "$agent_manifest" 3>&-)"; then
    while IFS=$'\t' read -r agent_name _ _ agent_scope; do
      [[ -n "$agent_name" ]] || continue
      if ! agent_row_selected "$agent_name" "$agent_scope" "$include_desktop" 3>&-; then
        agent_decision="$(agent_row_decision "$agent_name" "$agent_scope" "$include_desktop" 3>&-)"
        if [[ "$agent_decision" == desktop-off ]]; then
          report_check agents.cli skip "Agent CLI $agent_name: desktop baseline is disabled."
        else
          report_check agents.cli skip "Agent CLI $agent_name: unsupported architecture ($agent_decision)."
        fi
        continue
      fi
      if ! agent_path="$(find_agent_cli "$agent_name" 3>&-)"; then
        log_missing "$agent_name"
        report_check agents.cli error "Agent CLI $agent_name: launcher is missing." "$agent_repair"
        record_repair "$agent_repair"
        errors=$((errors + 1))
      elif agent_version="$(capture_probe "$agent_path" --version </dev/null 3>&-)"; then
        log_ok "$agent_name" "$agent_version"
        report_check agents.cli ok "Agent CLI $agent_name: version probe passed."
      else
        agent_status=$?
        log_error "'$agent_path --version' failed with exit $agent_status. Repair that copy with its installer." "$agent_version"
        report_check agents.cli error "Agent CLI $agent_name: version probe failed. Repair the selected launcher."
        errors=$((errors + 1))
      fi
    done <<<"$agent_rows"
  else
    report_check agents.cli error 'Agent CLI inventory could not be read.'
    errors=$((errors + 1))
  fi
  if ((errors == errors_before_agents)); then
    log_info "Agent launchers verified (sign-in untested). Optional secrets overlay: $secrets_overlay_state."
  fi
else
  report_check agents.cli skip 'The agents stack is disabled.'
fi

# Shell assets
before="$errors"
oh_my_zsh_dir="$(oh_my_devenv_oh_my_zsh_dir 3>&-)"
zsh_manifest="$manifests_dir/shell/oh-my-zsh-plugins.txt"
zsh_repair="$(installer_command install-oh-my-zsh-assets.sh "$zsh_manifest")"
zsh_entrypoint="$oh_my_zsh_dir/oh-my-zsh.sh"
if [[ -e "$zsh_entrypoint" || (! -e "$oh_my_zsh_dir" && ! -L "$oh_my_zsh_dir") ]]; then
  check_path "$zsh_entrypoint" "oh-my-zsh" "$zsh_repair"
  check_oh_my_zsh_plugins "$zsh_manifest" "$oh_my_zsh_dir/custom" "$zsh_repair" 3>&-
  report_result shell.assets "$before" 'Oh My Zsh assets'
elif [[ -d "$oh_my_zsh_dir/.git" ]] && git -C "$oh_my_zsh_dir" cat-file -e HEAD:oh-my-zsh.sh 2>/dev/null 3>&-; then
  printf -v zsh_restore 'git -C %q checkout HEAD -- oh-my-zsh.sh' "$oh_my_zsh_dir"
  check_path "$zsh_entrypoint" "oh-my-zsh" "$zsh_restore"
  check_oh_my_zsh_plugins "$zsh_manifest" "$oh_my_zsh_dir/custom" "$zsh_repair" 3>&-
  report_result shell.assets "$before" 'Oh My Zsh assets'
else
  log_missing oh-my-zsh "$zsh_entrypoint is missing."
  zsh_conflict_repair="Move '$oh_my_zsh_dir' aside, then run \`$zsh_repair\`."
  log_next "$zsh_conflict_repair"
  errors=$((errors + 1))
  report_check shell.assets error "$zsh_conflict_repair"
fi
before="$errors"
completion_installer=install-shell-completions.sh
completion_manifest="$manifests_dir/shell/completions.txt"
if ! bash "$scripts_dir/$completion_installer" check "$platform" "$completion_manifest" "$enabled_stacks" 3>&-; then
  record_repair "$repair_path $(installer_command "$completion_installer" install "$platform" "$completion_manifest" "$enabled_stacks")"
  errors=$((errors + 1))
fi
report_result shell.completions "$before" 'Managed shell completions'

if [[ "$include_desktop" == true && -n "$check_packages" ]]; then
  # Desktop baseline
  font_manifest="$manifests_dir/desktop/maple-mono-nf-cn.env"
  desktop_font_manifest_load "$font_manifest" 3>&-
  desktop_package_manifest="$manifests_dir/desktop/$package_file"
  desktop_packages_repair="$(installer_command "$package_installer" "$desktop_package_manifest")"
  before="$errors"
  "$check_packages" "$desktop_package_manifest" "$desktop_packages_repair" 3>&-
  report_result desktop.packages "$before" 'Desktop package manifest' "$desktop_packages_repair"
  before="$errors"
  ghostty_bin="$(resolve_ghostty_bin || true)"
  if managed_config_conflicts "$XDG_CONFIG_HOME/ghostty/config.ghostty"; then
    log_error "Expected a regular file at '$XDG_CONFIG_HOME/ghostty/config.ghostty'. Move the conflicting entry aside."
    errors=$((errors + 1))
  else
    check_path "$XDG_CONFIG_HOME/ghostty/config.ghostty" "ghostty config file"
    check_ghostty_config "$ghostty_bin" 3>&-
  fi
  if [[ "$platform" == "darwin" ]]; then
    check_desktop_font_macos
  else
    font_repair="$(installer_command install-maple-mono-font.sh "$font_manifest")"
    check_desktop_font_fontconfig 3>&-
  fi
  report_result desktop.assets "$before" 'Ghostty configuration and desktop font'
else
  report_check desktop.packages skip 'Desktop package checks are disabled or unavailable.'
  report_check desktop.assets skip 'Desktop asset checks are disabled or unavailable.'
fi

core_tools=0
print_version_line() {
  local name="$1" output="" executable="$1" version=""
  case "$name" in
    chezmoi) executable="$chezmoi_bin" ;;
    ghostty) executable="$ghostty_bin" ;;
  esac
  if [[ -z "$executable" ]] || ! command -v "$executable" >/dev/null 2>&1; then
    report_check system.version skip "$name: executable is unavailable."
    return 0
  fi

  if output="$(capture_probe "$executable" --version)"; then
    case "$name" in
      chezmoi) version="$(awk 'NR==1 {gsub(/,/, "", $3); print $3}' <<<"$output")" ;;
      mise) version="$(awk 'NR==1 {print $1}' <<<"$output")" ;;
      ghostty) version="$(awk 'NR==1 {print $2}' <<<"$output")" ;;
    esac
    log_ok "$name" "${version:-installed}"
    report_check system.version ok "$name: version probe passed."
    core_tools=$((core_tools + 1))
  else
    log_missing "$name" "Version probe failed."
    report_check system.version error "$name: version probe failed."
    [[ -z "$output" ]] || log_detail "$output"
    if [[ "$name" == ghostty ]]; then record_repair "$desktop_packages_repair"; fi
    errors=$((errors + 1))
  fi
}

# mise prints one `<tool> <version>` line per tool in its current configuration.
print_mise_toolchain() {
  local listing="" tool="" version=""
  if ! command -v mise >/dev/null 2>&1; then
    report_check runtime.mise skip 'mise current: executable is unavailable.'
    return 0
  fi

  if ! listing="$(cd / 2>&1 && capture_probe mise current)"; then
    log_missing "mise toolchain" "Version probe failed."
    report_check runtime.mise error 'mise current: version probe failed.'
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
  report_check runtime.mise ok 'mise current: version probe passed.'
}

log_info "Core tools in this environment:"
print_version_line chezmoi 3>&-
if git_version="$(confirm_git_version 3>&-)"; then
  log_ok git "$git_version"
  report_check system.version ok 'git: version requirement verified.'
  core_tools=$((core_tools + 1))
else
  report_check system.version error 'git: version requirement failed. Install the required Git version.'
  errors=$((errors + 1))
fi
print_version_line mise 3>&-
print_mise_toolchain 3>&-
if [[ "$include_desktop" == true ]]; then
  print_version_line ghostty 3>&-
fi

log_phase_done
check_complete=true
if ((errors > 0)); then
  if ((errors == 1)); then
    log_summary_failed "Checks failed." "1 failed check"
  else
    log_summary_failed "Checks failed." "$errors failed checks"
  fi
  log_detail "$(diagnostic_hints)"
  print_repairs
  exit 1
fi
log_summary "All checks passed." "$core_tools core tools"
