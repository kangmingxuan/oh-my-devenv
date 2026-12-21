#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
set -euo pipefail
shopt -u nocasematch nocaseglob dotglob

usage() {
  if [[ $# -eq 0 ]]; then
    printf 'Usage: omd [--config <path>] <command>\n'
  fi
  case "${1:-}" in
    '' | help) printf '  omd --help | help [<command>]\n' ;;
  esac
  case "${1:-}" in
    '' | where) printf '  omd where\n' ;;
  esac
  case "${1:-}" in
    '' | update) printf '  omd update\n' ;;
  esac
  case "${1:-}" in
    '' | check) printf '  omd check [--format json]\n' ;;
  esac
  case "${1:-}" in
    '' | doctor) printf '  omd doctor\n' ;;
  esac
  case "${1:-}" in
    '' | overlay)
      printf '  omd overlay list\n  omd overlay init <id> [--name <stem>]\n'
      printf '  omd overlay import <dir|https-git-url> [--apply] [--commit <full-sha>]\n'
      ;;
  esac
  case "${1:-}" in
    '' | uninstall) printf '  omd uninstall [--confirm] [--no-backup]\n' ;;
  esac
  case "${1:-}" in
    '' | restore) printf '  omd restore [<timestamp>] [--apply]\n' ;;
  esac
}

usage_error() {
  printf '%s\n' "$1" >&2
  usage >&2
  exit 2
}

log_error() { printf '%s\n' "$@" >&2; }

fail() {
  log_error "$1"
  exit 1
}

omd_script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
repo_root="$(cd -- "$omd_script_dir/../.." && pwd -P)"
config=
config_args=()
case "${1:-}" in
  --config)
    [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || usage_error '--config requires a path.'
    config="$2"
    shift 2
    ;;
  --config=*)
    config="${1#*=}"
    [[ -n "$config" ]] || usage_error '--config requires a path.'
    shift
    ;;
esac
if [[ -n "$config" ]]; then config_args=(--config="$config"); fi

