#!/usr/bin/env bash
set -euo pipefail

usage() {
  printf '%s\n' 'Usage: bash bootstrap/install.sh [--preset NAME] [--branch BRANCH] [--repo URL] [--name NAME] [--email EMAIL] [--dry-run] [-h|--help]'
}
error() { printf '%s\n' "$*" >&2; }
invalid() {
  error "$*"
  usage >&2; exit 2
}
reject_existing_config() {
  if [[ -n "$preset" && (-e "$config_file" || -L "$config_file") ]]; then
    error "Existing chezmoi configuration found at $config_file. '--preset' seeds first-time initialization only. Use 'chezmoi edit-config' and 'chezmoi apply' to change saved choices."
    return 1
  fi
}
find_brew() {
  local candidate remaining="${PATH-}" path_entry
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [[ -f "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"; return
    fi
  done
  [[ ${PATH+x} ]] || return 1
  while :; do
    path_entry="${remaining%%:*}"
    candidate="${path_entry:-.}/brew"
    if [[ -f "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"; return
    fi
    case "$remaining" in *:*) remaining="${remaining#*:}" ;; *) return 1 ;; esac
  done
}
has_bootstrap_tool() {
  local tool_path
  tool_path="$(command -v "$1")" || return 1
  if [[ "$1" == git && "$platform" == darwin && "$tool_path" == /usr/bin/git ]]; then
    # The system shim can invoke the Xcode Command Line Tools installer.
    xcode-select -p >/dev/null 2>&1
  fi
}
verify_checkout() {
  local root physical_source physical_root origin current_branch status
  [[ ! -L "$source_dir" ]] || {
    error "Source checkout is a symlink: $source_dir. Inspect it before retrying."; return 1
  }
  root="$(git -C "$source_dir" rev-parse --show-toplevel 2>/dev/null)" || {
    error "Not a Git checkout: $source_dir. Inspect or move it before retrying."; return 1
  }
  physical_source="$(cd -P "$source_dir" && pwd -P)"
  physical_root="$(cd -P "$root" && pwd -P)"
  [[ "$physical_root" == "$physical_source" ]] || {
    error "Source is not a checkout root: $source_dir"; return 1
  }
  origin="$(git -C "$source_dir" remote get-url origin)" || return 1
  current_branch="$(git -C "$source_dir" symbolic-ref --quiet --short HEAD)" || {
    error 'Checkout has no current branch.'; return 1
  }
  status="$(GIT_OPTIONAL_LOCKS=0 git -c core.fsmonitor=false -C "$source_dir" status --porcelain --untracked-files=all)" || return 1
  if [[ "${origin%.git}" != "${repo%.git}" || "$current_branch" != "$branch" || -n "$status" ]]; then
    error "Checkout $source_dir has a different origin, branch, or uncommitted changes. Inspect it before retrying."
    return 1
  fi
}
branch=stable
repo=https://github.com/kangmingxuan/oh-my-devenv.git
preset='' name='' email='' dry_run=false help_requested=false seen=' '
while (($#)); do
  flag="$1"; shift
  case "$flag" in
    --preset | --branch | --repo | --name | --email)
      [[ "$seen" != *" $flag "* ]] || invalid "Duplicate option: $flag"
      seen+="$flag "
      (($#)) && [[ -n "$1" && "$1" != -* ]] || invalid "Missing or invalid value for $flag"
      case "$flag" in
        --preset) preset="$1" ;; --branch) branch="$1" ;; --repo) repo="$1" ;;
        --name) name="$1" ;; --email) email="$1" ;;
      esac
      shift
      ;;
    --dry-run | -h | --help)
      key="$flag"
      [[ "$key" != -h ]] || key=--help
      [[ "$seen" != *" $key "* ]] || invalid "Duplicate option: $flag"
      seen+="$key "
      if [[ "$key" == --help ]]; then help_requested=true; else dry_run=true; fi
      ;;
    *) invalid 'Unknown option.' ;;
  esac
