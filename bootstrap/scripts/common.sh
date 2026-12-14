# shellcheck shell=bash

# Decide against the destination descriptor before writing anything.
_log_rich() {
  [[ -t "$1" && -z "${NO_COLOR:-}" && -z "${CI:-}" && "${TERM:-}" != dumb ]]
}

_log_render() {
  local level="$1" message="$2" detail="${3:-}"
  local fd=1 indent='  ' plain='' rich='' style='' rich_mode=0
  local detail_style='' reset=$'\033[0m' esc=$'\033['

  case "$level" in
    phase)          indent=''; plain='==>'; rich='❯'; style='1;36' ;;
    done)           plain='[done]'; rich='✓ done'; style=2 ;;
    ok)             plain='[ok]'; rich='✓'; style=32; detail_style=2 ;;
    skip)           plain='[skip]'; rich='›'; style=2 ;;
    info)           plain='[info]'; rich='›' ;;
    missing)        fd=2; plain='[missing]'; rich='✗'; style=31 ;;
    warn)           fd=2; plain='[warn]'; rich='!'; style='1;33' ;;
    error)          fd=2; plain='[error]'; rich='✗'; style='1;31' ;;
    detail)         fd=2; indent='    ' ;;
    would)          plain='[would]'; rich='▸'; style=36 ;;
    next)           plain='[next]'; rich='next'; style=36 ;;
    summary)        indent=''; rich='✓'; style='1;32'; detail_style=2 ;;
    summary_failed) fd=2; indent=''; plain='[failed]'; rich='✗'; style='1;31'; detail_style=2 ;;
  esac

  if _log_rich "$fd"; then
    rich_mode=1
    if [[ -n "$style" ]]; then
      case "$level" in
        phase|done|error|summary|summary_failed)
          message="$esc${style}m$rich $message$reset"
          rich=''
          ;;
        *) rich="$esc${style}m$rich$reset" ;;
      esac
    fi
    plain="$rich"
  fi
  if [[ -n "$detail" ]]; then
    case "$level" in
      ok|missing)
        if (( rich_mode )); then
          message="$(printf '%-16s' "$message")"
        fi
        ;;
      summary|summary_failed) detail="($detail)" ;;
    esac
    if (( rich_mode )) && [[ -n "$detail_style" ]]; then
      detail="$esc${detail_style}m$detail$reset"
    fi
  fi
  printf '%s%s%s%s\n' "$indent" "${plain:+$plain }" "$message" "${detail:+ $detail}" >&"$fd"
}

log_phase() {
  log_phase_started=$SECONDS
  _log_render phase "$*"
}

log_phase_done() {
  local duration="${1:-$((SECONDS - log_phase_started))}"
  if (( duration >= 1 )); then
    _log_render 'done' "in ${duration}s"
  fi
  printf '\n'
}

log_ok()             { _log_render ok "$1" "${2:-}"; }
log_skip()           { _log_render skip "$*"; }
log_info()           { _log_render info "$*"; }
log_missing()        { _log_render missing "$1" "${2:-}"; }
log_warn()           { _log_render warn "$*"; }
log_would()          { _log_render would "$1" "$2"; }
log_next()           { _log_render next "$*"; }
log_summary()        { _log_render summary "$1" "${2:-}"; }
log_summary_failed() { _log_render summary_failed "$1" "${2:-}"; }

log_detail() {
  local line
  while IFS= read -r line; do
    _log_render detail "${line%$'\r'}"
  done <<<"$1"
}

log_error() {
  _log_render error "$1"
  shift
  local detail
  for detail in "$@"; do
    [[ -z "$detail" ]] || log_detail "$detail"
  done
  printf '\n' >&2
}

# Capture stdout on success. On failure return both streams through the
# substitution so the caller can render them under its diagnostic header.
capture_probe() {
  local error_file output status=0
  error_file="$(mktemp 2>&1)" || {
    status=$?
    printf '%s\n' "$error_file"
    return "$status"
  }
  output="$("$@" 2>"$error_file")" || status=$?
  if [[ -n "$output" ]]; then
    printf '%s\n' "$output"
  fi
  if (( status )) && [[ -s "$error_file" ]]; then
    printf '%s\n' "$(<"$error_file")"
  fi
  rm -f "$error_file"
  return "$status"
}

