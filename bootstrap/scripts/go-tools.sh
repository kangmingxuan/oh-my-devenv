# shellcheck shell=bash
# Source after common.sh for logging.

# Resolve the global Go toolchain outside any project directory.
resolve_mise_go() {
  local go_executable=""
  if ! go_executable="$(cd / 2>&1 && capture_probe mise which go)" \
    || [[ "$go_executable" != /* || ! -f "$go_executable" || ! -x "$go_executable" ]]; then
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

  if ! go_bin_dir="$(capture_probe "$go_executable" env GOBIN)" \
    || [[ -n "$go_bin_dir" && ("$go_bin_dir" != /* || "$go_bin_dir" == *$'\n'*) ]]; then
    log_error "could not resolve the Go install directory with 'go env GOBIN'" "$go_bin_dir"
    return 1
  fi
  if [[ -z "$go_bin_dir" ]]; then
    if ! go_path="$(capture_probe "$go_executable" env GOPATH)" \
      || [[ "$go_path" != /* || "$go_path" == *$'\n'* ]]; then
      log_error "could not resolve the Go install directory with 'go env GOPATH'" "$go_path"
      return 1
    fi
    go_path="${go_path%%:*}"
    go_bin_dir="${go_path%/}/bin"
  fi
  printf '%s\n' "$go_bin_dir"
)

resolve_go_env_var() (
  local go_executable="$1" env_var="$2" value=""
  unset GOFLAGS GOROOT
  cd / || return 1

  if ! value="$(GOTOOLCHAIN=local capture_probe "$go_executable" env "$env_var")" \
    || [[ "$value" != *[![:space:]]* || "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
    log_error "could not resolve a single value with 'go env $env_var'" "$value"
    return 1
  fi
  printf '%s\n' "$value"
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

  tool="${tool%@*}"
  name="${tool##*/}"
  if [[ "$tool" == */* && "$name" =~ $major_suffix_pattern ]]; then
    tool="${tool%/*}"
    name="${tool##*/}"
  fi

  printf '%s\n' "$name"
}

# Validate the entire manifest before a caller installs or probes a tool.
read_go_tool_manifest() {
  local manifest="$1" entries="" tool=""
  local pattern='^[^@[:space:]]+@v[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$'

  entries="$(manifest_entries "$manifest" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')" || return 1
  [[ -n "$entries" ]] || return 0
  while IFS= read -r tool; do
    if [[ ! "$tool" =~ $pattern ]]; then
      log_error "$manifest: Go tool entry must pin an exact module version (module@vX.Y.Z): $tool"
      return 1
    fi
  done <<<"$entries"
  printf '%s\n' "$entries"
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