done
validate_arguments() (
  local LC_ALL=C
  [[ "$branch" != *[[:space:][:cntrl:]~^:?*\[\\]* && "$branch" != *..* && "$branch" != */.* && "$branch" != .* && "$branch" != /* && "$branch" != */ && "$branch" != *//* && "$branch" != *@\{* && "$branch" != *.lock && "$branch" != *.lock/* && "$branch" != *. && "$branch" != HEAD ]] || invalid "Invalid branch: $branch"
  https_pattern='^https://[A-Za-z0-9.-]+(/[A-Za-z0-9_~.-]+)+/?$'
  ssh_pattern='^git@[A-Za-z0-9.-]+:[A-Za-z0-9_~.-]+/[A-Za-z0-9_~.-]+\.git$'
  if [[ ! "$repo" =~ $https_pattern && ! "$repo" =~ $ssh_pattern ]]; then
    [[ "${OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO:-}" == 1 && "$repo" == /* && "$repo" != *[[:cntrl:]]* ]] || invalid 'Invalid repository URL.'
  fi
  [[ "$repo" != *'/../'* && "$repo" != *'/./'* && "$repo" != */.. && "$repo" != */. && "$repo" != git@*':.'* ]] || invalid 'Invalid repository path.'
  for answer in "$name" "$email"; do
    [[ "$answer" != *[,$'\r'$'\n']* ]] || invalid 'Name and email cannot contain commas or line breaks.'
  done
)
validate_arguments
if [[ "$help_requested" == true ]]; then
  usage; exit 0
fi
if [[ "${XDG_CONFIG_HOME+x}" == x && "${XDG_CONFIG_HOME-}" != "$HOME/.config" ]]; then
  error "Unsupported XDG_CONFIG_HOME '$XDG_CONFIG_HOME'; use $HOME/.config."
  exit 1
fi
case "$(uname -s)" in
  Darwin)
    platform=darwin
    manager=brew
    ;;
  Linux)
    if command -v apt-get >/dev/null 2>&1; then
      platform=linux
      manager=apt-get
    elif command -v pacman >/dev/null 2>&1; then
      platform=linux
      manager=pacman
    else
      error 'Unsupported Linux package manager; apt-get or pacman is required.'; exit 1
    fi
    ;;
  *)
    error 'Unsupported operating system.'; exit 1
    ;;
esac
bootstrap_tools=(git curl chezmoi)
missing=()
for tool in "${bootstrap_tools[@]}"; do has_bootstrap_tool "$tool" || missing+=("$tool"); done
printf 'Platform: %s; package manager: %s\n' "$platform" "$manager"
printf 'Missing bootstrap tools: %s\n' "${missing[*]:-none}"
printf 'Repository: %s\nBranch: %s\n' "$repo" "$branch"
if [[ "$dry_run" == true ]]; then
  if command -v chezmoi >/dev/null 2>&1; then
    source_dir="$(chezmoi source-path)"
    config_file="$(chezmoi execute-template '{{ .chezmoi.configFile }}')"
    reject_existing_config || exit 1
    printf 'Source directory: %s\n' "$source_dir"
    if [[ -e "$source_dir" || -L "$source_dir" ]]; then
      has_bootstrap_tool git || {
        error 'Git is required to verify the existing checkout.'; exit 1
      }
      verify_checkout || exit 1
    fi
    if [[ -n "$preset" ]]; then printf 'Preset %s: resolved from %s/bootstrap/manifests/presets.tsv on run\n' "$preset" "$source_dir"; fi
  else
    printf '%s\n' 'Source directory: resolved by chezmoi after installation'
    if [[ -n "$preset" ]]; then printf 'Preset %s: resolved after checkout\n' "$preset"; fi
  fi
  if [[ -e "${config_file:-}" || -L "${config_file:-}" ]]; then
    printf '%s\n' 'Planned: chezmoi apply --source=<sourceDir>'
  else
    printf '%s\n' 'Planned for first install: chezmoi init --source=<sourceDir> [--promptBool answers] [--promptString identity] --apply'
    [[ -n "${config_file:-}" ]] || printf '%s\n' 'With an existing config: chezmoi apply --source=<sourceDir>'
  fi
  exit 0
fi
if [[ -n "$preset" ]] && command -v chezmoi >/dev/null 2>&1; then
  config_file="$(chezmoi execute-template '{{ .chezmoi.configFile }}')"
  reject_existing_config || exit 1