require_sudo() {
  local purpose="${1:-perform privileged operations}"

  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    return 0
  fi

  if ! command -v sudo >/dev/null 2>&1; then
    log_error "sudo is required to $purpose"
    return 1
  fi

  if ! sudo -v; then
    log_error "failed to acquire sudo credentials to $purpose"
    return 1
  fi
}

# Call after this file has resolved XDG_STATE_HOME and loaded bootstrap.env.
first_run_backup_root() {
  printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-first-run-backup"
}

# Shared "what to try next" text for the error trap and the final check.
diagnostic_hints() {
  local backup_root=""

  backup_root="$(first_run_backup_root)"

  printf '%s\n' "What to try next:
1. Re-run with verbose output: chezmoi apply --verbose --debug
2. Check connectivity to your package mirrors, Homebrew, get.chezmoi.io, mise.run, github.com, and your Go / PyPI proxies.
3. If a step repeatedly fails, run it with chezmoi apply --verbose <script-under-.chezmoiscripts>.
4. Look for pre-bootstrap config backups under $backup_root/.
5. Report the failing script, line, and exit code when filing an issue."
}

_bootstrap_error_handler() {
  local exit_code="$1"
  local line_no="$2"
  local script="${3:-${BASH_SOURCE[1]:-unknown}}"

  log_error "Bootstrap step failed (exit $exit_code)." \
    "script: $script, line $line_no" "${4:-}" "$(diagnostic_hints)"
}

# Install a trap that reports the failing script, line, and exit code before
# bash exits. Intended to be called once per top-level bootstrap script.
install_error_trap() {
  local script="${1:-${BASH_SOURCE[1]:-unknown}}"

  trap '_bootstrap_error_handler "$?" "$LINENO" "'"$script"'"' ERR
}

manifest_entries() {
  local manifest="$1"

  if [[ ! -f "$manifest" ]]; then
    log_error "$manifest not found"
    return 1
  fi

  sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$manifest"
}

# Put user-local binaries, mise shims, Homebrew on macOS, and any extra
# directories ahead of PATH for hooks that run mise-managed tools. Directories
# need not exist yet.
export_tool_path() {
  local tool_path=""
  local extra_dir=""
  local brew_bin=""

  tool_path="$HOME/.local/bin:$(oh_my_devenv_mise_shims_dir)"
  if [[ "${OSTYPE:-}" == darwin* ]] && brew_bin="$(brew_command 2>/dev/null)"; then
    tool_path="$tool_path:$(dirname "$brew_bin")"
  fi
  for extra_dir in "$@"; do
    tool_path="$tool_path:$extra_dir"
  done
  PATH="$tool_path:$PATH"
  export PATH
}

# Report a missing Homebrew installation to bootstrap callers.
brew_command() {
  if ! oh_my_devenv_brew_command; then
    log_error "brew not found in PATH or common install locations"
    return 1
  fi
}

common_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
common_repo_root="$(cd "$common_script_dir/../.." && pwd)"

# Resolve XDG directories before bootstrap reads any local configuration.
# shellcheck disable=SC1091
source "$common_repo_root/dot_local/share/oh-my-devenv/xdg.sh"
# shellcheck disable=SC1091
source "$common_script_dir/local-overlays.sh"
oh_my_devenv_setup_xdg_dirs
local_overlay_load || return 1
bootstrap_env_location="$(local_overlay_location bootstrap_env exact)" || return 1
bootstrap_env_path="$(local_overlay_expand "$bootstrap_env_location" exact)" || return 1
if [[ -L "$bootstrap_env_path" || ( -e "$bootstrap_env_path" && ! -f "$bootstrap_env_path" ) ]]; then
  log_error "overlay bootstrap_env: expected a regular file at '$bootstrap_env_path'. Move it aside before retrying."
  return 1
fi
oh_my_devenv_source_env_file "$bootstrap_env_path"
bootstrap_env_status=$?
if (( bootstrap_env_status != 0 )); then
  return "$bootstrap_env_status"
fi

unset common_script_dir bootstrap_env_location bootstrap_env_path bootstrap_env_status
