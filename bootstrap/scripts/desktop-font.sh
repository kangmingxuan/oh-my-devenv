# shellcheck shell=bash
# Source after common.sh for the XDG data path and logging.

maple_mono_font_dir() {
  printf '%s\n' "$XDG_DATA_HOME/fonts/maple-mono-nf-cn"
}

# The installer writes this marker into the font directory it owns.
maple_mono_font_marker() {
  printf '%s\n' "$(maple_mono_font_dir)/.oh-my-devenv-managed"
}

# Load the desktop font manifest into MAPLE_MONO_* variables and validate its
# schema, then publish the derived archive URL as MAPLE_MONO_URL.
# The manifest is a repository-owned file of fixed scalar assignments.
# Unquoted values contain one or more ASCII letters, digits, or . _ : / -.
# Double-quoted values also allow spaces.
desktop_font_manifest_load() {
  local manifest="$1"
  local LC_ALL=C
  local keys=(
    MAPLE_MONO_FAMILY
    MAPLE_MONO_POSTSCRIPT_NAMES
    MAPLE_MONO_VERSION
    MAPLE_MONO_ARCHIVE
    MAPLE_MONO_RELEASES_URL
    MAPLE_MONO_SHA256
  )
  local values=() postscript_names=()
  local contents="" line="" key="" value=""
  local line_number=0 index=0
  local assignment_pattern='^([A-Z0-9_]+)=("([A-Za-z0-9 ._:/-]*)"|([A-Za-z0-9._:/-]+))$'
  local postscript_name="" seen_names=" "
  local family_pattern='^[A-Za-z0-9][A-Za-z0-9 -]*$'
  local postscript_pattern='^[A-Za-z0-9-]+$'
  local release_segment_pattern='^[A-Za-z0-9][A-Za-z0-9._-]*$'
  local host_label_pattern='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  local releases_url_pattern="^https://$host_label_pattern(\.$host_label_pattern)*(/[A-Za-z0-9._-]+)*\$"
  local sha256_pattern='^[0-9a-f]{64}$'

  if [[ ! -f "$manifest" ]]; then
    log_error "$manifest not found"
    return 1
  fi
  # Bash discards NUL bytes in command substitutions. Keep them detectable.
  if ! contents="$(LC_ALL=C tr '\000' '\001' 2>/dev/null <"$manifest")"; then
    log_error "Could not read desktop font manifest: $manifest"
    return 1
  fi

  while IFS= read -r line; do
    line_number=$((line_number + 1))
    if [[ "$line" == *$'\001'* ]]; then
      log_error "Invalid data in desktop font manifest: $manifest:$line_number"
      return 1
    fi
    if [[ "$line" =~ ^[[:space:]]*# || "$line" =~ ^[[:space:]]*$ ]]; then
      continue
    fi
    if [[ ! "$line" =~ $assignment_pattern ]]; then
      log_error "Invalid assignment in desktop font manifest: $manifest:$line_number"
      return 1
    fi
    key="${BASH_REMATCH[1]}"
    for ((index = 0; index < ${#keys[@]}; index++)); do
      [[ "$key" == "${keys[index]}" ]] && break
    done
    if (( index == ${#keys[@]} )); then
      log_error "Unknown key $key in desktop font manifest: $manifest:$line_number"
      return 1
    fi
    if [[ "${values[index]+set}" ]]; then
      log_error "Duplicate assignment for $key in desktop font manifest: $manifest:$line_number"
      return 1
    fi
    if [[ "$key" == MAPLE_MONO_FAMILY && "${BASH_REMATCH[2]}" != \"* ]]; then
      log_error "$key must be double-quoted in desktop font manifest: $manifest:$line_number"
      return 1
    fi
    values[index]="${BASH_REMATCH[3]:-}${BASH_REMATCH[4]:-}"
  done <<<"$contents"

  for index in "${!keys[@]}"; do
    key="${keys[index]}"
    value="${values[index]:-}"
    if [[ -z "$value" ]]; then
      log_error "$manifest does not define $key"
      return 1
    fi
    case "$key" in
      MAPLE_MONO_FAMILY)
        if [[ ! "$value" =~ $family_pattern ]]; then
          log_error "$key must contain only letters, digits, spaces, and hyphens: $value"
          return 1
        fi
        ;;
      MAPLE_MONO_POSTSCRIPT_NAMES)
        IFS=' ' read -r -a postscript_names <<<"$value"
        if (( ${#postscript_names[@]} == 0 )); then
          log_error "$manifest: $key must contain at least one name"
          return 1
        fi
        for postscript_name in "${postscript_names[@]}"; do
          if [[ ! "$postscript_name" =~ $postscript_pattern ]]; then
            log_error "$key contains an invalid PostScript name: $postscript_name"
            return 1
          fi
          if [[ "$seen_names" == *" $postscript_name "* ]]; then
            log_error "$manifest: $key contains a duplicate PostScript name: $postscript_name"
            return 1
          fi
          seen_names+="$postscript_name "
        done
        ;;
      MAPLE_MONO_SHA256)
        if [[ ! "$value" =~ $sha256_pattern ]]; then
          log_error "$key is not a lowercase SHA-256 digest"
          return 1
        fi
        ;;
      MAPLE_MONO_VERSION|MAPLE_MONO_ARCHIVE)
        if [[ ! "$value" =~ $release_segment_pattern ]]; then
          log_error "$key must be a single release path segment: $manifest"
          return 1
        fi
        ;;
      MAPLE_MONO_RELEASES_URL)
        if [[ ! "$value" =~ $releases_url_pattern ]]; then
          log_error "$key must be an HTTPS release base URL without an explicit port or trailing slash: $manifest"
          return 1
        fi
        ;;
    esac
  done

  for index in "${!keys[@]}"; do
    printf -v "${keys[index]}" '%s' "${values[index]}"
  done
  # The Linux installer and demo image consume this value.
  # shellcheck disable=SC2034
  printf -v MAPLE_MONO_URL '%s/v%s/%s' "$MAPLE_MONO_RELEASES_URL" "$MAPLE_MONO_VERSION" "$MAPLE_MONO_ARCHIVE"
}
