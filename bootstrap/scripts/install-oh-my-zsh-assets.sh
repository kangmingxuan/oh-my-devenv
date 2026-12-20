#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$script_dir/common.sh"

MANIFEST="${1:-}"

if [[ -z "$MANIFEST" ]]; then
  log_error "$0 <manifest-path>"
  exit 1
fi

if [[ ! -f "$MANIFEST" ]]; then
  log_error "$MANIFEST not found"
  exit 1
fi

if ! command -v git >/dev/null 2>&1; then
  log_error "git not found in PATH"
  exit 1
fi

if ! command -v zsh >/dev/null 2>&1; then
  log_error "zsh not found in PATH"
  exit 1
fi

ZSH_DIR="$(oh_my_devenv_oh_my_zsh_dir)"
ZSH_CUSTOM_DIR="$ZSH_DIR/custom"

OH_MY_ZSH_REPO="${DOTFILES_OH_MY_ZSH_GIT_URL:-$(github_asset_url https://github.com/ohmyzsh/ohmyzsh.git)}"

clone_or_update_repo() {
  local repo_url="$1"
  local target_dir="$2"

  if [[ ! -e "$target_dir" ]]; then
    mkdir -p "$(dirname "$target_dir")"
    git clone --depth 1 "$repo_url" "$target_dir"
    return 0
  fi

  if [[ ! -d "$target_dir/.git" ]]; then
    log_warn "$target_dir exists but is not a git repository, skipping"
    return 0
  fi

  if [[ -n "$(git -C "$target_dir" status --porcelain 2>/dev/null)" ]]; then
    log_warn "$target_dir has local changes, skipping update"
    return 0
  fi

  git -C "$target_dir" pull --ff-only --quiet
}

entries="$(manifest_entries "$MANIFEST")"
repos=()
paths=()
while IFS= read -r plugin; do
  [[ -n "$plugin" ]] || continue
  read -r repo path extra <<<"$plugin"
  if [[ -z "$repo" || -z "$path" || -n "$extra" ]]; then
    log_error "invalid plugin entry '$plugin' in $MANIFEST"
    exit 1
  fi
  repos+=("$repo")
  paths+=("$path")
done <<<"$entries"

log_info "Ensuring oh-my-zsh is installed in $ZSH_DIR"
clone_or_update_repo "$OH_MY_ZSH_REPO" "$ZSH_DIR"
mkdir -p "$ZSH_CUSTOM_DIR"

if [[ ${#repos[@]} -eq 0 ]]; then
  log_skip "No oh-my-zsh plugins to install."
  exit 0
fi

log_info "Ensuring oh-my-zsh plugins from $MANIFEST"
for index in "${!repos[@]}"; do
  repo="${repos[index]}"
  log_info "Syncing $repo"
  clone_or_update_repo "$(github_asset_url "https://github.com/$repo.git")" "$ZSH_CUSTOM_DIR/${paths[index]}"
done

log_ok oh-my-zsh "Assets ready."
