# shellcheck shell=bash
# Shared helpers for the runner and its isolated phase processes.
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts

smoke_brew_lookup_order() {
  grep -oE '/opt/homebrew/bin/brew|/usr/local/bin/brew' "$1" | head -2
}

map_smoke_brew_prefixes() {
  local input="$1" fixture_root="$2"

  sed -e "s|/opt/homebrew|$fixture_root/opt/homebrew|g" \
    -e "s|/usr/local/bin/brew|$fixture_root/usr/local/bin/brew|g" "$input"
}

cleanup_phase() {
  rm -rf "$tmp_dir"
  exit "$1"
}

require_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    fail_test "required command not found: $1"
  fi
}

stage_banner_fixture() {
  banner_source="$tmp_dir/banner-source"
  banner_home="$tmp_dir/banner-home"
  banner_config="$tmp_dir/banner-config.toml"
  mkdir -p "$banner_source/.chezmoiscripts" "$banner_home"
  : >"$banner_config"
  cp "$1" "$banner_source/.chezmoiscripts/run_before_00-banner.sh"
  printf 'updated\n' >"$banner_source/dot_existing"
  printf 'created\n' >"$banner_source/dot_new"
  # shellcheck disable=SC2016
  printf '#!/bin/bash\nprintf ran >"$HOME/later-hook"\n' \
    >"$banner_source/.chezmoiscripts/run_before_10-marker.sh"
}

copy_writable_smoke_source() {
  cp -R "$1" "$2"
  chmod -R u+w "$2"
}

render_smoke_hook() {
  local hook="$1" output="$2" platform="$3" source_root="${4:-$smoke_source}"
  chezmoi --source="$source_root" --override-data "$(desktop_override_data "$platform")" \
    execute-template --file "$source_root/.chezmoiscripts/$hook.sh.tmpl" >"$output"
}

# The two interactive shell loaders must point to protected exact slots.
shell_secret_location() {
  local row location match platform sensitivity
  row="$(local_overlay_row "$1")" || return 1
  IFS=$'\t' read -r _ _ location match platform sensitivity <<<"$row"
  if [[ "$sensitivity" != secret || "$match" != exact ]] || ! local_overlay_platform_matches "$platform" "$2"; then
    fail_test "Expected an exact secret slot for the $2 shell loader: $1"
  fi
  printf '%s\n' "$location"
}

render_template() {
  local template_path="$1"
  local output_path="$2"

  # --override-data-file injects the same fields that `.chezmoi.toml.tmpl`
  # would populate after `chezmoi init`. Without it, templates that read
  # .name / .email explode on a fresh CI runner where `chezmoi init` has
  # never run. Values are fake-but-well-formed; real users supply their
  # own at init time.
  chezmoi --source="$repo_root" \
    --override-data-file "$tmp_data_file" \
    execute-template \
    --file "$repo_root/$template_path" >"$output_path"
}

stage_omz_git_stub() {
  local stub_bin="$1"
  mkdir -p "$stub_bin"
  cat >"$stub_bin/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
target="${!#}"
printf '%s\n' "$target" >>"$OMZ_GIT_LOG"
mkdir -p "$target/.git"
EOF
  chmod +x "$stub_bin/git"
  ln -s "$(command -v zsh)" "$stub_bin/zsh"
}

stage_smoke_shell_resolver() {
  local fixture_home="$1" input="$2"
  local fixture_brew="$fixture_home/opt/homebrew/bin/brew"

  map_smoke_brew_prefixes "$input" "$fixture_home" >"$fixture_home/.local/share/oh-my-devenv/xdg.sh"
  mkdir -p "${fixture_brew%/*}"
  cat >"$fixture_brew" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"${SMOKE_BREW_LOG:-${0%/*}/brew.calls}"
STUB
  chmod +x "$fixture_brew"
}

assert_smoke_brew_call() {
  local brew_log="$1"
  if [[ "$(uname -s)" == Darwin ]]; then
    [[ -f "$brew_log" && "$(<"$brew_log")" == shellenv ]] \
      || fail_test "expected one fixture brew shellenv in $brew_log"
  fi
}

run_smoke_shell() {
  local brew_log="$1/opt/homebrew/bin/brew.calls" status=0
  shift
  rm -f "$brew_log"
  "$@" || status=$?
  assert_smoke_brew_call "$brew_log"
  return "$status"
}