resolve_chezmoi() {
  chezmoi_bin="$(type -P -- "${CHEZMOI_EXECUTABLE:-chezmoi}")" || fail 'Put the chezmoi executable on PATH.'
  if [[ "$chezmoi_bin" != /* ]]; then chezmoi_bin="$PWD/$chezmoi_bin"; fi
}

read_script_environment() {
  local entry diagnostic_fd="${1:-2}"
  script_env=()
  # NUL framing preserves whitespace, quotes, empty values and embedded newlines.
  while IFS= read -r -d '' entry; do
    [[ -n "$entry" ]] || return 0
    script_env+=("$entry")
  done < <(
    exec 2>&"$diagnostic_fd"
    # shellcheck disable=SC2016
    "$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} dump-config --format=json \
      | "$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} execute-template --with-stdin \
        '{{ range $key, $value := (mustFromJson .chezmoi.stdin).scriptEnv }}{{ if contains "\x00" (printf "%s=%s" $key $value) }}{{ fail "NUL in scriptEnv" }}{{ end }}{{ printf "%s=%s%c" $key $value 0 }}{{ end }}' \
      && printf '\0'
  )
  return 1
}

load_backup_state_home() {
  local entry
  local -a script_env
  read_script_environment || return 1
  for entry in ${script_env[@]+"${script_env[@]}"}; do
    if [[ "$entry" == XDG_STATE_HOME=* ]]; then export XDG_STATE_HOME="${entry#*=}"; fi
  done
}

git_source() {
  git --no-optional-locks -C "$repo_root" "$@"
}

require_git_root() {
  local prefix
  prefix="$(git_source rev-parse --show-prefix 2>/dev/null)" && [[ -z "$prefix" ]]
}

show_location() {
  local location source_path config_path destination backup branch revision sha config_exists=false
  prepare_overlay_environment
  resolve_chezmoi
  location="$("$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} execute-template \
    '{{ .chezmoi.sourceDir }}{{ "\n" }}{{ .chezmoi.configFile }}{{ "\n" }}{{ .chezmoi.destDir }}')" || exit 1
  {
    IFS= read -r source_path
    IFS= read -r config_path
    IFS= read -r destination
  } <<<"$location" \
    || fail 'Could not read the source, config, and destination from chezmoi.'
  if [[ -f "$config_path" ]]; then config_exists=true; fi
  backup="$(
    load_backup_state_home || exit 1
    oh_my_devenv_first_run_backup_root
  )" || exit 1
  require_git_root || fail "Expected a Git checkout at '$repo_root'."
  branch="$(git_source symbolic-ref --quiet --short HEAD)" || branch=detached
  revision="$(git_source describe --always --dirty --match 'v[0-9]*')" || exit 1
  sha="$(git_source rev-parse --short HEAD)" || exit 1
  if [[ "$revision" != "$sha" ]]; then revision="$revision ($sha)"; fi
  printf 'source: %s\nconfig: %s\nconfig_exists: %s\ndestination: %s\nbackup_root: %s\nbranch: %s\nrevision: %s\n' \
    "$source_path" "$config_path" "$config_exists" "$destination" "$backup" "$branch" "$revision"
}

update_source() {
  local branch upstream status
  local release_docs="$repo_root/docs/02-reference.md#release-channels"

  require_git_root || fail "Expected a Git checkout at '$repo_root'. See $release_docs."
  status="$(git_source status --porcelain --untracked-files=no)" || exit 1
  [[ -z "$status" ]] || fail "Commit or set aside tracked changes in '$repo_root' before updating. See $release_docs."
  branch="$(git_source symbolic-ref --quiet --short HEAD)" \
    || fail "Switch '$repo_root' to a release channel branch before updating. See $release_docs."
  upstream="$(git_source rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" \
    || fail "Set the upstream for '$branch' in '$repo_root' before updating. See $release_docs."

  resolve_chezmoi
  printf 'Updating %s from %s\n' "$branch" "$upstream"
  exec "$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} --source="$repo_root" update
}

# Walk literal components from HOME. When creating, mkdir one level at a
# time so an existing symlink can never satisfy a directory check.
omd_home_parent() {
  local directory="$1" create="$2" operation="$3" protected="${4:-}" current="${HOME%/}" rest component
  [[ -n "$current" && "$directory/" == "$current/"* && -d "$current" && ! -L "$current" ]] \
    || {
      log_error "Expected a non-linked home directory at '$current'."; return 1
    }
  if [[ -n "$protected" && "$current" -ef "$protected" ]]; then
    log_error "Restore directory '$current' overlaps the first-run backup root."
    return 1
  fi
  [[ "$current" != "$directory" ]] || return 0
  rest="${directory#"$current/"}"
  while [[ -n "$rest" ]]; do
    component="${rest%%/*}"
    case "$component" in
      '' | . | ..)
        log_error "Unsafe $operation directory '$directory'."; return 1
        ;;
    esac
    current="$current/$component"
    if [[ -L "$current" || (-e "$current" && ! -d "$current") ]]; then
      log_error "Expected a non-linked directory at '$current'."
      return 1
    fi
    if [[ -n "$protected" && "$current" -ef "$protected" ]]; then
      log_error "Restore directory '$current' overlaps the first-run backup root."
      return 1
    fi
    if [[ ! -d "$current" && "$create" == true ]]; then
      (
        umask 077
        mkdir -- "$current"
      ) || return 1
      if [[ -L "$current" || ! -d "$current" ]]; then
        log_error "Expected a non-linked directory at '$current'."
        return 1
      fi
    fi
    if [[ -d "$current" && ! -x "$current" ]]; then
      log_error "Cannot access $operation directory '$current'."
      return 1
    fi
    [[ "$rest" == */* ]] || break
    rest="${rest#*/}"
  done
}

overlay_file_safe() {
  local path="$1" id="$2" sensitivity="$3" mode
  [[ -f "$path" && -r "$path" ]] || return 1
  if [[ -L "$path" ]]; then local_overlay_allows_symlink "$id" "$sensitivity" || return 1; fi
  [[ "$sensitivity" == secret ]] || return 0
  mode="$(oh_my_devenv_regular_file_mode "$path")" || return 1
  [[ "$mode" == "$(oh_my_devenv_required_secret_mode)" ]]
}

overlay_state() {
  local id="$1" target="$2" match="$3" sensitivity="$4" candidate parent="${2%/*}" count=0
  if ! omd_home_parent "$parent" false overlay 2>/dev/null; then
    printf 'unsafe\n'
  elif [[ "$match" == exact ]]; then
    if [[ ! -e "$target" && ! -L "$target" ]]; then
      printf 'absent\n'
    elif overlay_file_safe "$target" "$id" "$sensitivity"; then
      printf 'present\n'
    else
      printf 'unsafe\n'
    fi
  elif [[ -d "$parent" && ! -r "$parent" ]]; then
    printf 'unsafe\n'
  else
    for candidate in "$parent"/* "$parent"/.[!.]* "$parent"/..?*; do
      # Only the final component of the inventory location is a pattern.
      # shellcheck disable=SC2053
      [[ "${candidate##*/}" == ${target##*/} ]] || continue
      [[ -e "$candidate" || -L "$candidate" ]] || continue
      if ! overlay_file_safe "$candidate" "$id" "$sensitivity"; then
        printf 'unsafe\n'
        return 0
      fi
      count=$((count + 1))
    done
    if ((count)); then printf '%s active\n' "$count"; else printf 'absent\n'; fi
  fi
}

