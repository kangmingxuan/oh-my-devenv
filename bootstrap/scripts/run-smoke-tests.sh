#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
set -euo pipefail

if [[ $# == 0 ]]; then
  docs_only=false
elif [[ $# == 1 && "$1" == --docs ]]; then
  docs_only=true
else
  printf 'Usage: %s [--docs]\n' "${0##*/}" >&2
  exit 2
fi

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

# Keep fixture lookup away from host Homebrew. Map the filesystem roots only
# in copies that the smoke suite executes.
map_smoke_brew_prefixes() {
  local input="$1" fixture_root="$2"

  sed -e "s|/opt/homebrew|$fixture_root/opt/homebrew|g" \
    -e "s|/usr/local/bin/brew|$fixture_root/usr/local/bin/brew|g" "$input"
}

xdg_resolver="$repo_root/dot_local/share/oh-my-devenv/xdg.sh"
if [[ "$docs_only" == false ]]; then
  # Run standalone scripts and executable hook renders from an isolated source.
  smoke_source="$tmp_dir/bootstrap-source"
  mkdir -p "$smoke_source"
  cp -R "$repo_root"/{.chezmoi.toml.tmpl,.chezmoiignore,.chezmoiscripts,.chezmoitemplates,AppData,bootstrap,dot_*,private_dot_*} \
    "$smoke_source/"
  script_dir="$smoke_source/bootstrap/scripts"
  smoke_xdg_resolver="$smoke_source/dot_local/share/oh-my-devenv/xdg.sh"
  map_smoke_brew_prefixes "$xdg_resolver" "$smoke_source" >"$smoke_xdg_resolver"
fi

# shellcheck source=/dev/null
source "$script_dir/common.sh"

require_command() {
  local command_name="$1"

  if ! command -v "$command_name" >/dev/null 2>&1; then
    log_error "required command not found: $command_name"
    exit 1
  fi
}

require_command git
# shellcheck source=../tests/smoke/common.sh
source "$bootstrap_dir/tests/smoke/common.sh"
# shellcheck source=../tests/smoke/docs.sh
source "$bootstrap_dir/tests/smoke/docs.sh"
if [[ "$docs_only" == true ]]; then
  log_phase_done
  log_summary "Documentation smoke tests passed."
  exit 0
fi

# shellcheck source=/dev/null
source "$script_dir/desktop-font.sh"
# shellcheck source=/dev/null
source "$script_dir/go-tools.sh"
# shellcheck source=/dev/null
source "$script_dir/stack-selection.sh"
# shellcheck source=/dev/null
source "$script_dir/uv-tools.sh"
full_stacks="$(read_known_stacks | paste -sd ' ' -)"
full_stacks_json="$(stack_fixture_data json true)"

# CI sets SMOKE_SHELLCHECK=false on all but one platform. The platform loop below
# lints every rendered Bash template for every platform arm on any host.
if [[ "${SMOKE_SHELLCHECK:-true}" == false ]]; then
  shellcheck() { :; }
else
  require_command shellcheck
fi
require_command chezmoi
require_command bash
require_command zsh
require_command sh
require_command script

# shellcheck source=../tests/smoke/output.sh
source "$bootstrap_dir/tests/smoke/output.sh"

# Stand-in persisted user data for rendering without an initialized machine.
desktop_font_manifest="$repo_root/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
desktop_font_manifest_load "$desktop_font_manifest"
tmp_data_file="$tmp_dir/chezmoi-data.toml"
{
  printf 'name = "Smoke Tests"\nemail = "smoke@example.com"\ndesktopBaseline = true\n'
  stack_fixture_data override-toml true
} >"$tmp_data_file"

# Source each part in phase order. Later phases reuse earlier fixtures.
# shellcheck source=../tests/smoke/bootstrap-env.sh
source "$bootstrap_dir/tests/smoke/bootstrap-env.sh"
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
# shellcheck source=../tests/smoke/omd.sh
source "$bootstrap_dir/tests/smoke/omd.sh"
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
