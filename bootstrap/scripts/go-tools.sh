# shellcheck shell=bash
# Source after common.sh for logging.

# Resolve the global Go toolchain outside any project directory.
resolve_mise_go() {
  local go_executable=""
  if ! go_executable="$(cd / 2>&1 && capture_probe mise which go)" ||
    [[ "$go_executable" != /* || ! -f "$go_executable" || ! -x "$go_executable" ]]; then
    log_error "could not resolve the mise-selected Go with 'mise which go' from /" "$go_executable"
    return 1
  fi
  printf '%s\n' "$go_executable"
}

resolve_go_bin_dir() (
  local go_executable="$1" go_bin_dir="" go_path=""
  unset GOFLAGS GOROOT
  export GOTOOLCHAIN=local
  cd / || return 1

  if ! go_bin_dir="$(capture_probe "$go_executable" env GOBIN)" ||
    [[ -n "$go_bin_dir" && ( "$go_bin_dir" != /* || "$go_bin_dir" == *$'\n'* ) ]]; then
    log_error "could not resolve the Go install directory with 'go env GOBIN'" "$go_bin_dir"
    return 1
  fi
  if [[ -z "$go_bin_dir" ]]; then
    if ! go_path="$(capture_probe "$go_executable" env GOPATH)" ||
      [[ "$go_path" != /* || "$go_path" == *$'\n'* ]]; then
      log_error "could not resolve the Go install directory with 'go env GOPATH'" "$go_path"
      return 1
    fi
    go_path="${go_path%%:*}"
    go_bin_dir="${go_path%/}/bin"
  fi
  printf '%s\n' "$go_bin_dir"
)

resolve_go_version() (
  local go_executable="$1" go_version=""
  unset GOFLAGS GOROOT
  cd / || return 1

  if ! go_version="$(GOTOOLCHAIN=local capture_probe "$go_executable" env GOVERSION)" ||
    [[ "$go_version" != *[![:space:]]* || "$go_version" == *$'\n'* || "$go_version" == *$'\r'* ]]; then
    log_error "could not resolve the Go toolchain version with 'go env GOVERSION'" "$go_version"
    return 1
  fi
  printf '%s\n' "$go_version"
)

# Prepare the hook PATH for callers that run Go-installed tools.
setup_go_tool_path() {
  local inherited_path="$PATH" go_executable="" go_bin_dir=""
  export_tool_path
  go_executable="$(resolve_mise_go)" || return 1
  go_bin_dir="$(resolve_go_bin_dir "$go_executable")" || return 1
  mkdir -p "$go_bin_dir" || return 1
  PATH="$inherited_path"
  export_tool_path "$go_bin_dir"
}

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

# Use the resolved toolchain and the default text build-info format.
read_go_tool_build_info() (
  unset GOFLAGS GOROOT
  GOTOOLCHAIN=local capture_probe "$1" version -m "$2"
)

go_tool_build_metadata() {
  awk -F '\t' '
    /^\tpath\t/ { paths++; if (NF == 3) path = $3 }
    /^\tmod\t/ { modules++; if ($3 != "") version = $4 }
    END {
      if (paths != 1 || modules != 1 || path == "" || version == "") exit 1
      print path "\t" version
    }
  '
}
