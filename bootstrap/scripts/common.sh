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
    phase)
      indent=''
      plain='==>'
      rich='❯'
      style='1;36'
      ;;
    done)
      plain='[done]'
      rich='✓ done'
      style=2
      ;;
    ok)
      plain='[ok]'
      rich='✓'
      style=32
      detail_style=2
      ;;
    skip)
      plain='[skip]'
      rich='›'
      style=2
      ;;
    info)
      plain='[info]'
      rich='›'
      ;;
    missing)
      fd=2
      plain='[missing]'
      rich='✗'
      style=31
      ;;
    warn)
      fd=2
      plain='[warn]'
      rich='!'
      style='1;33'
      ;;
    error)
      fd=2
      plain='[error]'
      rich='✗'
      style='1;31'
      ;;
    detail)
      fd=2
      indent='    '
      ;;
    would)
      plain='[would]'
      rich='▸'
      style=36
      ;;
    next)
      plain='[next]'
      rich='next'
      style=36
      ;;
    summary)
      indent=''
      rich='✓'
      style='1;32'
      detail_style=2
      ;;
    summary_failed)
      fd=2
      indent=''
      plain='[failed]'
      rich='✗'
      style='1;31'
      detail_style=2
      ;;
  esac

  if _log_rich "$fd"; then
    rich_mode=1
    if [[ -n "$style" ]]; then
      case "$level" in
        phase | done | error | summary | summary_failed)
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
      ok | missing)
        if ((rich_mode)); then
          message="$(printf '%-16s' "$message")"
        fi
        ;;
      summary | summary_failed) detail="($detail)" ;;
    esac
    if ((rich_mode)) && [[ -n "$detail_style" ]]; then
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
  if ((duration >= 1)); then
    _log_render 'done' "in ${duration}s"
  fi
  printf '\n'
}

log_ok() { _log_render ok "$1" "${2:-}"; }
log_skip() { _log_render skip "$*"; }
log_info() { _log_render info "$*"; }
log_missing() { _log_render missing "$1" "${2:-}"; }
log_warn() { _log_render warn "$*"; }
log_would() { _log_render would "$1" "$2"; }
log_next() { _log_render next "$*"; }
log_summary() { _log_render summary "$1" "${2:-}"; }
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
  if ((status)) && [[ -s "$error_file" ]]; then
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

  if sudo -n true 2>/dev/null; then
    return 0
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
  local tool_path
  local extra_dir=""

  tool_path="$(oh_my_devenv_managed_tool_path)"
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

bootstrap_env_assignment_error() {
  log_error "Invalid bootstrap.env '$1' on line $2 ($3): $4. Edit the line or move the file aside before retrying."
}

load_bootstrap_env() {
  local option parent="" status=0
  local -a enabled_options=()

  if parent="$(local_overlay_first_unsafe_parent "$1")"; then
    if [[ -L "$parent" || ! -d "$parent" ]]; then
      log_error "overlay bootstrap_env: expected a directory at '$parent'. Move it aside before retrying."
    else
      log_error "overlay bootstrap_env: could not access '$parent'. Check directory search permissions."
    fi
    return 1
  fi

  # Bash 3.2 can also use nocaseglob for regular expression matching.
  for option in nocasematch nocaseglob; do
    if shopt -q "$option"; then enabled_options+=("$option"); fi
  done
  shopt -u nocasematch nocaseglob
  read_bootstrap_env "$@" || status=$?
  for option in ${enabled_options[@]+"${enabled_options[@]}"}; do
    shopt -s "$option"
  done
  return "$status"
}

