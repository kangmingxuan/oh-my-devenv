#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$script_dir/common.sh"

manifest="${1:-}"
if [[ -z "$manifest" || ! -f "$manifest" ]]; then
  log_error "$0 <existing-manifest-path>"
  exit 1
fi

entries="$(manifest_entries "$manifest")"
packages=()
while read -r package; do
  [[ -n "$package" ]] || continue
  [[ "$package" =~ ^[a-zA-Z0-9@_+.-]+$ && "$package" != -* ]] || {
    log_error "invalid pacman package: $package"
    exit 1
  }
  packages+=("$package")
done <<<"$entries"
(( ${#packages[@]} > 0 )) || exit 0

pacman_cmd=(pacman)
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  require_sudo "install pacman packages"
  pacman_cmd=(sudo "${pacman_cmd[@]}")
fi
# Use the existing synchronized databases. Never refresh with -Sy alone:
# Arch requires a full system upgrade, which is a separate user action.
"${pacman_cmd[@]}" -S --needed --noconfirm -- "${packages[@]}"
