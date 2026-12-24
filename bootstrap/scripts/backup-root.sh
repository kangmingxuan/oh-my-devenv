# shellcheck shell=bash
# Source after loading the shared XDG resolver and log_error.

resolve_backup_root() {
  local root state_home
  root="$(oh_my_devenv_first_run_backup_root)"
  state_home="${root%/*}"
  if [[ "$state_home" != /* || "$state_home/" == */../* ]]; then
    log_error "Unsupported XDG_STATE_HOME='$state_home'. Use an absolute path without '..' segments."
    return 1
  fi
  if [[ "${1:-}" == uninstall ]]; then
    root="$state_home/chezmoi-uninstall-backup"
  fi
  printf '%s\n' "$root"
}
