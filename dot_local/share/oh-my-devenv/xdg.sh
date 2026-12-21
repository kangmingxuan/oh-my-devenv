# shellcheck shell=bash
# Shared environment helpers for managed Bash/Zsh and bootstrap scripts.
# This file is sourced by Bash and Zsh, so keep it portable between both.

oh_my_devenv_resolve_xdg_config_home() {
  if [ "${XDG_CONFIG_HOME+x}" = x ] && [ "$XDG_CONFIG_HOME" != "$HOME/.config" ]; then
    printf "WARNING: ignoring unsupported XDG_CONFIG_HOME='%s'; using %s/.config\n" \
      "$XDG_CONFIG_HOME" "$HOME" >&2
  fi
  printf '%s\n' "$HOME/.config"
}

oh_my_devenv_setup_xdg_config_home() {
  XDG_CONFIG_HOME="$(oh_my_devenv_resolve_xdg_config_home)"
  export XDG_CONFIG_HOME
}

oh_my_devenv_first_run_backup_root() {
  printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup"
}

oh_my_devenv_resolve_xdg_data_home() {
  case "${XDG_DATA_HOME:-}" in
    "")
      printf '%s\n' "$HOME/.local/share"
      ;;
    /*)
      printf '%s\n' "$XDG_DATA_HOME"
      ;;
    *)
      # Intermediate lookups defer the warning to the checker.
      if [ "${1:-}" != quiet ]; then
        printf 'WARNING: ignoring relative XDG_DATA_HOME=%s; using %s/.local/share\n' \
          "$XDG_DATA_HOME" "$HOME" >&2
      fi
      printf '%s\n' "$HOME/.local/share"
      ;;
  esac
}

oh_my_devenv_setup_xdg_data_home() {
  XDG_DATA_HOME="$(oh_my_devenv_resolve_xdg_data_home)"
  export XDG_DATA_HOME
}

oh_my_devenv_setup_xdg_dirs() {
  oh_my_devenv_setup_xdg_config_home
  oh_my_devenv_setup_xdg_data_home
}

# Print the mise shim directory with mise's own precedence: MISE_SHIMS_DIR,
# then MISE_DATA_DIR, then XDG_DATA_HOME. Call after oh_my_devenv_setup_xdg_dirs.
oh_my_devenv_mise_shims_dir() {
  if [[ -n "${MISE_SHIMS_DIR:-}" ]]; then
    printf '%s\n' "$MISE_SHIMS_DIR"
  elif [[ -n "${MISE_DATA_DIR:-}" ]]; then
    printf '%s\n' "$MISE_DATA_DIR/shims"
  else
    printf '%s\n' "$XDG_DATA_HOME/mise/shims"
  fi
}

# Print the oh-my-zsh directory. Plugins live in its custom/ subdirectory.
oh_my_devenv_oh_my_zsh_dir() {
  printf '%s\n' "$HOME/.oh-my-zsh"
}

# Prefer the Apple Silicon installation when both standard prefixes exist.
oh_my_devenv_brew_command() {
  local apple_silicon_brew="/opt/homebrew/bin/brew" intel_brew="/usr/local/bin/brew"
  local brew_bin="" remaining="${PATH-}" path_entry=""

  if [[ -f "$apple_silicon_brew" && -x "$apple_silicon_brew" ]]; then
    printf '%s\n' "$apple_silicon_brew"
    return
  elif [[ -f "$intel_brew" && -x "$intel_brew" ]]; then
    printf '%s\n' "$intel_brew"
    return
  fi

  # Read each entry literally, including leading and trailing empty entries.
  [[ ${PATH+x} ]] || return 1
  while :; do
    path_entry="${remaining%%:*}"
    brew_bin="${path_entry:-.}/brew"
    if [[ -f "$brew_bin" && -x "$brew_bin" ]]; then
      printf '%s\n' "$brew_bin"
      return
    fi
    case "$remaining" in
      *:*) remaining="${remaining#*:}" ;;
      *) return 1 ;;
    esac
  done
}

# Print the managed tool directories in bootstrap lookup order.
# Call after resolving XDG_DATA_HOME.
oh_my_devenv_managed_tool_path() {
  local tool_path brew_bin=""
  tool_path="$HOME/.local/bin:$(oh_my_devenv_mise_shims_dir)"
  if [[ "${OSTYPE:-}" == darwin* ]] && brew_bin="$(oh_my_devenv_brew_command)"; then
    tool_path="$tool_path:$(dirname "$brew_bin")"
  fi
  printf '%s\n' "$tool_path"
}

# Read all permission bits, including setuid, setgid, and sticky.
oh_my_devenv_regular_file_mode() {
  local mode=""
  # Bash can inherit OSTYPE. Select stat syntax for the actual host.
  case "$(command -p uname -s)" in
    Darwin)
      # %Lp omits special bits. Remove only the file type from the full mode.
      mode="$(/usr/bin/stat -f '%p' "$1" 2>/dev/null)" || return 1
      printf '%o\n' "$((8#$mode & 8#7777))"
      ;;
    *) /usr/bin/stat -c '%a' "$1" 2>/dev/null ;;
  esac
}

oh_my_devenv_required_secret_mode() {
  printf '600\n'
}

# Keep sourcing at the call site so interactive overlays retain global scope.
oh_my_devenv_can_source_overlay() {
  local file="$1" parent="${HOME%/}" remaining="" mode="" expected_mode=""
  remaining="${file#"$parent/"}"
  if [ "$remaining" = "$file" ]; then
    printf 'WARNING: skipping overlay outside HOME: %s\n' "$file" >&2
    return 1
  fi
  while :; do
    if [[ -L "$parent" ]]; then
      printf 'WARNING: skipping %s. Restore a real directory at %s.\n' "$file" "$parent" >&2
      return 1
    fi
    [[ "$remaining" == */* ]] || break
    parent="$parent/${remaining%%/*}"
    remaining="${remaining#*/}"
  done
  [[ -e "$file" || -L "$file" ]] || return 1
  if [[ ! -f "$file" || ! -r "$file" ]]; then
    printf 'WARNING: skipping %s. Expected a readable regular file.\n' "$file" >&2
    return 1
  fi
  if [[ "$2" == secret ]]; then
    expected_mode="$(oh_my_devenv_required_secret_mode)"
    if [[ -L "$file" ]] || ! mode="$(oh_my_devenv_regular_file_mode "$file")" || [[ "$mode" != "$expected_mode" ]]; then
      printf 'WARNING: skipping %s. Expected a non-linked file with mode 0%s.\n' "$file" "$expected_mode" >&2
      return 1
    fi
  fi
}

oh_my_devenv_source_env_file() {
  local env_file="$1"
  local expected_xdg_config_home="$XDG_CONFIG_HOME"
  local expected_xdg_data_home="$XDG_DATA_HOME"

  if oh_my_devenv_can_source_overlay "$env_file" standard; then
    # shellcheck disable=SC1090
    source "$env_file"
  fi

  if [[ "${XDG_CONFIG_HOME:-}" != "$expected_xdg_config_home" ]]; then
    XDG_CONFIG_HOME="$expected_xdg_config_home"
    export XDG_CONFIG_HOME
    printf 'ERROR: %s must not change XDG_CONFIG_HOME; only %s/.config is supported\n' \
      "$env_file" "$HOME" >&2
    return 1
  fi

  if [[ "${XDG_DATA_HOME:-}" != "$expected_xdg_data_home" ]]; then
    XDG_DATA_HOME="$expected_xdg_data_home"
    export XDG_DATA_HOME
    printf 'ERROR: %s must not change XDG_DATA_HOME; export it before starting the shell or chezmoi\n' \
      "$env_file" >&2
    return 1
  fi
}