prepare_overlay_environment() {
  # The bootstrap context probes resolve XDG paths in separate subshells.
  # shellcheck disable=SC2031
  local config_home_set="${XDG_CONFIG_HOME+x}" config_home="${XDG_CONFIG_HOME-}"
  if [[ "$config_home_set" == x && "$config_home" != "$HOME/.config" ]]; then
    fail "Unsupported XDG_CONFIG_HOME='$config_home'. Unset it or set it to '$HOME/.config'."
  fi
  # Keep overlay commands available when bootstrap.env needs repair.
  # shellcheck source=../../dot_local/share/oh-my-devenv/xdg.sh
  source "$repo_root/dot_local/share/oh-my-devenv/xdg.sh"
  oh_my_devenv_setup_xdg_config_home
  [[ ! -L "$repo_root/bootstrap/manifests/local-overlays.tsv" ]] \
    || fail "Expected a regular inventory in '$repo_root/bootstrap/manifests/local-overlays.tsv'."
}

read_overlay_counterparts() {
  local LC_ALL=C manifest="$repo_root/bootstrap/manifests/local-overlay-counterparts.tsv"
  local id example location match platform sensitivity unix_ids=' ' windows_ids=' '
  local content='' row unix_id windows_id seen=$'\n' line=0
  local pattern=$'^[a-z][a-z0-9_]*\t[a-z][a-z0-9_]*$'
  [[ -f "$manifest" && ! -L "$manifest" && -r "$manifest" ]] || fail "Expected a readable regular file at '$manifest'."
  while IFS=$'\t' read -r id example location match platform sensitivity; do
    case "$platform" in
      unix) unix_ids+="$id " ;;
      windows) windows_ids+="$id " ;;
    esac
  done <<<"$1"
  if IFS= read -r -d '' content <"$manifest"; then fail "Unexpected NUL byte in '$manifest'."; fi
  while IFS= read -r row; do
    line=$((line + 1))
    if [[ "$line" == 1 ]]; then
      [[ "$row" == $'unix_id\twindows_id' ]] || fail "Invalid overlay counterpart header in '$manifest'."
      continue
    fi
    unix_id="${row%%$'\t'*}"
    windows_id="${row#*$'\t'}"
    if [[ ! "$row" =~ $pattern ]] || [[ "$unix_ids" != *" $unix_id "* || "$windows_ids" != *" $windows_id "*
      || "$seen" == *$'\n'"$row"$'\n'* ]]; then
      fail "$manifest:$line: expected a unique Unix and Windows overlay pair."
    fi
    seen+="$row"$'\n'
  done <<<"${content%$'\n'}"
  ((line > 1)) || fail "Missing overlay counterpart pairs in '$manifest'."
  printf '%s' "${seen#$'\n'}"
}

overlay_counterpart_hint() {
  local unix_id windows_id choices=''
  while IFS=$'\t' read -r unix_id windows_id; do
    if [[ "$windows_id" == "$1" ]]; then choices="${choices:+$choices, }$unix_id"; fi
  done <<<"$2"
  if [[ -n "$choices" ]]; then printf ' Try %s.' "$choices"; fi
}

list_overlays() {
  local id example location match platform sensitivity target state hint pairs
  pairs="$(read_overlay_counterparts "$1")" || exit 1
  printf 'id\tplatform\tmatch\ttarget\texample\tstate\n'
  while IFS=$'\t' read -r id example location match platform sensitivity; do
    target="$(local_overlay_expand "$location" exact)" || exit 1
    if local_overlay_platform_matches "$platform" unix; then
      state="$(overlay_state "$id" "$target" "$match" "$sensitivity")" || exit 1
    else
      hint="$(overlay_counterpart_hint "$id" "$pairs")"
      state="unavailable ($platform)${hint:+.$hint}"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$platform" "$match" "$target" "$example" "$state"
  done <<<"$1"
}

overlay_is_standard_git_hook() {
  [[ "$1" == git_hooks && "$2" == standard ]]
}

