#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bootstrap_dir="$(cd "$script_dir/.." && pwd)"
bash "$bootstrap_dir/tests/check-smoke-phase-registration.sh"
repo_root="$(cd "$bootstrap_dir/.." && pwd)"
real_home="$(cd "$HOME" && pwd -P)"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

# Smoke tests must not inherit machine-local bootstrap settings.
export NO_COLOR=1
export HOME="$tmp_dir/home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache"
mkdir -p "$HOME"

# shellcheck source=/dev/null
source "$script_dir/common.sh"
# shellcheck disable=SC1091
source "$script_dir/desktop-font.sh"
# shellcheck disable=SC1091
source "$script_dir/ecosystem-tools.sh"
# shellcheck source=/dev/null
source "$script_dir/stack-selection.sh"
# shellcheck source=/dev/null
source "$script_dir/uv-tools.sh"
full_stacks="$(read_known_stacks | paste -sd ' ' -)"
# shellcheck source=/dev/null
source "$script_dir/local-overlays.sh"

require_command() {
  local command_name="$1"

  if ! command -v "$command_name" >/dev/null 2>&1; then
    log_error "required command not found: $command_name"
    exit 1
  fi
}

# CI sets SMOKE_SHELLCHECK=false on all but one platform. The platform loop below
# lints every rendered Bash template for every platform arm on any host.
if [[ "${SMOKE_SHELLCHECK:-true}" == false ]]; then
  shellcheck() { :; }
else
  require_command shellcheck
fi
require_command chezmoi
require_command bash
require_command git
require_command zsh
require_command sh
require_command script

# shellcheck source=../tests/smoke/common.sh
source "$bootstrap_dir/tests/smoke/common.sh"
# shellcheck source=../tests/smoke/output.sh
source "$bootstrap_dir/tests/smoke/output.sh"

# Stand-in persisted user data for rendering without an initialized machine.
desktop_font_manifest="$repo_root/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
desktop_font_manifest_load "$desktop_font_manifest"
tmp_data_file="$tmp_dir/chezmoi-data.toml"
cat >"$tmp_data_file" <<EOF
name = "Smoke Tests"
email = "smoke@example.com"
desktopBaseline = true
[stacks]
go = true
node = true
python-tools = true
agents = true
EOF

# Source each part in phase order. Later phases reuse earlier fixtures.
# shellcheck source=../tests/smoke/render.sh
source "$bootstrap_dir/tests/smoke/render.sh"
# shellcheck source=../tests/smoke/stacks-completions.sh
source "$bootstrap_dir/tests/smoke/stacks-completions.sh"
# shellcheck source=../tests/smoke/checker.sh
source "$bootstrap_dir/tests/smoke/checker.sh"
# shellcheck source=../tests/smoke/installers-desktop.sh
source "$bootstrap_dir/tests/smoke/installers-desktop.sh"
# shellcheck source=../tests/smoke/lifecycle.sh
source "$bootstrap_dir/tests/smoke/lifecycle.sh"
# shellcheck source=../tests/smoke/render-contracts.sh
source "$bootstrap_dir/tests/smoke/render-contracts.sh"
# shellcheck source=../tests/smoke/installers-mise.sh
source "$bootstrap_dir/tests/smoke/installers-mise.sh"
# shellcheck source=../tests/smoke/render-init.sh
source "$bootstrap_dir/tests/smoke/render-init.sh"
# shellcheck source=../tests/smoke/installers.sh
source "$bootstrap_dir/tests/smoke/installers.sh"
# shellcheck source=../tests/smoke/contracts.sh
source "$bootstrap_dir/tests/smoke/contracts.sh"
