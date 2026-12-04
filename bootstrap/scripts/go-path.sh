# shellcheck shell=bash
# Use the Go environment without launching a toolchain during shell startup.
oh_my_devenv_go_path_entry() {
  if [[ -n "${GOBIN:-}" ]]; then
    printf '%s\n' "$GOBIN"
    return
  fi

  local go_path="${GOPATH:-$HOME/go}"
  go_path="${go_path%%:*}"
  if [[ -n "$go_path" ]]; then
    printf '%s/bin\n' "${go_path%/}"
  fi
}
