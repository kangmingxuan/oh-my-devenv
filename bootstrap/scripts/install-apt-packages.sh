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

# Read the package list before invoking apt-get.
entries="$(manifest_entries "$MANIFEST")"
packages=()
while IFS= read -r package; do
  [[ -n "$package" ]] || continue
  if [[ ! "$package" =~ ^[a-z0-9][a-z0-9+.-]+(:[a-z0-9-]+)?$ ]]; then
    log_error "invalid apt package: $package"
    exit 1
  fi
  packages+=("$package")
done <<<"$entries"

if [[ ${#packages[@]} -eq 0 ]]; then
  log_skip "No packages to install."
  exit 0
fi

log_info "Installing apt packages from $MANIFEST"

apt_get=(env DEBIAN_FRONTEND=noninteractive apt-get)
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  require_sudo "install apt packages"
  apt_get=(sudo "${apt_get[@]}")
fi

"${apt_get[@]}" update -qq
"${apt_get[@]}" install -y --no-install-recommends -- "${packages[@]}"

log_ok apt "Packages installed."