fixture_bootstrap_env() {
  local fixture_home="$1"

  HOME="$fixture_home" XDG_CONFIG_HOME="$fixture_home/.config" \
    local_overlay_expand "$(local_overlay_location bootstrap_env)" exact
}

syntax_check() {
  local shell_name="$1"
  local file_path="$2"

  "$shell_name" -n "$file_path"
}

smoke_shellcheck() {
  if [[ "${SMOKE_SHELLCHECK:-true}" != false ]]; then
    shellcheck "$@"
  fi
}

assert_output_exact() {
  if ! diff -u "$1" "$2"; then
    fail_test "renderer output differed from its golden fixture"
  fi
}

fail_test() {
  log_error "$*"
  exit 1
}

assert_file_contains() {
  local file_path="$1"
  local expected="$2"

  if ! grep -Fq -- "$expected" "$file_path"; then
    fail_test "$file_path is missing expected content: $expected"
  fi
}

# Fail when find fails or prints any path. Pass the message, then find arguments.
assert_find_empty() {
  local message="$1"
  local found=""
  shift

  found="$(find "$@")" || fail_test "could not search with: find $*"
  [[ -z "$found" ]] || fail_test "$message"
}

assert_file_not_contains() {
  local file_path="$1"
  local unexpected="$2"
  local grep_status=0

  grep -Fq -- "$unexpected" "$file_path" || grep_status=$?
  case "$grep_status" in
    0) fail_test "$file_path contains unexpected content: $unexpected" ;;
    1) return 0 ;;
    *) fail_test "Could not search $file_path for unexpected content (grep exit $grep_status): $unexpected" ;;
  esac
}

# Run a command that must fail and keep its stderr for follow-up assertions.
expect_failure() {
  local error_file="$1"
  shift

  if "$@" >/dev/null 2>"$error_file"; then
    fail_test "command unexpectedly succeeded: $*"
  fi
}

# Stack fixtures default to one boolean. Pass name=value overrides and use
# name= to omit a key in a negative render case.
stack_fixture_data() {
  local format="$1" default_value="$2" section='data.stacks'
  shift 2
  if [[ "$format" == override-toml ]]; then section=stacks; fi
  local stack_name value override override_name separator=""

  for override in "$@"; do
    override_name="${override%%=*}"
    if [[ "$override_name" == *' '* || " $full_stacks " != *" $override_name "* ]]; then
      fail_test "unknown stack fixture override: '$override_name'"
    fi
  done

  if [[ "$format" == json ]]; then
    printf '{'
  else
    printf '[%s]\n' "$section"
  fi
  for stack_name in $full_stacks; do
    value="$default_value"
    for override in "$@"; do
      if [[ "${override%%=*}" == "$stack_name" ]]; then
        value="${override#*=}"
        break
      fi
    done
    [[ -n "$value" ]] || continue
    if [[ "$format" == json ]]; then
      printf '%s"%s":%s' "$separator" "$stack_name" "$value"
      separator=,
    else
      printf '%s = %s\n' "$stack_name" "$value"
    fi
  done
  if [[ "$format" == json ]]; then
    printf '}'
  fi
}

# Override only user data and the native platform facts. Templates obtain
# desktop support and the font family from the main source.
desktop_override_data() {
  local chezmoi_data="$1"

  printf '{"desktopBaseline":true,"stacks":%s,"chezmoi":%s}' "$full_stacks_json" "$chezmoi_data"
}

