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
# schema. The manifest is a repository-owned file of fixed scalar assignments.
desktop_font_manifest_load() {
  local manifest="$1"
  local required_value=""
  local required_values=(
    MAPLE_MONO_FAMILY
    MAPLE_MONO_POSTSCRIPT_NAMES
    MAPLE_MONO_VERSION
    MAPLE_MONO_ARCHIVE
    MAPLE_MONO_URL
    MAPLE_MONO_SHA256
  )
  local postscript_name=""
  local family_pattern='^[A-Za-z0-9][A-Za-z0-9 -]*$'
  local postscript_pattern='^[A-Za-z0-9-]+$'
  local sha256_pattern='^[0-9a-f]{64}$'

  if [[ ! -f "$manifest" ]]; then
    log_error "$manifest not found"
    return 1
  fi

  for required_value in "${required_values[@]}"; do
    if [[ "$(grep -Ec "^[[:blank:]]*$required_value=" "$manifest")" -gt 1 ]]; then
      log_error "Duplicate assignment for $required_value in desktop font manifest: $manifest"
      return 1
    fi
  done

  MAPLE_MONO_FAMILY=""
  MAPLE_MONO_POSTSCRIPT_NAMES=""
  # MAPLE_MONO_VERSION, MAPLE_MONO_ARCHIVE, and MAPLE_MONO_URL are public
  # outputs of this loader. This file only checks them for presence through
  # the ${!required_value} indirection below; install-maple-mono-font.sh reads
  # them after calling this function, so ShellCheck cannot see the consumers.
  # shellcheck disable=SC2034
  MAPLE_MONO_VERSION=""
  # shellcheck disable=SC2034
  MAPLE_MONO_ARCHIVE=""
  # shellcheck disable=SC2034
  MAPLE_MONO_URL=""
  MAPLE_MONO_SHA256=""
  # shellcheck disable=SC1090
  source "$manifest"

  for required_value in "${required_values[@]}"; do
    if [[ -z "${!required_value:-}" ]]; then
      log_error "$manifest does not define $required_value"
      return 1
    fi
  done

  if [[ ! "$MAPLE_MONO_FAMILY" =~ $family_pattern ]]; then
    log_error "MAPLE_MONO_FAMILY must contain only letters, digits, spaces, and hyphens: $MAPLE_MONO_FAMILY"
    return 1
  fi

  for postscript_name in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    if [[ ! "$postscript_name" =~ $postscript_pattern ]]; then
      log_error "MAPLE_MONO_POSTSCRIPT_NAMES contains an invalid PostScript name: $postscript_name"
      return 1
    fi
  done

  if [[ ! "$MAPLE_MONO_SHA256" =~ $sha256_pattern ]]; then
    log_error "MAPLE_MONO_SHA256 is not a lowercase SHA-256 digest"
    return 1
  fi
}