read_bootstrap_env() {
  local path="$1" manifest="$2" LC_ALL=C
  local content='' line='' line_number=0 key='' value='' rule='' kind='' platform='' problem=''
  local known_keys=' ' seen_keys=' ' newlines='' read_status=2
  local key_pattern='[A-Z_][A-Z0-9_]*' blank_or_comment='^[[:blank:]]*(#.*)?$'
  # Match UTF-8 byte sequences in the C locale. NUL is handled by read.
  # Restrict the second byte where needed to exclude overlong sequences,
  # surrogates, and code points above U+10FFFF.
  local continuation=$'[\200-\277]'
  local utf8_two=$'[\302-\337]'"$continuation"
  local utf8_three=$'(\340[\240-\277]|[\341-\354\356-\357][\200-\277]|\355[\200-\237])'"$continuation"
  local utf8_four=$'(\360[\220-\277]|[\361-\363][\200-\277]|\364[\200-\217])'"$continuation$continuation"
  local utf8_pattern=$'^([^\200-\377]'"|$utf8_two|$utf8_three|$utf8_four)*$"
  local host_label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
  local -a rules=() assignments=()
  local manifest_pattern="^($key_pattern)"$'\t''(url|goproxy|flag)'$'\t''(unix|windows|both)$'
  local assignment_pattern="^($key_pattern)=(.*)$"
  local diagnostic_key_pattern="^(export[[:blank:]]+)?($key_pattern)="
  local port='0*([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])'
  local url="https://$host_label(\.$host_label)*(:$port)?(/([A-Za-z0-9._~+/-]|%[A-Fa-f0-9]{2})*)?"
  local proxy_item="(direct|off|$url)"
  local url_pattern="^$url$" goproxy_pattern="^$proxy_item([,|]$proxy_item)*$"

  if [[ -L "$path" || (-e "$path" && ! -f "$path") ]]; then
    log_error "overlay bootstrap_env: expected a regular file at '$path'. Move it aside before retrying."
    return 1
  fi
  [[ -e "$path" ]] || return 0

  # Open the descriptor before reading. Status 0 means NUL and 1 means EOF.
  if [[ -f "$manifest" && -r "$manifest" ]]; then
    {
      read_status=0
      IFS= read -r -d '' content <&3 || read_status=$?
    } 2>/dev/null 3<"$manifest" || read_status=2
  fi
  if ((read_status != 1)); then
    log_error "Cannot read bootstrap environment rules from '$manifest'. Restore the manifest from the checkout."
    return 1
  fi
  while IFS= read -r line; do
    line_number=$((line_number + 1))
    [[ ! "$line" =~ $blank_or_comment ]] || continue
    if [[ ! "$line" =~ $manifest_pattern || "$known_keys" == *" ${BASH_REMATCH[1]} "* ]]; then
      log_error "Invalid or duplicate bootstrap environment rule in '$manifest' on line $line_number. Restore the manifest from the checkout."
      return 1
    fi
    known_keys+="${BASH_REMATCH[1]} "
    rules+=("$line")
  done <<<"${content//$'\r\n'/$'\n'}"
  if [[ "$known_keys" == ' ' ]]; then
    log_error "Empty bootstrap environment manifest '$manifest'. Restore it from the checkout."
    return 1
  fi

  content=''
  read_status=2
  if [[ -r "$path" ]]; then
    {
      read_status=0
      IFS= read -r -d '' content <&3 || read_status=$?
    } 2>/dev/null 3<"$path" || read_status=2
  fi
  if ((read_status == 1)) && [[ ! "$content" =~ $utf8_pattern ]]; then
    log_error "Invalid UTF-8 in bootstrap.env '$path'. Save it as UTF-8 or move it aside before retrying."
    return 1
  fi
  content="${content#$'\357\273\277'}"
  if ((read_status != 1)); then
    if ((read_status == 0)); then
      newlines="${content//[!$'\n']/}"
      line="${content##*$'\n'}"
      key='<assignment>'
      [[ ! "$line" =~ $diagnostic_key_pattern ]] || key="${BASH_REMATCH[2]}"
      bootstrap_env_assignment_error "$path" "$((${#newlines} + 1))" "$key" 'expected literal KEY=VALUE'
    else
      log_error "Cannot read bootstrap.env '$path'. Check its permissions or move it aside before retrying."
    fi
    return 1
  fi

  line_number=0
  while IFS= read -r line; do
    line_number=$((line_number + 1))
    [[ ! "$line" =~ $blank_or_comment ]] || continue
    key='<assignment>'
    if [[ "$line" =~ $assignment_pattern ]]; then
      key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[2]}"
      if [[ "$known_keys" != *" $key "* ]]; then
        problem='unknown key'
      elif [[ "$seen_keys" == *" $key "* ]]; then
        problem='duplicate key'
      else
        for rule in ${rules[@]+"${rules[@]}"}; do
          [[ "$rule" == "$key"$'\t'* ]] && break
        done
        kind="${rule#*$'\t'}" platform="${rule##*$'\t'}"
        kind="${kind%%$'\t'*}"
        if [[ "$platform" != both && "$platform" != unix ]]; then
          problem='key is unavailable on Unix'
        elif [[ "$kind" == flag && "$value" != 1 ]]; then
          problem='expected flag value 1'
        elif [[ "$kind" == url && ! "$value" =~ $url_pattern ]]; then
          problem='expected a literal HTTPS URL'
        elif [[ "$kind" == goproxy && ! "$value" =~ $goproxy_pattern ]]; then
          problem='expected a Go proxy list of HTTPS URLs, direct, or off'
        fi
      fi
    else
      [[ ! "$line" =~ $diagnostic_key_pattern ]] || key="${BASH_REMATCH[2]}"
      problem='expected literal KEY=VALUE'
    fi
    if [[ -n "$problem" ]]; then
      bootstrap_env_assignment_error "$path" "$line_number" "$key" "$problem"
      return 1
    fi
    seen_keys+="$key "
    assignments+=("$line")
  done <<<"${content//$'\r\n'/$'\n'}"

  # Export only after the complete file passes validation.
  [[ "$seen_keys" == ' ' ]] || export "${assignments[@]}"
}

github_asset_url() {
  local upstream='https://github.com' original="$1"
  local base="${DOTFILES_GITHUB_BASE_URL:-$upstream}"
  if [[ "$original" == "$upstream/"* ]]; then
    while [[ "$base" == */ ]]; do base="${base%/}"; done
    printf '%s/%s\n' "$base" "${original#"$upstream/"}"
  else
    printf '%s\n' "$original"
  fi
}

common_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
common_repo_root="$(cd "$common_script_dir/../.." && pwd)" || return 1

# Bootstrap must stop before reading settings from an unintended configuration root.
if [[ "${XDG_CONFIG_HOME+x}" == x && "${XDG_CONFIG_HOME-}" != "$HOME/.config" ]]; then
  log_error "unsupported XDG_CONFIG_HOME='$XDG_CONFIG_HOME'; unset it or set it to $HOME/.config"
  return 1
fi
export XDG_CONFIG_HOME="$HOME/.config"

# shellcheck disable=SC1091
source "$common_repo_root/dot_local/share/oh-my-devenv/xdg.sh" || return 1
# shellcheck disable=SC1091
source "$common_script_dir/local-overlays.sh" || return 1
oh_my_devenv_setup_xdg_data_home || return 1
local_overlay_load || return 1
bootstrap_env_location="$(local_overlay_location bootstrap_env exact unix)" || return 1
bootstrap_env_path="$(local_overlay_expand "$bootstrap_env_location" exact)" || return 1
load_bootstrap_env "$bootstrap_env_path" "$common_repo_root/bootstrap/manifests/bootstrap-env.tsv" || return 1

unset common_script_dir bootstrap_env_location bootstrap_env_path