stage_completion_fixture() {
  completion_installer="$script_dir/install-shell-completions.sh"
  completion_manifest="$repo_root/bootstrap/manifests/shell/completions.txt"
  completion_stub_bin="$tmp_dir/completion-stub-bin"
  completion_system_fixture="$tmp_dir/completion-system"
  completion_brew_prefix="$tmp_dir/completion-brew"
  mkdir -p "$completion_stub_bin" "$completion_system_fixture/usr/share/bash-completion/completions" \
    "$completion_system_fixture/usr/share/zsh/vendor-completions" \
    "$completion_system_fixture/usr/share/zsh/site-functions" "$completion_brew_prefix/share/zsh/site-functions"
  printf '_bat() { COMPREPLY=(stub); }\ncomplete -F _bat batcat\n' \
    >"$completion_system_fixture/usr/share/bash-completion/completions/batcat"
  printf '#compdef batcat\n' >"$completion_system_fixture/usr/share/zsh/vendor-completions/_batcat"
  # macOS bat ships a completion. The Linux fixture exercises the batcat adapter.
  printf '#compdef bat\n' >"$completion_brew_prefix/share/zsh/site-functions/_bat"
  # Resolve a missing HOMEBREW_PREFIX through common.sh's brew_command route.
  cat >"$completion_stub_bin/brew" <<'EOF'
#!/bin/sh
[ "$1" = --prefix ] || exit 1
printf '%s\n' "$OH_MY_DEVENV_SMOKE_COMPLETION_ROOT/brew"
EOF
  chmod +x "$completion_stub_bin/brew"
  cat >"$completion_stub_bin/completion-generator" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
command_name="${0##*/}"
if [[ "$command_name" == gh ]]; then
  [[ $# == 3 && "$1" == completion && "$2" == -s && -d "${GH_CONFIG_DIR:-}" && -z "$(ls -A "$GH_CONFIG_DIR")" ]] || exit 1
  shell_name="$3"
else
  [[ $# == 2 ]] || exit 1
  shell_name="$2"
fi
[[ "$shell_name" == bash || "$shell_name" == zsh ]] || exit 1
case "$command_name:$1" in
  uv:generate-shell-completion | ruff:generate-shell-completion | uvx:--generate-shell-completion | \
  mise:completion | golangci-lint:completion | dlv:completion | chezmoi:completion | gh:completion | codex:completion) ;;
  *)
    printf 'Unexpected completion argv for %s: %s\n' "$command_name" "$*" >&2
    exit 1
    ;;
esac
if [[ "${FAIL_COMPLETION_FOR:-}" == "$command_name" ]]; then
  exit 1
fi
if [[ "$shell_name" == zsh ]]; then
  printf '#compdef %s\n_arguments "*:value:((stub))"\n' "$command_name"
else
  function_name="${command_name//-/_}_completion"
  printf '%s() { COMPREPLY=(stub); }\ncomplete -F %s %s\n' \
    "$function_name" "$function_name" "$command_name"
fi
EOF
  chmod +x "$completion_stub_bin/completion-generator"
  # Stub every command the production manifest lists. A command without a
  # generator adapter fails the install below, which is the documented contract.
  local production_completion_commands completion_command
  production_completion_commands="$(manifest_entries "$completion_manifest" | awk '{ print $1 }')"
  if [[ -z "$production_completion_commands" ]]; then
    fail_test "completion manifest declares no commands"
  fi
  while IFS= read -r completion_command; do
    ln -s completion-generator "$completion_stub_bin/$completion_command"
  done <<<"$production_completion_commands"
}

# Run the completion installer against stubbed generators and a fixture data
# directory. Use stage_completion_fixture first.
run_completion_installer() {
  local data_home="$1"
  shift
  if [[ $# == 3 && ("$1" == install || "$1" == check) ]]; then
    set -- "$@" "$full_stacks"
  fi

  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$data_home" \
    HOMEBREW_PREFIX="$completion_brew_prefix" \
    OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
    bash "$completion_installer" "$@"
}

# Golden payloads are UTF-8 with explicit newline and ESC escapes.
output_expected() {
  local mode stream level bytes
  while IFS=$'\t' read -r mode stream level bytes; do
    if [[ "$mode" == "$1" && "$stream" == "$2" && ($# -lt 3 || "$level" == "$3") ]]; then
      printf '%b' "$bytes"
    fi
  done <"$output_fixtures/cli-output.tsv"
}

output_label() {
  local expected
  expected="$(output_expected plain "$1" "$2")"
  expected="${expected#"  "}"
  printf '%s' "${expected%% *}"
}

smoke_phase() {
  if [[ -n "${log_phase_started:-}" ]]; then log_phase_done; fi
  log_phase "$1"
}

file_mode() {
  if [[ "$(uname -s)" == Darwin ]]; then
    stat -f '%Lp' "$1"
  else
    stat -c '%a' "$1"
  fi
}

# shellcheck disable=SC2034
if [[ "${1:-}" != runner ]]; then
  bootstrap_dir="$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd)"
  repo_root="$(cd "$bootstrap_dir/.." && pwd)"
  smoke_source="${SMOKE_SOURCE:?Run this phase with bootstrap/scripts/run-smoke-tests.sh}"
  script_dir="$smoke_source/bootstrap/scripts"
  tmp_dir="$(mktemp -d "${SMOKE_RUN_DIR:?}/phase.XXXXXX")"
  trap 'cleanup_phase "$?"' EXIT

  export NO_COLOR=1
  export HOME="$tmp_dir/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  export XDG_DATA_HOME="$HOME/.local/share"
  export XDG_STATE_HOME="$HOME/.local/state"
  export XDG_CACHE_HOME="$HOME/.cache"
  export XDG_RUNTIME_DIR="$tmp_dir/runtime"
  export TMPDIR="$tmp_dir"
  mkdir -p "$HOME"
  mkdir -m 700 "$XDG_RUNTIME_DIR"

  # shellcheck source=bootstrap/scripts/common.sh
  source "$script_dir/common.sh"
  xdg_resolver="$repo_root/dot_local/share/oh-my-devenv/xdg.sh"
  smoke_xdg_resolver="$smoke_source/dot_local/share/oh-my-devenv/xdg.sh"
  output_fixtures="$bootstrap_dir/tests/fixtures"
  git_minimum="$(<"$bootstrap_dir/manifests/git-min-version.txt")"
  require_command git
  if [[ "$1" == docs ]]; then return; fi

  require_command chezmoi
  require_command bash
  require_command zsh
  require_command sh
  require_command script
  if [[ "${SMOKE_SHELLCHECK:-true}" != false ]]; then
    require_command shellcheck
  fi

  # shellcheck source=bootstrap/scripts/desktop-font.sh
  source "$script_dir/desktop-font.sh"
  # shellcheck source=bootstrap/scripts/go-tools.sh
  source "$script_dir/go-tools.sh"
  # shellcheck source=bootstrap/scripts/stack-selection.sh
  source "$script_dir/stack-selection.sh"
  # shellcheck source=bootstrap/scripts/uv-tools.sh
  source "$script_dir/uv-tools.sh"
  full_stacks="$(read_known_stacks | paste -sd ' ' -)"
  full_stacks_json="$(stack_fixture_data json true)"

  desktop_font_manifest="$bootstrap_dir/manifests/desktop/maple-mono-nf-cn.env"
  desktop_font_manifest_load "$desktop_font_manifest"
  tmp_data_file="$tmp_dir/chezmoi-data.toml"
  {
    printf 'name = "Smoke Tests"\nemail = "smoke@example.com"\ndesktopBaseline = true\n'
    stack_fixture_data override-toml true
  } >"$tmp_data_file"

  plain_ok_label="$(output_label stdout ok)"
  plain_skip_label="$(output_label stdout skip)"
  plain_would_label="$(output_label stdout would)"
  plain_next_label="$(output_label stdout next)"
  plain_missing_label="$(output_label stderr missing)"
  plain_error_label="$(output_label stderr error)"
  plain_failed_label="$(output_label stderr summary_failed)"

  # Synthetic chezmoi platform data for boundary renders. --override-data merges
  # into the host data, so every osRelease field the templates read is explicit.
  darwin_chezmoi_data='{"os":"darwin","osRelease":null,"kernel":null}'
  windows_chezmoi_data='{"os":"windows","osRelease":null,"kernel":null}'
  supported_linux_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"linux"}}'
  debian_chezmoi_data='{"os":"linux","osRelease":{"id":"debian","versionID":"13","idLike":""},"kernel":{"osrelease":"linux"}}'
  wsl_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"microsoft-standard-WSL2"}}'
  unsupported_chezmoi_data='{"os":"linux","osRelease":{"id":"unsupported-smoke-distro","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'

  # Render every hook for synthetic platforms so each package-manager and desktop
  # template arm is syntax-checked and linted on any host.
  hook_platforms=(
    "macos|$darwin_chezmoi_data"
    "ubuntu|$supported_linux_chezmoi_data"
    "debian|$debian_chezmoi_data"
    'arch|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'
    "wsl|$wsl_chezmoi_data"
    "unsupported|$unsupported_chezmoi_data"
  )
fi
