# shellcheck shell=bash
# Source after common.sh for the repository root and output styling.

terminal_columns() {
  local cols="${COLUMNS:-}"
  if [[ ! "$cols" =~ ^[1-9][0-9]*$ ]]; then
    cols="$(tput cols 2>/dev/null || true)"
  fi
  if [[ ! "$cols" =~ ^[1-9][0-9]*$ ]]; then
    cols="$( { stty size </dev/tty; } 2>/dev/null | awk '{print $2}' || true)"
  fi
  if [[ "$cols" =~ ^[1-9][0-9]*$ ]]; then
    printf '%s\n' "$cols"
  else
    printf '80\n'
  fi
}

_banner_width() {
  awk 'length > width { width = length } END { print width }' "$1"
}

_banner_version() {
  local source_dir="$1" git_bin version
  [[ -n "$source_dir" && -e "$source_dir/.git" ]] || return 0
  git_bin="$(command -v git)" || return 0
  if [[ "$git_bin" == /usr/bin/git && "$(uname -s)" == Darwin ]]; then
    xcode-select -p >/dev/null 2>&1 || return 0
  fi
  version="$(GIT_TERMINAL_PROMPT=0 "$git_bin" --no-optional-locks -C "$source_dir" describe --always --dirty --match 'v[0-9]*' </dev/null 2>/dev/null)" || return 0
  version="${version%$'\r'}"
  if [[ -n "$version" && "$version" != *$'\n'* ]]; then
    printf '%s\n' "$version"
  fi
}

print_startup_banner() {
  [[ -t 1 && "${NO_LOGO:-}" != 1 && -z "${CI:-}" ]] || return 0

  local assets_dir="${common_repo_root:?source common.sh before startup-banner.sh}/bootstrap/assets"
  local art="$assets_dir/banner-wide.txt"
  local width cols line i ch span style r g b pad max_width version candidate footer="$1"
  local colored=0 truecolor=0 dim='' reset=''
  local subtitle='bootstrap your dev env at lightning speed'

  if (( $# >= 2 )); then
    version="$2"
  else
    version="$(_banner_version "$common_repo_root")"
  fi

  width="$(_banner_width "$art")"
  cols="$(terminal_columns)"
  if (( cols < width + 2 )); then
    art="$assets_dir/banner-narrow.txt"
    width="$(_banner_width "$art")"
  fi
  span=$((width - 1))
  max_width=$width
  if (( cols < max_width )); then max_width=$cols; fi
  if [[ -n "$version" ]]; then
    candidate="$version | $1"
    if (( ${#candidate} <= max_width )); then footer="$candidate"; fi
  fi

  if _log_rich 1; then
    colored=1
    dim=$'\033[2m'
    reset=$'\033[0m'
    if [[ "${COLORTERM:-}" == truecolor || "${COLORTERM:-}" == 24bit || "${WT_SESSION+x}" == x ]]; then
      truecolor=1
    fi
  fi

  while IFS= read -r line; do
    if (( ! colored )); then
      printf '%s\n' "$line"
      continue
    fi
    for (( i=0; i<${#line}; i++ )); do
      ch="${line:i:1}"
      if [[ "$ch" == ' ' ]]; then
        printf ' '
        continue
      fi
      style=35
      if (( truecolor )); then
        r=$((255 - 80 * i / span))
        g=$((95 + 40 * i / span))
        b=$((175 + 80 * i / span))
        style="38;2;$r;$g;$b"
      fi
      printf '\033[%sm%s%s' "$style" "$ch" "$reset"
    done
    printf '\n'
  done <"$art"

  pad=$(( width > ${#subtitle} ? width - ${#subtitle} : 0 ))
  printf '%*s%s%s%s\n' "$pad" '' "$dim" "$subtitle" "$reset"
  pad=$(( max_width > ${#footer} ? max_width - ${#footer} : 0 ))
  printf '%*s%s%s%s\n' "$pad" '' "$dim" "$footer" "$reset"
  printf '\n'
}