overlay_file_mode() {
  if overlay_is_standard_git_hook "$1" "$2"; then
    printf '0755\n'
  elif [[ "$2" == secret ]]; then
    oh_my_devenv_required_secret_mode
  else
    printf '0600\n'
  fi
}

init_overlay() {
  local LC_ALL=C
  local wanted="$1" name="$2" row id example location match platform sensitivity selected='' valid_ids=''
  local target pattern suffix source_file parent placeholder_lines mode pairs
  pairs="$(read_overlay_counterparts "$3")" || exit 1
  while IFS= read -r row; do
    IFS=$'\t' read -r id example location match platform sensitivity <<<"$row"
    if local_overlay_platform_matches "$platform" unix; then valid_ids="${valid_ids:+$valid_ids, }$id"; fi
    if [[ "$id" == "$wanted" ]]; then selected="$row"; fi
  done <<<"$3"
  [[ -n "$selected" ]] || usage_error "Unknown overlay '$wanted'. Unix IDs: $valid_ids"
  IFS=$'\t' read -r id example location match platform sensitivity <<<"$selected"
  local_overlay_platform_matches "$platform" unix || usage_error "Overlay '$id' is unavailable on Unix ($platform only).$(overlay_counterpart_hint "$id" "$pairs")"
  target="$(local_overlay_expand "$location" exact)" || exit 1
  if [[ "$match" == exact ]]; then
    [[ -z "$name" ]] || usage_error "Overlay '$id' does not accept --name."
  else
    [[ -n "$name" ]] || usage_error "Overlay '$id' requires --name <stem>."
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$name" != *..* && "$name" != *. ]] \
      || usage_error "Invalid overlay name '$name'."
    pattern="${target##*/}"
    suffix="${pattern#\*}"
    [[ "$pattern" == '*' || ("$pattern" == '*.'* && "$suffix" =~ ^\.[A-Za-z0-9._-]+$) ]] \
      || fail "Unsupported overlay pattern '$pattern'."
    if [[ "$name" != *"$suffix" ]]; then name="$name$suffix"; fi
    target="${target%/*}/$name"
  fi

  [[ "$example" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.example$ ]] || fail "Unsafe overlay example '$example'."
  source_file="$repo_root/docs/local-overlay-examples/$example"
  [[ -f "$source_file" && ! -L "$source_file" && -r "$source_file" ]] \
    || fail "Expected a readable, non-linked example at '$source_file'."
  parent="${target%/*}"
  case "${target##*/}" in
    '' | . | ..) fail "Unsafe overlay target '$target'." ;;
  esac
  omd_home_parent "$parent" false overlay || exit 1
  [[ ! -e "$target" && ! -L "$target" ]] || fail "Overlay already exists at '$target'. Move it aside or merge the example manually."
  omd_home_parent "$parent" true overlay || exit 1
  omd_home_parent "$parent" false overlay || exit 1
  [[ -d "$parent" ]] || fail "Overlay directory disappeared: '$parent'."
  [[ ! -e "$target" && ! -L "$target" ]] || fail "Overlay appeared at '$target' during initialization."
  mode="$(overlay_file_mode "$id" "$sensitivity")" || exit 1
  (
    umask 077
    set -C
    cat <"$source_file" >"$target"
  ) || fail "Could not create overlay '$target' exclusively."
  if [[ "$mode" != 0600 && "$mode" != 600 ]]; then
    omd_home_parent "$parent" false overlay || exit 1
    if overlay_is_standard_git_hook "$id" "$sensitivity"; then
      [[ -f "$target" && ! -L "$target" ]] || fail "Expected a non-linked hook file at '$target'."
    else
      [[ -f "$target" && ! -L "$target" ]] || fail "Expected a non-linked overlay file at '$target'."
    fi
    chmod "$mode" "$target" || exit 1
  fi
  printf 'Created %s\n' "$target"
  if overlay_is_standard_git_hook "$id" "$sensitivity"; then
    printf '[next] Review the hook and register it with the managed Git dispatcher. See docs/local-overlay-examples/README.md.\n'
  fi
  if placeholder_lines="$(local_overlay_placeholder_line_numbers "$source_file")" && [[ -n "$placeholder_lines" ]]; then
    printf '[next] Edit the placeholders in this overlay before running omd check.\n'
  fi
}

