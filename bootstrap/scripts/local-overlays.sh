# shellcheck shell=bash

declare -a OH_MY_DEVENV_LOCAL_OVERLAY_ROWS=()
OH_MY_DEVENV_LOCAL_OVERLAY_MANIFEST=""

local_overlay_allows_symlink() {
  [[ "$2" == standard && "$1" != bootstrap_env ]]
}

# Check parents under HOME in order so no probe descends through an unsafe entry.
local_overlay_first_unsafe_parent() {
  local path="$1" home_root="${HOME%/}" parent="" remaining=""

  remaining="${path#"$home_root/"}"
  [[ "$remaining" != "$path" ]] || return 1
  parent="${home_root:-/}"
  while :; do
    if [[ -L "$parent" ]]; then
      printf '%s\n' "$parent"
      return 0
    fi
    [[ -e "$parent" ]] || return 1
    if [[ ! -d "$parent" || ! -x "$parent" ]]; then
      printf '%s\n' "$parent"
      return 0
    fi
    [[ "$remaining" == */* ]] || return 1
    parent="${parent%/}/${remaining%%/*}"
    remaining="${remaining#*/}"
  done
}

local_overlay_placeholder_line_numbers() {
  LC_ALL=C awk '
    !/^[[:space:]]*[#;]/ && /<[a-z][a-z0-9-][a-z0-9-][a-z0-9-]*>/ { print NR }
  ' "$1"
}

local_overlay_manifest_path() {
  local script_dir=""

  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  printf '%s/../manifests/local-overlays.tsv\n' "$script_dir"
}

local_overlay_load() {
  local manifest="${1:-$(local_overlay_manifest_path)}"
  local inventory=""
  local row=""
  local -a rows=()

  if [[ "$OH_MY_DEVENV_LOCAL_OVERLAY_MANIFEST" == "$manifest" ]]; then
    return 0
  fi

  if [[ ! -f "$manifest" ]]; then
    log_error "local overlay inventory not found: $manifest"
    return 1
  fi

  # The incoming PATH may omit the system directories.
  # shellcheck disable=SC2016
  if ! inventory="$(command -p awk -F '\t' '
    /^#/ || /^[[:space:]]*$/ { next }
    {
      rows++
      id = $1
      example = $2
      location = $3
      match_type = $4
    }
    NF != 6 {
      printf "invalid local overlay inventory row %d: expected 6 fields, got %d\n", NR, NF
      invalid = 1
      next
    }
    id !~ /^[a-z][a-z0-9_]*$/ {
      printf "invalid local overlay id on row %d: %s\n", NR, id
      invalid = 1
    }
    example !~ /\.example$/ {
      printf "invalid local overlay example on row %d: %s\n", NR, example
      invalid = 1
    }
    location !~ /^\$(HOME|XDG_CONFIG_HOME)\// {
      printf "invalid local overlay location on row %d: %s\n", NR, location
      invalid = 1
    }
    match_type != "exact" && match_type != "glob" {
      printf "invalid local overlay match type on row %d: %s\n", NR, match_type
      invalid = 1
    }
    $5 !~ /^(unix|windows|both)$/ {
      printf "invalid local overlay platform on row %d: %s\n", NR, $5
      invalid = 1
    }
    $6 !~ /^(standard|secret)$/ {
      printf "invalid local overlay sensitivity on row %d: %s\n", NR, $6
      invalid = 1
    }
    {
      has_glob = index(location, "*") || index(location, "?") || index(location, "[")
      if (match_type == "exact" && has_glob) {
        printf "exact local overlay contains a glob on row %d: %s\n", NR, location
        invalid = 1
      }
      if (match_type == "glob" && !has_glob) {
        printf "glob local overlay has no pattern on row %d: %s\n", NR, location
        invalid = 1
      }
    }
    {
      if (seen_id[id]++) {
        printf "duplicate local overlay id on row %d: %s\n", NR, id
        invalid = 1
      }
      if (seen_example[example]++) {
        printf "duplicate local overlay example on row %d: %s\n", NR, example
        invalid = 1
      }
      if (seen_location[location]++) {
        printf "duplicate local overlay location on row %d: %s\n", NR, location
        invalid = 1
      }
    }
    { entries[rows] = $0 }
    END {
      if (rows == 0) {
        printf "local overlay inventory is empty\n"
        invalid = 1
      }
      if (invalid) { exit 1 }
      for (i = 1; i <= rows; i++) { print entries[i] }
    }
  ' "$manifest" 2>&1)"; then
    log_error "Invalid local overlay inventory: $manifest" "$inventory"
    return 1
  fi

  while IFS= read -r row; do
    rows[${#rows[@]}]="$row"
  done <<<"$inventory"

  OH_MY_DEVENV_LOCAL_OVERLAY_ROWS=("${rows[@]}")
  OH_MY_DEVENV_LOCAL_OVERLAY_MANIFEST="$manifest"
}

local_overlay_inventory() {
  local manifest="${1:-$(local_overlay_manifest_path)}"

  local_overlay_load "$manifest" || return 1
  printf '%s\n' "${OH_MY_DEVENV_LOCAL_OVERLAY_ROWS[@]}"
}

# Print an inventory location with its $HOME or $XDG_CONFIG_HOME prefix
# expanded. For glob rows, metacharacters in the expanded base are escaped so
# only the inventory's own pattern can match.
local_overlay_expand() {
  local location="$1"
  local match="$2"
  local prefix=""
  local base=""

  case "$location" in
    "\$HOME/"*)
      prefix="\$HOME/"
      base="${HOME%/}"
      ;;
    "\$XDG_CONFIG_HOME/"*)
      prefix="\$XDG_CONFIG_HOME/"
      base="${XDG_CONFIG_HOME%/}"
      ;;
    *)
      log_error "unsupported local overlay location: $location"
      return 1
      ;;
  esac

  if [[ "$match" == "glob" ]]; then
    base="${base//\\/\\\\}"
    base="${base//\*/\\*}"
    base="${base//\?/\\?}"
    base="${base//\[/\\[}"
    base="${base//\]/\\]}"
  fi

  printf '%s/%s\n' "$base" "${location#"$prefix"}"
}

