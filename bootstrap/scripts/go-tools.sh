# shellcheck shell=bash
# Source after common.sh for logging.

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