run_uninstall() {
  local confirm=false no_backup=false arg explicit_context default_context
  local -a flags=()
  for arg in "$@"; do
    case "$arg" in
      --confirm)
        [[ "$confirm" == false ]] || usage_error "Duplicate flag '$arg'."
        confirm=true
        ;;
      --no-backup)
        [[ "$no_backup" == false ]] || usage_error "Duplicate flag '$arg'."
        no_backup=true
        ;;
      *) usage_error "Unknown uninstall argument '$arg'." ;;
    esac
    flags+=("$arg")
  done
  if [[ "$no_backup" == true && "$confirm" == false ]]; then usage_error '--no-backup requires --confirm.'; fi

  resolve_chezmoi
  local context='{{ printf "%q %q %t" .chezmoi.configFile .chezmoi.destDir (eq .chezmoi.destDir .chezmoi.homeDir) }}'
  explicit_context="$("$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} --source="$repo_root" execute-template "$context")" || exit 1
  default_context="$(
    # Match the tool resolution and configuration inside uninstall.sh.
    # shellcheck source=common.sh
    source "$omd_script_dir/common.sh" >&2 || exit 1
    [[ "${HOME%/}" == "$invocation_home" && "$(command -v chezmoi)" -ef "$chezmoi_bin" ]] \
      || fail 'Uninstall uses the default chezmoi executable and HOME. Correct PATH and retry.'
    chezmoi --source="$repo_root" execute-template "$context"
  )" || exit 1
  [[ "$explicit_context" == "$default_context" ]] \
    || fail 'Uninstall requires the default chezmoi config and destination. Preview again with the default config.'
  # The wrapped uninstaller removes bootstrap-owned assets under HOME too.
  [[ "$default_context" == *" true" ]] || fail 'Uninstall requires the chezmoi destination to be HOME.'

  load_backup_state_home || exit 1
  exec bash "$omd_script_dir/uninstall.sh" ${flags[@]+"${flags[@]}"}
}

publish_omd_file() (
  local backup="$1" target="$2" mode="$3" backup_root="$4" operation="$5" parent="${2%/*}" stage staged
  omd_home_parent "$parent" true "$operation" "$backup_root" || return 1
  cd -P -- "$parent" || return 1
  omd_home_parent "$parent" false "$operation" "$backup_root" || return 1
  [[ . -ef "$parent" && -f "$backup" && ! -L "$backup" ]] || return 1
  # Pin the working directory and publish the complete file with one link.
  # Passing "." makes ln use the staged file's basename even if a directory
  # appears at the target path.
  stage="$(mktemp -d ".omd-$operation.XXXXXXXX")" || return 1
  staged="$stage/${target##*/}"
  trap 'rm -f -- "$staged"; rmdir -- "$stage"' EXIT
  (
    umask 077
    set -C
    cat <"$backup" >"$staged"
  ) || return 1
  chmod "$mode" "$staged" || return 1
  omd_home_parent "$parent" false "$operation" "$backup_root" || return 1
  [[ . -ef "$parent" ]] || return 1
  ln -- "$staged" .
)

check_restore_plan_path() {
  local target="$1" prefix="$1" previous
  # Use the same case-folded comparison as the overlay check. A snapshot and
  # its destination can have different filename case rules.
  shopt -s nocasematch
  for previous in ${targets[@]+"${targets[@]}"}; do
    [[ "$previous" != "$target" ]] || fail "Duplicate snapshot target '$target'."
  done
  for previous in ${required_directories[@]+"${required_directories[@]}"}; do
    [[ "$previous" != "$target" ]] || fail "Snapshot target '$target' is also a required directory."
  done
  while [[ "$prefix" != "$HOME" ]]; do
    if local_overlay_matches_path "$prefix"; then
      fail "Snapshot target '$target' overlaps a user-owned overlay at '$prefix'."
    fi
    prefix="${prefix%/*}"
    [[ "$prefix" != "$HOME" ]] || break
    for previous in ${targets[@]+"${targets[@]}"}; do
      [[ "$previous" != "$prefix" ]] || fail "Snapshot target '$prefix' is also a required directory."
    done
    required_directories+=("$prefix")
  done
  shopt -u nocasematch
}

normalize_restore_path() {
  # Keep links visible to the parent checks. The caller rejects '..' in the backup root.
  local path="$1/" double_slash='//' dot_segment='/./'
  while [[ "$path" == *"$double_slash"* || "$path" == *"$dot_segment"* ]]; do
    path="${path//$double_slash//}"
    path="${path//$dot_segment//}"
  done
  printf '%s\n' "${path%/}"
}

