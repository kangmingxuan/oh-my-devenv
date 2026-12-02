#!/usr/bin/env bash
# Source after common.sh for logging and command probes.

go_tool_binary_name() {
  local tool="$1"
  local name=""
  local major_suffix_pattern='^v([2-9]|[1-9][0-9]+)$'

  tool="${tool%%[[:space:]]*}"
  tool="${tool%@*}"
  name="${tool##*/}"
  if [[ "$tool" == */* && "$name" =~ $major_suffix_pattern ]]; then
    tool="${tool%/*}"
    name="${tool##*/}"
  fi

  printf '%s\n' "$name"
}

uv_tool_binary_name() {
  local tool="$1"

  tool="$(printf '%s\n' "$tool" | sed -E 's/[[:space:]].*$//; s/\[.*$//; s/(===|==|~=|!=|<=|>=|<|>|@).*$//')"

  printf '%s\n' "$tool"
}

# Set MISE_PYTHON and MISE_PYTHON_VERSION from global mise configuration.
# Resolve from / so project configuration cannot change ecosystem runtimes.
resolve_mise_python() {
  local output
  MISE_PYTHON=""
  MISE_PYTHON_VERSION=""

  if ! output="$(cd / 2>&1 && capture_probe mise which python)" || [[ -z "$output" ]]; then
    log_error "could not resolve the mise-selected Python with 'mise which python' from /" "$output"
    return 1
  fi
  MISE_PYTHON="$output"
  if ! output="$(capture_probe "$MISE_PYTHON" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])')"; then
    log_error "could not read the mise-selected Python version: $MISE_PYTHON" "$output"
    return 1
  fi
  # install-uv-tools.sh and check.sh consume this public output.
  # shellcheck disable=SC2034
  MISE_PYTHON_VERSION="$output"
}

# Succeed when <tool-dir>/<name> runs on both its recorded Python version and
# the expected mise-selected version. Otherwise print the problem and fail.
uv_tool_env_healthy() {
  local env_dir="$1/$2"
  local expected_version="$3"
  local built_on=""
  local running=""

  if ! running="$("$env_dir/bin/python" -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null)"; then
    printf 'interpreter is missing\n'
    return 1
  fi

  built_on="$(sed -n 's/^version_info[[:space:]]*=[[:space:]]*//p' "$env_dir/pyvenv.cfg" 2>/dev/null | cut -d. -f1-3 || true)"
  if [[ "$built_on" != "$running" ]]; then
    printf 'built on Python %s but runs Python %s\n' "${built_on:-unknown}" "$running"
    return 1
  fi
  if [[ "$running" != "$expected_version" ]]; then
    printf 'runs Python %s but mise selects Python %s\n' "$running" "$expected_version"
    return 1
  fi
}

# Print the exact module version pinned by a go-tools.txt entry. Every entry
# must use `module@vX.Y.Z` (pre-release and pseudo-version suffixes allowed).
go_tool_version() {
  local tool="$1"
  local version=""
  local version_pattern='^v[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$'

  tool="${tool%%[[:space:]]*}"
  version="${tool##*@}"

  if [[ "$version" == "$tool" || ! "$version" =~ $version_pattern ]]; then
    log_error "Go tool entry must pin an exact module version (module@vX.Y.Z): $1"
    return 1
  fi

  printf '%s\n' "$version"
}