fi
if ((${#missing[@]})); then
  case "$manager" in
    brew)
      brew_bin="$(find_brew || true)"
      if [[ -z "$brew_bin" ]]; then
        installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
        /bin/bash -c "$installer"
        brew_bin="$(find_brew || true)"
      fi
      [[ -n "$brew_bin" ]] || {
        error 'Homebrew was not found after installation.'; exit 1
      }
      "$brew_bin" install "${missing[@]}"
      PATH="$(dirname "$brew_bin"):$PATH"
      export PATH
      ;;
    apt-get)
      packages=()
      for tool in "${missing[@]}"; do case "$tool" in git | curl) packages+=("$tool") ;; esac; done
      if ((${#packages[@]})); then
        packages+=(ca-certificates)
        sudo_cmd=()
        if ((EUID != 0)); then
          command -v sudo >/dev/null 2>&1 || {
            error 'sudo is required to install packages. Install sudo or run as root.'; exit 1
          }
          sudo_cmd=(sudo)
        fi
        "${sudo_cmd[@]+"${sudo_cmd[@]}"}" env DEBIAN_FRONTEND=noninteractive apt-get update
        "${sudo_cmd[@]+"${sudo_cmd[@]}"}" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${packages[@]}"
      fi
      if ! command -v chezmoi >/dev/null 2>&1; then
        mkdir -p "$HOME/.local/bin"
        installer="$(curl -fsSL https://get.chezmoi.io)"
        sh -c "$installer" -- -b "$HOME/.local/bin"
        PATH="$HOME/.local/bin:$PATH"
        export PATH
      fi
      ;;
    pacman)
      sudo_cmd=()
      if ((EUID != 0)); then
        command -v sudo >/dev/null 2>&1 || {
          error 'sudo is required to install packages. Install sudo or run as root.'; exit 1
        }
        sudo_cmd=(sudo)
      fi
      "${sudo_cmd[@]+"${sudo_cmd[@]}"}" pacman -S --needed --noconfirm "${missing[@]}"
      ;;
  esac
fi
for tool in "${bootstrap_tools[@]}"; do has_bootstrap_tool "$tool" || {
  error "Missing required command: $tool"; exit 1
}; done
git --version >/dev/null 2>&1 || {
  error 'Git failed to run. Check the Git installation and retry.'; exit 1
}
git check-ref-format --branch "$branch" >/dev/null 2>&1 || invalid "Invalid branch: $branch"
source_dir="$(chezmoi source-path)"
config_file="$(chezmoi execute-template '{{ .chezmoi.configFile }}')"
reject_existing_config || exit 1
if [[ ! -e "$source_dir" && ! -L "$source_dir" ]]; then
  mkdir -p "${source_dir%/*}"
  git clone --branch "$branch" -- "$repo" "$source_dir"
fi
verify_checkout || exit 1
# shellcheck source=bootstrap/scripts/common.sh
source "$source_dir/bootstrap/scripts/common.sh"
# shellcheck source=bootstrap/scripts/git-version.sh
source "$source_dir/bootstrap/scripts/git-version.sh"
confirm_git_version "$source_dir/bootstrap/manifests/git-min-version.txt" >/dev/null
if [[ -e "$config_file" || -L "$config_file" ]]; then
  chezmoi apply "--source=$source_dir"
  exit $?
fi
args=(init "--source=$source_dir")
if [[ -n "$preset" ]]; then
  # shellcheck source=bootstrap/scripts/stack-selection.sh
  source "$source_dir/bootstrap/scripts/stack-selection.sh"
  # shellcheck source=bootstrap/scripts/presets.sh
  source "$source_dir/bootstrap/scripts/presets.sh"
  answers="$(preset_answers "$preset")" || exit $?
  if [[ "${answers%%,*}" == *=true ]]; then
    supported="$(chezmoi --source="$source_dir" execute-template '{{ includeTemplate "desktop-platform-supported" . }}')"
    if [[ "$supported" != true ]]; then
      headless="$(awk -F '\t' '!/^#/ && $2 == "false" { printf "%s%s", separator, $1; separator=", " }' "$source_dir/bootstrap/manifests/presets.tsv")"
      error "This preset needs a supported desktop platform. Headless presets: ${headless:-none}."
      exit 1
    fi
  fi
  args+=(--promptBool "$answers")
fi
strings=''
[[ -z "$name" ]] || strings="Git author name=$name"
[[ -z "$email" ]] || strings+="${strings:+,}Git author email address=$email"
[[ -z "$strings" ]] || args+=(--promptString "$strings")
if [[ ! -t 0 && -n "$preset" && -n "$name" && -n "$email" ]]; then args+=(--no-tty); fi
args+=(--apply)
chezmoi "${args[@]}"
