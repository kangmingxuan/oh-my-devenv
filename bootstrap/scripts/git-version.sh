# shellcheck shell=bash
# Source after common.sh. The manifest holds one MAJOR.MINOR[.PATCH] line.

confirm_git_version() {
  local manifest="${1:-${BASH_SOURCE[0]%/*}/../manifests/git-min-version.txt}"
  local number='[0-9]{1,9}' minimum="" output requirement
  local version_pattern="($number)\.($number)(\.($number))?"
  local release_suffix='([.+~-][0-9A-Za-z][0-9A-Za-z.+~-]*)?( \([^()[:cntrl:]]+\))?'
  local required_major required_minor required_patch major minor patch

  if [[ -f "$manifest" && -r "$manifest" ]]; then
    # Read through EOF. A successful read means the file contained a NUL.
    if IFS= read -r -d '' minimum 2>/dev/null <"$manifest"; then
      minimum=""
    else
      case "$minimum" in
        *$'\r\n') minimum="${minimum%$'\r\n'}" ;;
        *) minimum="${minimum%$'\n'}" ;;
      esac
    fi
  fi
  if [[ ! "$minimum" =~ ^${version_pattern}$ ]]; then
    log_error "Invalid Git minimum version manifest '$manifest'. Restore its single MAJOR.MINOR[.PATCH] line (1 to 9 digits per component)."
    return 1
  fi
  required_major="${BASH_REMATCH[1]}"
  required_minor="${BASH_REMATCH[2]}"
  required_patch="${BASH_REMATCH[4]:-0}"
  requirement="Git $minimum or newer is required for merge.conflictstyle = zdiff3. Install or upgrade Git and ensure it is on PATH."

  if ! command -v git >/dev/null 2>&1; then
    log_error "Git was not found on PATH. $requirement"
    return 1
  fi
  if ! output="$(capture_probe git --version)"; then
    log_error "Could not run 'git --version'. $requirement" "$output"
    return 1
  fi
  output="${output%$'\r'}"
  if [[ ! "$output" =~ ^git\ version\ ${version_pattern}${release_suffix}$ ]]; then
    log_error "Could not parse 'git --version'. $requirement" "$output"
    return 1
  fi
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  patch="${BASH_REMATCH[4]:-0}"
  if (( 10#$major < 10#$required_major ||
    (10#$major == 10#$required_major && 10#$minor < 10#$required_minor) ||
    (10#$major == 10#$required_major && 10#$minor == 10#$required_minor && 10#$patch < 10#$required_patch) )); then
    log_error "Found '$output'. $requirement"
    return 1
  fi

  output="${output#git version }"
  printf '%s\n' "${output%% *}"
}