run_restore() {
  local LC_ALL=C
  local stamp='' apply=false arg configured home backup_root snapshot candidate file target parent mode
  local stamp_pattern='^[0-9]{8}T[0-9]{6}Z$'
  local total=0 count restored=0 unchanged=0 conflict=0 complete=false state comparison
  local -a snapshots=() sources=() targets=() actions=() modes=() required_directories=()
  export LC_ALL
  if [[ $# -eq 1 && ("$1" == -h || "$1" == --help) ]]; then
    usage restore; return
  fi
  for arg in "$@"; do
    if [[ "$arg" == --apply ]]; then
      [[ "$apply" == false ]] || usage_error "Duplicate flag '$arg'."
      apply=true
    elif [[ -z "$stamp" && "$arg" =~ $stamp_pattern ]]; then
      stamp="$arg"
    else
      usage_error "Invalid restore argument '$arg'. Use a timestamp in YYYYMMDDTHHMMSSZ format."
    fi
  done

  prepare_overlay_environment
  home="$(normalize_restore_path "$HOME")"
  [[ "$home" == /* && -d "$home" && ! -L "$home" ]] || fail "Expected a non-linked home directory at '$home'."
  resolve_chezmoi
  if [[ -n "$config" ]]; then
    configured="$("$chezmoi_bin" "--config=$config" --source="$repo_root" execute-template \
      '{{ .chezmoi.destDir }}')" || exit 1
    [[ "$configured" == /* && -d "$configured" && "$configured" -ef "$home" ]] \
      || fail "Chezmoi destination '$configured' differs from HOME '$home'."
  fi
  backup_root="$(
    load_backup_state_home || exit 1
    oh_my_devenv_first_run_backup_root
  )" || exit 1
  if [[ "$backup_root" != /* || "/$backup_root/" == */../* ]]; then
    fail "Unsupported XDG_STATE_HOME for backup root '$backup_root'. Use an absolute path without '..' segments."
  fi
  local unsafe_parent physical_home
  backup_root="$(normalize_restore_path "$backup_root")"
  physical_home="$(cd -P -- "$HOME" 2>/dev/null && pwd -P)" || fail "Cannot resolve HOME '$HOME'."
  if unsafe_parent="$(HOME="$home" local_overlay_first_unsafe_parent "$backup_root")" \
    || { [[ "$physical_home" != "$home" ]] && unsafe_parent="$(HOME="$physical_home" local_overlay_first_unsafe_parent "$backup_root")"; }; then
    fail "Unsafe backup directory '$unsafe_parent'. Move it aside before retrying."
  fi
  [[ ! -L "$backup_root" ]] || fail "First-run backup root is a link: '$backup_root'."
  if [[ -e "$backup_root" ]]; then
    [[ -d "$backup_root" && -r "$backup_root" && -x "$backup_root" ]] \
      || fail "Expected a readable first-run backup directory at '$backup_root'."
    backup_root="$(cd -P -- "$backup_root" && pwd -P)" || exit 1
    if [[ -n "$stamp" ]]; then
      snapshots=("$backup_root/$stamp")
    else
      for candidate in "$backup_root"/*; do
        [[ "${candidate##*/}" =~ $stamp_pattern ]] || continue
        snapshots+=("$candidate")
      done
    fi
  fi
  if [[ ${#snapshots[@]} -eq 0 ]]; then
    printf 'No first-run backups found at %q.\n' "$backup_root"
    [[ "$apply" == false && -z "$stamp" ]] || exit 1
    return
  fi
  for candidate in "${snapshots[@]}"; do
    [[ -d "$candidate" && ! -L "$candidate" && -r "$candidate" && -x "$candidate" ]] \
      || fail "Expected a readable, non-linked snapshot directory at '$candidate'."
  done
  if [[ ${#snapshots[@]} -gt 1 ]]; then
    for candidate in "${snapshots[@]}"; do
      count="$(find -P "$candidate" -type f -print0 | tr -cd '\000' | wc -c)" || exit 1
      printf '%s (%d files)\n' "${candidate##*/}" "$count"
    done
    printf 'Pass an explicit timestamp to select a first-run backup.\n'
    [[ "$apply" == false ]] || exit 2
    return
  fi

  snapshot="${snapshots[0]}"
  # Use the physical HOME for targets and overlay matching. The original
  # spelling is also accepted when the only aliases are above HOME.
  HOME="$physical_home"
  unset XDG_CONFIG_HOME
  oh_my_devenv_setup_xdg_config_home
  local_overlay_load || exit 1

  # Pass 1. A NUL sentinel distinguishes a completed traversal from a find
  # error. No target is changed until every entry has been checked.
  while IFS= read -r -d '' file; do
    if [[ -z "$file" ]]; then
      complete=true; break
    fi
    [[ ! -L "$file" && -r "$file" ]] || fail "Unsafe or unreadable snapshot entry '$file'."
    if [[ -d "$file" && -x "$file" ]]; then continue; fi
    [[ -f "$file" ]] || fail "Expected a regular snapshot file at '$file'."
    target="${file#"$snapshot"}"
    if [[ "$target" == "$home/"* ]]; then target="$HOME/${target#"$home/"}"; fi
    [[ "$target" == "$HOME/"* ]] || fail "Snapshot target is outside HOME: '$target'."
    [[ "$target" != "$backup_root" && "$target" != "$backup_root/"*
      && (-L "$target" || ! "$target" -ef "$backup_root") ]] \
      || fail "Snapshot target overlaps the first-run backup root: '$target'."
    parent="${target%/*}"
    omd_home_parent "$parent" false restore "$backup_root" || exit 1
    check_restore_plan_path "$target"

    mode=''
    if [[ -L "$target" || (-e "$target" && ! -f "$target") ]]; then
      state=conflict
    elif [[ -f "$target" ]]; then
      comparison=0
      cmp -s -- "$file" "$target" || comparison=$?
      case "$comparison" in
        0) state=unchanged ;;
        1) state=conflict ;;
        *) fail "Could not compare '$target' with the backup." ;;
      esac
    else
      state=restore
      mode="$(oh_my_devenv_regular_file_mode "$file")" || fail "Could not determine safe permissions for '$file'."
      [[ "$mode" =~ ^[0-7]{1,4}$ ]] || fail "Could not determine safe permissions for '$file'."
      mode="$(printf '%03o' "$((8#$mode & 0777))")"
    fi
    sources+=("$file")
    targets+=("$target")
    modes+=("$mode")
    actions+=("$state")
    total=$((total + 1))
  done < <(find -P "$snapshot" -mindepth 1 -print0 && printf '\0')
  [[ "$complete" == true ]] || fail "Could not read all of snapshot '$snapshot'."
  ((total)) || fail "No regular files in snapshot '$snapshot'."

  # Pass 2. A concurrent creation cannot authorize replacing an existing file.
  local index restore_count=0
  printf 'Snapshot %s\n' "${snapshot##*/}"
  for ((index = 0; index < total; index++)); do
    target="${targets[index]}"
    state="${actions[index]}"
    case "$state" in
      restore)
        restore_count=$((restore_count + 1))
        if [[ "$apply" == true ]]; then
          publish_omd_file "${sources[index]}" "$target" "${modes[index]}" "$backup_root" restore \
            || fail "Could not restore '$target' exclusively. Review the error and preview again."
          restored=$((restored + 1))
          state=restored
        fi
        ;;
      unchanged) unchanged=$((unchanged + 1)) ;;
      conflict) conflict=$((conflict + 1)) ;;
    esac
    printf '  %s %q\n' "$state" "$target"
  done
  if [[ "$apply" == true ]]; then
    printf 'Summary: restored=%s unchanged=%s conflict=%s\n' "$restored" "$unchanged" "$conflict"
    ((conflict == 0))
  else
    printf 'Summary: restore=%s unchanged=%s conflict=%s\n' "$restore_count" "$unchanged" "$conflict"
    printf 'After review, run: bash %q' "$omd_script_dir/omd.sh"
    if [[ -n "$config" ]]; then printf ' --config %q' "$config"; fi
    printf ' restore %s --apply\n' "${snapshot##*/}"
  fi
}

case "${1:-}" in
  -h | --help)
    [[ $# -eq 1 ]] || usage_error 'Unexpected arguments after help.'
    usage
    ;;
  help)
    [[ $# -le 2 ]] || usage_error 'Expected at most one help topic.'
    if [[ $# -eq 1 ]]; then
      usage
    else
      case "$2" in
        help | where | update | check | doctor | overlay | uninstall | restore) usage "$2" ;;
        *) usage_error "Unknown help topic '$2'." ;;
      esac
    fi
    ;;
  where)
    [[ $# -eq 1 ]] || usage_error 'where takes no arguments.'
    show_location
    ;;
  update)
    [[ $# -eq 1 ]] || usage_error 'update takes no arguments.'
    update_source
    ;;
  doctor)
    [[ $# -eq 1 ]] || usage_error 'doctor takes no arguments.'
    skill="$repo_root/.agents/skills/devenv-doctor/SKILL.md"
    [[ -f "$skill" && ! -L "$skill" ]] || fail "Expected a regular skill file at '$skill'."
    cat "$skill" || exit 1
    ;;
  check)
    shift
    if [[ $# -ne 0 && ($# -ne 2 || "$1" != --format || "$2" != json) ]]; then
      usage_error 'Expected check [--format json].'
    fi
    # Use the checker's tool lookup without changing its inherited PATH.
    chezmoi_bin="$(
      # shellcheck source=../../dot_local/share/oh-my-devenv/xdg.sh
      source "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" || exit 1
      XDG_DATA_HOME="$(oh_my_devenv_resolve_xdg_data_home quiet)" || exit 1
      # Keep the lookup Path local to this command.
      # shellcheck disable=SC2031
      PATH="$(oh_my_devenv_managed_tool_path):$PATH" resolve_chezmoi
      printf '%s\n' "$chezmoi_bin"
    )" || exit 1
    probe_diagnostic_fd=2
    probe_stderr=''
    if [[ $# -ne 0 ]]; then
      # Chezmoi can emit configuration notices on successful lookups.
      probe_stderr="$(mktemp)" || fail 'Could not capture chezmoi setup diagnostics.'
      trap 'rm -f -- "$probe_stderr"' EXIT
      exec 3>"$probe_stderr"
      probe_diagnostic_fd=3
    fi
    read_script_environment "$probe_diagnostic_fd" || {
      [[ ! -s "$probe_stderr" ]] || cat -- "$probe_stderr" >&2
      fail 'Could not read the chezmoi script environment.'
    }
    if [[ -n "$probe_stderr" ]]; then exec 3>"$probe_stderr"; fi
    config_path="$("$chezmoi_bin" ${config_args[@]+"${config_args[@]}"} execute-template '{{ .chezmoi.configFile }}' 2>&"$probe_diagnostic_fd")" || {
      [[ ! -s "$probe_stderr" ]] || cat -- "$probe_stderr" >&2
      fail 'Could not resolve the chezmoi configuration.'
    }
    checker="$omd_script_dir/check.sh"
    if [[ $# -eq 0 ]]; then
      exec env -- "CHEZMOI_EXECUTABLE=$chezmoi_bin" ${script_env[@]+"${script_env[@]}"} "$BASH" "$checker" "$config_path"
    fi
    exec 3>&-
    rm -f -- "$probe_stderr"
    trap - EXIT
    check_exit=0
    env -- "CHEZMOI_EXECUTABLE=$chezmoi_bin" ${script_env[@]+"${script_env[@]}"} \
      "$BASH" "$checker" "$@" "$config_path" || check_exit=$?
    case "$check_exit" in
      126 | 127) fail 'Could not launch the environment checker.' ;;
      *) exit "$check_exit" ;;
    esac
    ;;
  overlay)
    # Keep the inventory array in script scope on Bash 3.2.
    # shellcheck source=local-overlays.sh
    source "$omd_script_dir/local-overlays.sh"
    case "${2:-}" in
      list)
        [[ $# -eq 2 ]] || usage_error 'overlay list takes no arguments.'
        prepare_overlay_environment
        inventory="$(local_overlay_inventory)" || exit 1
        list_overlays "$inventory"
        ;;
      init)
        if [[ $# -ne 3 && ($# -ne 5 || "$4" != --name || -z "$5") ]]; then
          usage_error 'Expected overlay init <id> [--name <stem>].'
        fi
        [[ -n "$3" && "$3" != -* ]] || usage_error 'overlay init requires an ID.'
        prepare_overlay_environment
        inventory="$(local_overlay_inventory)" || exit 1
        init_overlay "$3" "${5:-}" "$inventory"
        ;;
      import)
        shift 2
        # shellcheck source=overlay-import.sh
        source "$omd_script_dir/overlay-import.sh"
        import_overlays "$@"
        ;;
      *) usage_error 'Expected overlay list, init, or import.' ;;
    esac
    ;;
  uninstall)
    shift
    invocation_home="${HOME%/}"
    run_uninstall "$@"
    ;;
  restore)
    shift
    # shellcheck source=local-overlays.sh
    source "$omd_script_dir/local-overlays.sh"
    run_restore "$@"
    ;;
  '') usage_error 'A command is required.' ;;
  *) usage_error "Unknown command '$1'." ;;
esac