local_overlay_location() {
  local wanted_id="$1"
  local required_match="${2:-}"
  local required_platform="${3:-}"
  local row=""
  local -a fields=()

  row="$(local_overlay_row "$wanted_id")" || return 1
  IFS=$'\t' read -r -a fields <<<"$row"
  if [[ -n "$required_match" && "${fields[3]}" != "$required_match" ]]; then
    log_error "local overlay $wanted_id requires an $required_match row: ${fields[2]}"
    return 1
  fi
  if [[ -n "$required_platform" ]] && ! local_overlay_platform_matches "${fields[4]}" "$required_platform"; then
    log_error "local overlay $wanted_id is unavailable on $required_platform: ${fields[2]}"
    return 1
  fi
  printf '%s\n' "${fields[2]}"
}

local_overlay_example() {
  local row=""
  local -a fields=()

  row="$(local_overlay_row "$1")" || return 1
  IFS=$'\t' read -r -a fields <<<"$row"
  printf '%s\n' "${fields[1]}"
}

local_overlay_row() {
  local wanted_id="$1"
  local row=""

  local_overlay_load || return 1
  for row in "${OH_MY_DEVENV_LOCAL_OVERLAY_ROWS[@]}"; do
    if [[ "${row%%$'\t'*}" == "$wanted_id" ]]; then
      printf '%s\n' "$row"
      return 0
    fi
  done

  log_error "local overlay id not found: $wanted_id"
  return 1
}

local_overlay_platform_matches() {
  [[ "$1" == both || "$1" == "$2" ]]
}

local_overlay_matches_path() {
  local target="$1"
  local row location match resolved
  local -a fields=()

  local_overlay_load || return 1
  for row in "${OH_MY_DEVENV_LOCAL_OVERLAY_ROWS[@]}"; do
    IFS=$'\t' read -r -a fields <<<"$row"
    location="${fields[2]}"
    match="${fields[3]}"
    resolved="$(local_overlay_expand "$location" "$match")" || return 1
    case "$match" in
      exact)
        [[ "$target" == "$resolved" ]] && return 0
        ;;
      glob)
        # shellcheck disable=SC2053
        [[ "$target" == $resolved ]] && return 0
        ;;
    esac
  done

  return 1
}

local_overlay_existing_paths() {
  local row location match resolved path
  local -a fields=()

  local_overlay_load || return 1
  for row in "${OH_MY_DEVENV_LOCAL_OVERLAY_ROWS[@]}"; do
    IFS=$'\t' read -r -a fields <<<"$row"
    location="${fields[2]}"
    match="${fields[3]}"
    resolved="$(local_overlay_expand "$location" "$match")" || return 1
    case "$match" in
      exact)
        [[ -e "$resolved" || -L "$resolved" ]] && printf '%s\n' "$resolved"
        ;;
      glob)
        while IFS= read -r path; do
          [[ -e "$path" || -L "$path" ]] && printf '%s\n' "$path"
        done < <(compgen -G "$resolved" || true)
        ;;
    esac
  done

  return 0
}
