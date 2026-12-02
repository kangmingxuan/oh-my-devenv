#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bootstrap_dir="$(cd "$script_dir/.." && pwd)"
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

# shellcheck disable=SC1091
source "$script_dir/common.sh"
# shellcheck disable=SC1091
source "$script_dir/stack-selection.sh"
# shellcheck disable=SC1091
source "$script_dir/uv-tools.sh"
full_stacks="$(read_known_stacks | paste -sd ' ' -)"
# shellcheck disable=SC1091
source "$script_dir/local-overlays.sh"

require_command() {
  local command_name="$1"

  if ! command -v "$command_name" >/dev/null 2>&1; then
    log_error "required command not found: $command_name"
    exit 1
  fi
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

syntax_check() {
  local shell_name="$1"
  local file_path="$2"

  "$shell_name" -n "$file_path"
}

shellcheck_rendered_bash() {
  local file_path="$1"

  shellcheck -s bash -e SC1091 "$file_path"
}

fail_test() {
  log_error "$*"
  exit 1
}

assert_desktop_platform_support() {
  local override_data="$1"
  local expected="$2"
  local actual=""

  actual="$(
    chezmoi --source="$repo_root" \
      --override-data "$override_data" \
      execute-template '{{ includeTemplate "desktop-platform-supported" . }}'
  )"
  if [[ "$actual" != "$expected" ]]; then
    fail_test "desktop platform detection returned '$actual'; expected '$expected' for $override_data"
  fi
}

assert_file_contains() {
  local file_path="$1"
  local expected="$2"

  if ! grep -Fq -- "$expected" "$file_path"; then
    fail_test "$file_path is missing expected content: $expected"
  fi
}

assert_file_not_contains() {
  local file_path="$1"
  local unexpected="$2"

  if grep -Fq -- "$unexpected" "$file_path"; then
    fail_test "$file_path contains unexpected content: $unexpected"
  fi
}

# Run a command that must fail and keep its stderr for follow-up assertions.
expect_failure() {
  local error_file="$1"
  shift

  if "$@" >/dev/null 2>"$error_file"; then
    fail_test "command unexpectedly succeeded: $*"
  fi
}

# Override only user data and the native platform facts. Templates obtain
# desktop support and the font family from the main source.
desktop_override_data() {
  local chezmoi_data="$1"

  printf '{"desktopBaseline":true,"stacks":{"go":true,"node":true,"python-tools":true,"agents":true},"chezmoi":%s}' "$chezmoi_data"
}

# Run the completion installer against stubbed generators and a fixture data
# directory. Globals are assigned in the completion section below.
run_completion_installer() {
  local data_home="$1"
  shift
  if [[ $# == 3 && ( "$1" == install || "$1" == check ) ]]; then
    set -- "$@" "$full_stacks"
  fi

  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$data_home" \
    HOMEBREW_PREFIX="$completion_brew_prefix" \
    OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
    bash "$completion_installer" "$@"
}

assert_toml_section_contains() {
  local file_path="$1"
  local section_name="$2"
  local expected="$3"
  local section_header="[$section_name]"

  if ! awk -v section_header="$section_header" -v expected="$expected" '
    $0 == section_header { in_section = 1; next }
    /^\[[^]]+\]/ && in_section { exit }
    in_section && index($0, expected) { found = 1 }
    END { exit found ? 0 : 1 }
  ' "$file_path"; then
    fail_test "$file_path section [$section_name] is missing expected content: $expected"
  fi
}

# The zsh-completions fallback must sit after user completions and before
# oh-my-zsh runs compinit.
check_zsh_completions_fpath_order() {
  local rendered_zshrc="$1"
  local fallback_path="$2"
  local user_fpath_line=""
  local fallback_fpath_line=""
  local omz_source_line=""

  # shellcheck disable=SC2016
  user_fpath_line="$(grep -nF 'fpath=("$XDG_DATA_HOME/zsh/site-functions" $fpath)' "$rendered_zshrc" | cut -d: -f1)"
  fallback_fpath_line="$(grep -nF "$fallback_path" "$rendered_zshrc" | cut -d: -f1)"
  # shellcheck disable=SC2016
  omz_source_line="$(grep -nF 'source "$ZSH/oh-my-zsh.sh"' "$rendered_zshrc" | cut -d: -f1)"
  if [[ -z "$user_fpath_line" || -z "$fallback_fpath_line" || -z "$omz_source_line" \
    || "$user_fpath_line" -ge "$fallback_fpath_line" || "$fallback_fpath_line" -ge "$omz_source_line" ]]; then
    fail_test "Zsh completion fpath precedence must be user, system/oh-my-zsh, then zsh-completions fallback"
  fi
}

check_oh_my_zsh_manifest_contract() {
  local manifest="$1"
  local rendered_zshrc="$2"
  local entry=""
  local plugin_repo=""
  local plugin_path=""
  local extra_field=""
  local plugin_name=""

  while IFS= read -r entry; do
    read -r plugin_repo plugin_path extra_field <<<"$entry"

    if [[ -z "$plugin_repo" || -z "$plugin_path" || -n "$extra_field" ]]; then
      fail_test "Invalid oh-my-zsh plugin entry in $manifest: $entry"
    fi

    plugin_name="${plugin_path##*/}"

    if [[ "$plugin_name" == "zsh-completions" ]]; then
      assert_file_not_contains "$rendered_zshrc" "    zsh-completions"
      check_zsh_completions_fpath_order "$rendered_zshrc" "$plugin_path/src"
      continue
    fi

    assert_file_contains "$rendered_zshrc" "    $plugin_name"
  done < <(manifest_entries "$manifest")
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

# Golden payloads are UTF-8 with explicit newline and ESC escapes.
output_fixtures="$bootstrap_dir/tests/fixtures"
output_expected() {
  local mode stream level bytes
  while IFS=$'\t' read -r mode stream level bytes; do
    if [[ "$mode" == "$1" && "$stream" == "$2" && ( $# -lt 3 || "$level" == "$3" ) ]]; then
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

plain_ok_label="$(output_label stdout ok)"
plain_skip_label="$(output_label stdout skip)"
plain_would_label="$(output_label stdout would)"
plain_next_label="$(output_label stdout next)"
plain_missing_label="$(output_label stderr missing)"
plain_error_label="$(output_label stderr error)"
plain_failed_label="$(output_label stderr summary_failed)"

output_pty() {
  local scenario="$1"
  shift
  local -a runner
  if [[ "$(uname -s)" == Darwin ]]; then
    runner=(script -q /dev/null bash "$output_fixtures/cli-output.sh")
  else
    # shellcheck disable=SC2016
    runner=(script -q -e -c 'bash "$OUTPUT_HARNESS"' /dev/null)
  fi
  # Remove PTY line discipline CR and the macOS script EOF echo.
  env -u CI -u NO_COLOR -u NO_LOGO -u COLORTERM -u WT_SESSION TERM=xterm     OUTPUT_COMMON="$script_dir/common.sh" OUTPUT_HARNESS="$output_fixtures/cli-output.sh"     OUTPUT_CASE="$scenario" OUTPUT_REDIRECTED="$tmp_dir/output.redirected"     "$@" "${runner[@]}" </dev/null | tr -d '\r' | sed "1s/^\\^D$(printf '\b\b')//"
}

assert_output_exact() {
  if ! diff -u "$1" "$2"; then
    fail_test "renderer output differed from its golden fixture"
  fi
}

log_phase "Testing CLI output bytes and terminal behavior..."
for output_mode in plain rich; do
  for output_stream in stdout stderr; do
    output_expected "$output_mode" "$output_stream" >"$tmp_dir/$output_mode.$output_stream"
  done
  cat "$tmp_dir/$output_mode.stdout" "$tmp_dir/$output_mode.stderr" >"$tmp_dir/$output_mode.merged"
done

OUTPUT_CASE=plain OUTPUT_COMMON="$script_dir/common.sh" NO_COLOR='' CI='' TERM=xterm   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr"
assert_output_exact "$tmp_dir/plain.stdout" "$tmp_dir/output.stdout"
assert_output_exact "$tmp_dir/plain.stderr" "$tmp_dir/output.stderr"
output_pty rich >"$tmp_dir/output.terminal"
assert_output_exact "$tmp_dir/rich.merged" "$tmp_dir/output.terminal"

for output_override in NO_COLOR=anything CI=anything TERM=dumb; do
  output_pty rich "$output_override" >"$tmp_dir/output.terminal"
  assert_output_exact "$tmp_dir/plain.merged" "$tmp_dir/output.terminal"
done
for output_stream in stdout stderr; do
  if [[ "$output_stream" == stdout ]]; then terminal_stream=stderr; else terminal_stream=stdout; fi
  output_pty "${output_stream}_redirected" >"$tmp_dir/output.terminal"
  assert_output_exact "$tmp_dir/plain.$output_stream" "$tmp_dir/output.redirected"
  assert_output_exact "$tmp_dir/rich.$terminal_stream" "$tmp_dir/output.terminal"
done

banner_span="$(awk 'length > width {width = length} END {print width}' "$bootstrap_dir/assets/banner-wide.txt")"
output_esc=$'\033'
for output_art in wide narrow; do
  if [[ "$output_art" == wide ]]; then columns=$((banner_span + 2)); else columns=$((banner_span + 1)); fi
  art_path="$bootstrap_dir/assets/banner-$output_art.txt"
  art_width="$(awk 'length > width {width = length} END {print width}' "$art_path")"
  {
    cat "$art_path"
    for subtitle in 'bootstrap your dev env at lightning speed' 'Fixture OS, arm64'; do
      printf '%*s%s\n' "$((art_width - ${#subtitle}))" '' "$subtitle"
    done
    printf '\n'
  } >"$tmp_dir/banner.expected"
  output_pty banner "COLUMNS=$columns" NO_COLOR=1 >"$tmp_dir/banner.plain"
  assert_output_exact "$tmp_dir/banner.expected" "$tmp_dir/banner.plain"

  for output_color in COLORTERM=truecolor COLORTERM=24bit WT_SESSION=fixture WT_SESSION= COLORTERM=; do
    output_pty banner "COLUMNS=$columns" "$output_color" >"$tmp_dir/banner.rich"
    if [[ "$output_color" == COLORTERM= ]]; then
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[35m"
      assert_file_not_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;"
    else
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;255;95;175m"
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;175;135;255m"
    fi
    assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[2mbootstrap your dev env at lightning speed"
    if grep -Eq "${output_esc}\\[(35|38;2;[0-9;]+)m " "$tmp_dir/banner.rich"; then
      fail_test "banner applied color to an art space"
    fi
    sed -E "s/${output_esc}\\[[0-9;]+m//g" "$tmp_dir/banner.rich" >"$tmp_dir/banner.visible"
    assert_output_exact "$tmp_dir/banner.expected" "$tmp_dir/banner.visible"
  done
done
for output_override in NO_LOGO=1 CI=anything; do
  output_pty banner "$output_override" >"$tmp_dir/banner.hidden"
  [[ ! -s "$tmp_dir/banner.hidden" ]] || fail_test "$output_override must hide the banner"
done
OUTPUT_CASE=banner OUTPUT_COMMON="$script_dir/common.sh"   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/banner.redirected"
[[ ! -s "$tmp_dir/banner.redirected" ]] || fail_test "redirected stdout must hide the banner"

output_status=0
OUTPUT_CASE=failure OUTPUT_COMMON="$script_dir/common.sh"   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr" || output_status=$?
[[ "$output_status" == 7 && ! -s "$tmp_dir/output.stdout" ]] || fail_test "error trap did not preserve child exit 7"
assert_file_contains "$tmp_dir/output.stderr" "$plain_error_label Bootstrap step failed (exit 7)."
assert_file_contains "$tmp_dir/output.stderr" '    script: fixture, line '
log_phase_done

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

# Use the production ignore template in a source with only sentinel writes.
# Running a broken guard must never reach real bootstrap commands.
guard_source="$tmp_dir/stack-guard-source"
guard_home="$tmp_dir/stack-guard-home"
guard_config="$tmp_dir/stack-guard.toml"
mkdir -p "$guard_source/.chezmoiscripts" "$guard_home"
cp "$repo_root/.chezmoiignore" "$guard_source/"
cp -R "$repo_root/.chezmoitemplates" "$guard_source/"
printf 'sentinel\n' >"$guard_source/dot_stack-guard"
printf '#!/bin/bash\ntouch "%s/.hook-ran"\n' "$guard_home" >"$guard_source/.chezmoiscripts/run_before_guard.sh"
mkdir -p "$guard_source/bootstrap/manifests"
cp "$repo_root/bootstrap/manifests/stacks.txt" "$guard_source/bootstrap/manifests/"
for guard_key in $full_stacks; do
  for guard_value in missing nonboolean; do
    {
      printf '[data]\ndesktopBaseline = false\n[data.stacks]\n'
      for stack_key in $full_stacks; do
        if [[ "$stack_key" != "$guard_key" ]]; then
          printf '%s = true\n' "$stack_key"
        elif [[ "$guard_value" == nonboolean ]]; then
          printf '%s = "false"\n' "$stack_key"
        fi
      done
    } >"$guard_config"
    expect_failure "$tmp_dir/stack-guard.err" chezmoi --config="$guard_config" --source="$guard_source" \
      --destination="$guard_home" --persistent-state="$tmp_dir/stack-guard.boltdb" apply
    assert_file_contains "$tmp_dir/stack-guard.err" "stacks.$guard_key"
    assert_file_contains "$tmp_dir/stack-guard.err" 'chezmoi init'
    [[ ! -e "$guard_home/.stack-guard" && ! -e "$guard_home/.hook-ran" ]] \
      || fail_test "invalid stacks.$guard_key reached managed writes or a before hook"
  done
done

# Synthetic chezmoi platform data for boundary renders. --override-data merges
# into the host data, so every osRelease field the templates read is explicit.
darwin_chezmoi_data='{"os":"darwin","osRelease":null,"kernel":null}'
windows_chezmoi_data='{"os":"windows","osRelease":null,"kernel":null}'
supported_linux_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"linux"}}'
wsl_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"microsoft-standard-WSL2"}}'
unsupported_chezmoi_data='{"os":"linux","osRelease":{"id":"unsupported-smoke-distro","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'

# Literal strings asserted against rendered templates.
shared_secrets_literal="$(local_overlay_location secrets)"
env_overlay_literal="$(local_overlay_location env)"
bootstrap_overlay_literal="$(local_overlay_location bootstrap_env)"
zsh_overlay_literal="$(local_overlay_location zshrc)"
bash_overlay_literal="$(local_overlay_location bashrc)"
gitconfig_overlay_literal="$(local_overlay_location gitconfig)"
ssh_overlay_literal="$(local_overlay_location ssh_config)"
ghostty_overlay_literal="$(local_overlay_location ghostty)"
gitconfig_include_path="$(local_overlay_expand "$gitconfig_overlay_literal" exact)"
gitconfig_include_literal="path = \"$gitconfig_include_path\""
ssh_include_literal="Include ~/${ssh_overlay_literal#\$HOME/}"
ghostty_include_literal="config-file = ?${ghostty_overlay_literal##*/}"
# shellcheck disable=SC2016
xdg_source_literal='source "$HOME/.local/share/oh-my-devenv/xdg.sh"'

smoke_phase() {
  if [[ -n "${log_phase_started:-}" ]]; then log_phase_done; fi
  log_phase "$1"
}

# The renderer test closed its own phase.
unset log_phase_started
smoke_phase "Checking unsupported XDG_CONFIG_HOME rejection..."
render_template .chezmoiscripts/run_before_00-banner.sh.tmpl "$tmp_dir/xdg-banner.sh"
for unsupported_xdg in "$tmp_dir/custom-config" "relative/config" "" "$tmp_dir/home/.config/"; do
  for xdg_entrypoint in "$tmp_dir/xdg-banner.sh" "$script_dir/check.sh"; do
    expect_failure "$tmp_dir/unsupported-xdg.err" env -i PATH="$PATH" HOME="$tmp_dir/home" \
      XDG_CONFIG_HOME="$unsupported_xdg" bash "$xdg_entrypoint"
    assert_file_contains "$tmp_dir/unsupported-xdg.err" "unsupported XDG_CONFIG_HOME='$unsupported_xdg'"
    assert_file_contains "$tmp_dir/unsupported-xdg.err" "$tmp_dir/home/.config"
  done
done

# Exercise chezmoi's actual before-script boundary, including a later hook.
# All files, state, and script outputs remain under the fixture HOME.
banner_source="$tmp_dir/banner-source"
banner_home="$tmp_dir/banner-home"
banner_config="$tmp_dir/banner-config.toml"
mkdir -p "$banner_source/.chezmoiscripts" "$banner_home"
: >"$banner_config"
cp "$tmp_dir/xdg-banner.sh" "$banner_source/.chezmoiscripts/run_before_00-banner.sh"
printf 'updated\n' >"$banner_source/dot_existing"
printf 'created\n' >"$banner_source/dot_new"
# shellcheck disable=SC2016
printf '#!/bin/bash\nprintf ran >"$HOME/later-hook"\n' \
  >"$banner_source/.chezmoiscripts/run_before_10-marker.sh"
for unsupported_xdg in "$tmp_dir/custom-config" "relative/config" "" "$banner_home/.config/"; do
  printf 'original\n' >"$banner_home/.existing"
  expect_failure "$tmp_dir/banner-apply.err" env -i PATH="$PATH" HOME="$banner_home" \
    XDG_CONFIG_HOME="$unsupported_xdg" chezmoi --config="$banner_config" \
    --source="$banner_source" --destination="$banner_home" \
    --persistent-state="$tmp_dir/banner-state.boltdb" apply --force
  assert_file_contains "$tmp_dir/banner-apply.err" "unsupported XDG_CONFIG_HOME='$unsupported_xdg'"
  [[ "$(cat "$banner_home/.existing")" == original && ! -e "$banner_home/.new" && ! -e "$banner_home/later-hook" ]] \
    || fail_test "a rejected XDG_CONFIG_HOME changed targets or ran a later hook"
done
for supported_xdg_mode in unset default; do
  supported_xdg_env=()
  if [[ "$supported_xdg_mode" == default ]]; then
    supported_xdg_env=(XDG_CONFIG_HOME="$banner_home/.config")
  fi
  env -i PATH="$PATH" HOME="$banner_home" ${supported_xdg_env[@]+"${supported_xdg_env[@]}"} \
    chezmoi --config="$banner_config" --source="$banner_source" --destination="$banner_home" \
    --persistent-state="$tmp_dir/banner-state.boltdb" apply --force >/dev/null
  [[ "$(cat "$banner_home/.existing")" == updated && -f "$banner_home/.new" && -f "$banner_home/later-hook" ]] \
    || fail_test "supported XDG_CONFIG_HOME did not allow apply"
done

smoke_phase "Checking XDG directory resolution..."
xdg_resolver="$repo_root/dot_local/share/oh-my-devenv/xdg.sh"
syntax_check bash "$xdg_resolver"
syntax_check zsh "$xdg_resolver"
shellcheck -s bash "$xdg_resolver"
# shellcheck disable=SC2016
resolve_xdg_command='source "$1"; oh_my_devenv_setup_xdg_config_home; printf "%s\n" "$XDG_CONFIG_HOME"'

default_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  bash -c "$resolve_xdg_command" \
  _ "$xdg_resolver")"
if [[ "$default_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "unset XDG_CONFIG_HOME resolved to '$default_xdg'"
fi

empty_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="" \
  bash -c "$resolve_xdg_command" \
  _ "$xdg_resolver" 2>"$tmp_dir/empty-xdg.err")"
if [[ "$empty_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "empty XDG_CONFIG_HOME resolved to '$empty_xdg'"
fi
assert_file_contains "$tmp_dir/empty-xdg.err" "ignoring unsupported XDG_CONFIG_HOME=''"

custom_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  XDG_CONFIG_HOME="$tmp_dir/custom-config" \
  bash -c "$resolve_xdg_command" \
  _ "$xdg_resolver" 2>"$tmp_dir/custom-xdg.err")"
if [[ "$custom_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "absolute XDG_CONFIG_HOME resolved to '$custom_xdg'"
fi

assert_file_contains "$tmp_dir/custom-xdg.err" "ignoring unsupported XDG_CONFIG_HOME='$tmp_dir/custom-config'"

relative_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  XDG_CONFIG_HOME="relative/config" \
  bash -c "$resolve_xdg_command" \
  _ "$xdg_resolver" 2>"$tmp_dir/relative-xdg.err")"
if [[ "$relative_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "relative XDG_CONFIG_HOME resolved to '$relative_xdg'"
fi
assert_file_contains "$tmp_dir/relative-xdg.err" "ignoring unsupported XDG_CONFIG_HOME='relative/config'"

for resolver_shell in bash zsh; do
  # shellcheck disable=SC2016
  env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/custom-config" \
    "$resolver_shell" -c 'source "$1"; oh_my_devenv_setup_xdg_config_home; oh_my_devenv_setup_xdg_config_home' \
    _ "$xdg_resolver" 2>"$tmp_dir/xdg-once.err"
  [[ "$(wc -l <"$tmp_dir/xdg-once.err")" -eq 1 ]] || fail_test "$resolver_shell must warn once after normalizing XDG_CONFIG_HOME"
done

# shellcheck disable=SC2016
resolve_xdg_data_command='source "$1"; oh_my_devenv_setup_xdg_data_home; printf "%s\n" "$XDG_DATA_HOME"'
default_xdg_data="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  bash -c "$resolve_xdg_data_command" _ "$xdg_resolver")"
if [[ "$default_xdg_data" != "$tmp_dir/home/.local/share" ]]; then
  fail_test "unset XDG_DATA_HOME resolved to '$default_xdg_data'"
fi
relative_xdg_data="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_DATA_HOME="relative/data" \
  bash -c "$resolve_xdg_data_command" _ "$xdg_resolver" 2>"$tmp_dir/relative-xdg-data.err")"
if [[ "$relative_xdg_data" != "$tmp_dir/home/.local/share" ]]; then
  fail_test "relative XDG_DATA_HOME resolved to '$relative_xdg_data'"
fi
assert_file_contains "$tmp_dir/relative-xdg-data.err" "ignoring relative XDG_DATA_HOME=relative/data"

mkdir -p "$tmp_dir/home/.config/oh-my-devenv"
printf '%s\n' 'export OH_MY_DEVENV_SMOKE_SHELL=loaded' >"$tmp_dir/home/.config/oh-my-devenv/env.sh"
printf '%s\n' 'export OH_MY_DEVENV_SMOKE_BOOTSTRAP=loaded' >"$tmp_dir/home/.config/oh-my-devenv/bootstrap.env"
# shellcheck disable=SC2016
source_env_command='source "$1"; oh_my_devenv_setup_xdg_dirs; oh_my_devenv_source_env_file "$XDG_CONFIG_HOME/oh-my-devenv/env.sh"; printf "%s:%s\n" "${OH_MY_DEVENV_SMOKE_SHELL:-unset}" "${OH_MY_DEVENV_SMOKE_BOOTSTRAP:-unset}"'
loaded_env="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/home/.config" \
  bash -c "$source_env_command" \
  _ "$xdg_resolver")"
if [[ "$loaded_env" != "loaded:unset" ]]; then
  fail_test "shell env consumer boundary returned '$loaded_env'"
fi

# shellcheck disable=SC2016
source_bootstrap_command='source "$1"; printf "%s:%s\n" "${OH_MY_DEVENV_SMOKE_SHELL:-unset}" "${OH_MY_DEVENV_SMOKE_BOOTSTRAP:-unset}"'
loaded_bootstrap="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/home/.config" \
  bash -c "$source_bootstrap_command" \
  _ "$repo_root/bootstrap/scripts/common.sh")"
if [[ "$loaded_bootstrap" != "unset:loaded" ]]; then
  fail_test "bootstrap env consumer boundary returned '$loaded_bootstrap'"
fi

for guarded_env_name in env.sh bootstrap.env; do
  guarded_env_home="$tmp_dir/$guarded_env_name-must-not-move-xdg"
  guarded_env_root="$guarded_env_home/.config"
  mkdir -p "$guarded_env_root/oh-my-devenv"
  printf '%s\n' 'unset XDG_CONFIG_HOME' >"$guarded_env_root/oh-my-devenv/$guarded_env_name"
  # shellcheck disable=SC2016
  source_moving_env_command='source "$1"; oh_my_devenv_setup_xdg_dirs; if oh_my_devenv_source_env_file "$XDG_CONFIG_HOME/oh-my-devenv/$2"; then exit 1; fi; printf "%s\n" "$XDG_CONFIG_HOME"'
  restored_xdg="$(HOME="$guarded_env_home" XDG_CONFIG_HOME="$guarded_env_root" \
    bash -c "$source_moving_env_command" \
    _ "$xdg_resolver" "$guarded_env_name" 2>"$tmp_dir/$guarded_env_name-moved-xdg.err")"
  if [[ "$restored_xdg" != "$guarded_env_root" ]]; then
    fail_test "$guarded_env_name changed XDG_CONFIG_HOME to '$restored_xdg' despite the guard"
  fi
  assert_file_contains "$tmp_dir/$guarded_env_name-moved-xdg.err" "must not change XDG_CONFIG_HOME"
done

smoke_phase "Rendering and checking shell templates..."
render_template dot_zshrc.tmpl "$tmp_dir/dot_zshrc"
syntax_check zsh "$tmp_dir/dot_zshrc"
assert_file_contains "$tmp_dir/dot_zshrc" "$shared_secrets_literal"
assert_file_contains "$tmp_dir/dot_zshrc" "$zsh_overlay_literal"
synthetic_macos_zshrc="$tmp_dir/dot_zshrc.macos"
chezmoi --source="$repo_root" \
  --override-data '{"chezmoi":{"os":"darwin","osRelease":null,"kernel":null}}' \
  execute-template --file "$repo_root/dot_zshrc.tmpl" >"$synthetic_macos_zshrc"
syntax_check zsh "$synthetic_macos_zshrc"
# shellcheck disable=SC2016
assert_file_contains "$synthetic_macos_zshrc" 'fpath+=("$HOMEBREW_PREFIX/share/zsh/site-functions")'

syntax_check zsh "$repo_root/dot_zprofile"

render_template dot_zsh/env.zsh.tmpl "$tmp_dir/env.zsh"
syntax_check zsh "$tmp_dir/env.zsh"
assert_file_contains "$tmp_dir/env.zsh" "$xdg_source_literal"
assert_file_contains "$tmp_dir/env.zsh" "oh_my_devenv_setup_xdg_dirs"
assert_file_contains "$tmp_dir/env.zsh" "oh_my_devenv_source_env_file"
assert_file_contains "$tmp_dir/env.zsh" "$env_overlay_literal"
assert_file_not_contains "$tmp_dir/env.zsh" "$bootstrap_overlay_literal"
assert_file_not_contains "$tmp_dir/env.zsh" "$shared_secrets_literal"
assert_file_not_contains "$tmp_dir/env.zsh" "$zsh_overlay_literal"

# The oh-my-zsh location comes from the shared resolver; inherited ZSH and
# ZSH_CUSTOM values must not redirect the zshrc or the installer.
omz_home="$tmp_dir/omz-home"
omz_elsewhere="$tmp_dir/omz-elsewhere"
mkdir -p "$omz_home/.zsh" "$omz_home/.local/share/oh-my-devenv" "$tmp_dir/omz-empty-config"
cp "$xdg_resolver" "$omz_home/.local/share/oh-my-devenv/xdg.sh"
cp "$tmp_dir/env.zsh" "$omz_home/.zsh/env.zsh"
cp "$tmp_dir/dot_zshrc" "$omz_home/.zshrc"
omz_dir="$(HOME="$omz_home" bash -c 'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$xdg_resolver")"
mkdir -p "$omz_dir"
# The stub stops the shell after reporting, so the rest of the zshrc never
# initializes host tools such as mise or fzf.
# shellcheck disable=SC2016
printf 'print -r -- "$ZSH|$ZSH_CUSTOM"\nexit 0\n' >"$omz_dir/oh-my-zsh.sh"
# shellcheck disable=SC2016
omz_loaded="$(env -i HOME="$omz_home" PATH=/usr/bin:/bin XDG_CONFIG_HOME="$omz_home/.config" \
  ZSH="$omz_elsewhere" ZSH_CUSTOM="$omz_elsewhere/custom" \
  zsh -fc 'source "$HOME/.zshrc"')"
[[ "$omz_loaded" == "$omz_dir|$omz_dir/custom" ]] \
  || fail_test "zshrc loaded oh-my-zsh as '$omz_loaded'; expected '$omz_dir|$omz_dir/custom'"

omz_stub_bin="$tmp_dir/omz-stub-bin"
omz_git_log="$tmp_dir/omz-git.log"
mkdir -p "$omz_stub_bin"
cat >"$omz_stub_bin/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
target="${!#}"
printf '%s\n' "$target" >>"$OMZ_GIT_LOG"
mkdir -p "$target/.git"
EOF
chmod +x "$omz_stub_bin/git"
ln -s "$(command -v zsh)" "$omz_stub_bin/zsh"
printf '%s\n' 'example/plugin plugins/example-plugin' >"$tmp_dir/omz-plugins.txt"
env -i HOME="$omz_home" PATH="$omz_stub_bin:/usr/bin:/bin" XDG_CONFIG_HOME="$omz_home/.config" \
  ZSH="$omz_elsewhere" ZSH_CUSTOM="$omz_elsewhere/custom" OMZ_GIT_LOG="$omz_git_log" \
  bash "$repo_root/bootstrap/scripts/install-oh-my-zsh-assets.sh" "$tmp_dir/omz-plugins.txt" >/dev/null
printf '%s\n' "$omz_dir/custom/plugins/example-plugin" >"$tmp_dir/omz-git.expected"
# The fixture oh-my-zsh directory already exists without .git, so only the
# plugin is cloned; the installer must target the resolved custom directory.
cmp -s "$tmp_dir/omz-git.expected" "$omz_git_log" \
  || fail_test "oh-my-zsh installer cloned into: $(<"$omz_git_log")"
[[ ! -e "$omz_elsewhere" ]] || fail_test "oh-my-zsh installer followed an inherited ZSH or ZSH_CUSTOM"

render_template dot_bashrc.tmpl "$tmp_dir/dot_bashrc"
syntax_check bash "$tmp_dir/dot_bashrc"
shellcheck_rendered_bash "$tmp_dir/dot_bashrc"
assert_file_contains "$tmp_dir/dot_bashrc" "$shared_secrets_literal"
assert_file_contains "$tmp_dir/dot_bashrc" "$bash_overlay_literal"

render_template dot_bash/env.bash.tmpl "$tmp_dir/env.bash"
syntax_check bash "$tmp_dir/env.bash"
shellcheck_rendered_bash "$tmp_dir/env.bash"
assert_file_contains "$tmp_dir/env.bash" "$xdg_source_literal"
assert_file_contains "$tmp_dir/env.bash" "oh_my_devenv_setup_xdg_dirs"
assert_file_contains "$tmp_dir/env.bash" "oh_my_devenv_source_env_file"
assert_file_contains "$tmp_dir/env.bash" "$env_overlay_literal"
assert_file_not_contains "$tmp_dir/env.bash" "$bootstrap_overlay_literal"
assert_file_not_contains "$tmp_dir/env.bash" "$shared_secrets_literal"
assert_file_not_contains "$tmp_dir/env.bash" "$bash_overlay_literal"

syntax_check sh "$repo_root/dot_profile"
syntax_check bash "$repo_root/dot_bash_profile"

# Login shells must load the shared overlay even though .bashrc returns early
# for non-interactive shells. Source the exact login entry in a clean Bash
# without host /etc/profile or dotfiles; every managed dependency is a fixture.
login_home="$tmp_dir/login-home"
mkdir -p "$login_home/.bash" "$login_home/.config/oh-my-devenv" "$login_home/.local/share/oh-my-devenv"
cp "$repo_root/dot_bash_profile" "$login_home/.bash_profile"
cp "$repo_root/dot_profile" "$login_home/.profile"
cp "$xdg_resolver" "$login_home/.local/share/oh-my-devenv/xdg.sh"
cp "$tmp_dir/env.bash" "$login_home/.bash/env.bash"
cp "$tmp_dir/dot_bashrc" "$login_home/.bashrc"
printf 'overlay_probe() { printf "loaded"; }\n' >"$login_home/.config/oh-my-devenv/env.sh"
# shellcheck disable=SC2016
login_overlay="$(env -u __BASH_ENV_DONE HOME="$login_home" XDG_CONFIG_HOME="$login_home/.config" \
  bash --noprofile --norc -c '. "$HOME/.bash_profile"; overlay_probe')"
[[ "$login_overlay" == loaded ]] || fail_test "non-interactive login shells must load the env.sh overlay"

# path_reorder_front is the PATH API for the shared env.sh overlay. Both shells
# run the same overlay and scenario through their deployed login entry in a
# clean fixture HOME, and must report the same fixture-only PATH projection.
# Fixture names include spaces, glob metacharacters, and decoys they would
# match as patterns; the inherited PATH holds adjacent and scattered duplicates.
# Nonfixture entries must keep their order through every move, and calls that
# move nothing must leave PATH byte-for-byte unchanged. Empty entries (the
# current directory) are kept in Bash; Zsh deduplicates them via typeset -U.
path_root="$tmp_dir/path-fixture"
for path_fixture_dir in a b c d gx 'g*' qz 'q?' '[c]' 'with space'; do
  mkdir -p "$path_root/$path_fixture_dir"
done
path_inherited="$path_root/a:$path_root/a:$path_root/b:$path_root/c:$path_root/gx:$path_root/g*"
path_inherited="$path_inherited:$path_root/qz:$path_root/q?:$path_root/with space:$path_root/[c]"
path_inherited="$path_inherited:$path_root/d:$path_root/c:/usr/bin:/bin"
path_overlay="$tmp_dir/path-overlay.sh"
cat >"$path_overlay" <<'EOF'
path_overlay_loads=$(( ${path_overlay_loads:-0} + 1 ))
root="$OH_MY_DEVENV_SMOKE_PATH_ROOT"
[ -n "${path_before_overlay+set}" ] || path_before_overlay="$PATH"
path_reorder_front "$root/c" "$root/a" "" "$root/missing" "$root/c"
EOF
path_scenario="$tmp_dir/path-scenario.sh"
cat >"$path_scenario" <<'EOF'
report() { printf '%s|%s\n' "$1" "$2"; }
root="$OH_MY_DEVENV_SMOKE_PATH_ROOT"
report before-overlay "$path_before_overlay"
report overlay "$PATH"
report child "$("$OH_MY_DEVENV_SMOKE_SHELL" "$OH_MY_DEVENV_SMOKE_SHELL_FLAG" -c '. "$HOME/$1"; printf "%s" "$PATH"' _ "$OH_MY_DEVENV_SMOKE_ENTRY")"
path_reorder_front "$root/g*" "$root/q?" "$root/[c]" "$root/with space"
report literal "$PATH"
path_reorder_front "$root/g*" "$root/q?" "$root/[c]" "$root/with space"
report repeated-call "$PATH"
path_reorder_front
report no-args "$PATH"
path_reorder_front "" "$root/missing" "$root/*"
report skipped "$PATH"
. "$HOME/$OH_MY_DEVENV_SMOKE_ENV"
report resourced "$PATH"
report overlay-loads "$path_overlay_loads"
report sentinels "$i:$d:$dir:$entry:$keep"
(
  cd "$root" || exit 1
  for edge in "" "a:" ":a" "::" ":b::a:"; do
    PATH="$edge"
    path_reorder_front a
    report "edge:[$edge]" "$PATH"
  done
)
EOF

path_projection() {
  local output="$1"
  local line label value entry projected nonfixture baseline="" literal=""
  local -a entries

  while IFS= read -r line; do
    label="${line%%|*}"
    value="${line#*|}"
    case "$label" in
      overlay-loads | sentinels | functions | edge:*)
        printf '%s|%s\n' "$label" "$value"
        continue
        ;;
    esac
    projected=""
    nonfixture=""
    IFS=: read -r -a entries <<<"$value"
    for entry in "${entries[@]}"; do
      if [[ "$entry" == "$path_root"/* ]]; then
        projected="${projected:+$projected:}${entry#"$path_root"/}"
      else
        nonfixture="$nonfixture:$entry"
      fi
    done
    # The pre-overlay PATH only supplies the nonfixture baseline; its fixture
    # order depends on each shell's own deduplication.
    if [[ "$label" == before-overlay ]]; then
      baseline="$nonfixture"
      continue
    fi
    printf '%s|%s\n' "$label" "$projected"
    [[ "$nonfixture" == "$baseline" ]] || printf '%s-nonfixture|%s\n' "$label" "$nonfixture"
    case "$label" in
      literal) literal="$value" ;;
      repeated-call | no-args | skipped | resourced)
        [[ "$value" == "$literal" ]] || printf '%s-full|%s\n' "$label" "$value"
        ;;
    esac
  done <<<"$output"
}

path_expected_overlay='c:a:b:gx:g*:qz:q?:with space:[c]:d'
path_expected_literal='g*:q?:[c]:with space:c:a:b:gx:qz:d'
path_expected="$(printf '%s\n' \
  "functions|path_reorder_front" \
  "overlay|$path_expected_overlay" \
  "child|$path_expected_overlay" \
  "literal|$path_expected_literal" \
  "repeated-call|$path_expected_literal" \
  "no-args|$path_expected_literal" \
  "skipped|$path_expected_literal" \
  "resourced|$path_expected_literal" \
  "overlay-loads|1" \
  "sentinels|sentinel:sentinel:sentinel:sentinel:sentinel")"
# Edge inputs move fixture "a" (relative to the fixture root) past empty entries.
path_expected_edges_shared="$(printf '%s\n' \
  "edge:[]|a:" \
  "edge:[a:]|a:" \
  "edge:[:a]|a:")"
path_expected_edges_bash="$(printf '%s\n' \
  "edge:[::]|a:::" \
  "edge:[:b::a:]|a::b::")"
path_expected_edges_zsh="$(printf '%s\n' \
  "edge:[::]|a:" \
  "edge:[:b::a:]|a::b")"

bash_bin="$(command -v bash)"
zsh_bin="$(command -v zsh)"
for path_shell in bash zsh; do
  path_home="$tmp_dir/path-home-$path_shell"
  mkdir -p "$path_home/.config/oh-my-devenv" "$path_home/.local/share/oh-my-devenv"
  cp "$xdg_resolver" "$path_home/.local/share/oh-my-devenv/xdg.sh"
  cp "$path_overlay" "$path_home/.config/oh-my-devenv/env.sh"
  if [[ "$path_shell" == bash ]]; then
    mkdir -p "$path_home/.bash"
    cp "$repo_root/dot_bash_profile" "$path_home/.bash_profile"
    cp "$repo_root/dot_profile" "$path_home/.profile"
    cp "$tmp_dir/env.bash" "$path_home/.bash/env.bash"
    cp "$tmp_dir/dot_bashrc" "$path_home/.bashrc"
    path_shell_bin="$bash_bin"
    path_shell_flag=--norc
    path_entry=.bash_profile
    path_env=.bash/env.bash
    # shellcheck disable=SC2016
    path_functions='compgen -A function path_'
    path_shell_expected="$path_expected
$path_expected_edges_shared
$path_expected_edges_bash"
  else
    mkdir -p "$path_home/.zsh"
    cp "$repo_root/dot_zprofile" "$path_home/.zprofile"
    cp "$tmp_dir/env.zsh" "$path_home/.zsh/env.zsh"
    path_shell_bin="$zsh_bin"
    path_shell_flag=-f
    path_entry=.zprofile
    path_env=.zsh/env.zsh
    # shellcheck disable=SC2016
    path_functions='print -rl -- ${(ok)functions[(I)path_*]}'
    path_shell_expected="$path_expected
$path_expected_edges_shared
$path_expected_edges_zsh"
  fi
  # shellcheck disable=SC2016
  path_command='i=sentinel d=sentinel dir=sentinel entry=sentinel keep=sentinel
. "$HOME/$OH_MY_DEVENV_SMOKE_ENTRY"
for f in $('"$path_functions"'); do printf "functions|%s\n" "$f"; done
. "$1"'
  path_output="$(env -i HOME="$path_home" PATH="$path_inherited" \
    OH_MY_DEVENV_SMOKE_PATH_ROOT="$path_root" OH_MY_DEVENV_SMOKE_SHELL="$path_shell_bin" \
    OH_MY_DEVENV_SMOKE_SHELL_FLAG="$path_shell_flag" \
    OH_MY_DEVENV_SMOKE_ENTRY="$path_entry" OH_MY_DEVENV_SMOKE_ENV="$path_env" \
    "$path_shell_bin" "$path_shell_flag" -c "$path_command" _ "$path_scenario" 2>"$tmp_dir/path-$path_shell.err")" \
    || fail_test "$path_shell path_reorder_front scenario exited with status $?"
  [[ ! -s "$tmp_dir/path-$path_shell.err" ]] \
    || fail_test "$path_shell path_reorder_front scenario wrote to stderr: $(cat "$tmp_dir/path-$path_shell.err")"
  path_actual="$(path_projection "$path_output")"
  if [[ "$path_actual" != "$path_shell_expected" ]]; then
    printf 'Expected:\n%s\nActual:\n%s\n' "$path_shell_expected" "$path_actual" >&2
    fail_test "$path_shell path_reorder_front contract mismatch"
  fi
done

# Bash directory comparison must stay case-sensitive under nocasematch, and the
# caller's option state must survive every call. Foo and foo are distinct PATH
# strings even where the filesystem folds them to one directory. The CPU limit
# bounds a scenario that loops instead of making progress.
mkdir -p "$path_root/Foo" "$path_root/foo"
# shellcheck disable=SC2016
path_case_command='. "$HOME/.bash/env.bash"
r="$OH_MY_DEVENV_SMOKE_PATH_ROOT"
shopt -s nocasematch
PATH="$r/foo:$r/Foo::$r/foo:$r/keep:$r/Foo"
path_reorder_front "$r/Foo"; printf "upper|%s\n" "$PATH"
path_reorder_front "$r/Foo"; printf "repeated-call|%s\n" "$PATH"
path_reorder_front "$r/foo" "$r/Foo"; printf "both|%s\n" "$PATH"
path_reorder_front "$r/Foo" "$r/foo"; printf "both-reversed|%s\n" "$PATH"
path_reorder_front "" "$r/missing"; printf "skipped|%s\n" "$PATH"
path_reorder_front; printf "no-args|%s\n" "$PATH"
shopt -q nocasematch && printf "option|enabled\n"
shopt -u nocasematch
path_reorder_front "$r/foo"; printf "disabled|%s\n" "$PATH"
shopt -q nocasematch || printf "option|disabled\n"'
path_case_output="$(
  ulimit -t 10
  env -i HOME="$tmp_dir/path-home-bash" PATH="$path_inherited" \
    OH_MY_DEVENV_SMOKE_PATH_ROOT="$path_root" \
    "$bash_bin" --norc -c "$path_case_command" 2>"$tmp_dir/path-case.err"
)" || fail_test "bash nocasematch path_reorder_front scenario exited with status $?"
[[ ! -s "$tmp_dir/path-case.err" ]] \
  || fail_test "bash nocasematch path_reorder_front scenario wrote to stderr: $(cat "$tmp_dir/path-case.err")"
path_case_expected="$(printf '%s\n' \
  "upper|$path_root/Foo:$path_root/foo::$path_root/foo:$path_root/keep" \
  "repeated-call|$path_root/Foo:$path_root/foo::$path_root/foo:$path_root/keep" \
  "both|$path_root/foo:$path_root/Foo::$path_root/keep" \
  "both-reversed|$path_root/Foo:$path_root/foo::$path_root/keep" \
  "skipped|$path_root/Foo:$path_root/foo::$path_root/keep" \
  "no-args|$path_root/Foo:$path_root/foo::$path_root/keep" \
  "option|enabled" \
  "disabled|$path_root/foo:$path_root/Foo::$path_root/keep" \
  "option|disabled")"
if [[ "$path_case_output" != "$path_case_expected" ]]; then
  printf 'Expected:\n%s\nActual:\n%s\n' "$path_case_expected" "$path_case_output" >&2
  fail_test "bash path_reorder_front must compare directories case-sensitively under nocasematch"
fi

# Both shells put the mise shim directory first, resolved with mise's own
# precedence: MISE_SHIMS_DIR, then MISE_DATA_DIR, then XDG_DATA_HOME.
# The fixture root contains spaces so every path stays a single argument.
mise_root="$tmp_dir/mise shims fixture"
mise_home="$mise_root/home"
# The default data root comes from the XDG resolver, which has its own tests;
# only mise's "<data root>/mise/shims" layout is asserted here.
# shellcheck disable=SC2016
mise_default_data="$(env -i HOME="$mise_home" bash -c 'source "$1"; oh_my_devenv_resolve_xdg_data_home' _ "$xdg_resolver")"
mkdir -p "$mise_default_data/mise/shims" "$mise_root/xdg-data/mise/shims" \
  "$mise_root/mise-data/shims" "$mise_root/shims-override" "$mise_root/empty-config"
cp "$tmp_dir/env.bash" "$mise_root/env.bash"
cp "$tmp_dir/env.zsh" "$mise_root/env.zsh"
mkdir -p "$mise_home/.local/share/oh-my-devenv"
cp "$xdg_resolver" "$mise_home/.local/share/oh-my-devenv/xdg.sh"
for mise_case in default xdg-data mise-data shims-dir; do
  mise_env=()
  case "$mise_case" in
    default)
      expected_shims="$mise_default_data/mise/shims"
      ;;
    xdg-data)
      mise_env=("XDG_DATA_HOME=$mise_root/xdg-data")
      expected_shims="$mise_root/xdg-data/mise/shims"
      ;;
    mise-data)
      mise_env=("XDG_DATA_HOME=$mise_root/xdg-data" "MISE_DATA_DIR=$mise_root/mise-data")
      expected_shims="$mise_root/mise-data/shims"
      ;;
    shims-dir)
      mise_env=("MISE_DATA_DIR=$mise_root/mise-data" "MISE_SHIMS_DIR=$mise_root/shims-override")
      expected_shims="$mise_root/shims-override"
      ;;
  esac
  for mise_shell in bash zsh; do
    # shellcheck disable=SC2016
    actual_shims="$(env -i HOME="$mise_home" PATH=/usr/bin:/bin XDG_CONFIG_HOME="$mise_home/.config" \
      ${mise_env[@]+"${mise_env[@]}"} \
      "$mise_shell" -c '. "$1"; printf "%s\n" "${PATH%%:*}"' _ "$mise_root/env.$mise_shell")"
    [[ "$actual_shims" == "$expected_shims" ]] \
      || fail_test "$mise_shell mise shims for $mise_case resolved to '$actual_shims'; expected '$expected_shims'"
  done
done

smoke_phase "Rendering and checking chezmoi hooks..."
# Render every hook for synthetic platforms so each package-manager and desktop
# template arm is syntax-checked and linted on any host.
hook_platforms=(
  "macos|$darwin_chezmoi_data"
  "ubuntu|$supported_linux_chezmoi_data"
  'debian|{"os":"linux","osRelease":{"id":"debian","versionID":"13","idLike":""},"kernel":{"osrelease":"linux"}}'
  'arch|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'
  "wsl|$wsl_chezmoi_data"
  "unsupported|$unsupported_chezmoi_data"
)
for hook_platform in "${hook_platforms[@]}" "windows|$windows_chezmoi_data"; do
  hook_platform_name="${hook_platform%%|*}"
  platform_override="{\"desktopBaseline\":true,\"stacks\":{\"go\":true,\"node\":true,\"python-tools\":true,\"agents\":true},\"chezmoi\":${hook_platform#*|}}"

  stack_templates=(dot_config/mise/config.toml.tmpl)
  if [[ "$hook_platform_name" == windows ]]; then
    stack_templates+=(
      dot_config/oh-my-devenv/powershell/stack-go.txt.tmpl
      .chezmoiscripts/run_after_15-profile.ps1.tmpl
      .chezmoiscripts/run_onchange_after_40-install-runtimes.ps1.tmpl
      .chezmoiscripts/run_onchange_after_50-sync-ecosystem-tools.ps1.tmpl
      .chezmoiscripts/run_onchange_after_51-install-agent-clis.ps1.tmpl
      .chezmoiscripts/run_after_55-install-shell-completions.ps1.tmpl
      .chezmoiscripts/run_after_60-check.ps1.tmpl
    )
  else
    stack_templates+=(
      dot_bash/env.bash.tmpl dot_zsh/env.zsh.tmpl
      .chezmoiscripts/run_onchange_after_40-install-runtimes.sh.tmpl
      .chezmoiscripts/run_onchange_after_50-sync-ecosystem-tools.sh.tmpl
      .chezmoiscripts/run_onchange_after_51-install-agent-clis.sh.tmpl
      .chezmoiscripts/run_after_55-install-shell-completions.sh.tmpl
      .chezmoiscripts/run_after_60-check.sh.tmpl
    )
  fi
  for stack_template in "${stack_templates[@]}"; do
    stack_render="$tmp_dir/$hook_platform_name-${stack_template##*/}"
    for stack_state in true false missing '"false"'; do
      stack_override="${platform_override/\"go\":true/\"go\":$stack_state}"
      if [[ "$stack_state" == missing ]]; then
        stack_override="${platform_override/\"go\":true,/}"
      fi
      case "$stack_state" in
        true | false)
          chezmoi --source="$repo_root" --override-data "$stack_override" execute-template \
            --file "$repo_root/$stack_template" >"$stack_render.$stack_state"
          ;;
        *)
          expect_failure "$stack_render.err" chezmoi --source="$repo_root" --override-data "$stack_override" \
            execute-template --file "$repo_root/$stack_template"
          assert_file_contains "$stack_render.err" 'chezmoi init'
          ;;
      esac
    done
    if cmp -s "$stack_render.true" "$stack_render.false"; then
      fail_test "$stack_template rendered identically with Go on and off for $hook_platform_name"
    fi
    case "$stack_template" in
      */config.toml.tmpl)
        assert_file_contains "$stack_render.true" 'go = '
        assert_file_not_contains "$stack_render.false" 'go = '
        ;;
      */env.bash.tmpl | */env.zsh.tmpl)
        stack_shell="${stack_template%.tmpl}"
        syntax_check "${stack_shell##*.}" "$stack_render.false"
        assert_file_not_contains "$stack_render.false" GOPATH
        assert_file_not_contains "$stack_render.false" GOBIN
        ;;
      */stack-go.txt.tmpl)
        [[ "$(<"$stack_render.true")" == true && "$(<"$stack_render.false")" == false ]] \
          || fail_test 'PowerShell profile stack data must be a single boolean literal'
        ;;
      *.sh.tmpl)
        syntax_check bash "$stack_render.false"
        shellcheck_rendered_bash "$stack_render.false"
        ;;
    esac
  done

  for shared_template in dot_gitconfig.tmpl private_dot_ssh/private_config.tmpl dot_config/mise/config.toml.tmpl; do
    shared_render="$tmp_dir/$hook_platform_name-$(basename "$shared_template" .tmpl)"
    chezmoi --source="$repo_root" --destination="$HOME" \
      --override-data-file "$tmp_data_file" --override-data "$platform_override" \
      execute-template --file "$repo_root/$shared_template" >"$shared_render"
  done
  assert_file_contains "$tmp_dir/$hook_platform_name-dot_gitconfig" "$gitconfig_include_literal"
  assert_file_not_contains "$tmp_dir/$hook_platform_name-dot_gitconfig" 'insteadOf'
  assert_file_contains "$tmp_dir/$hook_platform_name-private_config" "$ssh_include_literal"

  managed_platform="$(chezmoi --source="$repo_root" --destination="$HOME" \
    --override-data-file "$tmp_data_file" --override-data "$platform_override" managed --format=)"
  if [[ "$hook_platform_name" == windows ]]; then
    windows_git_keys="$(git -C "$tmp_dir" config --file "$tmp_dir/windows-dot_gitconfig" --list | cut -d= -f1)"
    grep -Fxq 'core.autocrlf' <<<"$windows_git_keys" \
      || fail_test 'Windows gitconfig does not define core.autocrlf'
    grep -Fxq 'core.longpaths' <<<"$windows_git_keys" \
      || fail_test 'Windows gitconfig does not define core.longpaths'
    windows_core_line="$(grep -n '^\[core\]$' "$tmp_dir/windows-dot_gitconfig" | head -n 1 | cut -d: -f1)"
    windows_include_line="$(grep -n '^\[include\]$' "$tmp_dir/windows-dot_gitconfig" | head -n 1 | cut -d: -f1)"
    [[ -n "$windows_core_line" && -n "$windows_include_line" && "$windows_core_line" -lt "$windows_include_line" ]] \
      || fail_test 'Windows gitconfig must place [core] before [include]'
    windows_last_git_key="$(tail -n 1 <<<"$windows_git_keys")"
    [[ "$windows_last_git_key" == 'include.path' ]] \
      || fail_test "Windows gitconfig must keep include.path last; got '$windows_last_git_key'"
    windows_dispatch="$(chezmoi --source="$repo_root" --override-data "$platform_override" \
      execute-template '{{ includeTemplate "system-package-manager" . }} {{ includeTemplate "desktop-platform-supported" . }}')"
    [[ "$windows_dispatch" == 'winget true' ]] || fail_test "unexpected Windows dispatch: $windows_dispatch"
    assert_file_contains "$tmp_dir/windows-private_config" 'IdentitiesOnly yes'
    for ssh_option in ControlMaster ControlPath ControlPersist; do
      assert_file_not_contains "$tmp_dir/windows-private_config" "$ssh_option"
    done
    cmp -s "$tmp_dir/macos-config.toml" "$tmp_dir/windows-config.toml" \
      || fail_test 'Windows and macOS mise configs differ'
    grep -Fxq '.config/oh-my-devenv/powershell/profile.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell profile body'
    windows_prompt_themes=("$repo_root"/dot_config/oh-my-devenv/powershell/*.omp.json)
    [[ "${#windows_prompt_themes[@]}" == 1 && -f "${windows_prompt_themes[0]}" ]] \
      || fail_test 'Expected one managed Oh My Posh theme'
    windows_prompt_theme=".config/oh-my-devenv/powershell/${windows_prompt_themes[0]##*/}"
    grep -Fxq "$windows_prompt_theme" <<<"$managed_platform" \
      || fail_test 'Windows does not manage the Oh My Posh theme'
    for unix_startup in .bash_profile .bashrc .profile .zprofile .zshenv .zshrc; do
      if grep -Fxq "$unix_startup" <<<"$managed_platform"; then
        fail_test "Windows manages Unix startup file $unix_startup"
      fi
    done
    if grep -Eq '^([.]chezmoiscripts/.*[.]sh$|[.](bash|zsh|local)(/|$)|[.]config/(fontconfig|ghostty)(/|$))' <<<"$managed_platform"; then
      fail_test 'Windows manages a Unix-only target'
    fi
    terminal_fragment_dir='AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv'
    terminal_fragment="$terminal_fragment_dir/desktop.json"
    grep -Fxq "$terminal_fragment" <<<"$managed_platform" \
      || fail_test 'Windows desktop baseline does not manage the Terminal fragment'
    while IFS= read -r managed_path; do
      case "$managed_path" in
        .*|"$terminal_fragment_dir"|"$terminal_fragment_dir/"*) ;;
        *) [[ "$terminal_fragment_dir" == "$managed_path/"* ]] \
             || fail_test "Windows manages an unexpected non-dotfile target: $managed_path" ;;
      esac
    done <<<"$managed_platform"
    chezmoi --source="$repo_root" --destination="$HOME" --override-data "$platform_override" \
      cat "$HOME/$terminal_fragment" >"$tmp_dir/windows-desktop.json"
    # shellcheck disable=SC2016
    rendered_family="$(chezmoi --source="$tmp_dir" execute-template '
      {{- $fragment := include "windows-desktop.json" | mustFromJson -}}
      {{- if ne (len $fragment.profiles) 1 }}{{ fail "expected one Terminal profile update" }}{{ end -}}
      {{- $profile := index $fragment.profiles 0 -}}
      {{- if ne $profile.updates "{574e775e-4f2a-5b96-ac1e-a2962a402336}" }}{{ fail "expected a PowerShell 7 profile update" }}{{ end -}}
      {{- $profile.font.face -}}')"
    [[ "$rendered_family" == "$MAPLE_MONO_FAMILY" ]] \
      || fail_test "unexpected Windows Terminal font family: $rendered_family"
    windows_desktop_home="$tmp_dir/windows-desktop-home"
    windows_desktop_target="$windows_desktop_home/$terminal_fragment"
    windows_desktop_neighbor="$(dirname "$windows_desktop_target")/other.json"
    mkdir -p "$(dirname "$windows_desktop_target")"
    printf 'keep\n' >"$windows_desktop_neighbor"
    for windows_desktop_setting in '"desktopBaseline":false,' ''; do
      chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
        --override-data "$platform_override" apply --exclude=scripts "$windows_desktop_home/AppData"
      [[ -s "$windows_desktop_target" ]] || fail_test 'Windows desktop apply did not write its Terminal fragment'
      windows_minimal_override="{$windows_desktop_setting\"stacks\":{\"go\":true,\"node\":true,\"python-tools\":true,\"agents\":true},\"chezmoi\":$windows_chezmoi_data}"
      managed_windows_minimal="$(chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
        --override-data "$windows_minimal_override" managed --format=)"
      if grep -Fxq '.chezmoiscripts/22-install-desktop-assets.ps1' <<<"$managed_windows_minimal"; then
        fail_test 'Windows manages the desktop installer with the baseline disabled or omitted'
      fi
      grep -Fxq '.chezmoiscripts/20-install-system-packages.ps1' <<<"$managed_windows_minimal" \
        || fail_test 'Windows disables system packages with the desktop baseline'
      grep -Fxq "$windows_prompt_theme" <<<"$managed_windows_minimal" \
        || fail_test 'Windows does not manage the prompt theme with the desktop baseline disabled or omitted'
      chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
        --override-data "$windows_minimal_override" apply --exclude=scripts "$windows_desktop_home/AppData"
      [[ ! -e "$windows_desktop_target" ]] || fail_test 'Windows desktop opt-out left the Terminal fragment in place'
      [[ "$(cat "$windows_desktop_neighbor")" == keep ]] || fail_test 'Windows desktop opt-out changed another Terminal fragment'
      chezmoi --source="$repo_root" --destination="$windows_desktop_home" --override-data "$windows_minimal_override" \
        execute-template --file "$repo_root/.chezmoiscripts/run_after_60-check.ps1.tmpl" >"$tmp_dir/windows-check-disabled.ps1"
      # shellcheck disable=SC2016
      assert_file_contains "$tmp_dir/windows-check-disabled.ps1" '-DesktopBaseline:$false'
    done
    # Native syntax and lint checks of the rendered hooks run in Windows CI.
    for runtime_hook in 30-install-mise 40-install-runtimes 50-sync-ecosystem-tools; do
      grep -Fxq ".chezmoiscripts/$runtime_hook.ps1" <<<"$managed_platform" \
        || fail_test "Windows does not manage the phase-4 hook $runtime_hook"
    done
    grep -Fxq '.chezmoiscripts/55-install-shell-completions.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell completion hook'
    [[ -f "$repo_root/.chezmoiscripts/run_after_55-install-shell-completions.ps1.tmpl" ]] \
      || fail_test 'The Windows completion hook must run on every apply'
    grep -Fxq '.config/oh-my-devenv/powershell/completions.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell completion loader'
    for hook_template in "$repo_root"/.chezmoiscripts/*.ps1.tmpl; do
      rendered_hook="$tmp_dir/hook-windows-$(basename "$hook_template" .tmpl)"
      chezmoi --source="$repo_root" --destination="$HOME" --override-data "$platform_override" \
        execute-template --file "$hook_template" >"$rendered_hook"
      [[ -s "$rendered_hook" ]] || fail_test "empty Windows hook: $hook_template"
      hook_target="$(basename "$hook_template" .tmpl)"
      grep -Fxq ".chezmoiscripts/${hook_target##*_}" <<<"$managed_platform" \
        || fail_test "Windows does not manage $hook_template"
    done
    continue
  fi
  assert_file_not_contains "$tmp_dir/$hook_platform_name-dot_gitconfig" '[core]'
  if git -C "$tmp_dir" config --file "$tmp_dir/$hook_platform_name-dot_gitconfig" --get-regexp '^core\.' >/dev/null 2>&1; then
    fail_test "Unix $hook_platform_name gitconfig unexpectedly defines core.* settings"
  fi
  if grep -Eq '^([.]chezmoiscripts/.*[.]ps1|[.]config/oh-my-devenv(/|$)|AppData(/|$))' <<<"$managed_platform"; then
    fail_test "$hook_platform_name manages a Windows-only target, including the PowerShell profile and theme"
  fi
  for hook_template in "$repo_root"/.chezmoiscripts/*.sh.tmpl; do
    rendered_hook="$tmp_dir/hook-$hook_platform_name-$(basename "$hook_template" .tmpl)"
    chezmoi --source="$repo_root" \
      --override-data "{\"desktopBaseline\":true,\"stacks\":{\"go\":true,\"node\":true,\"python-tools\":true,\"agents\":true},\"chezmoi\":${hook_platform#*|}}" \
      execute-template --file "$hook_template" >"$rendered_hook"
    syntax_check bash "$rendered_hook"
    shellcheck_rendered_bash "$rendered_hook"
  done
  for bash_template in dot_bashrc.tmpl dot_bash/env.bash.tmpl; do
    rendered_bash="$tmp_dir/bash-$hook_platform_name-$(basename "$bash_template" .tmpl)"
    chezmoi --source="$repo_root" \
      --override-data-file "$tmp_data_file" \
      --override-data "{\"chezmoi\":${hook_platform#*|}}" \
      execute-template --file "$repo_root/$bash_template" >"$rendered_bash"
    syntax_check bash "$rendered_bash"
    shellcheck_rendered_bash "$rendered_bash"
  done
  # Register each main-source application template for every platform arm.
  for config_template in "$repo_root"/dot_config/*/*.tmpl "$repo_root"/dot_config/fontconfig/conf.d/*.tmpl; do
    rendered_config="$tmp_dir/config-$hook_platform_name-$(basename "$config_template" .tmpl)"
    chezmoi --source="$repo_root" \
      --override-data "{\"desktopBaseline\":true,\"stacks\":{\"go\":true,\"node\":true,\"python-tools\":true,\"agents\":true},\"chezmoi\":${hook_platform#*|}}" \
      execute-template --file "$config_template" >"$rendered_config"
    if [[ "$config_template" == *.toml.tmpl ]]; then
      # shellcheck disable=SC2016
      chezmoi --source="$repo_root" execute-template --with-stdin '{{ .chezmoi.stdin | fromToml | toJson }}' \
        <"$rendered_config" >/dev/null || fail_test "invalid TOML in $config_template for $hook_platform_name"
    fi
  done
done

# Rendered hooks run below with only these commands on PATH, so a hook that
# unexpectedly reaches an installer fails instead of touching the host.
hook_stub_bin="$tmp_dir/hook-stub-bin"
mkdir -p "$hook_stub_bin" "$tmp_dir/hook-home"
for fixture_command in bash dirname; do
  ln -s "$(command -v "$fixture_command")" "$hook_stub_bin/$fixture_command"
done
run_rendered_hook() {
  env -i PATH="$hook_stub_bin" HOME="$tmp_dir/hook-home" XDG_CONFIG_HOME="$tmp_dir/hook-home/.config" \
    bash "$tmp_dir/hook-$1-$2.sh"
}

# Unsupported systems stop in the first hooks instead of guessing a package manager.
for hook_name in run_once_before_10-bootstrap run_onchange_after_20-install-system-packages; do
  expect_failure "$tmp_dir/unsupported-hook.err" run_rendered_hook unsupported "$hook_name"
  assert_file_contains "$tmp_dir/unsupported-hook.err" "$plain_error_label"
done
# A requested desktop baseline on a platform without desktop support only warns.
run_rendered_hook wsl run_onchange_after_22-install-desktop-assets >/dev/null 2>"$tmp_dir/wsl-desktop.err" \
  || fail_test "desktop hook must not install anything on a platform without desktop support"
assert_file_contains "$tmp_dir/wsl-desktop.err" "Desktop baseline requested"

# Exercise the remaining phase wrappers against stub child installers.
phase_source="$tmp_dir/phase-output-source"
mkdir -p "$phase_source/bootstrap/manifests/ecosystem" "$phase_source/bootstrap/scripts" "$phase_source/dot_local/share/oh-my-devenv"
cp "$script_dir/common.sh" "$phase_source/bootstrap/scripts/"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$phase_source/dot_local/share/oh-my-devenv/"
for child in install-oh-my-zsh-assets install-go-tools install-uv-tools install-agent-clis install-shell-completions; do
  printf '#!/bin/bash\nprintf "%%s\\n" "%s called"\n' "$child" >"$phase_source/bootstrap/scripts/$child.sh"
done
printf 'fixture-agent\thttps://installer.invalid/unix\thttps://installer.invalid/windows\n' \
  >"$phase_source/bootstrap/manifests/ecosystem/agent-clis.txt"
ln -s "$(command -v mkdir)" "$hook_stub_bin/mkdir"
plain_phase_label="$(output_label stdout phase)"
while IFS='|' read -r hook_name phase_message child; do
  phase_hook="$phase_source/$hook_name.sh"
  chezmoi --source="$repo_root" \
    --override-data "{\"stacks\":{\"go\":true,\"node\":true,\"python-tools\":true,\"agents\":true},\"chezmoi\":{\"sourceDir\":\"$phase_source\",\"os\":\"linux\"}}" \
    execute-template --file "$repo_root/.chezmoiscripts/$hook_name.sh.tmpl" >"$phase_hook"
  env -i PATH="$hook_stub_bin" HOME="$tmp_dir/hook-home" NO_COLOR=1 \
    bash "$phase_hook" >"$phase_source/hook.out"
  assert_file_contains "$phase_source/hook.out" "$plain_phase_label $phase_message"
  assert_file_contains "$phase_source/hook.out" "$child called"
done <<'EOF'
run_onchange_after_25-install-shell-assets|Installing shell assets...|install-oh-my-zsh-assets
run_onchange_after_50-sync-ecosystem-tools|Syncing ecosystem tools...|install-uv-tools
run_onchange_after_51-install-agent-clis|Installing agent CLIs...|install-agent-clis
run_after_55-install-shell-completions|Installing shell completions...|install-shell-completions
EOF

# These installers must parse and execute on Bash 3.2 through their normal CLI.
# Put only fixture commands on PATH, so the apt and Go commands cannot escape.
installer_fixture="$tmp_dir/installer-output"
mkdir -p "$installer_fixture/bin" "$installer_fixture/home" \
  "$installer_fixture/old-go/bin" "$installer_fixture/selected-go/bin"
for fixture_command in bash dirname mkdir mktemp rm sed; do
  ln -s "$(command -v "$fixture_command")" "$installer_fixture/bin/$fixture_command"
done
cat >"$installer_fixture/bin/sudo" <<'EOF'
#!/bin/bash
printf 'stub sudo:'
printf ' <%s>' "$@"
printf '\n'
EOF
cat >"$installer_fixture/bin/mise" <<'EOF'
#!/bin/bash
[[ "$PWD" == / && "$*" == "which go" ]] || exit 1
printf '%s\n' "$HOME/../selected-go/bin/go"
EOF
cat >"$installer_fixture/old-go/bin/go" <<'EOF'
#!/bin/bash
printf 'stale Go selected from PATH\n' >&2
exit 1
EOF
cat >"$installer_fixture/selected-go/bin/go" <<'EOF'
#!/bin/bash
if [[ ${GOROOT+x} ]]; then
  printf 'selected Go inherited GOROOT=%s\n' "$GOROOT" >&2
  exit 1
fi
printf 'stub go: %s\n' "$*"
EOF
chmod +x "$installer_fixture/bin/sudo" "$installer_fixture/bin/mise" \
  "$installer_fixture/old-go/bin/go" "$installer_fixture/selected-go/bin/go"
printf 'fixture-package\n' >"$installer_fixture/apt.txt"
printf 'example.com/fixture@v1.2.3\n' >"$installer_fixture/go.txt"
env -i PATH="$installer_fixture/bin" HOME="$installer_fixture/home" NO_COLOR=1 \
  bash "$script_dir/install-apt-packages.sh" "$installer_fixture/apt.txt" >"$installer_fixture/apt.out"
cat >"$installer_fixture/apt.expected" <<'EOF'
stub sudo: <env> <DEBIAN_FRONTEND=noninteractive> <apt-get> <update> <-qq>
stub sudo: <env> <DEBIAN_FRONTEND=noninteractive> <apt-get> <install> <-y> <--no-install-recommends> <fixture-package>
EOF
sed -n '/^stub sudo: <-v>$/d; /^stub sudo:/p' "$installer_fixture/apt.out" >"$installer_fixture/apt.calls"
cmp -s "$installer_fixture/apt.expected" "$installer_fixture/apt.calls" \
  || fail_test "Unexpected apt package installer arguments: $(cat "$installer_fixture/apt.calls")"
for path_go in old-go selected-go; do
  env -i PATH="$installer_fixture/$path_go/bin:$installer_fixture/bin" HOME="$installer_fixture/home" \
    GOROOT="$installer_fixture/old-go" NO_COLOR=1 \
    bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt" >"$installer_fixture/go.out" 2>&1 \
    || fail_test "Go installer failed with $path_go first on PATH: $(<"$installer_fixture/go.out")"
  assert_file_contains "$installer_fixture/go.out" 'stub go: install example.com/fixture@v1.2.3'
done
mkdir -p "$installer_fixture/home/.config/oh-my-devenv"
cat >"$installer_fixture/home/.config/oh-my-devenv/bootstrap.env" <<'EOF'
export CI=true
printf 'loaded\n' >"$HOME/ci-overlay-loaded"
EOF
expect_failure "$installer_fixture/ci-guard.err" env -i PATH="$installer_fixture/bin" \
  HOME="$installer_fixture/home" bash "$script_dir/ci-apply.sh" false false
assert_file_contains "$installer_fixture/ci-guard.err" "$plain_error_label $script_dir/ci-apply.sh applies to"
[[ ! -e "$installer_fixture/home/ci-overlay-loaded" ]] || fail_test "CI guard loaded bootstrap.env before refusing"

# The runtime hook finds mise through the resolved shim directory before any
# runtime exists and without GOBIN.
hook_mise_data="$tmp_dir/hook-mise-data"
mkdir -p "$hook_mise_data/shims"
printf '#!/bin/sh\necho "mise stub: $*"\n' >"$hook_mise_data/shims/mise"
chmod +x "$hook_mise_data/shims/mise"
env -i PATH="$hook_stub_bin" HOME="$tmp_dir/hook-home" XDG_CONFIG_HOME="$tmp_dir/hook-home/.config" \
  MISE_DATA_DIR="$hook_mise_data" \
  bash "$tmp_dir/hook-ubuntu-run_onchange_after_40-install-runtimes.sh" >"$tmp_dir/hook-mise.out" 2>&1 \
  || fail_test "runtime hook did not find mise in the resolved shim directory: $(<"$tmp_dir/hook-mise.out")"
assert_file_contains "$tmp_dir/hook-mise.out" "mise stub: install --yes"

# The top-level call reports an explicit function failure without errtrace.
# Bash 3.2 errtrace would also report guarded command substitutions, so verify
# both the diagnostic and the absence of that false positive.
error_trap_env=(
  HOME="$tmp_dir/hook-home"
  PATH=/usr/bin:/bin
  XDG_CONFIG_HOME="$tmp_dir/hook-home/.config"
)
# shellcheck disable=SC2016
expect_failure "$tmp_dir/error-trap-function.err" \
  env -i "${error_trap_env[@]}" /bin/bash -c \
  'set -euo pipefail; source "$1"; install_error_trap smoke; failing_function() { return 1; }; failing_function' \
  _ "$script_dir/common.sh"
assert_file_contains "$tmp_dir/error-trap-function.err" "Bootstrap step failed (exit 1)."
# shellcheck disable=SC2016
if ! env -i "${error_trap_env[@]}" /bin/bash -c \
  'set -euo pipefail; source "$1"; install_error_trap smoke; x="$(false)" || true' \
  _ "$script_dir/common.sh" >"$tmp_dir/error-trap-guarded.out" 2>"$tmp_dir/error-trap-guarded.err"; then
  fail_test "a guarded command substitution must succeed after install_error_trap"
fi
assert_file_not_contains "$tmp_dir/error-trap-guarded.out" "Bootstrap step failed (exit 1)."
assert_file_not_contains "$tmp_dir/error-trap-guarded.err" "Bootstrap step failed (exit 1)."

# Resolve Homebrew independently of the parent PATH on macOS. The lookup stub
# keeps the fixture away from the host's standard Homebrew prefixes.
homebrew_fixture_bin="$tmp_dir/homebrew-fixture/bin"
mkdir -p "$homebrew_fixture_bin"
for fixture_command in brew mise; do
  printf '#!/bin/sh\nexit 0\n' >"$homebrew_fixture_bin/$fixture_command"
  chmod +x "$homebrew_fixture_bin/$fixture_command"
done
# shellcheck disable=SC2016
env -i "${error_trap_env[@]}" OSTYPE=darwin HOMEBREW_FIXTURE_BIN="$homebrew_fixture_bin" \
  /bin/bash -c 'set -euo pipefail; source "$1"; brew_command() { printf "%s/brew\n" "$HOMEBREW_FIXTURE_BIN"; }; export_tool_path; command -v brew; command -v mise' \
  _ "$script_dir/common.sh" >"$tmp_dir/homebrew-tool-path.out" \
  || fail_test "export_tool_path did not expose the resolved Homebrew bin directory"
printf '%s/brew\n%s/mise\n' "$homebrew_fixture_bin" "$homebrew_fixture_bin" >"$tmp_dir/homebrew-tool-path.expected"
cmp -s "$tmp_dir/homebrew-tool-path.expected" "$tmp_dir/homebrew-tool-path.out" \
  || fail_test "export_tool_path resolved unexpected Homebrew tools: $(<"$tmp_dir/homebrew-tool-path.out")"
# shellcheck disable=SC2016
env -i "${error_trap_env[@]}" OSTYPE=darwin /bin/bash -c \
  'set -euo pipefail; source "$1"; brew_command() { return 1; }; export_tool_path' \
  _ "$script_dir/common.sh" || fail_test "export_tool_path must succeed when Homebrew is absent"
# shellcheck disable=SC2016
env -i "${error_trap_env[@]}" OSTYPE=linux HOMEBREW_FIXTURE_BIN="$homebrew_fixture_bin" \
  /bin/bash -c 'set -euo pipefail; source "$1"; brew_command() { printf "%s/brew\n" "$HOMEBREW_FIXTURE_BIN"; }; export_tool_path; [[ "$PATH" == "$HOME/.local/bin:$(oh_my_devenv_mise_shims_dir):/usr/bin:/bin" ]]' \
  _ "$script_dir/common.sh" || fail_test "export_tool_path changed Linux PATH construction"

disabled_desktop_hook="$tmp_dir/run_onchange_after_22-install-desktop-assets.disabled"
disabled_ghostty_config="$tmp_dir/config.ghostty.disabled"
disabled_fontconfig_fragment="$tmp_dir/99-oh-my-devenv-maple-mono-nf-cn.disabled.conf"
chezmoi --source="$repo_root" \
  --override-data '{"desktopBaseline":false,"stacks":{"go":true,"node":true,"python-tools":true,"agents":true}}' \
  execute-template \
  --file "$repo_root/.chezmoiscripts/run_onchange_after_22-install-desktop-assets.sh.tmpl" \
  >"$disabled_desktop_hook"
chezmoi --source="$repo_root" \
  --override-data '{"desktopBaseline":false,"stacks":{"go":true,"node":true,"python-tools":true,"agents":true}}' \
  execute-template \
  --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$disabled_ghostty_config"
chezmoi --source="$repo_root" \
  --override-data '{"desktopBaseline":false,"stacks":{"go":true,"node":true,"python-tools":true,"agents":true}}' \
  execute-template \
  --file "$repo_root/dot_config/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl" \
  >"$disabled_fontconfig_fragment"
if [[ -s "$disabled_desktop_hook" || -s "$disabled_ghostty_config" || -s "$disabled_fontconfig_fragment" ]]; then
  fail_test "desktop templates must render zero bytes when desktopBaseline is disabled"
fi

smoke_phase "Testing generated shell completion assets..."
completion_installer="$repo_root/bootstrap/scripts/install-shell-completions.sh"
completion_manifest="$repo_root/bootstrap/manifests/shell/completions.txt"
completion_stub_bin="$tmp_dir/completion-stub-bin"
completion_linux_data="$tmp_dir/completion-linux-data"
completion_macos_data="$tmp_dir/completion-macos-data"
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
[[ $# == 2 && ( "$2" == bash || "$2" == zsh ) ]] || exit 1
case "$command_name:$1" in
  uv:generate-shell-completion | ruff:generate-shell-completion | uvx:--generate-shell-completion | \
  mise:completion | golangci-lint:completion | dlv:completion | chezmoi:completion) ;;
  *)
    printf 'Unexpected completion argv for %s: %s\n' "$command_name" "$*" >&2
    exit 1
    ;;
esac
shell_name="$2"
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
production_completion_commands="$(manifest_entries "$completion_manifest" | awk '{ print $1 }')"
if [[ -z "$production_completion_commands" ]]; then
  fail_test "completion manifest declares no commands"
fi
while IFS= read -r completion_command; do
  ln -s completion-generator "$completion_stub_bin/$completion_command"
done <<<"$production_completion_commands"

smoke_phase "Testing Go stack transitions with stubbed installers..."
stack_source="$tmp_dir/stack-source"
stack_home="$tmp_dir/stack-home"
stack_config="$tmp_dir/stack-config.toml"
stack_calls="$tmp_dir/stack-calls"
stack_chezmoi="$(command -v chezmoi)"
mkdir -p "$stack_source"/{.chezmoiscripts,bootstrap/scripts,dot_config/mise,dot_local/share/oh-my-devenv} \
  "$stack_home/.local/bin" "$stack_home/uv-bin" "$stack_source/dot_config/oh-my-devenv"
cp "$repo_root/.chezmoiignore" "$stack_source/"
cp -R "$repo_root/.chezmoitemplates" "$stack_source/"
cp -R "$repo_root/bootstrap/manifests" "$stack_source/bootstrap/"
stack_uv_manifest="$stack_source/bootstrap/manifests/ecosystem/uv-tools.txt"
stack_shell_manifest="$stack_source/bootstrap/manifests/shell/completions.txt"
stack_completion_dir="$stack_home/.local/share/zsh/site-functions"
cat >"$stack_shell_manifest" <<'EOF'
uv
dlv	go
ruff	python-tools
EOF
stack_completion_rows="$(manifest_entries "$stack_shell_manifest")"
python_completion_paths="$(
  awk -F '\t' -v directory="$stack_completion_dir" '
    $2 ~ /^[[:space:]]*python-tools[[:space:]]*$/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
      print directory "/_" $1
    }
  ' <<<"$stack_completion_rows"
)"
[[ -n "$python_completion_paths" ]] || fail_test 'Stack fixture requires at least one Python-tools-owned completion'
cat >"$stack_uv_manifest" <<'EOF'
ruff==1.2.3	python-tools
basedpyright==2.3.4	python-tools
pre-commit==3.4.5
EOF
cp -R "$repo_root/bootstrap/windows" "$stack_source/bootstrap/"
cp -R "$repo_root/dot_config/oh-my-devenv/powershell" "$stack_source/dot_config/oh-my-devenv/"
cp "$repo_root"/.chezmoiscripts/{run_onchange_after_50-sync-ecosystem-tools,run_onchange_after_51-install-agent-clis,run_after_55-install-shell-completions}.ps1.tmpl \
  "$stack_source/.chezmoiscripts/"
cp "$repo_root"/.chezmoiscripts/run_onchange_after_{40,50,51}-*.sh.tmpl \
  "$repo_root/.chezmoiscripts/run_after_55-install-shell-completions.sh.tmpl" \
  "$repo_root/.chezmoiscripts/run_after_60-check.sh.tmpl" "$stack_source/.chezmoiscripts/"
cp "$repo_root/dot_config/mise/config.toml.tmpl" "$stack_source/dot_config/mise/"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$stack_source/dot_local/share/oh-my-devenv/"
cp "$script_dir"/{common,stack-selection,uv-tools,install-shell-completions,install-agent-clis}.sh "$stack_source/bootstrap/scripts/"
stack_agent_manifest="$stack_source/bootstrap/manifests/ecosystem/agent-clis.txt"
printf 'agy\thttps://installer.invalid/unix\thttps://installer.invalid/windows\n' >"$stack_agent_manifest"
mkdir -p "$stack_home/stubs"
: >"$stack_calls"
cat >"$stack_home/stubs/curl" <<'EOF'
#!/bin/bash
set -euo pipefail
printf 'agent download\n' >>"$STACK_CALLS"
while [[ "$1" != -o ]]; do shift; done
[[ $# == 3 && "$3" == https://installer.invalid/unix ]] || exit 1
cat >"$2" <<'INSTALLER'
#!/bin/bash
set -euo pipefail
for rc in .bashrc .bash_profile .profile .zshrc .zprofile; do
  printf 'vendor wrote profile\n' >>"$HOME/$rc"
done
sed '/^alias agy=/d' "$HOME/.zshrc" >"$HOME/.zshrc.cleaned"
mv "$HOME/.zshrc.cleaned" "$HOME/.zshrc"
[[ "$1" == --dir ]]
printf '#!/bin/bash\n[[ "$1" == --version ]]\n' >"$2/agy"
chmod +x "$2/agy"
INSTALLER
EOF
chmod +x "$stack_home/stubs/curl"
cat >"$stack_home/.local/bin/mise" <<'EOF'
#!/bin/bash
if [[ "$*" == "install --yes" ]]; then
  # The exact 'mise install' line also proves the hook ran it from /.
  if [[ "$PWD" == / ]]; then
    printf 'mise install\n' >>"$STACK_CALLS"
  else
    printf 'mise install from %s\n' "$PWD" >>"$STACK_CALLS"
  fi
else
  printf '#compdef mise\n'
fi
EOF
chmod +x "$stack_home/.local/bin/mise"
cat >"$stack_source/bootstrap/scripts/install-go-tools.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
printf 'go tools\n' >>"$STACK_CALLS"
printf 'retained binary\n' >"$GOBIN/fixture-tool"
EOF
cat >"$stack_source/bootstrap/scripts/install-uv-tools.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/common.sh"
source "${BASH_SOURCE[0]%/*}/stack-selection.sh"
source "${BASH_SOURCE[0]%/*}/uv-tools.sh"
[[ $# == 2 ]]
requirements="$(read_uv_tool_requirements "$1" "$2")"
printf 'uv tools\nuv stacks=<%s>\n' "$2" >>"$STACK_CALLS"
while IFS= read -r spec; do
  printf 'uv requirement %s\n' "$spec" >>"$STACK_CALLS"
  printf '%s\n' "$spec" >"$HOME/uv-bin/$(uv_tool_binary_name "$spec")"
done <<<"$requirements"
EOF
cat >"$stack_source/bootstrap/scripts/check.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
[[ $# == 3 && -f "$1" && "$3" == false ]]
printf 'checker\ncheck stacks=<%s>\n' "$2" >>"$STACK_CALLS"
EOF
while IFS= read -r stack_command; do
  ln -s "$completion_stub_bin/completion-generator" "$stack_home/.local/bin/$stack_command"
done <<<"$(awk -F '\t' '{ print $1 }' <<<"$stack_completion_rows")"

apply_stack_fixture() {
  local go_enabled="$1"
  local node_enabled="${2:-true}" python_tools_enabled="${3:-false}"
  local override_stacks="${4:-}" agents_enabled="${5:-false}"
  local downloads_before="" apply_status=0
  printf '[data]\ndesktopBaseline = false\n[data.stacks]\ngo = %s\nnode = %s\npython-tools = %s\nagents = %s\n' \
    "$go_enabled" "$node_enabled" "$python_tools_enabled" "$agents_enabled" >"$stack_config"
  if [[ "$agents_enabled" == false ]]; then
    downloads_before="$(grep -Fxc 'agent download' "$stack_calls" || true)"
  fi
  env -i HOME="$stack_home" PATH="$stack_home/stubs:/usr/bin:/bin" NO_COLOR=1 STACK_CALLS="$stack_calls" \
    XDG_DATA_HOME="$stack_home/.local/share" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
    "$stack_chezmoi" --config="$stack_config" --source="$stack_source" --destination="$stack_home" \
    --persistent-state="$stack_home.boltdb" --override-data "{\"chezmoi\":$supported_linux_chezmoi_data$override_stacks}" apply || apply_status=$?
  if [[ "$agents_enabled" == false && "$(grep -Fxc 'agent download' "$stack_calls" || true)" != "$downloads_before" ]]; then
    fail_test 'An agents-off apply attempted an agent download'
  fi
  return "$apply_status"
}

assert_unchanged_tool_calls() {
  local context="$1"
  local selection=""
  selection="$(sed -n 's/^check stacks=<\(.*\)>$/\1/p' "$stack_calls.before" | tail -n 1)"
  printf 'checker\ncheck stacks=<%s>\n' "$selection" >>"$stack_calls.before"
  cmp -s "$stack_calls.before" "$stack_calls" || fail_test "$context must run hook 60 without syncing tools"
}

# The expected calls are fixed to the fixture rows above. Keep them
# independent of the reader the stub installer uses.
core_uv_specs='pre-commit==3.4.5'
all_uv_specs=$'ruff==1.2.3\nbasedpyright==2.3.4\npre-commit==3.4.5'
assert_uv_sync() {
  local specs="$1" call_start="$2" spec=""
  tail -n "+$((call_start + 1))" "$stack_calls" | sed -n 's/^uv requirement //p' >"$stack_calls.uv"
  [[ "$(<"$stack_calls.uv")" == "$specs" ]] || fail_test 'Apply synced the wrong uv requirements'
  while IFS= read -r spec; do
    assert_file_contains "$stack_home/uv-bin/$(uv_tool_binary_name "$spec")" "$spec"
  done <<<"$specs"
}
assert_python_completions() {
  local state="$1" context="$2" completion_path=""
  while IFS= read -r completion_path; do
    if [[ "$state" == present ]]; then
      [[ -s "$completion_path" ]] || fail_test "$context missed completion $completion_path"
    else
      [[ ! -e "$completion_path" ]] || fail_test "$context kept completion $completion_path"
    fi
  done <<<"$python_completion_paths"
}
apply_stack_fixture false >"$tmp_dir/stack-clean-off.log" 2>&1
[[ ! -e "$stack_home/go/bin" ]] || fail_test 'Go-off apply created GOBIN'
assert_uv_sync "$core_uv_specs" 0
for optional_uv_tool in ruff basedpyright; do
  [[ ! -e "$stack_home/uv-bin/$optional_uv_tool" ]] || fail_test "Clean Python-tools-off apply installed $optional_uv_tool"
done
assert_python_completions absent 'Clean Python-tools-off apply'
assert_file_not_contains "$stack_calls" 'go tools'
apply_stack_fixture true >"$tmp_dir/stack-on.log" 2>&1
printf '# user\n' >"$stack_completion_dir/_stack-neighbor"
apply_stack_fixture false >"$tmp_dir/stack-off.log" 2>&1
assert_file_contains "$stack_home/go/bin/fixture-tool" 'retained binary'
assert_file_contains "$stack_completion_dir/_stack-neighbor" '# user'
while IFS=$'\t' read -r stack_command stack_owner; do
  if [[ "$stack_owner" == go ]]; then
    [[ ! -e "$stack_completion_dir/_$stack_command" ]] || fail_test "Go-off apply kept completion for $stack_command"
  elif [[ -z "$stack_owner" ]]; then
    [[ -s "$stack_completion_dir/_$stack_command" ]] || fail_test "Go-off apply lost core completion for $stack_command"
  fi
done <<<"$stack_completion_rows"
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture false >"$tmp_dir/stack-off-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged Go-off apply'
# A change to the disabled stack's version, manifest and installer has no effect
# on the rendered inputs of any hook.
sed 's/^go = .*/go = "fixture-updated-pin"/' "$stack_source/dot_config/mise/config.toml.tmpl" >"$tmp_dir/stack-updated-mise"
mv "$tmp_dir/stack-updated-mise" "$stack_source/dot_config/mise/config.toml.tmpl"
printf '\n# Go-only manifest change\n' >>"$stack_source/bootstrap/manifests/ecosystem/go-tools.txt"
printf '\n# Go-only installer change\n' >>"$stack_source/bootstrap/scripts/install-go-tools.sh"
apply_stack_fixture false >"$tmp_dir/stack-off-updated-go.log" 2>&1
assert_unchanged_tool_calls 'Go-only source updates with Go off'
apply_stack_fixture true >"$tmp_dir/stack-on-again.log" 2>&1
[[ "$(grep -Fxc 'go tools' "$stack_calls")" == 2 && "$(grep -Fxc 'uv tools' "$stack_calls")" == 4 &&
  "$(grep -Fxc 'mise install' "$stack_calls")" == 4 ]] \
  || fail_test "Unexpected hook calls after Go stack transitions: $(cat "$stack_calls")"
while IFS=$'\t' read -r stack_command stack_owner; do
  [[ "$stack_owner" != go || -s "$stack_completion_dir/_$stack_command" ]] \
    || fail_test "Go-on apply did not restore completion for $stack_command"
done <<<"$stack_completion_rows"
smoke_phase "Testing Python tools and Node stack transitions..."
mise_calls="$(grep -Fxc 'mise install' "$stack_calls")"
call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true true >"$tmp_dir/stack-python-on.log" 2>&1
assert_uv_sync "$all_uv_specs" "$call_start"
assert_python_completions present 'Enabling Python tools'

call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off.log" 2>&1
assert_uv_sync "$core_uv_specs" "$call_start"
assert_python_completions absent 'Disabling Python tools'
for optional_uv_tool in ruff basedpyright; do
  assert_file_contains "$stack_home/uv-bin/$optional_uv_tool" "$optional_uv_tool"
done
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged Python-tools-off apply'

render_windows_stack_hook() {
  "$stack_chezmoi" --source="$stack_source" --config="$stack_config" \
    --override-data '{"chezmoi":{"os":"windows"}}' execute-template \
    --file "$stack_source/.chezmoiscripts/$1.ps1.tmpl"
}
render_windows_stack_hook run_onchange_after_50-sync-ecosystem-tools >"$tmp_dir/windows-hook-50.before"
cp "$stack_uv_manifest" "$stack_uv_manifest.saved"
sed 's/^ruff==[^[:space:]]*/ruff==9999.0/' "$stack_uv_manifest.saved" >"$stack_uv_manifest"
# A fixed mtime proves the enabled completion files were not rewritten.
find "$stack_completion_dir" -type f -exec touch -t 200001010000 {} +
touch -t 200001010000 "$tmp_dir/completion-marker"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off-pin.log" 2>&1
assert_unchanged_tool_calls 'Disabled uv pin bump'
render_windows_stack_hook run_onchange_after_50-sync-ecosystem-tools >"$tmp_dir/windows-hook-50.after"
cmp -s "$tmp_dir/windows-hook-50.before" "$tmp_dir/windows-hook-50.after" \
  || fail_test 'Disabled uv pin bump changed Windows hook 50'
[[ -z "$(find "$stack_completion_dir" -type f -newer "$tmp_dir/completion-marker" -print)" ]] \
  || fail_test 'Disabled uv pin bump rewrote completion files'
mv "$stack_uv_manifest.saved" "$stack_uv_manifest"

for malformed_manifest in "$stack_uv_manifest" "$stack_shell_manifest"; do
  cp "$malformed_manifest" "$malformed_manifest.saved"
  printf 'fixture\tpython-tools\textra\n' >>"$malformed_manifest"
  case "$malformed_manifest" in
    "$stack_uv_manifest") windows_hook=run_onchange_after_50-sync-ecosystem-tools ;;
    "$stack_shell_manifest") windows_hook=run_after_55-install-shell-completions ;;
  esac
  expect_failure "$tmp_dir/stack-malformed.err" apply_stack_fixture true true false
  assert_file_contains "$tmp_dir/stack-malformed.err" "${malformed_manifest##*/}"
  assert_file_contains "$tmp_dir/stack-malformed.err" 'TAB-separated stack'
  cmp -s "$stack_calls.before" "$stack_calls" || fail_test 'Malformed disabled row reached a hook'
  expect_failure "$tmp_dir/stack-windows-malformed.err" render_windows_stack_hook "$windows_hook"
  assert_file_contains "$tmp_dir/stack-windows-malformed.err" "${malformed_manifest##*/}"
  mv "$malformed_manifest.saved" "$malformed_manifest"
done

call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true true >"$tmp_dir/stack-python-reenabled.log" 2>&1
assert_uv_sync "$all_uv_specs" "$call_start"
assert_python_completions present 'Re-enabling Python tools'
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$mise_calls" ]] || fail_test 'Python tools toggle reran hook 40'
assert_file_contains "$stack_completion_dir/_stack-neighbor" '# user'

# Hold Go and Python tools fixed while changing only Node.
apply_stack_fixture true false true >"$tmp_dir/stack-node-off.log" 2>&1
assert_file_not_contains "$stack_home/.config/mise/config.toml" 'node = '
assert_file_contains "$stack_home/.config/mise/config.toml" 'python = '
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$((mise_calls + 1))" ]] || fail_test 'Node toggle did not rerun hook 40'
assert_file_not_contains "$tmp_dir/stack-node-off.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/stack-node-off.log" 'Installing shell completions...'
assert_file_contains "$stack_calls" 'uv stacks=<python-tools>'
apply_stack_fixture true true true >"$tmp_dir/stack-node-on.log" 2>&1
assert_file_contains "$stack_home/.config/mise/config.toml" 'node = '

# Exercise differing apply and saved values, including an explicit empty set.
call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true true ',"stacks":{"go":false,"node":false,"python-tools":false,"agents":false}' \
  >"$tmp_dir/stack-override-all-off.log" 2>&1
assert_uv_sync "$core_uv_specs" "$call_start"
if ! grep -Fxq 'uv stacks=<>' "$stack_calls" || ! grep -Fxq 'check stacks=<>' "$stack_calls"; then
  fail_test 'Installer and checker disagreed on the explicit all-off override'
fi
assert_python_completions absent 'All-off override'

smoke_phase "Testing agent stack transitions and hook hashes..."
for rc in bashrc bash_profile profile zshrc zprofile; do
  printf '# managed fixture\nalias agy=fixture\n' >"$stack_source/dot_$rc"
  cp "$stack_source/dot_$rc" "$stack_home/.$rc"
done
apply_stack_fixture true true true >"$tmp_dir/agents-off.log" 2>&1
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-off.ps1"
[[ ! -s "$tmp_dir/agents-windows-off.ps1" ]] || fail_test 'Agent-off Windows hook must render empty'
[[ ! -e "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-off apply installed agy'
find "$stack_completion_dir" -type f | sort >"$tmp_dir/agents-completions-before"
mise_calls="$(grep -Fxc 'mise install' "$stack_calls")"
apply_stack_fixture true true true '' true >"$tmp_dir/agents-on.log" 2>&1
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-on.ps1"
assert_file_contains "$tmp_dir/agents-windows-on.ps1" 'Install-AgentCli'
assert_file_contains "$tmp_dir/agents-windows-on.ps1" '# agent-clis.txt:'
assert_file_contains "$tmp_dir/agents-on.log" 'Installing agent CLIs...'
assert_file_not_contains "$tmp_dir/agents-on.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/agents-on.log" 'Installing shell completions...'
[[ -x "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-on apply did not install agy'
for rc in bashrc bash_profile profile zshrc zprofile; do
  cmp -s "$stack_source/dot_$rc" "$stack_home/.$rc" || fail_test "agy changed .$rc during its first apply"
done
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged agent-on apply'
assert_file_not_contains "$tmp_dir/agents-on-unchanged.log" 'Installing agent CLIs...'
for agent_input in "$stack_agent_manifest" "$stack_source/bootstrap/scripts/install-agent-clis.sh"; do
  printf '\n# Agent-only edit\n' >>"$agent_input"
  cp "$stack_calls" "$stack_calls.before"
  apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-edit.log" 2>&1
  assert_file_contains "$tmp_dir/agents-on-edit.log" 'Agent CLI agy: skipped installer'
  assert_file_contains "$tmp_dir/agents-on-edit.log" 'Installing shell completions...'
  assert_unchanged_tool_calls "Agent-only edit to ${agent_input##*/}"
done
for tool_manifest in "$stack_source/bootstrap/manifests/ecosystem/go-tools.txt" "$stack_uv_manifest"; do
  case "$tool_manifest" in
    */go-tools.txt) printf '\n# Go-only edit\n' >>"$tool_manifest" ;;
    *) printf '\nfixture-package==1.2.3\n' >>"$tool_manifest" ;;
  esac
  apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-ecosystem-edit.log" 2>&1
  assert_file_contains "$tmp_dir/agents-on-ecosystem-edit.log" 'Syncing ecosystem tools...'
  assert_file_not_contains "$tmp_dir/agents-on-ecosystem-edit.log" 'Installing agent CLIs...'
done
apply_stack_fixture true true true >"$tmp_dir/agents-off-again.log" 2>&1
assert_file_not_contains "$tmp_dir/agents-off-again.log" 'Installing agent CLIs...'
assert_file_not_contains "$tmp_dir/agents-off-again.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/agents-off-again.log" 'Installing shell completions...'
[[ -x "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-off apply removed the installed agent'
apply_stack_fixture true true true '' true >"$tmp_dir/agents-reenabled.log" 2>&1
assert_file_not_contains "$tmp_dir/agents-reenabled.log" 'Installing agent CLIs...'
apply_stack_fixture true true true >"$tmp_dir/agents-off-for-edit.log" 2>&1
cp "$stack_calls" "$stack_calls.before"
printf '\n# manifest only, stack off\n' >>"$stack_agent_manifest"
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-off-edited.ps1"
cmp -s "$tmp_dir/agents-windows-off.ps1" "$tmp_dir/agents-windows-off-edited.ps1" \
  || fail_test 'Agent manifest edit changed Windows hook 51 with the stack off'
apply_stack_fixture true true true >"$tmp_dir/agents-off-manifest.log" 2>&1
assert_unchanged_tool_calls 'Agent manifest edit with the stack off'
[[ "$(grep -Fxc 'agent download' "$stack_calls")" == 1 ]] || fail_test 'Agent installer did not run exactly once'
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$mise_calls" ]] || fail_test 'Agent toggle reran hook 40'
find "$stack_completion_dir" -type f | sort >"$tmp_dir/agents-completions-after"
cmp -s "$tmp_dir/agents-completions-before" "$tmp_dir/agents-completions-after" || fail_test 'Agent toggle changed completion targets'

smoke_phase "Testing completion refresh after a generator upgrade..."
stack_native_command="$(awk -F '\t' 'NF == 1 && $1 != "bat" && $1 != "mise" { print $1; exit }' <<<"$stack_completion_rows")"
[[ -n "$stack_native_command" ]] || fail_test 'Completion upgrade fixture needs a core generator'
stack_generated_completion="$stack_completion_dir/_$stack_native_command"
assert_file_contains "$tmp_dir/stack-clean-off.log" "Installed shell completion: $stack_generated_completion"
stack_generator="$stack_home/.local/bin/$stack_native_command"
mv "$stack_generator" "$stack_generator.before"
cat >"$stack_generator" <<'EOF'
#!/bin/bash
printf '#compdef %s\n# upgraded generator\n' "${0##*/}"
EOF
chmod +x "$stack_generator"
assert_file_not_contains "$stack_generated_completion" '# upgraded generator'
apply_stack_fixture true true true >"$tmp_dir/stack-completion-upgrade.log" 2>&1
assert_file_contains "$stack_generated_completion" '# upgraded generator'
assert_file_contains "$tmp_dir/stack-completion-upgrade.log" "Updated shell completion: $stack_generated_completion"

touch -t 200001010000 "$stack_generated_completion"
touch -r "$stack_generated_completion" "$tmp_dir/completion-marker"
stack_completion_inode="$(ls -id "$stack_generated_completion")"
apply_stack_fixture true true true >"$tmp_dir/stack-completion-unchanged.log" 2>&1
assert_file_contains "$tmp_dir/stack-completion-unchanged.log" \
  "$stack_native_command shell completion up to date: $stack_generated_completion"
[[ "$(ls -id "$stack_generated_completion")" == "$stack_completion_inode" &&
   ! "$stack_generated_completion" -nt "$tmp_dir/completion-marker" &&
   ! "$stack_generated_completion" -ot "$tmp_dir/completion-marker" ]] ||
  fail_test 'An unchanged apply rewrote the generated completion'
mv -f "$stack_generator.before" "$stack_generator"

smoke_phase "Testing completion reconciliation after a system inventory change..."
stack_native_target="$completion_system_fixture/usr/share/zsh/vendor-completions/_$stack_native_command"
[[ -s "$stack_generated_completion" && ! -e "$stack_native_target" ]] \
  || fail_test 'Native replacement fixture needs an existing generated completion'
cp "$repo_root/.chezmoiscripts/run_onchange_after_20-install-system-packages.sh.tmpl" "$stack_source/.chezmoiscripts/"
cat >"$stack_source/bootstrap/scripts/install-apt-packages.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
if grep -Fxq fixture-native-completion "$1"; then
  printf '# native completion\n' >"$OH_MY_DEVENV_SMOKE_COMPLETION_ROOT/usr/share/zsh/vendor-completions/_$(cat "$HOME/native-command")"
fi
EOF
printf '%s\n' "$stack_native_command" >"$stack_home/native-command"
cat >>"$stack_source/bootstrap/scripts/check.sh" <<'EOF'
bootstrap_dir="${BASH_SOURCE[0]%/*}/.."
source "$bootstrap_dir/scripts/common.sh"
setup_go_env
export_tool_path "$GOBIN"
bash "$bootstrap_dir/scripts/install-shell-completions.sh" check linux \
  "$bootstrap_dir/manifests/shell/completions.txt" "$2"
EOF
apply_stack_fixture true true true >"$tmp_dir/stack-before-native.log" 2>&1
printf '\nfixture-native-completion\n' >>"$stack_source/bootstrap/manifests/system/apt-packages.txt"
if ! apply_stack_fixture true true true >"$tmp_dir/stack-native.log" 2>&1; then
  fail_test "System inventory change did not reconcile before hook 60: $(cat "$tmp_dir/stack-native.log")"
fi
[[ -s "$stack_native_target" && ! -e "$stack_generated_completion" ]] \
  || fail_test 'System inventory change left the generated completion in place'
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true true >"$tmp_dir/stack-native-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged apply after the native replacement'
assert_file_contains "$tmp_dir/stack-native-unchanged.log" 'Installing shell completions...'
rm "$stack_native_target"

smoke_phase "Checking completion ownership and generator adapters..."

# The generators stay on PATH for every selection.
for completion_selection in go python-tools "go python-tools" ""; do
  selection_data="$tmp_dir/completion-selection"
  run_completion_installer "$selection_data" install darwin "$completion_manifest" "$completion_selection"
  run_completion_installer "$selection_data" check darwin "$completion_manifest" "$completion_selection"
  while IFS=$'\t' read -r stack_command stack_owner; do
    [[ -n "$stack_owner" ]] || continue
    selection_file="$selection_data/zsh/site-functions/_$stack_command"
    if [[ " $completion_selection " == *" $stack_owner "* ]]; then
      [[ -s "$selection_file" ]] || fail_test "Completion missing for $stack_command with '$completion_selection'"
    else
      [[ ! -e "$selection_file" ]] || fail_test "Unexpected completion for $stack_command with '$completion_selection'"
    fi
  done <<<"$(manifest_entries "$completion_manifest")"
done

# `list` reports existing owned assets, not hypothetical manifest targets.
completion_list_data="$tmp_dir/completion-list-data"
for completion_platform in linux darwin; do
  completion_listing="$(run_completion_installer "$completion_list_data" \
    list "$completion_platform" "$completion_manifest")"
  if [[ -n "$completion_listing" ]]; then
    fail_test "completion list must be empty before installation: $completion_listing"
  fi
done

# Exercise both platforms with package paths isolated from the host.
run_completion_installer "$completion_linux_data" install linux "$completion_manifest"
run_completion_installer "$completion_linux_data" check linux "$completion_manifest"
linux_completion_listing="$(run_completion_installer "$completion_linux_data" list linux "$completion_manifest")"
while IFS= read -r completion_target; do
  [[ -s "$completion_target" ]] || fail_test "missing Linux completion asset: $completion_target"
done <<<"$linux_completion_listing"
if grep -Fxq bat <<<"$production_completion_commands"; then
  assert_file_contains "$completion_linux_data/bash-completion/completions/bat.bash" "complete -F _bat bat"
  assert_file_contains "$completion_linux_data/zsh/site-functions/_bat" "#compdef bat"
  assert_file_contains "$completion_linux_data/zsh/site-functions/_bat" 'autoload -Uz _batcat'
  bash -c 'source "$1"; complete -p bat' _ "$completion_linux_data/bash-completion/completions/bat.bash" >/dev/null
fi

run_completion_installer "$completion_macos_data" install darwin "$completion_manifest"
run_completion_installer "$completion_macos_data" check darwin "$completion_manifest"
macos_completion_listing="$(run_completion_installer "$completion_macos_data" list darwin "$completion_manifest" | sort)"
macos_installed_files="$(find "$completion_macos_data" -type f | sort)"
if [[ "$macos_installed_files" != "$macos_completion_listing" ]]; then
  fail_test "macOS completion install must create exactly the listed targets; got: $macos_installed_files"
fi
if run_completion_installer "$tmp_dir/completion-empty-data" check darwin "$completion_manifest" >/dev/null 2>&1; then
  fail_test "completion check must fail while the listed assets are missing"
fi

# A synthetic manifest exercises native detection, adapters, and failure
# handling independently of the commands the baseline currently selects.
synthetic_completion_manifest="$tmp_dir/completions.synthetic.txt"
synthetic_completion_data="$tmp_dir/completion-synthetic-data"

# Each writer must preserve a local file at a generated target.
completion_conflict_manifest="$tmp_dir/completions.conflict.txt"
completion_conflict_data="$tmp_dir/completion-conflict"
expect_completion_refusal() {
  local target="$1"
  local error_file="$tmp_dir/completion-conflict.err"
  expect_failure "$error_file" run_completion_installer "$completion_conflict_data" install linux "$completion_conflict_manifest"
  assert_file_contains "$error_file" "Refusing to overwrite unowned shell completion: $target"
}
mkdir -p "$completion_conflict_data/zsh/site-functions"
for completion_conflict_command in uv bat; do
  if [[ "$completion_conflict_command" == uv && ! -e "$completion_stub_bin/uv" ]]; then
    ln -s completion-generator "$completion_stub_bin/uv"
  fi
  printf '%s\n' "$completion_conflict_command" >"$completion_conflict_manifest"
  completion_conflict_target="$completion_conflict_data/zsh/site-functions/_$completion_conflict_command"
  printf '# local completion\n' >"$completion_conflict_target"
  expect_completion_refusal "$completion_conflict_target"
  [[ "$(<"$completion_conflict_target")" == '# local completion' ]] \
    || fail_test "Install changed an unowned completion: $completion_conflict_target"
done

cat >"$synthetic_completion_manifest" <<'EOF'
# command
uv
ruff
chezmoi
EOF
# Stub the synthetic commands from that manifest's own rows so this fixture
# stays independent of what the production manifest currently selects.
while IFS= read -r completion_command; do
  if [[ ! -e "$completion_stub_bin/$completion_command" ]]; then
    ln -s completion-generator "$completion_stub_bin/$completion_command"
  fi
done <<<"$(manifest_entries "$synthetic_completion_manifest" | awk '{ print $1 }')"
run_completion_installer "$synthetic_completion_data" install darwin "$synthetic_completion_manifest"
printf 'uv\n' >"$completion_conflict_manifest"
completion_conflict_target="$completion_conflict_data/zsh/site-functions/_uv"
completion_marked_target="$synthetic_completion_data/zsh/site-functions/_uv"
cp "$completion_marked_target" "$tmp_dir/completion-marked.original"
for completion_link_destination in "$completion_marked_target" "$tmp_dir/missing-completion"; do
  rm "$completion_conflict_target"
  ln -s "$completion_link_destination" "$completion_conflict_target"
  expect_completion_refusal "$completion_conflict_target"
  [[ -L "$completion_conflict_target" && "$(readlink "$completion_conflict_target")" == "$completion_link_destination" ]] \
    || fail_test "Install changed a symlink at a generated target: $completion_conflict_target"
done
cmp -s "$tmp_dir/completion-marked.original" "$completion_marked_target" \
  || fail_test "Refusing a symlink changed its marked destination"
[[ ! -e "$tmp_dir/missing-completion" ]] || fail_test "Refusing a dangling symlink created its destination"

synthetic_darwin_listing="$(run_completion_installer "$synthetic_completion_data" list darwin "$synthetic_completion_manifest")"
expected_darwin_listing="$synthetic_completion_data/zsh/site-functions/_uv
$synthetic_completion_data/zsh/site-functions/_ruff
$synthetic_completion_data/zsh/site-functions/_chezmoi"
if [[ "$synthetic_darwin_listing" != "$expected_darwin_listing" ]]; then
  fail_test "synthetic darwin completion inventory was: $synthetic_darwin_listing"
fi
run_completion_installer "$synthetic_completion_data" install linux "$synthetic_completion_manifest"
synthetic_linux_listing="$(run_completion_installer "$synthetic_completion_data" list linux "$synthetic_completion_manifest")"
expected_linux_listing="$synthetic_completion_data/zsh/site-functions/_uv
$synthetic_completion_data/bash-completion/completions/uv.bash
$synthetic_completion_data/zsh/site-functions/_ruff
$synthetic_completion_data/bash-completion/completions/ruff.bash
$synthetic_completion_data/zsh/site-functions/_chezmoi
$synthetic_completion_data/bash-completion/completions/chezmoi.bash"
if [[ "$synthetic_linux_listing" != "$expected_linux_listing" ]]; then
  fail_test "synthetic linux completion inventory was: $synthetic_linux_listing"
fi

run_completion_installer "$synthetic_completion_data" install linux "$synthetic_completion_manifest" \
  >"$tmp_dir/completion-unchanged.log"
assert_file_not_contains "$tmp_dir/completion-unchanged.log" 'removed obsolete shell completion:'
synthetic_installed_files="$(find "$synthetic_completion_data" ! -type d -print | sort)"
if [[ "$synthetic_installed_files" != "$(sort <<<"$expected_linux_listing")" ]]; then
  fail_test "unchanged install must leave exactly the expected completion targets; got: $synthetic_installed_files"
fi

run_completion_installer "$synthetic_completion_data" check linux "$synthetic_completion_manifest"
while IFS= read -r completion_target; do
  [[ -s "$completion_target" ]] || fail_test "missing synthetic completion asset: $completion_target"
done <<<"$synthetic_linux_listing"
if [[ "$(uname -s)" == Darwin ]]; then
  synthetic_completion_mode="$(stat -f '%Lp' "$synthetic_completion_data/zsh/site-functions/_uv")"
else
  synthetic_completion_mode="$(stat -c '%a' "$synthetic_completion_data/zsh/site-functions/_uv")"
fi
if [[ "$synthetic_completion_mode" != 644 ]]; then
  fail_test "generated completion assets must be installed with mode 0644 (got $synthetic_completion_mode)"
fi
bash -c 'source "$1"; complete -p ruff' \
  _ "$synthetic_completion_data/bash-completion/completions/ruff.bash" >/dev/null
zsh -fc 'fpath=("$1" ${fpath:#/usr/share/zsh/vendor-completions}); autoload -Uz compinit; compinit -D -i; [[ "${_comps[uv]}" == _uv ]]' \
  _ "$synthetic_completion_data/zsh/site-functions"

# A failing generator must not replace the previous valid asset or leave
# temporary files behind.
printf '# preserved\n' >>"$synthetic_completion_data/zsh/site-functions/_uv"
cp "$synthetic_completion_data/zsh/site-functions/_uv" "$tmp_dir/completion-preserved"
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$synthetic_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$completion_installer" install darwin "$synthetic_completion_manifest" go >/dev/null 2>&1; then
  fail_test "completion installation must fail when a generator fails"
fi
if ! cmp -s "$tmp_dir/completion-preserved" "$synthetic_completion_data/zsh/site-functions/_uv"; then
  fail_test "failed completion generation replaced the previous valid asset"
fi
if find "$synthetic_completion_data" -name '*.tmp.*' | grep -q .; then
  fail_test "failed completion generation left temporary files behind"
fi

# A failure inside the marker step happens after the generated temp exists and
# a second marked temp was created; the installer's EXIT trap must remove both
# and leave the previous asset alone. `tail` is stubbed to fail only for this
# run because the marker step uses it to copy the body after `#compdef`. The
# stub fails only for the expected `tail -n +2 <file>` call and prints a unique
# marker, so the assertions below prove the run actually reached that step; any
# other invocation is reported distinctly.
completion_failing_tail_bin="$tmp_dir/completion-failing-tail-bin"
completion_marker_failure_log="$tmp_dir/completion-marker-failure.log"
mkdir -p "$completion_failing_tail_bin"
cat >"$completion_failing_tail_bin/tail" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# -eq 3 && "$1" == "-n" && "$2" == "+2" ]]; then
  printf 'smoke-marker-copy-failure\n' >&2
  exit 1
fi
printf 'unexpected tail invocation in marker-failure fixture: %s\n' "$*" >&2
exit 2
EOF
chmod +x "$completion_failing_tail_bin/tail"
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_failing_tail_bin:$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$synthetic_completion_data" \
  bash "$completion_installer" install darwin "$synthetic_completion_manifest" go >"$completion_marker_failure_log" 2>&1; then
  fail_test "completion installation must fail when the marker step fails"
fi
assert_file_not_contains "$completion_marker_failure_log" "unexpected tail invocation in marker-failure fixture"
assert_file_contains "$completion_marker_failure_log" "smoke-marker-copy-failure"
if ! cmp -s "$tmp_dir/completion-preserved" "$synthetic_completion_data/zsh/site-functions/_uv"; then
  fail_test "failed completion marker step replaced the previous valid asset"
fi
if find "$synthetic_completion_data" -name '*.tmp.*' | grep -q .; then
  fail_test "failed completion marker step left temporary files behind"
fi
run_completion_installer "$synthetic_completion_data" install darwin "$synthetic_completion_manifest"
assert_file_not_contains "$synthetic_completion_data/zsh/site-functions/_uv" '# preserved'

# Argument and manifest validation.
completion_errors="$tmp_dir/completion.err"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" install darwin
assert_file_contains "$completion_errors" "$plain_error_label install-shell-completions.sh"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  install plan9 "$synthetic_completion_manifest"
assert_file_contains "$completion_errors" "$plain_error_label install-shell-completions.sh"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  list darwin "$tmp_dir/missing-completions.txt"
assert_file_contains "$completion_errors" "completion manifest not found"
invalid_completion_manifest="$tmp_dir/completions.invalid.txt"
invalid_completion_data="$tmp_dir/completions-invalid-data"
invalid_completion_target="$invalid_completion_data/zsh/site-functions/_stale"
mkdir -p "$(dirname "$invalid_completion_target")"
printf '# oh-my-devenv: generated by install-shell-completions.sh\n# preserved\n' >"$invalid_completion_target"
# Tab-only separators are blank, but a trailing tab on a command is an owner column.
printf 'uv\n \t \r\n' >"$invalid_completion_manifest"
run_completion_installer "$invalid_completion_data" list darwin "$invalid_completion_manifest" >/dev/null
cp "$stack_shell_manifest" "$stack_shell_manifest.saved"
cp "$invalid_completion_manifest" "$stack_shell_manifest"
completion_render='{{ includeTemplate "selected-manifest-rows" (dict "path" "bootstrap/manifests/shell/completions.txt" "enabled" "") }}'
[[ "$("$stack_chezmoi" --source="$stack_source" execute-template "$completion_render")" == uv ]] \
  || fail_test 'Template did not skip a whitespace-only completion row'
printf 'ruff\t\r\n' >"$stack_shell_manifest"
expect_failure "$completion_errors" "$stack_chezmoi" --source="$stack_source" execute-template "$completion_render"
assert_file_contains "$completion_errors" 'unknown stack'
mv "$stack_shell_manifest.saved" "$stack_shell_manifest"

while IFS='|' read -r invalid_rows expected_error; do
  printf 'ruff\n%b\n' "$invalid_rows" >"$invalid_completion_manifest"
  for invalid_completion_action in install check list; do
    expect_failure "$completion_errors" run_completion_installer "$invalid_completion_data" \
      "$invalid_completion_action" linux "$invalid_completion_manifest"
    assert_file_contains "$completion_errors" "$expected_error"
    assert_file_contains "$invalid_completion_target" '# preserved'
    [[ "$(find "$invalid_completion_data" -type f)" == "$invalid_completion_target" ]] \
      || fail_test "invalid manifest changed completion files during $invalid_completion_action"
  done
done <<'EOF'
uv linux|invalid completion command name
uv\tunknown|unknown completion stack
uv\tgo\textra|must be "<command>"
uv\t|unknown completion stack
uv\tgo\nuv|duplicate completion command
/bin/uv|invalid completion command name
EOF
# A manifest command without a generator adapter lists fine but cannot install.
printf '%s\n' 'no-adapter' >"$invalid_completion_manifest"
ln -s completion-generator "$completion_stub_bin/no-adapter"
run_completion_installer "$synthetic_completion_data" list linux "$invalid_completion_manifest" >/dev/null
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  install linux "$invalid_completion_manifest"
assert_file_contains "$completion_errors" "unsupported completion generator: no-adapter"

# Reconciliation: files this installer wrote for commands that later left the
# manifest or gained native replacements are pruned after every current entry installs,
# while unmarked files and symlinks in the same directories are left alone.
reconcile_completion_manifest="$tmp_dir/completions.reconcile.txt"
reconcile_completion_data="$tmp_dir/completion-reconcile-data"
reconcile_zsh_dir="$reconcile_completion_data/zsh/site-functions"
reconcile_bash_dir="$reconcile_completion_data/bash-completion/completions"
cat >"$reconcile_completion_manifest" <<'EOF'
uv
ruff
chezmoi
EOF
while IFS= read -r completion_command; do
  if [[ ! -e "$completion_stub_bin/$completion_command" ]]; then
    ln -s completion-generator "$completion_stub_bin/$completion_command"
  fi
done <<<"$(manifest_entries "$reconcile_completion_manifest" | awk '{ print $1 }')"
run_completion_installer "$reconcile_completion_data" install linux "$reconcile_completion_manifest"
if [[ "$(head -n 1 "$reconcile_zsh_dir/_uv")" != "#compdef uv" ]]; then
  fail_test "ownership marker must not displace the #compdef line of generated Zsh completions"
fi
# Unrelated neighbors: an unmarked user file per directory, and a symlink to an
# owned-looking file the installer must neither follow nor delete.
printf '#compdef custom\n' >"$reconcile_zsh_dir/_custom"
printf 'complete -W stub custom\n' >"$reconcile_bash_dir/custom.bash"
cp "$reconcile_zsh_dir/_ruff" "$tmp_dir/completion-linked-owned"
ln -s "$tmp_dir/completion-linked-owned" "$reconcile_zsh_dir/_linked"

# Native ruff assets appear, and chezmoi leaves the manifest entirely.
printf '# native ruff\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_ruff"
printf '# native ruff\n' >"$completion_system_fixture/usr/share/bash-completion/completions/ruff"
cat >"$reconcile_completion_manifest" <<'EOF'
uv
ruff
EOF
reconcile_current_targets="$reconcile_zsh_dir/_uv
$reconcile_bash_dir/uv.bash"
reconcile_obsolete_targets="$reconcile_zsh_dir/_ruff
$reconcile_bash_dir/ruff.bash
$reconcile_zsh_dir/_chezmoi
$reconcile_bash_dir/chezmoi.bash"
expect_failure "$completion_errors" run_completion_installer "$reconcile_completion_data" \
  check linux "$reconcile_completion_manifest"
while IFS= read -r completion_target; do
  completion_name="${completion_target##*/}"
  completion_name="${completion_name#_}"
  assert_file_contains "$completion_errors" "$plain_missing_label ${completion_name%.bash} stale: $completion_target"
done <<<"$reconcile_obsolete_targets"
reconcile_listing="$(run_completion_installer "$reconcile_completion_data" \
  list linux "$reconcile_completion_manifest" | sort)"
expected_reconcile_listing="$(printf '%s\n%s\n' "$reconcile_current_targets" "$reconcile_obsolete_targets" | sort)"
if [[ "$reconcile_listing" != "$expected_reconcile_listing" ]]; then
  fail_test "completion list must include obsolete owned files before reinstall; got: $reconcile_listing"
fi
# A failing current entry must leave the obsolete files for the next attempt.
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$reconcile_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$completion_installer" install linux "$reconcile_completion_manifest" go >/dev/null 2>&1; then
  fail_test "completion installation must fail when a generator fails"
fi
while IFS= read -r completion_target; do
  [[ -f "$completion_target" ]] \
    || fail_test "failed completion install must not prune obsolete files: $completion_target"
done <<<"$reconcile_obsolete_targets"

run_completion_installer "$reconcile_completion_data" install linux "$reconcile_completion_manifest" >/dev/null
while IFS= read -r completion_target; do
  [[ ! -e "$completion_target" ]] \
    || fail_test "completion install must prune obsolete owned files: $completion_target"
done <<<"$reconcile_obsolete_targets"
for completion_target in "$reconcile_zsh_dir/_custom" "$reconcile_bash_dir/custom.bash"; do
  [[ -f "$completion_target" ]] \
    || fail_test "completion install must preserve unmarked files: $completion_target"
done
if [[ ! -L "$reconcile_zsh_dir/_linked" || ! -f "$tmp_dir/completion-linked-owned" ]]; then
  fail_test "completion install must neither remove nor follow symlinks in completion directories"
fi
run_completion_installer "$reconcile_completion_data" check linux "$reconcile_completion_manifest" >/dev/null
reconcile_listing="$(run_completion_installer "$reconcile_completion_data" \
  list linux "$reconcile_completion_manifest" | sort)"
if [[ "$reconcile_listing" != "$(sort <<<"$reconcile_current_targets")" ]]; then
  fail_test "completion list must converge on current targets after reconcile; got: $reconcile_listing"
fi

rm "$completion_system_fixture/usr/share/zsh/site-functions/_ruff" \
  "$completion_system_fixture/usr/share/bash-completion/completions/ruff"

# Native detection is per command and per shell. Start with owned files, then
# introduce native replacements so check/list/install prove stale reconciliation.
native_completion_data="$tmp_dir/completion-native-data"
run_completion_installer "$native_completion_data" install linux "$synthetic_completion_manifest"
printf '# native uv\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_uv"
printf '# native ruff\n' >"$completion_system_fixture/usr/share/zsh/vendor-completions/_ruff"
printf '# native chezmoi\n' >"$completion_system_fixture/usr/share/bash-completion/completions/chezmoi"
native_obsolete_targets="$native_completion_data/zsh/site-functions/_uv
$native_completion_data/zsh/site-functions/_ruff
$native_completion_data/bash-completion/completions/chezmoi.bash"
expect_failure "$completion_errors" run_completion_installer "$native_completion_data" check linux "$synthetic_completion_manifest"
native_listing="$(run_completion_installer "$native_completion_data" list linux "$synthetic_completion_manifest")"
while IFS= read -r completion_target; do
  completion_name="${completion_target##*/}"
  completion_name="${completion_name#_}"
  assert_file_contains "$completion_errors" "$plain_missing_label ${completion_name%.bash} stale: $completion_target"
  grep -Fxq "$completion_target" <<<"$native_listing" || fail_test "list omitted stale native replacement: $completion_target"
done <<<"$native_obsolete_targets"
# Native assets are skipped; the other shell still needs generated assets.
run_completion_installer "$native_completion_data" install linux "$synthetic_completion_manifest" >/dev/null
while IFS= read -r completion_target; do
  [[ ! -e "$completion_target" ]] || fail_test "native replacement was generated or not pruned: $completion_target"
done <<<"$native_obsolete_targets"
for completion_target in "$native_completion_data/bash-completion/completions/uv.bash" \
  "$native_completion_data/bash-completion/completions/ruff.bash" "$native_completion_data/zsh/site-functions/_chezmoi"; do
  [[ -s "$completion_target" ]] || fail_test "missing generation for shell without native asset: $completion_target"
done
run_completion_installer "$native_completion_data" check linux "$synthetic_completion_manifest" >/dev/null
rm "$completion_system_fixture/usr/share/zsh/site-functions/_uv" \
  "$completion_system_fixture/usr/share/zsh/vendor-completions/_ruff" \
  "$completion_system_fixture/usr/share/bash-completion/completions/chezmoi"

# Arch bat uses its native assets without copying or wrapping them.
printf 'bat\n' >"$tmp_dir/completions.bat.txt"
run_completion_installer "$native_completion_data" install linux "$tmp_dir/completions.bat.txt" >/dev/null
printf '# native bat\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_bat"
printf '# native bat\n' >"$completion_system_fixture/usr/share/bash-completion/completions/bat"
run_completion_installer "$native_completion_data" install linux "$tmp_dir/completions.bat.txt" >/dev/null
[[ ! -e "$native_completion_data/zsh/site-functions/_bat" && ! -e "$native_completion_data/bash-completion/completions/bat.bash" ]] \
  || fail_test "native bat completions must not be copied or wrapped"
rm "$completion_system_fixture/usr/share/zsh/site-functions/_bat" \
  "$completion_system_fixture/usr/share/bash-completion/completions/bat"

# macOS resolves a custom Homebrew prefix through brew_command when the prefix
# is absent from the environment. A native replacement prunes only marked files.
mkdir -p "$completion_system_fixture/brew/share/zsh/site-functions"
printf 'uv\n' >"$tmp_dir/completions.native-macos.txt"
run_completion_installer "$native_completion_data" install darwin "$tmp_dir/completions.native-macos.txt" >/dev/null
printf '# native uv\n' >"$completion_system_fixture/brew/share/zsh/site-functions/_uv"
HOMEBREW_PREFIX='' OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$native_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$completion_installer" install darwin "$tmp_dir/completions.native-macos.txt" go >/dev/null
[[ ! -e "$native_completion_data/zsh/site-functions/_uv" ]] || fail_test "Homebrew native completion must replace the marked file"
[[ ! -d "$native_completion_data/bash-completion/completions" || -z "$(find "$native_completion_data/bash-completion/completions" -type f -print)" ]] \
  || fail_test "macOS must not generate Bash assets"

# Registered desktop faces pass and missing faces fail. Font identities come
# from the manifest.
# These stubs are called by the extracted function, outside static analysis.
# shellcheck disable=SC2317,SC2329
(
  eval "$(sed -n '/^check_desktop_font_fontconfig() {$/,/^}$/p' "$script_dir/check.sh")"
  fc-list() {
    local face
    [[ "$#" == 3 && "$1" == -f && "$2" == '%{postscriptname}\n' && "$3" == ":family=$MAPLE_MONO_FAMILY" ]] \
      || fail_test "Unexpected fc-list arguments: $*"
    for face in $MAPLE_MONO_POSTSCRIPT_NAMES; do printf '%s\n' "$face"; done
  }
  errors=0
  check_desktop_font_fontconfig >/dev/null
  [[ "$errors" == 0 ]] || fail_test "registered desktop fonts must pass validation"
  fc-list() { :; }
  check_desktop_font_fontconfig >/dev/null
  [[ "$errors" == 1 ]] || fail_test "missing desktop fonts must still fail validation"
)

# The shared check helpers count every missing command and path.
(
  eval "$(sed -n '/^check_cmd() {$/,/^}$/p; /^check_path() {$/,/^}$/p' "$script_dir/check.sh")"
  errors=0
  if check_cmd smoke-missing-command '' 2>/dev/null; then
    fail_test 'check_cmd accepted a missing command'
  fi
  check_path "$tmp_dir/smoke-missing-path" "smoke missing path" 2>/dev/null
  [[ "$errors" == 2 ]] || fail_test "check helpers must count each missing command and path; counted $errors"
)

# Fail one write of a path with an exported printf, so the test needs no race.
# Every write counts, so each write site on the path fails in turn.
run_completion_with_failed_write() (
  export FAIL_WRITE_PATH="$1"
  export FAIL_WRITE_AT="$2"
  export FAIL_WRITE_COUNTER="$completion_write_counter"
  shift 2
  # shellcheck disable=SC2317,SC2329
  printf() {
    local writes=""
    local argument=""
    for argument in "$@"; do
      [[ "$argument" == "$FAIL_WRITE_PATH" ]] || continue
      read -r writes <"$FAIL_WRITE_COUNTER"
      writes=$((writes + 1))
      echo "$writes" >"$FAIL_WRITE_COUNTER"
      [[ "$writes" -ne "$FAIL_WRITE_AT" ]] || return 1
    done
    # shellcheck disable=SC2059
    builtin printf "$@"
  }
  export -f printf
  run_completion_installer "$completion_write_data" "$@" >/dev/null 2>&1
)

# Call a check once for each write of the path. Its arguments are the path, the
# write number, and the exit status.
for_each_failed_write() {
  local action="$1"
  local path="$2"
  local check="$3"
  local fail_at=1
  local writes=0
  local status=0

  while :; do
    echo 0 >"$completion_write_counter"
    status=0
    run_completion_with_failed_write "$path" "$fail_at" "$action" linux "$completion_manifest" || status=$?
    read -r writes <"$completion_write_counter"
    if [[ "$writes" -lt "$fail_at" ]]; then
      [[ "$fail_at" -gt 1 ]] || fail_test "no $action write of $path was injected"
      return 0
    fi
    "$check" "$path" "$fail_at" "$status"
    fail_at=$((fail_at + 1))
  done
}

assert_reports_failed_write() {
  [[ "$3" -ne 0 ]] || fail_test "completion run hid failed write $2 of $1"
}

assert_install_keeps_target() {
  assert_reports_failed_write "$@"
  [[ -f "$1" ]] || fail_test "completion install removed $1 after failed write $2"
}

completion_write_data="$tmp_dir/completion-write-data"
completion_write_counter="$tmp_dir/completion-write-counter"
run_completion_installer "$completion_write_data" install linux "$completion_manifest"
completion_write_listing="$(run_completion_installer "$completion_write_data" list linux "$completion_manifest")"
completion_write_target="${completion_write_listing%%$'\n'*}"
completion_write_obsolete="$(dirname "$completion_write_target")/_obsolete-fixture"
completion_write_bash_target=""
while IFS= read -r completion_write_entry; do
  if [[ "$completion_write_entry" == *.bash ]]; then
    completion_write_bash_target="$completion_write_entry"
    break
  fi
done <<<"$completion_write_listing"
[[ -n "$completion_write_bash_target" ]] || fail_test "no Bash completion target to test failed writes"
# An obsolete file fails the check by itself, so test the check before adding one.
run_completion_installer "$completion_write_data" check linux "$completion_manifest" >/dev/null 2>&1 \
  || fail_test "completion check must pass before a write fails"
for_each_failed_write check "$completion_write_target" assert_reports_failed_write
for_each_failed_write check "$completion_write_bash_target" assert_reports_failed_write
cp "$completion_write_target" "$completion_write_obsolete"
for_each_failed_write list "$completion_write_target" assert_reports_failed_write
for_each_failed_write list "$completion_write_bash_target" assert_reports_failed_write
for_each_failed_write list "$completion_write_obsolete" assert_reports_failed_write
# A successful install removes the obsolete file, so test that path first.
for_each_failed_write install "$completion_write_obsolete" assert_reports_failed_write
for_each_failed_write install "$completion_write_target" assert_install_keeps_target

smoke_phase "Testing the standalone environment check with stubbed tools..."
check_root="$tmp_dir/check-fixture"
check_stub_bin="$check_root/bin"
check_config="$check_root/home/.config/chezmoi/chezmoi.toml"
mkdir -p "$check_stub_bin" "$check_root/bootstrap/scripts" "$check_root/.chezmoitemplates" \
  "$check_root/dot_local/share/oh-my-devenv" "$check_root/home/.config/mise" "$check_root/home/.config/chezmoi" \
  "$check_root/home/.config/ghostty" "$check_root/home/Library/Fonts"
cp "$script_dir"/{check,common,stack-selection,uv-tools,install-uv-tools,install-agent-clis}.sh "$check_root/bootstrap/scripts/"
cp -R "$repo_root/bootstrap/manifests" "$check_root/bootstrap/"
check_go_manifest="$check_root/bootstrap/manifests/ecosystem/go-tools.txt"
check_uv_manifest="$check_root/bootstrap/manifests/ecosystem/uv-tools.txt"
printf '%s\n' 'example.invalid/fixture-go/cmd/fixture-first@v1.2.3' \
  'example.invalid/fixture-go/v2/cmd/fixture-second@v2.3.4' >"$check_go_manifest"
printf '\n%s\n' 'fixture-unpinned' $'fixture-optional==1.2.3\tpython-tools' >>"$check_uv_manifest"
check_agent_manifest="$check_root/bootstrap/manifests/ecosystem/agent-clis.txt"
printf 'fixture-agent\thttps://installer.invalid/unix\thttps://installer.invalid/windows\n' >"$check_agent_manifest"
cat >"$check_stub_bin/fixture-agent" <<'EOF'
#!/bin/bash
[[ "$#" == 1 && "$1" == --version ]] || exit 91
[[ "${FAIL_CHECK:-}" != agent ]] || exit 29
printf 'fixture agent version\n'
EOF
chmod +x "$check_stub_bin/fixture-agent"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$check_root/dot_local/share/oh-my-devenv/"
cp "$repo_root/.chezmoitemplates/system-package-manager" \
  "$repo_root/.chezmoitemplates/desktop-platform-supported" \
  "$repo_root"/.chezmoitemplates/{stack-enabled,enabled-stacks} "$check_root/.chezmoitemplates/"
printf '[data]\ndesktopBaseline = true\n[data.stacks]\ngo = true\nnode = true\npython-tools = true\nagents = true\n' >"$check_config"
printf '# fixture\n' >"$check_root/home/.config/mise/config.toml"
printf '# fixture\n' >"$check_root/home/.config/ghostty/config.ghostty"
printf '%s\n' "$MAPLE_MONO_POSTSCRIPT_NAMES" | tr ' ' '\n' >"$check_root/font-faces"
for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
  touch "$check_root/home/Library/Fonts/$font_face.ttf"
done
# Derive shell directories and ecosystem command names from the current manifests.
check_omz_dir="$(HOME="$check_root/home" XDG_DATA_HOME="$check_root/data" \
  bash -c 'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$script_dir/common.sh")"
mkdir -p "$check_omz_dir"
touch "$check_omz_dir/oh-my-zsh.sh"
while read -r plugin_repo plugin_path _; do
  mkdir -p "$check_omz_dir/custom/$plugin_path"
done < <(manifest_entries "$repo_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt")
cat >"$check_stub_bin/check-tool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name="${0##*/}"
printf '%s %s\n' "$name" "$*" >>"$CHECK_ROOT/calls"
case "$name" in
  chezmoi | selected-chezmoi)
    if [[ "${1:-}" == --version ]]; then
      printf 'chezmoi version fixture,\n'
    else
      exec "$REAL_CHEZMOI" --override-data "{\"chezmoi\":$CHECK_PLATFORM_DATA}" "$@"
    fi
    ;;
  mise)
    case "${1:-}" in
      ls)
        if [[ "${FAIL_CHECK:-}" == mise ]]; then
          printf '%s\n' 'fixture mise failure' 'second diagnostic line' >&2
          exit 1
        fi
        printf 'fixture mise success diagnostic\n' >&2
        if [[ "${FAIL_CHECK:-}" == overlay-go ]]; then
          printf 'go overlay-version\n'
        fi
        [[ "$PWD" == / ]] || printf 'project-runtime missing\n'
        ;;
      current)
        if [[ "$PWD" == / ]]; then
          printf 'smoke-runtime fixture\n'
        else
          printf 'project-runtime fixture\n'
        fi
        ;;
      which)
        [[ "$PWD" == / && "${FAIL_CHECK:-}" != "$2" ]] || exit 1
        case "$2" in
          go) printf '%s/selected-go\n' "$CHECK_ROOT" ;;
          python) printf '%s/python\n' "$CHECK_ROOT" ;;
          uv) printf '%s/selected-uv\n' "$CHECK_ROOT" ;;
          *) exit 1 ;;
        esac
        ;;
      --version) printf 'fixture\n' ;;
      *) exit 1 ;;
    esac
    ;;
  brew)
    [[ "$#" == 5 && "$1 $2" == 'bundle check' && "$4" == --no-upgrade && "$5" == --verbose ]]
    case "$3" in
      --file="$CHECK_ROOT/bootstrap/manifests/system/Brewfile" | --file="$CHECK_ROOT/bootstrap/manifests/desktop/Brewfile")
        [[ -f "${3#--file=}" ]]
        ;;
      *) exit 1 ;;
    esac
    ;;
  dpkg-query)
    [[ "$#" == 3 && "$1" == -W && "$2" == '-f=${Status}' && -n "$3" ]]
    grep -Fxq -- "$3" <(sed 's/#.*//' "$CHECK_ROOT/bootstrap/manifests/"{system,desktop}/apt-packages.txt)
    printf 'install ok installed\n'
    ;;
  pacman) [[ "$1" == -Q ]] ;;
  selected-go)
    [[ "$#" == 3 && "$1 $2" == 'version -m' && "$3" == "$HOME/go/bin/"* && -x "$3" && -z "${GOROOT+x}" && "$GOTOOLCHAIN" == local ]]
    if [[ "${FAIL_CHECK:-}" == "go-build-info-${3##*/}" ]]; then
      printf 'fixture could not read build info\n' >&2
      exit 1
    fi
    if [[ "${GOFLAGS:-}" == -json ]]; then
      printf '{"GoVersion":"go1-fixture"}\n'
    else
      cat "$CHECK_ROOT/go-build-info/${3##*/}"
    fi
    ;;
  selected-uv)
    case "$1 $2" in
      'tool dir')
        if [[ "${3:-}" == --bin ]]; then
          printf '%s/uv-bin\n' "$CHECK_ROOT"
        else
          printf '%s/uv-tools\n' "$CHECK_ROOT"
        fi
        ;;
      'tool list')
        if [[ "${FAIL_CHECK:-}" == uv-tool-list ]]; then
          printf 'fixture uv tool list failed\n' >&2
          exit 75
        fi
        cat "$CHECK_ROOT/uv-tool-list"
        ;;
      'tool uninstall') ;;
      'tool install') printf '%s\n' "$5" >>"$CHECK_ROOT/uv-installs" ;;
      *) exit 1 ;;
    esac
    ;;
  fc-list)
    [[ "$#" == 3 && "$1" == -f && "$2" == '%{postscriptname}\n' && "$3" == ":family=$CHECK_FONT_FAMILY" ]]
    cat "$CHECK_ROOT/font-faces"
    ;;
  ghostty)
    [[ "${FAIL_CHECK:-}" != ghostty ]] || exit 1
    [[ "$1" != --version ]] || printf 'ghostty fixture\n'
    ;;
  git) printf 'git version fixture\n' ;;
  awk)
    if [[ "${FAIL_CHECK:-}" == uv-inventory-parser && "${1:-}" == -v && "${2:-}" == name=fixture-unpinned ]]; then
      printf 'fixture uv inventory parser failed\n' >&2
      exit 74
    fi
    exec "$REAL_AWK" "$@"
    ;;
esac
EOF
chmod +x "$check_stub_bin/check-tool"
for fixture_command in chezmoi mise brew dpkg-query pacman fc-list ghostty git awk; do
  ln -s check-tool "$check_stub_bin/$fixture_command"
done
ln -s "$check_stub_bin/check-tool" "$check_root/selected-go"
ln -s "$check_stub_bin/check-tool" "$check_root/selected-uv"
mkdir -p "$check_root/home/.local/bin" "$check_root/data/mise/shims"
cat >"$check_root/home/.local/bin/uv" <<'EOF'
#!/bin/sh
printf 'PATH uv %s\n' "$*" >>"$CHECK_ROOT/calls"
exit 99
EOF
chmod +x "$check_root/home/.local/bin/uv"
ln -s "$check_root/selected-uv" "$check_root/data/mise/shims/uv"
printf '#!/bin/sh\necho 3.13.16\n' >"$check_root/python"
chmod +x "$check_root/python"
checker_tool_specs() {
  case "$1" in
    go) manifest_entries "$check_go_manifest" ;;
    uv) read_uv_tool_requirements "$check_uv_manifest" "$full_stacks" ;;
  esac
}

write_go_build_info() {
  printf '%s: go1-fixture\n\tpath\t%s\n\tmod\texample.invalid/fixture-module\t%s\tfixture-checksum\n' "$@"
}
mkdir -p "$check_root/go-build-info"
: >"$check_root/uv-tool-list"
for tool_manifest_kind in go uv; do
  case "$tool_manifest_kind" in
    go) check_owned_bin="$check_root/home/go/bin" ;;
    uv) check_owned_bin="$check_root/uv-bin" ;;
  esac
  mkdir -p "$check_owned_bin"
  while IFS= read -r tool_spec; do
    command_name="$("${tool_manifest_kind}_tool_binary_name" "$tool_spec")"
    cp "$check_stub_bin/check-tool" "$check_owned_bin/$command_name"
    case "$tool_manifest_kind" in
      go)
        write_go_build_info "$check_owned_bin/$command_name" "${tool_spec%%@*}" "$(go_tool_version "$tool_spec")" \
          >"$check_root/go-build-info/$command_name"
        ;;
      uv)
        tool_version=2.0.0
        if [[ "$tool_spec" == *==* ]]; then tool_version="${tool_spec#*==}"; fi
        printf '%s v%s\n- %s\n' "$command_name" "$tool_version" "$command_name" >>"$check_root/uv-tool-list"
        ;;
    esac
  done < <(checker_tool_specs "$tool_manifest_kind")
done
# Completion behavior has its own tests above. Here verify the check delegates
# with the runtime platform and the same manifest, without host package assets.
cat >"$check_root/bootstrap/scripts/install-shell-completions.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == check && "$3" == "$CHECK_ROOT/bootstrap/manifests/shell/completions.txt" ]] || exit 1
printf 'completions %s\n' "$2" >>"$CHECK_ROOT/calls"
printf 'completion stacks=%s\n' "$4" >>"$CHECK_ROOT/calls"
EOF
run_check_fixture() {
  local platform_data="$1"
  shift
  env -i PATH="$check_stub_bin:$check_root/uv-bin:/usr/bin:/bin" HOME="$check_root/home" OSTYPE=linux \
    XDG_CONFIG_HOME="$check_root/home/.config" XDG_DATA_HOME="$check_root/data" \
    XDG_STATE_HOME="$check_root/state" CHECK_ROOT="$check_root" CHECK_FONT_FAMILY="$MAPLE_MONO_FAMILY" \
    REAL_CHEZMOI="$(command -v chezmoi)" REAL_AWK="$(command -v awk)" \
    CHEZMOI_EXECUTABLE="${CHECK_CHEZMOI_EXECUTABLE-$check_stub_bin/chezmoi}" \
    CHECK_PLATFORM_DATA="$platform_data" FAIL_CHECK="${FAIL_CHECK:-}" \
    GOFLAGS="${CHECK_GOFLAGS:-}" GOROOT=/fixture/stale/go "$@"
}

expect_completed_check_failure() {
  local log="$1" failed_checks="$2" status=0
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$log" 2>&1 || status=$?
  [[ "$status" == 1 ]] || fail_test "Expected checker exit 1, got $status: $(cat "$log")"
  assert_file_contains "$check_root/calls" 'completions darwin'
  assert_file_contains "$log" 'Core tools in this environment:'
  assert_file_contains "$log" "$plain_failed_label Checks failed. ($failed_checks)"
}
# Project-local mise configuration must not affect baseline checks or summaries.
# The stub reports a missing tool and a different summary outside /, and refuses
# Python resolution there.
mkdir -p "$check_root/project"
(
  cd "$check_root/project"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/global-toolchain.log" 2>&1
) || fail_test "standalone check must inspect the global toolchain from /: $(cat "$check_root/global-toolchain.log")"
assert_file_contains "$check_root/global-toolchain.log" 'All checks passed.'
[[ "$(grep -Fxc 'mise which uv' "$check_root/calls")" == 1 ]] \
  || fail_test 'Environment check must resolve the global uv once'
assert_file_contains "$check_root/calls" 'selected-uv tool dir --bin'
grep -Fxq 'selected-uv tool dir' "$check_root/calls" || fail_test 'Environment check must probe the selected uv tool directory'
assert_file_not_contains "$check_root/calls" 'PATH uv'
assert_file_contains "$check_root/global-toolchain.log" 'smoke-runtime'
assert_file_not_contains "$check_root/global-toolchain.log" 'project-runtime'
assert_file_not_contains "$check_root/global-toolchain.log" 'fixture mise success diagnostic'
cp "$check_root/calls" "$check_root/global-toolchain.calls"

# Keep each binary in its installer-owned directory while corrupting its metadata.
pin_failures=0
go_spec="$(checker_tool_specs go | sed -n '2p')"
go_name="$(go_tool_binary_name "$go_spec")"
go_path="${go_spec%%@*}"
go_version="$(go_tool_version "$go_spec")"
go_owned_binary="$check_root/home/go/bin/$go_name"
go_build_info="$check_root/go-build-info/$go_name"
cp "$go_build_info" "$go_build_info.valid"
printf -v go_repair 'bash %q %q' "$check_root/bootstrap/scripts/install-go-tools.sh" "$check_go_manifest"
for go_problem in version path unreadable malformed; do
  cp "$go_build_info.valid" "$go_build_info"
  failed_probe=""
  case "$go_problem" in
    version)
      write_go_build_info "$go_owned_binary" "$go_path" "${go_version}-wrong" >"$go_build_info"
      diagnostic="module version '${go_version}-wrong', expected '$go_version'"
      ;;
    path)
      write_go_build_info "$go_owned_binary" "$go_path/wrong" "$go_version" >"$go_build_info"
      diagnostic="command path '$go_path/wrong', expected '$go_path'"
      ;;
    unreadable)
      failed_probe="go-build-info-$go_name"
      diagnostic='fixture could not read build info'
      ;;
    malformed)
      sed -n '/^[[:space:]]*path[[:space:]]/p' "$go_build_info.valid" >>"$go_build_info"
      diagnostic='expected one command path and one module version'
      ;;
  esac
  if FAIL_CHECK="$failed_probe" run_check_fixture "$darwin_chezmoi_data" \
    bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/go-$go_problem.log" 2>&1; then
    log_warn "Environment check accepted Go build info with $go_problem failure"
    pin_failures=$((pin_failures + 1))
  else
    assert_file_contains "$check_root/go-$go_problem.log" "$diagnostic"
    assert_file_contains "$check_root/go-$go_problem.log" "$go_repair"
  fi
done
mv "$go_build_info.valid" "$go_build_info"

optional_uv_spec="$(checker_tool_specs uv | awk '/^fixture-optional==/ { print }')"
optional_uv_tool="$(uv_tool_binary_name "$optional_uv_spec")"
optional_uv_version="${optional_uv_spec#*==}"
printf -v uv_repair 'bash %q --config %q %q %q' \
  "$check_root/bootstrap/scripts/install-uv-tools.sh" "$check_config" "$check_uv_manifest" "$full_stacks"
cp "$check_root/uv-tool-list" "$check_root/uv-tool-list.valid"
awk -v name="$optional_uv_tool" -v version="${optional_uv_version}.1" \
  '$1 == name { $2 = "v" version } { print }' "$check_root/uv-tool-list.valid" >"$check_root/uv-tool-list"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-pin.log" 2>&1; then
  log_warn 'Environment check accepted a wrong uv version for a selected pin'
  pin_failures=$((pin_failures + 1))
else
  assert_file_contains "$check_root/uv-pin.log" "uv tool $optional_uv_tool: installed version '${optional_uv_version}.1', expected '$optional_uv_version'"
  assert_file_contains "$check_root/uv-pin.log" "$uv_repair"
fi
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" 'go node agents' >"$check_root/uv-optional-off.log" 2>&1
assert_file_contains "$check_root/uv-optional-off.log" 'All checks passed.'

write_go_build_info "$go_owned_binary" "$go_path" "${go_version}-wrong" >"$go_build_info"
expect_completed_check_failure "$check_root/go-and-uv-pins.log" '2 failed checks'
assert_file_contains "$check_root/go-and-uv-pins.log" "Go tool $go_name: module version '${go_version}-wrong', expected '$go_version'"
assert_file_contains "$check_root/go-and-uv-pins.log" "uv tool $optional_uv_tool: installed version '${optional_uv_version}.1', expected '$optional_uv_version'"
write_go_build_info "$go_owned_binary" "$go_path" "$go_version" >"$go_build_info"

awk '$1 != "fixture-unpinned"' "$check_root/uv-tool-list.valid" >"$check_root/uv-tool-list"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-not-listed.log" 2>&1; then
  log_warn 'Environment check accepted an unpinned uv executable absent from the inventory'
  pin_failures=$((pin_failures + 1))
else
  assert_file_contains "$check_root/uv-not-listed.log" 'uv tool fixture-unpinned: not listed by uv tool list'
fi
mv "$check_root/uv-tool-list.valid" "$check_root/uv-tool-list"
[[ "$pin_failures" == 0 ]] || fail_test "$pin_failures ecosystem metadata checks unexpectedly passed"
[[ "$(grep -Fxc 'mise which go' "$check_root/global-toolchain.calls")" == 1 ]] \
  || fail_test 'Environment check must resolve the global Go once'
while IFS= read -r tool_spec; do
  command_name="$(go_tool_binary_name "$tool_spec")"
  [[ "$(grep -Fxc "selected-go version -m $check_root/home/go/bin/$command_name" "$check_root/global-toolchain.calls")" == 1 ]] \
    || fail_test "Environment check must read build info for $command_name once"
done < <(checker_tool_specs go)
[[ "$(grep -Fxc 'selected-uv tool list' "$check_root/global-toolchain.calls")" == 1 ]] \
  || fail_test 'Environment check must read the selected uv inventory once'

CHECK_GOFLAGS=-json run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/go-flags.log" 2>&1 \
  || fail_test "Environment check must read Go build info as text: $(cat "$check_root/go-flags.log")"
assert_file_contains "$check_root/go-flags.log" 'All checks passed.'

FAIL_CHECK=uv-tool-list expect_completed_check_failure "$check_root/uv-tool-list.log" '1 failed check'
assert_file_contains "$check_root/uv-tool-list.log" 'could not list installed uv tools (exit 75).'
assert_file_contains "$check_root/uv-tool-list.log" 'fixture uv tool list failed'
FAIL_CHECK=uv-inventory-parser expect_completed_check_failure "$check_root/uv-parser.log" '1 failed check'
assert_file_contains "$check_root/uv-parser.log" 'uv tool fixture-unpinned: could not parse uv tool list.'
assert_file_contains "$check_root/uv-parser.log" 'fixture uv inventory parser failed'

for check_platform in "${hook_platforms[@]}"; do
  check_platform_name="${check_platform%%|*}"
  [[ "$check_platform_name" != unsupported ]] || continue
  : >"$check_root/calls"
  check_log="$check_root/$check_platform_name.log"
  run_check_fixture "${check_platform#*|}" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_log" 2>&1
  assert_file_contains "$check_log" 'All checks passed.'
  assert_file_contains "$check_log" 'Core tools in this environment:'
  assert_file_contains "$check_log" 'smoke-runtime'
  assert_file_not_contains "$check_log" "$plain_next_label Reload your shell"
  assert_file_contains "$check_root/calls" "--config=$check_config"
  assert_file_contains "$check_root/calls" "completion stacks=$full_stacks"
  case "$check_platform_name" in
    macos) assert_file_contains "$check_root/calls" 'brew bundle check'; completion_platform=darwin ;;
    arch) assert_file_contains "$check_root/calls" 'pacman -Q'; completion_platform=linux ;;
    *) assert_file_contains "$check_root/calls" 'dpkg-query -W'; completion_platform=linux ;;
  esac
  assert_file_contains "$check_root/calls" "completions $completion_platform"
  case "$check_platform_name" in
    macos | ubuntu | arch) assert_file_contains "$check_root/calls" 'ghostty +validate-config' ;;
    *) assert_file_not_contains "$check_root/calls" 'ghostty +validate-config' ;;
  esac
done
# The constructed PATH must select installer-owned binaries. Symlinks to the
# same file pass, but distinct same-name executables must fail for both layers.
mkdir -p "$check_root/home/.local/bin"
for tool_manifest_kind in go uv; do
  tool_spec="$(checker_tool_specs "$tool_manifest_kind" | sed -n '1p')"
  command_name="$("${tool_manifest_kind}_tool_binary_name" "$tool_spec")"
  case "$tool_manifest_kind" in
    go) check_owned_bin="$check_root/home/go/bin" ;;
    uv) check_owned_bin="$check_root/uv-bin" ;;
  esac
  shadow_path="$check_root/home/.local/bin/$command_name"
  cp "$check_owned_bin/$command_name" "$shadow_path"
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/shadow.log" 2>&1; then
    fail_test "environment check must reject a shadowed $tool_manifest_kind tool"
  fi
  assert_file_contains "$check_root/shadow.log" "$command_name is shadowed: PATH selects $shadow_path; expected $check_owned_bin/$command_name"
  assert_file_contains "$check_root/shadow.log" "$plain_failed_label Checks failed. (1 failed check)"
  rm "$shadow_path"
  ln -s "$check_owned_bin/$command_name" "$shadow_path"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/alias.log" 2>&1
  assert_file_contains "$check_root/alias.log" 'All checks passed.'
  rm "$shadow_path"
  mv "$check_owned_bin/$command_name" "$check_owned_bin/$command_name.saved"
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/missing-tool.log" 2>&1; then
    fail_test "environment check must reject a missing $tool_manifest_kind tool"
  fi
  assert_file_contains "$check_root/missing-tool.log" "$plain_missing_label $command_name"
  assert_file_contains "$check_root/missing-tool.log" "$plain_failed_label Checks failed. (1 failed check)"
  assert_file_not_contains "$check_root/missing-tool.log" 'is shadowed:'
  mv "$check_owned_bin/$command_name.saved" "$check_owned_bin/$command_name"
done
# A consistent uv environment must still match the Python selected by mise.
uv_check_name="$(uv_tool_binary_name "$(checker_tool_specs uv | sed -n '1p')")"
mkdir -p "$check_root/uv-tools/$uv_check_name/bin"
printf '#!/bin/sh\necho 3.12.9\n' >"$check_root/uv-tools/$uv_check_name/bin/python"
chmod +x "$check_root/uv-tools/$uv_check_name/bin/python"
printf 'version_info = 3.12.9.final.0\n' >"$check_root/uv-tools/$uv_check_name/pyvenv.cfg"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-python.log" 2>&1; then
  fail_test "environment check must reject a uv tool on another Python"
fi
assert_file_contains "$check_root/uv-python.log" 'runs Python 3.12.9 but mise selects Python 3.13.16'
ln -sf "$check_root/python" "$check_root/uv-tools/$uv_check_name/bin/python"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$uv_check_name/pyvenv.cfg"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-python-matched.log" 2>&1
assert_file_contains "$check_root/uv-python-matched.log" 'All checks passed.'
# Re-run the repair hints using a config from outside the checkout and a saved
# choice opposite to the effective choice. The configured source is unusable.
repair_config="$check_root/home/repair inputs.toml"
repair_manifest="$check_root/bootstrap/manifests/ecosystem/uv-tools.txt"
repair_core_spec="$(read_uv_tool_requirements "$repair_manifest" "" | sed -n '1p')"
repair_python_spec="$(
  manifest_entries "$repair_manifest" | awk -F '\t' '
    !found && $2 ~ /^[[:space:]]*python-tools[[:space:]]*$/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
      print $1
      found = 1
    }
  '
)"
[[ -n "$repair_core_spec" && -n "$repair_python_spec" ]] || fail_test 'Repair fixture requires core and Python-tools-owned uv tools'
repair_core_tool="$(uv_tool_binary_name "$repair_core_spec")"
repair_python_tool="$(uv_tool_binary_name "$repair_python_spec")"
for repair_tool in "$repair_python_tool" "$repair_core_tool"; do
  mkdir -p "$check_root/uv-tools/$repair_tool/bin"
  ln -sf "$check_root/python" "$check_root/uv-tools/$repair_tool/bin/python"
  printf 'version_info = 3.12.9.final.0\n' >"$check_root/uv-tools/$repair_tool/pyvenv.cfg"
done
for repair_effective in python-tools ""; do
  if [[ -n "$repair_effective" ]]; then repair_saved=false; else repair_saved=true; fi
  printf 'sourceDir = "%s/wrong-source"\n[data]\ndesktopBaseline = true\n[data.stacks]\ngo = true\nnode = true\npython-tools = %s\nagents = false\n' \
    "$check_root" "$repair_saved" >"$repair_config"
  expect_failure "$check_root/uv-repair.err" run_check_fixture "$darwin_chezmoi_data" \
    bash "$check_root/bootstrap/scripts/check.sh" "$repair_config" "$repair_effective"
  # shellcheck disable=SC2016
  repair_command="$(sed -n 's/.*Run `\(.*\)` to rebuild it[.].*/\1/p' "$check_root/uv-repair.err" | sort -u)"
  [[ -n "$repair_command" ]] || fail_test 'Checker did not print a uv repair command'
  printf -v repair_config_quoted '%q' "$repair_config"
  assert_file_contains "$check_root/uv-repair.err" "--config $repair_config_quoted"
  : >"$check_root/uv-installs"
  run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
  [[ "$(<"$check_root/uv-installs")" == "$(read_uv_tool_requirements "$repair_manifest" "$repair_effective")" ]] \
    || fail_test 'Repair command changed the effective uv selection'
  : >"$check_root/uv-installs"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/install-uv-tools.sh" \
    --config "$repair_config" "$repair_manifest"
  repair_saved_stacks=""
  if [[ "$repair_saved" == true ]]; then repair_saved_stacks=python-tools; fi
  [[ "$(<"$check_root/uv-installs")" == "$(read_uv_tool_requirements "$repair_manifest" "$repair_saved_stacks")" ]] \
    || fail_test 'Standalone uv installer did not use its checkout and selected config'
done
# The disabled optional environments may stay stale while the direct check is clean.
printf '[data]\ndesktopBaseline = true\n[data.stacks]\ngo = true\nnode = true\npython-tools = false\nagents = false\n' >"$repair_config"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$repair_core_tool/pyvenv.cfg"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$repair_config" \
  >"$check_root/python-off-direct.log" 2>&1
assert_file_contains "$check_root/python-off-direct.log" 'All checks passed.'
assert_file_not_contains "$check_root/python-off-direct.log" "uv tool $repair_python_tool:"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$repair_python_tool/pyvenv.cfg"

# The uv checks share one manifest read. A failed open must be reported
# as a check failure, with neither the executable nor environment check run.
if [[ "$(id -u)" != 0 ]]; then
  : >"$check_root/calls"
  chmod 000 "$repair_manifest"
  unreadable_check_status=0
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/unreadable-uv.log" 2>&1 || unreadable_check_status=$?
  chmod 600 "$repair_manifest"
  [[ "$unreadable_check_status" != 0 ]] || fail_test 'Checker accepted an unreadable uv manifest'
  assert_file_contains "$check_root/unreadable-uv.log" "could not read uv tool manifest: $repair_manifest"
  assert_file_contains "$check_root/unreadable-uv.log" "$plain_failed_label Checks failed. (1 failed check)"
  assert_file_not_contains "$check_root/unreadable-uv.log" "[ok] $uv_check_name"
  if grep -Eq '^(selected-uv|PATH uv) tool dir( --bin)?$' "$check_root/calls"; then
    fail_test 'An unreadable manifest reached a uv directory probe'
  fi
fi

# Missing initialization must fail with a direct instruction, before the
# baseline checks. Cover normal config discovery and an explicit config path.
mv "$check_config" "$check_config.saved"
assert_direct_check_config_failure() {
  local case_name="$1" diagnostic="$2" mode="" error_file=""
  local config_args=()
  for mode in default explicit; do
    config_args=()
    if [[ "$mode" == explicit ]]; then
      config_args=("$check_config")
    fi
    error_file="$check_root/$case_name-$mode.err"
    expect_failure "$error_file" run_check_fixture "$darwin_chezmoi_data" \
      bash "$check_root/bootstrap/scripts/check.sh" ${config_args[@]+"${config_args[@]}"}
    assert_file_contains "$error_file" "Run 'chezmoi init' first."
    [[ -z "$diagnostic" ]] || assert_file_contains "$error_file" "$diagnostic"
    assert_file_not_contains "$error_file" 'Bootstrap step failed (exit'
    assert_file_not_contains "$error_file" 'map has no entry'
    assert_file_not_contains "$error_file" "$plain_failed_label Checks failed."
  done
}

assert_direct_check_config_failure missing ""
printf '[data]\n' >"$check_config"
assert_direct_check_config_failure uninitialized ""
sed '/^desktopBaseline =/d' "$check_config.saved" >"$check_config"
assert_direct_check_config_failure missing-desktop desktopBaseline
for stack_key in $full_stacks; do
  sed "/^$stack_key =/d" "$check_config.saved" >"$check_config"
  assert_direct_check_config_failure "missing-$stack_key" "stacks.$stack_key"
  sed "s/^$stack_key =.*/$stack_key = \"false\"/" "$check_config.saved" >"$check_config"
  assert_direct_check_config_failure "invalid-$stack_key" "stacks.$stack_key"
done
mv "$check_config.saved" "$check_config"

# A shell without user-local binaries on PATH must still find chezmoi after
# shared PATH setup. An explicitly selected binary must also supply its version.
mkdir -p "$check_root/home/.local/bin"
rm "$check_stub_bin/chezmoi"
ln -s "$check_stub_bin/check-tool" "$check_root/home/.local/bin/chezmoi"
CHECK_CHEZMOI_EXECUTABLE="" run_check_fixture "$darwin_chezmoi_data" \
  bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/path.log" 2>&1
assert_file_contains "$check_root/path.log" 'All checks passed.'
rm "$check_root/home/.local/bin/chezmoi"
ln -s "$check_stub_bin/check-tool" "$check_root/selected-chezmoi"
: >"$check_root/calls"
CHECK_CHEZMOI_EXECUTABLE="$check_root/selected-chezmoi" run_check_fixture "$darwin_chezmoi_data" \
  bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/selected.log" 2>&1
assert_file_contains "$check_root/selected.log" 'All checks passed.'
assert_file_contains "$check_root/calls" 'selected-chezmoi --version'
ln -s check-tool "$check_stub_bin/chezmoi"

# A persisted opt-out suppresses desktop checks even on a supported platform.
printf '[data]\ndesktopBaseline = false\n[data.stacks]\ngo = true\nnode = true\npython-tools = true\nagents = true\n' >"$check_config"
: >"$check_root/calls"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/opt-out.log" 2>&1
assert_file_contains "$check_root/opt-out.log" 'All checks passed.'
assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
printf '[data]\ndesktopBaseline = true\n[data.stacks]\ngo = true\nnode = true\npython-tools = true\nagents = true\n' >"$check_config"
for failed_check in mise ghostty python uv go; do
  : >"$check_root/calls"
  if FAIL_CHECK="$failed_check" run_check_fixture "$darwin_chezmoi_data" \
    bash "$check_root/bootstrap/scripts/check.sh" "$check_config" \
    >"$check_root/failure.out" 2>"$check_root/failure.err"; then
    fail_test "environment check must fail when $failed_check fails"
  fi
  assert_file_contains "$check_root/failure.err" "$plain_failed_label Checks failed."
  assert_file_contains "$check_root/failure.err" 'What to try next:'
  assert_file_not_contains "$check_root/failure.out" 'All checks passed.'
  if [[ "$failed_check" == mise ]]; then
    warning_label="$(output_label stderr warn)"
    awk -v header="  $warning_label mise could not inspect the configured toolchain" '
      $0 == "    second diagnostic line" && last == "    fixture mise failure" && previous == header { found = 1 }
      { previous = last; last = $0 }
      END { exit !found }
    ' "$check_root/failure.err" || fail_test "mise probe details must follow their stderr header"
  elif [[ "$failed_check" == uv ]]; then
    assert_file_contains "$check_root/failure.err" 'could not resolve the mise-selected uv'
    assert_file_contains "$check_root/calls" 'completions darwin'
    assert_file_not_contains "$check_root/calls" 'PATH uv'
    assert_file_not_contains "$check_root/calls" 'selected-uv tool'
  fi
done
expect_failure "$check_root/usage.err" bash "$script_dir/check.sh" extra extra extra extra
assert_file_contains "$check_root/usage.err" "$plain_error_label"
for invalid_desktop_choice in bogus ''; do
  desktop_arg_status=0
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" '' "$invalid_desktop_choice" >/dev/null 2>"$check_root/desktop-arg.err" || desktop_arg_status=$?
  [[ "$desktop_arg_status" -eq 2 ]] || fail_test "Invalid desktop choice '$invalid_desktop_choice' must exit 2"
  assert_file_contains "$check_root/desktop-arg.err" 'Invalid desktop baseline choice:'
done
# Render the hook with explicit selections, independently of the saved config.
render_check_fixture_hook() {
  chezmoi --source="$repo_root" \
    --override-data "{\"desktopBaseline\":${2:-true},\"stacks\":$1,\"chezmoi\":{\"os\":\"darwin\",\"sourceDir\":\"$check_root\",\"configFile\":\"$check_config\"}}" \
    execute-template --file "$repo_root/.chezmoiscripts/run_after_60-check.sh.tmpl" \
    >"$check_root/hook.sh"
}
for saved_desktop in true false; do
  effective_desktop=true
  if [[ "$saved_desktop" == true ]]; then effective_desktop=false; fi
  sed "s/^desktopBaseline = .*/desktopBaseline = $saved_desktop/" "$check_config" >"$check_config.tmp"
  mv "$check_config.tmp" "$check_config"
  render_check_fixture_hook '{"go":true,"node":true,"python-tools":true,"agents":true}' "$effective_desktop"
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/desktop-hook.log" 2>&1
  assert_file_contains "$check_root/desktop-hook.log" 'All checks passed.'
  if [[ "$effective_desktop" == true ]]; then
    assert_file_contains "$check_root/calls" 'ghostty +validate-config'
  else
    assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
  fi
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/desktop-standalone.log" 2>&1
  assert_file_contains "$check_root/desktop-standalone.log" 'All checks passed.'
  if [[ "$saved_desktop" == true ]]; then
    assert_file_contains "$check_root/calls" 'ghostty +validate-config'
  else
    assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
  fi
done
sed 's/^desktopBaseline = .*/desktopBaseline = true/' "$check_config" >"$check_config.tmp"
mv "$check_config.tmp" "$check_config"
render_check_fixture_hook '{"go":true,"node":true,"python-tools":true,"agents":true}'
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/hook.log" 2>&1
assert_file_contains "$check_root/hook.log" 'All checks passed.'
assert_file_contains "$check_root/hook.log" "$plain_next_label Reload your shell"

assert_file_contains "$check_root/hook.log" 'fixture agent version'
mv "$check_stub_bin/fixture-agent" "$check_root/fixture-agent"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$check_config" \
  >"$check_root/agent-missing.err" 2>&1; then
  fail_test 'direct check accepted a missing agent'
fi
assert_file_contains "$check_root/agent-missing.err" "$check_root/bootstrap/scripts/install-agent-clis.sh $check_agent_manifest"
mv "$check_root/fixture-agent" "$check_stub_bin/fixture-agent"
mkdir -p "$check_root/.chezmoiscripts"
cp "$check_root/hook.sh" "$check_root/.chezmoiscripts/run_after_check.sh"
if FAIL_CHECK=agent run_check_fixture "$darwin_chezmoi_data" "$(command -v chezmoi)" \
  --source="$check_root" --config="$check_config" --destination="$check_root/home" \
  --persistent-state="$check_root/agent-check.boltdb" apply --include=scripts >"$check_root/agent-broken.log" 2>&1; then
  fail_test 'apply accepted an agent with a failing --version'
fi
rm "$check_root/.chezmoiscripts/run_after_check.sh"
assert_file_contains "$check_root/agent-broken.log" "$check_stub_bin/fixture-agent --version' failed with exit 29"
mv "$check_agent_manifest" "$check_agent_manifest.saved"

# Leave the Go choice on in the saved config and remove its commands from PATH.
# The explicitly empty selection must win. A direct check also supports opt-out.
mv "$check_root/home/go/bin" "$check_root/home/go/old-bin"
render_check_fixture_hook '{"go":false,"node":false,"python-tools":false,"agents":false}'
: >"$check_root/calls"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/all-off-hook.log" 2>&1
assert_file_contains "$check_root/all-off-hook.log" 'All checks passed.'
grep -Fxq 'completion stacks=' "$check_root/calls" || fail_test 'Hook lost the explicit empty selection'
assert_file_not_contains "$check_root/calls" 'mise which go'
assert_file_not_contains "$check_root/calls" 'selected-go version'

printf '[data]\ndesktopBaseline = true\n[data.stacks]\ngo = false\nnode = false\npython-tools = false\nagents = false\n' >"$check_config"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/all-off-direct.log" 2>&1
assert_file_contains "$check_root/all-off-direct.log" 'All checks passed.'
[[ ! -e "$check_root/home/go/bin" ]] || fail_test "Go-off environment checks created GOBIN"
if FAIL_CHECK=overlay-go run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/overlay-go.log" 2>&1; then
  fail_test 'environment check accepted a missing overlay-selected Go'
fi
assert_file_contains "$check_root/overlay-go.log" "$plain_missing_label go overlay-version"
mv "$check_agent_manifest.saved" "$check_agent_manifest"
mv "$check_root/home/go/old-bin" "$check_root/home/go/bin"
printf '[data]\ndesktopBaseline = true\n[data.stacks]\ngo = true\nnode = true\npython-tools = true\nagents = true\n' >"$check_config"

if FAIL_CHECK=mise run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" \
  >"$check_root/hook-failure.log" 2>&1; then
  fail_test "hook must propagate a failed environment check"
fi
assert_file_not_contains "$check_root/hook-failure.log" "$plain_next_label Reload your shell"

smoke_phase "Testing the Homebrew installer with a stubbed brew..."
brew_fixture="$tmp_dir/brew-installer"
mkdir -p "$brew_fixture/bin"
cat >"$brew_fixture/bin/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$BREW_CALLS"
case "$1" in
  shellenv) printf 'export BREW_FIXTURE_ENV=loaded\n' ;;
  bundle)
    [[ "$BREW_FIXTURE_ENV" == loaded && "$2" == install && -f "${3#--file=}" ]] || exit 1
    [[ "${FAIL_BREW:-0}" != 1 ]]
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$brew_fixture/bin/brew"
for brewfile in "$repo_root/bootstrap/manifests/system/Brewfile" "$repo_root/bootstrap/manifests/desktop/Brewfile"; do
  env -i PATH="$brew_fixture/bin:/usr/bin:/bin" HOME="$brew_fixture" \
    XDG_CONFIG_HOME="$brew_fixture/.config" BREW_CALLS="$brew_fixture/calls" \
    bash "$script_dir/install-brew-packages.sh" "$brewfile" >"$brew_fixture/install.log"
  assert_file_contains "$brew_fixture/calls" "bundle install --file=$brewfile"
done
expect_failure "$brew_fixture/failure.err" env -i \
  PATH="$brew_fixture/bin:/usr/bin:/bin" HOME="$brew_fixture" XDG_CONFIG_HOME="$brew_fixture/.config" \
  BREW_CALLS="$brew_fixture/calls" FAIL_BREW=1 \
  bash "$script_dir/install-brew-packages.sh" "$repo_root/bootstrap/manifests/system/Brewfile"

smoke_phase "Testing the desktop font installer with a local archive..."
require_command zip
require_command unzip
font_fixture="$tmp_dir/font-installer"
mkdir -p "$font_fixture/bin" "$font_fixture/archive"
# Synthetic TTF payloads carry their manifest-derived face names. Fontconfig is
# stubbed; archive extraction, SHA-256 verification, and directory swaps are real.
for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
  printf '%s\n' "$font_face" >"$font_fixture/archive/$font_face.ttf"
done
(cd "$font_fixture/archive" && zip -q "$font_fixture/fonts.zip" ./*.ttf)
# macOS can provide shasum instead of the GNU SHA-256 command.
if command -v sha256sum >/dev/null 2>&1 && \
  sha256sum "$font_fixture/fonts.zip" | sha256sum --check --status >/dev/null 2>&1; then
  ln -s "$(command -v sha256sum)" "$font_fixture/bin/sha256sum"
else
  require_command shasum
  printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' >"$font_fixture/bin/sha256sum"
  chmod +x "$font_fixture/bin/sha256sum"
fi
font_archive_sha="$("$font_fixture/bin/sha256sum" "$font_fixture/fonts.zip" | awk '{print $1}')"
sed "s/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=$font_archive_sha/" \
  "$desktop_font_manifest" >"$font_fixture/manifest.env"
cat >"$font_fixture/bin/font-tool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
  curl)
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == --output ]]; then
        cp "$FONT_ARCHIVE" "$2"
        exit 0
      fi
      shift
    done
    exit 1
    ;;
  fc-scan) cat "${@: -1}" ;;
  fc-cache) [[ "${FAIL_FONT_CACHE:-0}" != 1 ]] ;;
  fc-list)
    for font_file in "$FONT_INSTALL_DIR"/*.ttf; do
      [[ -f "$font_file" ]] || continue
      cat "$font_file"
    done
    ;;
esac
EOF
chmod +x "$font_fixture/bin/font-tool"
for fixture_command in curl fc-scan fc-cache fc-list; do
  ln -s font-tool "$font_fixture/bin/$fixture_command"
done
font_data="$font_fixture/data"
font_install_dir="$(XDG_DATA_HOME="$font_data" maple_mono_font_dir)"
font_marker="$(XDG_DATA_HOME="$font_data" maple_mono_font_marker)"
run_font_installer() {
  env -i PATH="$font_fixture/bin:$PATH" HOME="$font_fixture/home" \
    XDG_CONFIG_HOME="$font_fixture/home/.config" XDG_DATA_HOME="$font_data" XDG_CACHE_HOME="$font_fixture/cache" \
    FONT_ARCHIVE="$font_fixture/fonts.zip" FONT_INSTALL_DIR="$font_install_dir" \
    FAIL_FONT_CACHE="${FAIL_FONT_CACHE:-0}" \
    bash "$script_dir/install-maple-mono-font.sh" "$1"
}
run_font_installer "$font_fixture/manifest.env" >"$font_fixture/install.log" 2>&1
assert_file_contains "$font_fixture/install.log" "$plain_ok_label $MAPLE_MONO_FAMILY $MAPLE_MONO_VERSION installed."
assert_file_contains "$font_marker" "version=$MAPLE_MONO_VERSION sha256=$font_archive_sha"
for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
  cmp -s "$font_fixture/archive/$font_face.ttf" "$font_install_dir/$font_face.ttf" \
    || fail_test "font installer did not install declared face $font_face"
done
cp -R "$font_install_dir" "$font_fixture/previous"
# A stale managed marker forces an update. Neither a checksum mismatch nor a
# failed post-swap Fontconfig refresh may damage the previous installation.
printf 'previous installation\n' >"$font_marker"
cp "$font_marker" "$font_fixture/previous/$(basename "$font_marker")"
bad_font_sha="$(printf 'invalid archive checksum\n' | "$font_fixture/bin/sha256sum" | awk '{print $1}')"
sed "s/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=$bad_font_sha/" \
  "$desktop_font_manifest" >"$font_fixture/mismatch.env"
expect_failure "$font_fixture/mismatch.err" run_font_installer "$font_fixture/mismatch.env"
assert_file_contains "$font_fixture/mismatch.err" 'checksum verification failed'
diff -r "$font_fixture/previous" "$font_install_dir" \
  || fail_test "checksum mismatch changed the existing font installation"
[[ ! -e "$font_fixture/cache/oh-my-devenv/downloads/$MAPLE_MONO_ARCHIVE" ]] \
  || fail_test "checksum mismatch left a corrupt cached archive"
expect_failure "$font_fixture/cache-failure.err" env -i \
  PATH="$font_fixture/bin:$PATH" HOME="$font_fixture/home" XDG_CONFIG_HOME="$font_fixture/home/.config" \
  XDG_DATA_HOME="$font_data" XDG_CACHE_HOME="$font_fixture/cache" \
  FONT_ARCHIVE="$font_fixture/fonts.zip" FONT_INSTALL_DIR="$font_install_dir" FAIL_FONT_CACHE=1 \
  bash "$script_dir/install-maple-mono-font.sh" "$font_fixture/manifest.env"
diff -r "$font_fixture/previous" "$font_install_dir" \
  || fail_test "failed Fontconfig refresh did not restore the previous installation"

smoke_phase "Verifying the main source deploys only dotfiles..."
# Repository documentation and metadata are not targets:
# every path the main source manages is a dot-path directly under HOME.
managed_listing="$(chezmoi managed --source="$repo_root" --override-data-file "$tmp_data_file" --path-style=absolute)"
while IFS= read -r managed_path; do
  [[ "$managed_path" == "$HOME/."* ]] \
    || fail_test "main chezmoi source deploys a non-dotfile target: $managed_path"
done <<<"$managed_listing"

smoke_phase "Checking the local overlay inventory..."
overlay_manifest="$repo_root/bootstrap/manifests/local-overlays.tsv"
overlay_examples_dir="$repo_root/docs/local-overlay-examples"

if ! local_overlay_load "$overlay_manifest"; then
  fail_test "local overlay inventory validation failed"
fi

if local_overlay_inventory "$tmp_dir/missing-local-overlays.tsv" >/dev/null 2>&1; then
  fail_test "missing local overlay inventory must fail validation"
fi
invalid_overlay_manifest="$tmp_dir/invalid-local-overlays.tsv"
printf '%s\n' $'broken\tbroken.example\t$HOME/.broken\tinvalid' >"$invalid_overlay_manifest"
if local_overlay_inventory "$invalid_overlay_manifest" >/dev/null 2>&1; then
  fail_test "invalid local overlay inventory must fail validation"
fi

duplicate_overlay_manifest="$tmp_dir/duplicate-local-overlays.tsv"
duplicate_overlay_errors="$tmp_dir/duplicate-local-overlays.err"
printf '%s\n' \
  $'first\tfirst.example\t$HOME/.first\texact' \
  $'second\tfirst.example\t$HOME/.second\texact' \
  $'third\tthird.example\t$HOME/.second\texact' \
  >"$duplicate_overlay_manifest"
if local_overlay_inventory "$duplicate_overlay_manifest" >/dev/null 2>"$duplicate_overlay_errors"; then
  fail_test "duplicate local overlay inventory must fail validation"
fi
assert_file_contains "$duplicate_overlay_errors" "duplicate local overlay example"
assert_file_contains "$duplicate_overlay_errors" "duplicate local overlay location"

(
  overlay_fixture="$tmp_dir/overlay-path-fixture"
  mkdir -p "$overlay_fixture"/{scripts,manifests}
  cp "$script_dir/local-overlays.sh" "$overlay_fixture/scripts/"
  printf '%s\n' \
    $'fixture_exact\tfixture-exact.example\t$XDG_CONFIG_HOME/fixture.env\texact' \
    $'fixture_glob\tfixture-glob.example\t$HOME/fixture/*.conf\tglob' \
    >"$overlay_fixture/manifests/local-overlays.tsv"
  # The resolver locates the synthetic manifest relative to the copied script.
  # shellcheck source=/dev/null
  source "$overlay_fixture/scripts/local-overlays.sh"

  trailing_xdg="$tmp_dir/xdg[smoke]/"
  exact_overlay="${trailing_xdg%/}/fixture.env"
  resolved_overlay="$(XDG_CONFIG_HOME="$trailing_xdg" local_overlay_expand "$(local_overlay_location fixture_exact)" exact)"
  [[ "$resolved_overlay" == "$exact_overlay" ]] \
    || fail_test 'overlay resolution did not normalize a trailing XDG_CONFIG_HOME slash'
  XDG_CONFIG_HOME="$trailing_xdg" local_overlay_matches_path "$exact_overlay" \
    || fail_test 'overlay matching failed with a trailing XDG_CONFIG_HOME slash'

  special_home="$tmp_dir/home[smoke]/"
  glob_overlay="${special_home%/}/fixture/smoke.conf"
  mkdir -p "$(dirname "$glob_overlay")"
  touch "$glob_overlay"
  HOME="$special_home" local_overlay_matches_path "$glob_overlay" \
    || fail_test 'overlay matching treated HOME metacharacters as a glob'
  existing_overlays="$(HOME="$special_home" local_overlay_existing_paths)"
  grep -Fxq "$glob_overlay" <<<"$existing_overlays" \
    || fail_test 'overlay discovery treated HOME metacharacters as a glob'
)

# Every inventory row names an existing example, and every example is
# protected by exactly one inventory row.
while IFS=$'\t' read -r -a overlay_fields; do
  if [[ ! -f "$overlay_examples_dir/${overlay_fields[1]}" ]]; then
    fail_test "overlay inventory example is missing: ${overlay_fields[1]}"
  fi
done < <(local_overlay_inventory "$overlay_manifest")

for overlay_example_path in "$overlay_examples_dir"/*.example; do
  overlay_example="$(basename "$overlay_example_path")"
  overlay_example_count="$(awk -F '\t' -v example="$overlay_example" '$0 !~ /^#/ && $2 == example { count++ } END { print count + 0 }' "$overlay_manifest")"
  if [[ "$overlay_example_count" != "1" ]]; then
    fail_test "overlay example must appear exactly once in inventory: $overlay_example"
  fi
done

git_config_example="$overlay_examples_dir/git-config.example"
git config --file "$git_config_example" --list >/dev/null

smoke_phase "Applying main-source configuration under temporary homes..."
config_test_home="$tmp_dir/main-config-home"
desktop_config="$tmp_dir/desktop-chezmoi.toml"
cat >"$desktop_config" <<'EOF'
[data]
name = "Config Smoke"
email = "config@example.com"
desktopBaseline = true
[data.stacks]
go = true
node = true
python-tools = true
agents = true
EOF
desktop_chezmoi() {
  local destination="$1"
  local override_data="$2"
  shift 2

  chezmoi --config="$desktop_config" --persistent-state="$destination.boltdb" \
    --source="$repo_root" --destination="$destination" \
    --override-data="$override_data" "$@"
}
mkdir -p "$config_test_home"
config_enabled="$(desktop_override_data "$supported_linux_chezmoi_data")"
config_managed_listing="$(desktop_chezmoi "$config_test_home" "$config_enabled" \
  managed --include=files,symlinks --path-style=absolute --format= "$config_test_home/.config")"
[[ -n "$config_managed_listing" ]] || fail_test "main source manages no config files"
while IFS= read -r config_target; do
  [[ "$config_target" == "$config_test_home/.config/"* ]] \
    || fail_test "config target escaped the main destination: $config_target"
done <<<"$config_managed_listing"
# Seed every overlay slot in the config root and prove that main apply preserves it.
config_overlay_listing="$(while IFS=$'\t' read -r -a overlay_fields; do
  # shellcheck disable=SC2016
  [[ "${overlay_fields[2]}" == '$XDG_CONFIG_HOME/'* ]] || continue
  overlay_target="$(HOME="$config_test_home" XDG_CONFIG_HOME="$config_test_home/.config" \
    local_overlay_expand "${overlay_fields[2]}" exact)"
  [[ "${overlay_fields[3]}" != glob ]] || overlay_target="${overlay_target/\*/smoke}"
  if grep -Fxq "$overlay_target" <<<"$config_managed_listing"; then
    fail_test "main source manages local overlay ${overlay_fields[0]}"
  fi
  mkdir -p "$(dirname "$overlay_target")"
  printf '# keep local overlay\n' >"$overlay_target"
  printf '%s\n' "$overlay_target"
done < <(local_overlay_inventory "$overlay_manifest"))"
desktop_chezmoi "$config_test_home" "$config_enabled" apply --exclude=scripts "$config_test_home/.config"
file_mode() {
  if [[ "$(uname -s)" == Darwin ]]; then
    stat -f '%Lp' "$1"
  else
    stat -c '%a' "$1"
  fi
}
[[ "$(file_mode "$config_test_home/.config")" == 755 ]] || fail_test "main config root must be 0755"
while IFS= read -r config_target; do
  [[ "$(file_mode "$config_target")" == 644 ]] || fail_test "config file permissions changed: $config_target"
done <<<"$config_managed_listing"
while IFS= read -r overlay_target; do
  [[ "$(cat "$overlay_target")" == '# keep local overlay' ]] || fail_test "main apply changed $overlay_target"
done <<<"$config_overlay_listing"
config_status="$(desktop_chezmoi "$config_test_home" "$config_enabled" status --exclude=scripts "$config_test_home/.config")"
[[ -z "$config_status" ]] || fail_test "main config source is dirty after apply: $config_status"

# Derive desktop targets by comparing enabled and disabled renders. Check
# removal both on opt-out and when a formerly supported machine is unsupported.
desktop_platform_cases=(
  "macos|true|$darwin_chezmoi_data"
  "ubuntu|true|$supported_linux_chezmoi_data"
  'arch|true|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'
  "wsl|false|$wsl_chezmoi_data"
  "unsupported|false|$unsupported_chezmoi_data"
)
for desktop_case in "${desktop_platform_cases[@]}"; do
  IFS='|' read -r desktop_name desktop_supported desktop_platform_data <<<"$desktop_case"
  desktop_home="$tmp_dir/desktop-$desktop_name-home"
  mkdir -p "$desktop_home"
  desktop_enabled="$(desktop_override_data "$desktop_platform_data")"
  desktop_disabled="${desktop_enabled/\"desktopBaseline\":true/\"desktopBaseline\":false}"
  desktop_targets=()
  while IFS= read -r desktop_target; do
    [[ -n "$(desktop_chezmoi "$desktop_home" "$desktop_enabled" cat "$desktop_target")" ]] || continue
    [[ -z "$(desktop_chezmoi "$desktop_home" "$desktop_disabled" cat "$desktop_target")" ]] || continue
    desktop_targets+=("$desktop_target")
  done < <(desktop_chezmoi "$desktop_home" "$desktop_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  if [[ "$desktop_supported" == true && ${#desktop_targets[@]} -eq 0 ]]; then
    fail_test "desktop baseline renders no targets on supported platform $desktop_name"
  fi
  if [[ "$desktop_supported" != true && ${#desktop_targets[@]} -ne 0 ]]; then
    fail_test "desktop baseline renders targets on unsupported platform $desktop_name: ${desktop_targets[*]}"
  fi
  # First populate every desktop target using the supported Ubuntu render.
  desktop_chezmoi "$desktop_home" "$config_enabled" apply --exclude=scripts "$desktop_home/.config"
  desktop_chezmoi "$desktop_home" "$desktop_enabled" apply --exclude=scripts "$desktop_home/.config"
  while IFS= read -r desktop_target; do
    if [[ -n "$(desktop_chezmoi "$desktop_home" "$desktop_enabled" cat "$desktop_target")" ]]; then
      [[ -s "$desktop_target" ]] || fail_test "main apply did not write $desktop_target"
    else
      [[ ! -e "$desktop_target" ]] || fail_test "inactive desktop config was not removed: $desktop_target"
    fi
  done < <(desktop_chezmoi "$desktop_home" "$desktop_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  for desktop_target in ${desktop_targets[@]+"${desktop_targets[@]}"}; do
    [[ -s "$desktop_target" ]] || fail_test "enabling the desktop baseline did not write $desktop_target"
  done
  desktop_chezmoi "$desktop_home" "$desktop_disabled" apply --exclude=scripts "$desktop_home/.config"
  # Ubuntu's desktop targets must now all be absent on every platform.
  while IFS= read -r desktop_target; do
    [[ -n "$(desktop_chezmoi "$desktop_home" "$config_enabled" cat "$desktop_target")" ]] || continue
    [[ -z "$(desktop_chezmoi "$desktop_home" "${config_enabled/\"desktopBaseline\":true/\"desktopBaseline\":false}" cat "$desktop_target")" ]] || continue
    [[ ! -e "$desktop_target" ]] || fail_test "opt-out or unsupported platform left $desktop_target in place"
  done < <(desktop_chezmoi "$desktop_home" "$config_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  printf '%s\n' ${desktop_targets[@]+"${desktop_targets[@]}"} >"$tmp_dir/desktop-$desktop_name-targets"
done
if [[ "$(wc -l <"$tmp_dir/desktop-ubuntu-targets")" -le "$(wc -l <"$tmp_dir/desktop-macos-targets")" ]]; then
  fail_test "Ubuntu desktop targets must include the Fontconfig workaround beyond the macOS set"
fi

# Hook 10 must back up main-source config files before they are overwritten.
backup_home="$tmp_dir/first-backup-home"
backup_config="$tmp_dir/first-backup.toml"
mkdir -p "$backup_home" "$tmp_dir/backup-bin"
cat >"$backup_config" <<'EOF'
[data]
name = "Backup Smoke"
email = "backup@example.com"
desktopBaseline = true
[data.stacks]
go = true
node = true
python-tools = true
agents = true
EOF
for backup_command in git curl brew; do
  printf '#!/bin/sh\nexit 0\n' >"$tmp_dir/backup-bin/$backup_command"
  chmod +x "$tmp_dir/backup-bin/$backup_command"
done
backup_listing="$(HOME="$backup_home" XDG_CONFIG_HOME="$backup_home/.config" \
  chezmoi --config="$backup_config" --source="$repo_root" managed \
  --include=files --path-style=absolute --format= "$backup_home/.config")"
while IFS= read -r backup_target; do
  backup_expected="$tmp_dir/backup-expected/${backup_target#"$backup_home/"}"
  mkdir -p "$(dirname "$backup_target")" "$(dirname "$backup_expected")"
  printf '# pre-existing config: %s\n' "${backup_target#"$backup_home/"}" >"$backup_expected"
  cp "$backup_expected" "$backup_target"
done <<<"$backup_listing"
HOME="$backup_home" XDG_CONFIG_HOME="$backup_home/.config" \
  chezmoi --config="$backup_config" --source="$repo_root" execute-template \
  --file "$repo_root/.chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" >"$tmp_dir/backup-hook.sh"
env -i HOME="$backup_home" PATH="$tmp_dir/backup-bin:$PATH" \
  XDG_CONFIG_HOME="$backup_home/.config" XDG_STATE_HOME="$backup_home/.local/state" \
  bash "$tmp_dir/backup-hook.sh" >"$tmp_dir/backup-hook.log"
while IFS= read -r backup_target; do
  backup_copy="$(find "$backup_home/.local/state" -type f -path "*$backup_target")"
  [[ -n "$backup_copy" ]] || fail_test "hook 10 did not back up $backup_target"
  backup_expected="$tmp_dir/backup-expected/${backup_target#"$backup_home/"}"
  cmp -s "$backup_expected" "$backup_copy" || fail_test "hook 10 changed the backup of $backup_target"
  cmp -s "$backup_expected" "$backup_target" || fail_test "hook 10 changed the original $backup_target"
done <<<"$backup_listing"

smoke_phase "Testing uninstall previews, backups, deletion, and state reset..."
uninstall_home="$tmp_dir/uninstall-home"
uninstall_config_home="$uninstall_home/.config"
uninstall_data_home="$tmp_dir/uninstall-data"
uninstall_state_home="$tmp_dir/uninstall-state"
mkdir -p "$uninstall_home" "$uninstall_config_home/chezmoi" "$uninstall_state_home"
cat >"$uninstall_config_home/chezmoi/chezmoi.toml" <<EOF
persistentState = "$uninstall_state_home/main.boltdb"
[data]
name = "Uninstall Smoke"
email = "uninstall@example.com"
desktopBaseline = false
[data.stacks]
go = false
node = true
python-tools = true
agents = true
EOF

# Every command, including every --confirm invocation, uses explicit fixture
# roots. Resolve symlinks before checking HOME so an alias cannot pass the guard.
with_uninstall_fixture() (
  export HOME="$uninstall_home"
  export XDG_CONFIG_HOME="$uninstall_config_home"
  export XDG_DATA_HOME="$uninstall_data_home"
  export XDG_STATE_HOME="$uninstall_state_home"
  export XDG_CACHE_HOME="$tmp_dir/uninstall-cache"
  fixture_home="$(cd "$HOME" && pwd -P)"
  fixture_root="$(cd "$tmp_dir" && pwd -P)"
  if [[ "$fixture_home" == "$real_home" || "$fixture_home" != "$fixture_root/"* ]]; then
    fail_test "refusing uninstall test outside a temporary HOME: $fixture_home"
  fi
  "$@"
)

case "$(uname -s)" in
  Darwin) uninstall_completion_platform=darwin ;;
  *) uninstall_completion_platform=linux ;;
esac
with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  install "$uninstall_completion_platform" "$completion_manifest" >/dev/null
uninstall_unowned_completion="$(with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  list "$uninstall_completion_platform" "$completion_manifest" | sed -n '1p')"
[[ -n "$uninstall_unowned_completion" ]] || fail_test "uninstall fixture generated no completions"
printf '# user completion at a current manifest target\n' >"$uninstall_unowned_completion"
# Reuse generated bytes so the installer remains the authority for ownership.
uninstall_obsolete_completion="$uninstall_data_home/zsh/site-functions/_smoke-obsolete"
cp "$reconcile_zsh_dir/_uv" "$uninstall_obsolete_completion"
uninstall_linked_completion="$uninstall_data_home/zsh/site-functions/_smoke-linked"
ln -s "$uninstall_obsolete_completion" "$uninstall_linked_completion"
uninstall_owned_completions="$(with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  list "$uninstall_completion_platform" "$completion_manifest")"
uninstall_replaced_completion="$uninstall_data_home/zsh/site-functions/_smoke-replaced"
cp "$reconcile_zsh_dir/_uv" "$uninstall_replaced_completion"

# Create ordinary and dangling-link fixtures from the real managed inventory.
uninstall_main_listing="$(with_uninstall_fixture chezmoi --source="$repo_root" managed \
  --include=files,symlinks --path-style=absolute --format=)"
while IFS= read -r uninstall_target; do
  [[ "$uninstall_target" == "$uninstall_home/"* ]] \
    || fail_test "uninstall fixture manages a path outside temporary HOME: $uninstall_target"
done <<<"$uninstall_main_listing"
uninstall_main_file="$(sed '/\/.config\//d' <<<"$uninstall_main_listing" | sed -n '1p')"
uninstall_dangling_link="$(sed '/\/.config\//d' <<<"$uninstall_main_listing" | sed -n '2p')"
[[ -n "$uninstall_main_file" && -n "$uninstall_dangling_link" ]] \
  || fail_test "uninstall test needs two managed fixture paths"
mkdir -p "$(dirname "$uninstall_main_file")" "$(dirname "$uninstall_dangling_link")"
printf 'managed fixture\n' >"$uninstall_main_file"
cp "$uninstall_main_file" "$tmp_dir/uninstall-file.expected"
ln -s "$uninstall_home/missing-link-target" "$uninstall_dangling_link"
with_uninstall_fixture chezmoi --source="$repo_root" apply --exclude=scripts "$uninstall_config_home" >/dev/null
# Inactive templates still own removal of their previous targets. Seed those
# files as well so uninstall covers every moved template on every host.
while IFS= read -r uninstall_target; do
  [[ "$uninstall_target" == "$uninstall_config_home/"* ]] || continue
  if [[ ! -f "$uninstall_target" ]]; then
    mkdir -p "$(dirname "$uninstall_target")"
    printf '# previously deployed config\n' >"$uninstall_target"
  fi
done <<<"$uninstall_main_listing"
uninstall_config_listing="$(while IFS= read -r uninstall_target; do
  if [[ "$uninstall_target" == "$uninstall_config_home/"* && -f "$uninstall_target" ]]; then
    printf '%s\n' "$uninstall_target"
  fi
done <<<"$uninstall_main_listing")"
[[ -n "$uninstall_config_listing" ]] || fail_test "main apply created no managed config fixture"
# shellcheck disable=SC2016
uninstall_omz_dir="$(with_uninstall_fixture bash -c \
  'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$script_dir/common.sh")"
uninstall_custom_plugin="$uninstall_omz_dir/custom/plugins/smoke/smoke.plugin.zsh"
mkdir -p "$(dirname "$uninstall_custom_plugin")"
printf '# keep existing custom plugin\n' >"$uninstall_custom_plugin"
# shellcheck disable=SC2016
uninstall_owned_directory="$(with_uninstall_fixture bash -c \
  'source "$1"; first_run_backup_root' _ "$script_dir/common.sh")"
mkdir -p "$uninstall_owned_directory"
printf 'owned tree fixture\n' >"$uninstall_owned_directory/smoke-owned"
cp "$uninstall_owned_directory/smoke-owned" "$tmp_dir/uninstall-tree.expected"
uninstall_sentinel="$uninstall_home/unrelated/sentinel"
mkdir -p "$(dirname "$uninstall_sentinel")"
printf 'keep unrelated file\n' >"$uninstall_sentinel"
create_uninstall_overlays() {
  local fixture=""
  local -a fields=()

  while IFS=$'\t' read -r -a fields; do
    fixture="$(local_overlay_expand "${fields[2]}" exact)"
    if [[ "${fields[3]}" == glob ]]; then
      fixture="${fixture/\*/smoke}"
    fi
    mkdir -p "$(dirname "$fixture")"
    printf '# keep overlay\n' >"$fixture"
    printf '%s\n' "$fixture"
  done < <(local_overlay_inventory "$overlay_manifest")
}
overlay_fixture_listing="$(with_uninstall_fixture create_uninstall_overlays)"

for uninstall_bucket in scriptState entryState smokePreserved; do
  with_uninstall_fixture chezmoi --source="$repo_root" state set \
    --bucket="$uninstall_bucket" --key=smoke --value='{"seeded":true}'
done
uninstall_preview="$(with_uninstall_fixture bash "$script_dir/uninstall.sh")"
assert_file_contains <(printf '%s\n' "$uninstall_preview") "rm -r -- \"\$HOME/.oh-my-zsh\""
assert_file_not_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label remove directory (whitelist): $uninstall_omz_dir"
for uninstall_bucket in scriptState entryState; do
  assert_file_contains <(printf '%s\n' "$uninstall_preview") \
    "$plain_would_label reset main chezmoi state bucket: $uninstall_bucket"
  uninstall_bucket_data="$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")"
  [[ "$uninstall_bucket_data" == *seeded* ]] || fail_test "uninstall preview changed $uninstall_bucket"
done
uninstall_removed_files="$uninstall_main_file
$uninstall_dangling_link
$uninstall_config_listing
$uninstall_owned_completions"
while IFS= read -r uninstall_target; do
  [[ -n "$uninstall_target" ]] || continue
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label remove file: $uninstall_target"
  [[ -e "$uninstall_target" || -L "$uninstall_target" ]] \
    || fail_test "uninstall preview removed a fixture: $uninstall_target"
done <<<"$uninstall_removed_files"
while IFS= read -r overlay_fixture; do
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label skip overlay-protected: $overlay_fixture"
done <<<"$overlay_fixture_listing"
for uninstall_target in "$uninstall_unowned_completion" "$uninstall_linked_completion"; do
  if grep -Fxq -- "  $plain_would_label remove file: $uninstall_target" <<<"$uninstall_preview"; then
    fail_test "uninstall preview includes an unowned completion: $uninstall_target"
  fi
done

# bootstrap.env may move the state root; the producer and uninstall must agree.
uninstall_bootstrap_env="$uninstall_config_home/oh-my-devenv/bootstrap.env"
uninstall_overlay_state_home="$tmp_dir/uninstall-overlay-state"
printf 'export XDG_STATE_HOME=%q\n' "$uninstall_overlay_state_home" >"$uninstall_bootstrap_env"
mkdir -p "$uninstall_overlay_state_home/chezmoi-first-run-backup"
uninstall_overlay_preview="$(with_uninstall_fixture bash "$script_dir/uninstall.sh")"
assert_file_contains <(printf '%s\n' "$uninstall_overlay_preview") "$uninstall_overlay_state_home/"
: >"$uninstall_bootstrap_env"

# Replace one owned file during backup to exercise the final ownership check.
uninstall_backup_stub_bin="$tmp_dir/uninstall-backup-stub-bin"
uninstall_real_tar="$(command -v tar)"
mkdir -p "$uninstall_backup_stub_bin"
cat >"$uninstall_backup_stub_bin/tar" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == -P ]]; then
  printf '# replaced after inventory\n' >"$UNINSTALL_TEST_COMPLETION"
fi
exec "$UNINSTALL_TEST_TAR" "$@"
STUB
chmod +x "$uninstall_backup_stub_bin/tar"
uninstall_log="$tmp_dir/uninstall-confirm.log"
with_uninstall_fixture env PATH="$uninstall_backup_stub_bin:$PATH" \
  UNINSTALL_TEST_TAR="$uninstall_real_tar" UNINSTALL_TEST_COMPLETION="$uninstall_replaced_completion" \
  bash "$script_dir/uninstall.sh" --confirm >"$uninstall_log"
assert_file_contains "$uninstall_custom_plugin" '# keep existing custom plugin'
assert_file_contains "$uninstall_log" "rm -r -- \"\$HOME/.oh-my-zsh\""
assert_file_contains "$uninstall_log" "$plain_skip_label completion is no longer owned: $uninstall_replaced_completion"
uninstall_archive="$(awk -v prefix="  $plain_ok_label backed-up " 'index($0,prefix)==1 {print substr($0,length(prefix)+1)}' "$uninstall_log" | sed -n '/\/managed-files\.tgz$/p')"
[[ -f "$uninstall_archive" ]] || fail_test "confirmed uninstall did not create a file backup"
tar -tzf "$uninstall_archive" 2>/dev/null | sed 's|^/||' >"$tmp_dir/uninstall-archive-list"
while IFS= read -r uninstall_target; do
  [[ -n "$uninstall_target" ]] || continue
  [[ ! -e "$uninstall_target" && ! -L "$uninstall_target" ]] \
    || fail_test "confirmed uninstall left a managed fixture: $uninstall_target"
  grep -Fxq "${uninstall_target#/}" "$tmp_dir/uninstall-archive-list" \
    || fail_test "uninstall archive omitted a removed file: $uninstall_target"
done <<<"$uninstall_removed_files"
if ! tar -P -xOzf "$uninstall_archive" "$uninstall_main_file" >"$tmp_dir/uninstall-file.restored" ||
  ! cmp -s "$tmp_dir/uninstall-file.expected" "$tmp_dir/uninstall-file.restored"; then
  fail_test "uninstall archive did not preserve bytes for $uninstall_main_file"
fi
[[ ! -e "$uninstall_owned_directory" ]] || fail_test "confirmed uninstall left an owned directory"
uninstall_tree_archive="$(awk -v prefix="  $plain_ok_label backed-up " 'index($0,prefix)==1 {print substr($0,length(prefix)+1)}' "$uninstall_log" | sed -n '/\/tree-.*\.tgz$/p')"
[[ -f "$uninstall_tree_archive" ]] || fail_test "confirmed uninstall did not back up the owned directory"
tar -tzf "$uninstall_tree_archive" | grep -Fq '/smoke-owned' \
  || fail_test "uninstall tree archive omitted the owned directory contents"
if ! tar -xOzf "$uninstall_tree_archive" "${uninstall_owned_directory##*/}/smoke-owned" >"$tmp_dir/uninstall-tree.restored" ||
  ! cmp -s "$tmp_dir/uninstall-tree.expected" "$tmp_dir/uninstall-tree.restored"; then
  fail_test 'uninstall tree archive did not preserve the owned sentinel bytes'
fi
for uninstall_bucket in scriptState entryState; do
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")" == '{}' ]] \
    || fail_test "confirmed uninstall did not clear $uninstall_bucket"
done
[[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=smokePreserved)" == *seeded* ]] \
  || fail_test "uninstall reset an unrelated state bucket"
uninstall_preserved_files="$overlay_fixture_listing
$uninstall_sentinel
$uninstall_unowned_completion
$uninstall_replaced_completion
$uninstall_linked_completion"
while IFS= read -r uninstall_target; do
  [[ -e "$uninstall_target" || -L "$uninstall_target" ]] \
    || fail_test "confirmed uninstall removed a protected fixture: $uninstall_target"
done <<<"$uninstall_preserved_files"
[[ -d "$repo_root" && -f "$script_dir/uninstall.sh" ]] \
  || fail_test "uninstall removed the source checkout"

# Confirm uninstall with Go enabled as well. This run skips backup but must
# still delete owned files and clear both script buckets.
find "$uninstall_state_home" -name '*.tgz' | sort >"$tmp_dir/uninstall-backups-before"
uninstall_config="$uninstall_config_home/chezmoi/chezmoi.toml"
sed 's/^go = false$/go = true/' "$uninstall_config" >"$tmp_dir/uninstall-go-on.toml"
mv "$tmp_dir/uninstall-go-on.toml" "$uninstall_config"
uninstall_data_home="$tmp_dir/uninstall-go-on-data"
with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  install "$uninstall_completion_platform" "$completion_manifest" >/dev/null
printf 'managed fixture without backup\n' >"$uninstall_main_file"
for uninstall_bucket in scriptState entryState; do
  with_uninstall_fixture chezmoi --source="$repo_root" state set \
    --bucket="$uninstall_bucket" --key=smoke --value='{"seeded":true}'
done
with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log"
assert_file_contains "$uninstall_custom_plugin" '# keep existing custom plugin'
assert_file_contains "$uninstall_log" "$plain_skip_label backup (--no-backup)"
assert_file_not_contains "$uninstall_log" "$plain_ok_label backed-up"
[[ ! -e "$uninstall_main_file" ]] || fail_test "--no-backup did not remove the managed fixture"
[[ -z "$(find "$uninstall_data_home" -type f)" ]] \
  || fail_test "confirmed Go-on uninstall left owned completions"
find "$uninstall_state_home" -name '*.tgz' | sort >"$tmp_dir/uninstall-backups-after"
cmp -s "$tmp_dir/uninstall-backups-before" "$tmp_dir/uninstall-backups-after" \
  || fail_test "--no-backup changed the backup inventory"
for uninstall_bucket in scriptState entryState; do
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")" == '{}' ]] \
    || fail_test "--no-backup did not clear $uninstall_bucket"
done

smoke_phase "Running manifest and template contract checks..."
# The real desktop support rule. Ubuntu versions sit far on either side of the
# release floor, so these cases check that the floor exists, not its value.
# WSL never receives the desktop baseline, whatever the distribution.
while IFS='|' read -r desktop_support_expected desktop_support_platform; do
  assert_desktop_platform_support "{\"chezmoi\":$desktop_support_platform}" "$desktop_support_expected"
done <<EOF
true|$darwin_chezmoi_data
true|$supported_linux_chezmoi_data
true|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}
true|{"os":"linux","osRelease":{"id":"smoke-arch-derivative","idLike":"smoke arch","versionID":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"ubuntu","versionID":"20.04","idLike":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"ubuntu","versionID":"","idLike":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"debian","versionID":"13","idLike":""},"kernel":{"osrelease":"linux"}}
|$wsl_chezmoi_data
|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"microsoft-standard-WSL2"}}
|$unsupported_chezmoi_data
EOF

# A run_onchange hook reruns only when its rendered text changes, so it must
# hash every script it runs or sources and every manifest it passes to a script.
for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
  # The patterns match the literal $scripts_dir and $manifests_dir hook text.
  # shellcheck disable=SC2016
  hook_inputs="$(
    grep -oE '((bash|source) "\$scripts_dir|"\$manifests_dir)/[^"]+"' "$hook_template" \
      | sed -E 's#^(bash|source) "\$scripts_dir/#bootstrap/scripts/#; s|^"\$manifests_dir/|bootstrap/manifests/|; s|"$||' \
      | sort -u
  )" || true
  while IFS= read -r hook_input; do
    [[ -n "$hook_input" ]] || continue
    if [[ "$hook_input" == bootstrap/scripts/common.sh ]]; then
      assert_file_contains "$hook_template" 'includeTemplate "common-bootstrap-hashes" .'
    else
      case "$hook_input" in
        */uv-tools.txt) manifest_rows=uvRows ;;
        */completions.txt) manifest_rows=completionRows ;;
        *)
          assert_file_contains "$hook_template" "include \"$hook_input\" | sha256sum"
          continue
          ;;
      esac
      assert_file_contains "$hook_template" "\$$manifest_rows := includeTemplate \"selected-manifest-rows\" (dict \"path\" \"$hook_input\" \"enabled\" \$enabled)"
      assert_file_contains "$hook_template" "{{ \$$manifest_rows | sha256sum }}"
    fi
  done <<<"$hook_inputs"
done

# Changes to either shared source file must change a rendered hook. Use a
# minimal source fixture so the working tree remains untouched.
shared_hash_source="$tmp_dir/shared-hash-source"
shared_hash_hook=.chezmoiscripts/run_onchange_after_30-install-mise.sh.tmpl
mkdir -p "$shared_hash_source/.chezmoiscripts" "$shared_hash_source/.chezmoitemplates" \
  "$shared_hash_source/bootstrap/scripts" "$shared_hash_source/dot_local/share/oh-my-devenv"
cp "$repo_root/$shared_hash_hook" "$shared_hash_source/$shared_hash_hook"
cp "$repo_root/.chezmoitemplates/common-bootstrap-hashes" \
  "$shared_hash_source/.chezmoitemplates/common-bootstrap-hashes"
cp "$repo_root/bootstrap/scripts/common.sh" "$shared_hash_source/bootstrap/scripts/common.sh"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" \
  "$shared_hash_source/dot_local/share/oh-my-devenv/xdg.sh"
shared_hash_before="$tmp_dir/shared-hash.before"
chezmoi --source="$shared_hash_source" execute-template \
  --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_before"
for shared_hash_input in bootstrap/scripts/common.sh dot_local/share/oh-my-devenv/xdg.sh; do
  printf '\n# smoke hash change\n' >>"$shared_hash_source/$shared_hash_input"
  shared_hash_after="$tmp_dir/shared-hash.$(basename "$shared_hash_input").after"
  chezmoi --source="$shared_hash_source" execute-template \
    --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_after"
  if cmp -s "$shared_hash_before" "$shared_hash_after"; then
    fail_test "changing $shared_hash_input did not change the rendered hook"
  fi
  shared_hash_before="$shared_hash_after"
done

# The template parser must read the manifest rather than a duplicate default.
font_template_source="$tmp_dir/font-template-source"
mkdir -p "$font_template_source/.chezmoitemplates" "$font_template_source/bootstrap/manifests/desktop" \
  "$font_template_source/dot_config/ghostty" "$font_template_source/dot_config/fontconfig/conf.d"
cp "$repo_root/.chezmoitemplates/desktop-font-family" \
  "$repo_root/.chezmoitemplates/desktop-platform-supported" \
  "$repo_root/.chezmoitemplates/system-package-manager" "$font_template_source/.chezmoitemplates/"
cp "$repo_root/dot_config/ghostty/config.ghostty.tmpl" "$font_template_source/dot_config/ghostty/"
cp "$repo_root/dot_config/fontconfig/conf.d/"*.tmpl "$font_template_source/dot_config/fontconfig/conf.d/"
font_template_manifest="$font_template_source/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
sed 's/^MAPLE_MONO_FAMILY=.*/MAPLE_MONO_FAMILY="Smoke Font Family"/' "$desktop_font_manifest" >"$font_template_manifest"
for font_template in "$font_template_source"/dot_config/ghostty/*.tmpl "$font_template_source"/dot_config/fontconfig/conf.d/*.tmpl; do
  chezmoi --source="$font_template_source" --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
    execute-template --file "$font_template" >"$tmp_dir/font-template-rendered"
  assert_file_contains "$tmp_dir/font-template-rendered" 'Smoke Font Family'
  assert_file_not_contains "$tmp_dir/font-template-rendered" "$MAPLE_MONO_FAMILY"
done
for invalid_template_family in missing duplicate malformed; do
  case "$invalid_template_family" in
    missing) : >"$font_template_manifest" ;;
    duplicate) printf 'MAPLE_MONO_FAMILY="Smoke One"\nMAPLE_MONO_FAMILY="Smoke Two"\n' >"$font_template_manifest" ;;
    malformed) printf 'MAPLE_MONO_FAMILY="<invalid>"\n' >"$font_template_manifest" ;;
  esac
  expect_failure "$tmp_dir/font-template.err" chezmoi --source="$font_template_source" \
    execute-template '{{ includeTemplate "desktop-font-family" . }}'
  assert_file_contains "$tmp_dir/font-template.err" 'desktop font manifest must declare one quoted MAPLE_MONO_FAMILY'
done

# The Ghostty font workaround renders only for the supported Ubuntu desktop.
synthetic_fontconfig_template="$repo_root/dot_config/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl"
synthetic_supported_fontconfig="$tmp_dir/fontconfig-supported-linux.conf"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
  execute-template --file "$synthetic_fontconfig_template" \
  >"$synthetic_supported_fontconfig"
assert_file_contains "$synthetic_supported_fontconfig" '<edit name="family" mode="prepend" binding="strong">'
assert_file_contains "$synthetic_supported_fontconfig" "<string>$MAPLE_MONO_FAMILY</string>"
for platform_data in \
  "$darwin_chezmoi_data" \
  '{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'; do
  synthetic_inactive_fontconfig="$tmp_dir/fontconfig-inactive.conf"
  chezmoi --source="$repo_root" \
    --override-data "$(desktop_override_data "$platform_data")" \
    execute-template --file "$synthetic_fontconfig_template" >"$synthetic_inactive_fontconfig"
  if [[ -s "$synthetic_inactive_fontconfig" ]]; then
    fail_test "Ghostty font workaround must render empty outside Ubuntu: $platform_data"
  fi
done

# Exercise Fontconfig substitutions without installed fonts or the host's rules.
# Linux CI installs Fontconfig; macOS only needs the cross-platform render checks.
if [[ "$(uname -s)" != Darwin ]]; then
  require_command fc-pattern
  for program in ghostty foot chromium; do
    actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" \
      fc-pattern -c -f '%{family}' "monospace:prgname=$program")"
    if [[ "$program" == ghostty ]]; then
      [[ "$actual_family" == "$MAPLE_MONO_FAMILY,monospace" ]] || fail_test "Ghostty workaround did not prefer the manifest font"
    else
      [[ "$actual_family" == monospace ]] || fail_test "Ghostty workaround changed $program fonts"
    fi
  done
  actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" fc-pattern -c -f '%{family}' monospace)"
  [[ "$actual_family" == monospace ]] || fail_test "Ghostty workaround changed the default monospace preference"
  actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" \
    fc-pattern -c -f '%{family}' 'Smoke Explicit Font,monospace:prgname=ghostty')"
  [[ "$actual_family" == "Smoke Explicit Font,$MAPLE_MONO_FAMILY,monospace" ]] || fail_test "Ghostty workaround displaced an explicitly selected font"
fi

synthetic_macos_ghostty="$tmp_dir/ghostty-macos.conf"
synthetic_linux_ghostty="$tmp_dir/ghostty-linux.conf"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$darwin_chezmoi_data")" \
  execute-template --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$synthetic_macos_ghostty"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
  execute-template --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$synthetic_linux_ghostty"
# Both platforms share the manifest font and the local overlay hook; macOS-only
# options must never leak into the Linux render. The remaining preferences are
# owned by the template.
for synthetic_ghostty in "$synthetic_macos_ghostty" "$synthetic_linux_ghostty"; do
  assert_file_contains "$synthetic_ghostty" "font-family = $MAPLE_MONO_FAMILY"
  assert_file_contains "$synthetic_ghostty" "$ghostty_include_literal"
  if [[ "$(grep -Ec '^font-family = ' "$synthetic_ghostty")" != 1 ]]; then
    fail_test "$synthetic_ghostty must set font-family exactly once"
  fi
done
if grep -Eq '^macos-' "$synthetic_linux_ghostty"; then
  fail_test "Linux Ghostty render must not contain macOS-only options"
fi
go_requirements="$(manifest_entries "$repo_root/bootstrap/manifests/ecosystem/go-tools.txt")" \
  || fail_test 'Could not read the Go tool manifest'
if [[ -n "$go_requirements" ]]; then
  while IFS= read -r go_requirement; do
    [[ -n "$(go_tool_binary_name "$go_requirement")" ]] \
      || fail_test "Could not derive a command name from Go tool entry: $go_requirement"
    go_tool_version "$go_requirement" >/dev/null \
      || fail_test "Invalid pin in the Go tool manifest: $go_requirement"
  done <<<"$go_requirements"
fi
uv_requirements="$(read_uv_tool_requirements "$repo_root/bootstrap/manifests/ecosystem/uv-tools.txt" "$full_stacks")" \
  || fail_test 'the uv reader rejected the production manifest'
[[ -n "$uv_requirements" ]] || fail_test 'the uv manifest declares no tools'
while IFS= read -r requirement; do
  [[ -n "$(uv_tool_binary_name "$requirement")" ]] || fail_test "Could not parse uv requirement: $requirement"
done <<<"$uv_requirements"
for valid_go_pin in \
  'example.com/tool/cmd/tool@v1.2.3' \
  'example.com/tool@v1.2.3-rc.1' \
  'example.com/tool@v0.0.0-20240101000000-abcdef123456'; do
  if [[ "$(go_tool_version "$valid_go_pin")" != "${valid_go_pin##*@}" ]]; then
    fail_test "go_tool_version rejected a valid pin: $valid_go_pin"
  fi
  if [[ "$(go_tool_binary_name "$valid_go_pin")" != tool ]]; then
    fail_test "go_tool_binary_name derived the wrong binary for $valid_go_pin"
  fi
done
while IFS='|' read -r go_name_spec expected_name; do
  [[ "$(go_tool_binary_name "$go_name_spec")" == "$expected_name" ]] \
    || fail_test "go_tool_binary_name must return $expected_name for $go_name_spec"
done <<'EOF'
example.com/foo/v2@v2.1.0|foo
example.com/foo/v12@v12.1.0|foo
example.com/foo/cmd/tool@v1.2.3|tool
example.com/foo/v1@v1.2.3|v1
example.com/foo/v2tool@v1.2.3|v2tool
EOF
go_pin_errors="$tmp_dir/go-pin.err"
for invalid_go_pin in 'example.com/tool@latest' 'example.com/tool' 'example.com/tool@v1.2' 'example.com/tool@1.2.3'; do
  expect_failure "$go_pin_errors" go_tool_version "$invalid_go_pin"
  assert_file_contains "$go_pin_errors" "must pin an exact module version"
done

render_template dot_config/mise/config.toml.tmpl "$tmp_dir/mise-config.toml"
# shellcheck disable=SC2016
chezmoi --source="$repo_root" execute-template --with-stdin '{{ .chezmoi.stdin | fromToml | toJson }}' \
  <"$tmp_dir/mise-config.toml" >/dev/null \
  || fail_test "mise config does not parse as TOML"
check_oh_my_zsh_manifest_contract "$repo_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt" "$tmp_dir/dot_zshrc"
# Synthetic manifests render the zshrc from a minimal source copy: one without
# zsh-completions, and one that keeps it under a different parent directory.
omz_contract_source="$tmp_dir/omz-contract-source"
mkdir -p "$omz_contract_source/bootstrap/manifests/shell"
cp "$repo_root/dot_zshrc.tmpl" "$omz_contract_source/dot_zshrc.tmpl"
omz_contract_manifest="$omz_contract_source/bootstrap/manifests/shell/oh-my-zsh-plugins.txt"
while IFS='|' read -r omz_contract_case omz_contract_rows; do
  printf '%b\n' "$omz_contract_rows" >"$omz_contract_manifest"
  chezmoi --source="$omz_contract_source" execute-template \
    --file "$omz_contract_source/dot_zshrc.tmpl" >"$tmp_dir/dot_zshrc.$omz_contract_case"
  syntax_check zsh "$tmp_dir/dot_zshrc.$omz_contract_case"
  check_oh_my_zsh_manifest_contract "$omz_contract_manifest" "$tmp_dir/dot_zshrc.$omz_contract_case"
done <<'OMZ_CASES'
without-completions|example/one plugins/one
vendor-completions|example/one plugins/one\nzsh-users/zsh-completions vendor/zsh-completions
OMZ_CASES
assert_file_not_contains "$tmp_dir/dot_zshrc.without-completions" '/src")'
# The desktop font manifest already passed schema validation while loading the
# smoke data; the loader must reject missing and malformed manifests.
font_manifest_errors="$tmp_dir/font-manifest.err"
# shellcheck disable=SC2016
font_manifest_load_command='source "$1"; desktop_font_manifest_load "$2"'
expect_failure "$font_manifest_errors" bash -c "$font_manifest_load_command" _ "$script_dir/common.sh" "$tmp_dir/missing-font.env"
assert_file_contains "$font_manifest_errors" "not found"
invalid_font_manifest="$tmp_dir/font-manifest.invalid.env"
while IFS='|' read -r invalid_assignment expected_error; do
  {
    sed -e "/^${invalid_assignment%%=*}=/d" "$desktop_font_manifest"
    printf '%s\n' "$invalid_assignment"
  } >"$invalid_font_manifest"
  expect_failure "$font_manifest_errors" bash -c "$font_manifest_load_command" _ "$script_dir/common.sh" "$invalid_font_manifest"
  assert_file_contains "$font_manifest_errors" "$expected_error"
done <<'EOF'
MAPLE_MONO_FAMILY=|does not define MAPLE_MONO_FAMILY
MAPLE_MONO_FAMILY="Bad; Family"|must contain only letters, digits, spaces, and hyphens
MAPLE_MONO_POSTSCRIPT_NAMES="Good-Face bad.face"|invalid PostScript name
MAPLE_MONO_SHA256=ABC|not a lowercase SHA-256 digest
EOF
smoke_phase "Running the rendered Linux mise hook against a stubbed installer..."
# The stub curl records its arguments and emits a fake installer that drops a
# stub mise into the fake HOME, so the `curl ... | sh` pipeline runs end to end
# without touching the network, the real HOME, or a real installer.
synthetic_linux_mise_hook="$tmp_dir/hook-debian-run_onchange_after_30-install-mise.sh"
synthetic_mise_install_url="https://mise-install.smoke.example/install.sh"
mise_stub_bin="$tmp_dir/mise-stub-bin"
mise_fake_home="$tmp_dir/mise-fake-home"
mise_curl_log="$tmp_dir/mise-curl.log"
mise_hook_output="$tmp_dir/mise-hook.out"
mkdir -p "$mise_stub_bin" "$mise_fake_home"
cat >"$mise_stub_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 2 || "$1" != "-fsSL" ]]; then
  printf 'unexpected curl invocation: %s\n' "$*" >&2
  exit 1
fi
printf '%s\n' "$2" >>"$SMOKE_MISE_CURL_LOG"
cat <<'INSTALLER'
#!/bin/sh
set -eu
mkdir -p "$HOME/.local/bin"
printf '%s\n' '#!/bin/sh' 'echo "mise smoke-stub"' >"$HOME/.local/bin/mise"
chmod +x "$HOME/.local/bin/mise"
INSTALLER
EOF
chmod +x "$mise_stub_bin/curl"
# Expose only fixture prerequisites, even on hosts with mise in /usr/bin.
for fixture_command in bash sh dirname cat mkdir chmod mktemp rm; do
  ln -s "$(command -v "$fixture_command")" "$mise_stub_bin/$fixture_command"
done
if env -i PATH="$mise_stub_bin" HOME="$mise_fake_home" \
  bash -c 'command -v mise' >/dev/null 2>&1; then
  fail_test "mise fixture PATH must not already provide mise"
fi
env -i PATH="$mise_stub_bin" HOME="$mise_fake_home" \
  SMOKE_MISE_CURL_LOG="$mise_curl_log" \
  DOTFILES_MISE_INSTALL_URL="$synthetic_mise_install_url" \
  bash "$synthetic_linux_mise_hook" >"$mise_hook_output" 2>&1 \
  || fail_test "rendered Linux mise hook failed: $(<"$mise_hook_output")"
if [[ ! -f "$mise_curl_log" || "$(<"$mise_curl_log")" != "$synthetic_mise_install_url" ]]; then
  fail_test "Linux mise hook must download exactly DOTFILES_MISE_INSTALL_URL once (log: $(cat "$mise_curl_log" 2>/dev/null))"
fi
if [[ ! -x "$mise_fake_home/.local/bin/mise" ]]; then
  fail_test "Linux mise hook did not pipe the downloaded installer into sh"
fi
assert_file_contains "$mise_hook_output" "mise smoke-stub"
assert_file_contains "$mise_hook_output" "$plain_ok_label mise mise smoke-stub"

smoke_phase "Verifying the chezmoi init template..."
# Values stored by an earlier init are reused; the prompt answers below would
# only appear if the template asked again.
tmp_chezmoi_toml="$tmp_dir/chezmoi-toml.rendered"
chezmoi execute-template --init \
  --source="$repo_root" \
  --override-data-file "$tmp_data_file" \
  --promptString 'Git author name=Prompted Again,Git author email address=prompted@example.com' \
  --file "$repo_root/.chezmoi.toml.tmpl" >"$tmp_chezmoi_toml"
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'name = "Smoke Tests"'
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'email = "smoke@example.com"'
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'desktopBaseline = true'
assert_toml_section_contains "$tmp_chezmoi_toml" "data.stacks" 'go = true'
assert_file_not_contains "$tmp_chezmoi_toml" '[interpreters.ps1]'
assert_toml_section_contains "$tmp_chezmoi_toml" "data.stacks" 'agents = true'

windows_init_override="{\"name\":\"Smoke Tests\",\"email\":\"smoke@example.com\",\"chezmoi\":$windows_chezmoi_data}"
chezmoi --source="$repo_root" --override-data "$windows_init_override" \
  execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" >"$tmp_dir/windows-init.toml"
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data" 'desktopBaseline = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'go = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'node = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'python-tools = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'agents = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'command = "pwsh"'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'args = ["-NoLogo", "-NoProfile", "-File"]'
chezmoi --source="$repo_root" --override-data "$windows_init_override" \
  execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" \
  --promptBool 'Install Windows desktop baseline (PowerToys + Windows Terminal settings + Maple Mono NF CN)=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' >"$tmp_dir/windows-init.toml"
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data" 'desktopBaseline = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'go = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'node = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'python-tools = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'agents = false'
# Upgrade an actual v0.6.0-format config with the old saved choice off.
upgrade_config="$tmp_dir/upgrade.toml"
upgrade_source="$tmp_dir/upgrade-source"
mkdir -p "$tmp_dir/upgrade-home" "$upgrade_source"
cp "$repo_root/.chezmoi.toml.tmpl" "$repo_root/.chezmoiignore" "$upgrade_source/"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/bootstrap" "$upgrade_source/"
cat >"$upgrade_config" <<'EOF'
[data]
name = "Smoke Tests"
email = "smoke@example.com"
desktopBaseline = false
[data.stacks]
go = false
EOF
upgrade_chezmoi() {
  chezmoi --config="$upgrade_config" --source="$upgrade_source" --destination="$tmp_dir/upgrade-home" \
    --persistent-state="$tmp_dir/upgrade.boltdb" "$@"
}
expect_failure "$tmp_dir/upgrade-managed.err" upgrade_chezmoi managed
assert_file_contains "$tmp_dir/upgrade-managed.err" 'stacks.node'
upgrade_chezmoi init --promptBool \
  'Install Go toolchain stack=true,Install Node.js toolchain stack=true,Install Python tools stack=true,Install AI agent CLI stack=true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'go = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'node = true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'python-tools = true'
upgrade_chezmoi managed >/dev/null
# Upgrade a v0.7.0/v0.8.0 configuration with all three old keys saved.
sed -e '/^[[:space:]]*agents =/d' -e 's/^[[:space:]]*node = .*/    node = false/' "$upgrade_config" >"$upgrade_config.old"
mv "$upgrade_config.old" "$upgrade_config"
expect_failure "$tmp_dir/upgrade-managed.err" upgrade_chezmoi managed
assert_file_contains "$tmp_dir/upgrade-managed.err" 'stacks.agents'
upgrade_chezmoi init --promptBool \
  'Install Go toolchain stack=true,Install Node.js toolchain stack=true,Install Python tools stack=false,Install AI agent CLI stack=false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'go = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'node = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'python-tools = true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'agents = false'
upgrade_chezmoi managed >/dev/null

smoke_phase "Exercising the agent installer with stub downloads..."
bash "$bootstrap_dir/tests/agent-clis.sh" "$script_dir/install-agent-clis.sh"


smoke_phase "Exercising the pacman installer with a stubbed sudo..."
pacman_stub_bin="$tmp_dir/pacman-stub-bin"
pacman_manifest="$tmp_dir/pacman-packages.txt"
pacman_log="$tmp_dir/pacman-args"
mkdir -p "$pacman_stub_bin"
cat >"$pacman_stub_bin/sudo" <<'STUB'
#!/usr/bin/env bash
[[ "${1:-}" == -n || "${1:-}" == -v ]] && exit 0
printf '%s\n' "$@" >"$PACMAN_TEST_LOG"
exit "${PACMAN_TEST_EXIT:-0}"
STUB
chmod +x "$pacman_stub_bin/sudo"
run_pacman_installer() {
  PATH="$pacman_stub_bin:$PATH" PACMAN_TEST_LOG="$pacman_log" \
    bash "$repo_root/bootstrap/scripts/install-pacman-packages.sh" "$pacman_manifest"
}
printf '# test inventory\nexample-one\n\nexample-two # inline comment\n' >"$pacman_manifest"
run_pacman_installer
printf 'pacman\n-S\n--needed\n--noconfirm\n--\nexample-one\nexample-two\n' >"$tmp_dir/pacman-expected"
cmp -s "$tmp_dir/pacman-expected" "$pacman_log" \
  || fail_test "pacman installer passed unexpected arguments: $(<"$pacman_log")"
if PACMAN_TEST_EXIT=42 run_pacman_installer >/dev/null 2>&1; then
  fail_test "pacman installer must propagate package manager failures"
fi
printf '%s\n' '--bad-option' >"$pacman_manifest"
expect_failure "$tmp_dir/pacman.err" run_pacman_installer
assert_file_contains "$tmp_dir/pacman.err" "invalid pacman package"

smoke_phase "Exercising the uv tool installer against stale tool environments..."
# Synthetic interpreters report fixed versions. The environments record the
# Python they were built on, as uv writes it into pyvenv.cfg.
uv_stub_bin="$tmp_dir/uv-stub-bin"
uv_tool_dir="$tmp_dir/uv-tools"
uv_manifest="$tmp_dir/uv-tools.txt"
uv_log="$tmp_dir/uv-args"
mkdir -p "$uv_stub_bin" "$tmp_dir/uv-shims" "$tmp_dir/uv-python" "$tmp_dir/uv-project"
cat >"$tmp_dir/selected uv" <<'STUB'
#!/usr/bin/env bash
if [[ -n "${UV_TEST_TRACE:-}" ]]; then
  printf '%s\n' "$*" >>"$UV_TEST_TRACE"
fi
case "$1 $2" in
  "tool dir") printf '%s\n' "$UV_TEST_TOOL_DIR" ;;
  "tool list")
    if [[ -n "${UV_TEST_LIST_EXIT:-}" ]]; then
      printf 'uv partial output'
      printf 'uv probe diagnostic\n' >&2
      exit "$UV_TEST_LIST_EXIT"
    fi
    printf 'healthy v1.0\n- healthy\ndrifted v1.0\n- drifted\norphaned v1.0\n- orphaned\nold-python v1.0\n- old-python\nbumped v0.9\n- bumped\n'
    ;;
  *) printf '%s\n' "$*" >>"$UV_TEST_LOG" ;;
esac
STUB
cat >"$uv_stub_bin/uv" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$UV_TEST_DECOY_LOG"
exit 99
STUB
ln -s "$tmp_dir/selected uv" "$tmp_dir/uv-shims/uv"
cat >"$uv_stub_bin/mise" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == which && "$PWD" == / ]] || exit 1
case "$2" in
  python)
    [[ "${UV_TEST_MISE_FAIL:-0}" != 1 ]] || exit 1
    printf '%s\n' "$UV_TEST_PYTHON"
    ;;
  uv) printf '%s\n' "$*" >>"$UV_TEST_MISE_LOG"; printf '%s\n' "$UV_TEST_EXECUTABLE" ;;
  *) exit 1 ;;
esac
STUB
printf '#!/bin/sh\necho 3.13.16\n' >"$tmp_dir/uv-python/python"
printf '#!/bin/sh\necho 3.12.9\n' >"$tmp_dir/uv-python/old-python"
chmod +x "$uv_stub_bin/uv" "$uv_stub_bin/mise" "$tmp_dir/selected uv" "$tmp_dir/uv-python/python" "$tmp_dir/uv-python/old-python"
export UV_TEST_DECOY_LOG="$tmp_dir/uv-decoy" UV_TEST_MISE_LOG="$tmp_dir/uv-mise" UV_TEST_EXECUTABLE="$tmp_dir/selected uv"
make_uv_tool_env() {
  mkdir -p "$uv_tool_dir/$1/bin"
  printf 'home = %s\nversion_info = %s\n' "$tmp_dir/uv-python" "$2" >"$uv_tool_dir/$1/pyvenv.cfg"
  ln -s "$3" "$uv_tool_dir/$1/bin/python"
}
make_uv_tool_env healthy 3.13.16.final.0 "$tmp_dir/uv-python/python"
make_uv_tool_env drifted 3.13.14 "$tmp_dir/uv-python/python"
make_uv_tool_env orphaned 3.13.14 "$tmp_dir/uv-python-removed/python"
make_uv_tool_env old-python 3.12.9.final.0 "$tmp_dir/uv-python/old-python"
make_uv_tool_env bumped 3.13.16.final.0 "$tmp_dir/uv-python/python"
printf 'healthy==1.0\ndrifted==1.0\norphaned==1.0\nold-python==1.0\nbumped==1.0\nabsent==1.0\n' >"$uv_manifest"

uv_tool_env_healthy "$uv_tool_dir" healthy 3.13.16 >/dev/null \
  || fail_test "a uv tool environment on its recorded Python must be healthy"
[[ "$(uv_tool_env_healthy "$uv_tool_dir" drifted 3.13.16)" == "built on Python 3.13.14 but runs Python 3.13.16" ]] \
  || fail_test "a uv tool environment on a different Python must report the drift"
[[ "$(uv_tool_env_healthy "$uv_tool_dir" orphaned 3.13.16)" == "interpreter is missing" ]] \
  || fail_test "a uv tool environment without its interpreter must report it"
if uv_problem="$(uv_tool_env_healthy "$uv_tool_dir" old-python 3.13.16)"; then
  fail_test "an internally consistent uv environment on another Python must be unhealthy"
fi
[[ "$uv_problem" == 'runs Python 3.12.9 but mise selects Python 3.13.16' ]] \
  || fail_test "uv health check must report the mise-selected Python mismatch: $uv_problem"

run_uv_installer() {
  : >"$uv_log"
  (
    cd "$tmp_dir/uv-project"
    PATH="$uv_stub_bin:$tmp_dir/uv-shims:$PATH" UV_TEST_TOOL_DIR="$uv_tool_dir" UV_TEST_LOG="$uv_log" \
      UV_TEST_PYTHON="$tmp_dir/uv-python/python" \
      bash "$repo_root/bootstrap/scripts/install-uv-tools.sh" "$uv_manifest" "" >/dev/null
  )
}
UV_TEST_TRACE="$tmp_dir/uv-selected-ops" run_uv_installer \
  || fail_test "uv installer must resolve global uv and Python from /"
[[ ! -s "$UV_TEST_DECOY_LOG" && "$(<"$UV_TEST_MISE_LOG")" == 'which uv' ]] \
  || fail_test 'uv installer must resolve uv once without invoking the PATH decoy'
printf '%s\n' 'tool uninstall drifted' "tool install --python $tmp_dir/uv-python/python drifted==1.0" \
  'tool uninstall orphaned' "tool install --python $tmp_dir/uv-python/python orphaned==1.0" \
  'tool uninstall old-python' "tool install --python $tmp_dir/uv-python/python old-python==1.0" \
  "tool install --python $tmp_dir/uv-python/python bumped==1.0" \
  "tool install --python $tmp_dir/uv-python/python absent==1.0" >"$tmp_dir/uv-expected"
cmp -s "$tmp_dir/uv-expected" "$uv_log" \
  || fail_test "uv installer must rebuild only stale tool environments: $(<"$uv_log")"
{ printf '%s\n' 'tool list' 'tool dir'; cat "$tmp_dir/uv-expected"; } >"$tmp_dir/uv-selected-expected"
cmp -s "$tmp_dir/uv-selected-expected" "$tmp_dir/uv-selected-ops" \
  || fail_test 'The mise-selected uv must receive every tool operation'
uv_force_home="$tmp_dir/uv-force-home"
mkdir -p "$uv_force_home/.config/oh-my-devenv"
printf '%s\n' 'DOTFILES_FORCE_REINSTALL=1' >"$uv_force_home/.config/oh-my-devenv/bootstrap.env"
HOME="$uv_force_home" XDG_CONFIG_HOME="$uv_force_home/.config" run_uv_installer
printf '%s\n' 'tool uninstall healthy' "tool install --python $tmp_dir/uv-python/python healthy==1.0" \
  'tool uninstall drifted' "tool install --python $tmp_dir/uv-python/python drifted==1.0" \
  'tool uninstall orphaned' "tool install --python $tmp_dir/uv-python/python orphaned==1.0" \
  'tool uninstall old-python' "tool install --python $tmp_dir/uv-python/python old-python==1.0" \
  'tool uninstall bumped' "tool install --python $tmp_dir/uv-python/python bumped==1.0" \
  "tool install --python $tmp_dir/uv-python/python absent==1.0" >"$tmp_dir/uv-expected"
cmp -s "$tmp_dir/uv-expected" "$uv_log" \
  || fail_test "uv installer must rebuild every installed tool on force reinstall: $(<"$uv_log")"
# The Bash reader, the hook render, and Windows Pester use the same corpus.
# Each case follows a valid row and puts the test requirement in a disabled
# stack. Include separators containing spaces, tabs, and CRLF.
uv_grammar_cases="$repo_root/bootstrap/tests/fixtures/uv-tool-requirements.tsv"
uv_trace="$tmp_dir/uv-trace"
render_uv_grammar() {
  "$stack_chezmoi" --source="$stack_source" execute-template \
    '{{ includeTemplate "selected-manifest-rows" (dict "path" "bootstrap/manifests/ecosystem/uv-tools.txt" "enabled" "'"$1"'") }}'
}
cp "$uv_manifest" "$uv_manifest.saved"
cp "$stack_uv_manifest" "$stack_uv_manifest.saved"
while IFS=$'\t' read -r grammar_case requirement; do
  printf 'healthy==1.0\n \t \r\n%s\tpython-tools # optional fixture\n' "$requirement" >"$uv_manifest"
  cp "$uv_manifest" "$stack_uv_manifest"
  if [[ "$grammar_case" == valid ]]; then
    [[ "$(read_uv_tool_requirements "$uv_manifest" "")" == 'healthy==1.0' ]] \
      || fail_test "Bash reader selected disabled requirement $requirement"
    [[ "$(read_uv_tool_requirements "$uv_manifest" python-tools)" == "$(printf 'healthy==1.0\n%s' "$requirement")" ]] \
      || fail_test "Bash reader changed requirement $requirement"
    [[ "$(render_uv_grammar "")" == 'healthy==1.0' ]] \
      || fail_test "Template selected disabled requirement $requirement"
    [[ "$(render_uv_grammar python-tools)" == "$(printf 'healthy==1.0\n%s\tpython-tools' "$requirement")" ]] \
      || fail_test "Template changed requirement $requirement"
  else
    # Keep the invalid requirement test independent of the blank-line case.
    printf 'healthy==1.0\n%s\tpython-tools\n' "$requirement" >"$uv_manifest"
    cp "$uv_manifest" "$stack_uv_manifest"
    : >"$uv_trace"
    UV_TEST_TRACE="$uv_trace" DOTFILES_FORCE_REINSTALL=1 expect_failure "$tmp_dir/uv-grammar.err" run_uv_installer
    assert_file_contains "$tmp_dir/uv-grammar.err" 'invalid uv tool entry'
    [[ ! -s "$uv_trace" ]] || fail_test "Invalid requirement reached uv: $requirement"
    expect_failure "$tmp_dir/uv-render.err" render_uv_grammar ""
    assert_file_contains "$tmp_dir/uv-render.err" 'invalid uv tool entry'
  fi
done <"$uv_grammar_cases"
printf 'healthy==1.0\noptional\t\r\n' >"$stack_uv_manifest"
expect_failure "$tmp_dir/uv-render.err" render_uv_grammar ""
assert_file_contains "$tmp_dir/uv-render.err" 'unknown stack'
mv "$uv_manifest.saved" "$uv_manifest"
mv "$stack_uv_manifest.saved" "$stack_uv_manifest"

if [[ "$(id -u)" != 0 ]]; then
  : >"$uv_trace"
  chmod 000 "$uv_manifest"
  unreadable_uv_status=0
  UV_TEST_TRACE="$uv_trace" run_uv_installer 2>"$tmp_dir/uv-unreadable.err" || unreadable_uv_status=$?
  chmod 600 "$uv_manifest"
  [[ "$unreadable_uv_status" != 0 ]] || fail_test 'Standalone installer accepted an unreadable uv manifest'
  assert_file_contains "$tmp_dir/uv-unreadable.err" "could not read uv tool manifest: $uv_manifest"
  [[ ! -s "$uv_trace" ]] || fail_test 'Unreadable manifest reached uv'
fi

# A valid first row cannot trigger a rebuild when a disabled row is invalid.
cp "$uv_manifest" "$uv_manifest.saved"
for bad_uv_row in 'invalid==1.0\tpython-tools\textra' 'invalid==1.0\t' 'invalid==1.0\tunknown' \
  'HEALTHY==2.0\tpython-tools' '--invalid\tpython-tools' 'invalid==\tpython-tools'; do
  printf 'healthy==1.0\n%b\n' "$bad_uv_row" >"$uv_manifest"
  DOTFILES_FORCE_REINSTALL=1 expect_failure "$tmp_dir/uv-invalid.err" run_uv_installer
  assert_file_contains "$tmp_dir/uv-invalid.err" "$uv_manifest"
  [[ ! -s "$uv_log" ]] || fail_test 'Malformed disabled row reached uv install or uninstall'
done
mv "$uv_manifest.saved" "$uv_manifest"
uv_probe_status=0
UV_TEST_LIST_EXIT=42 run_uv_installer 2>"$tmp_dir/uv-list.err" || uv_probe_status=$?
[[ "$uv_probe_status" == 42 ]] || fail_test "uv installer must preserve the failed probe status"
printf '%s\n' "  $plain_error_label could not list installed uv tools (exit 42)." \
  '    uv partial output' '    uv probe diagnostic' '' >"$tmp_dir/uv-list.expected"
assert_output_exact "$tmp_dir/uv-list.expected" "$tmp_dir/uv-list.err"
UV_TEST_MISE_FAIL=1 expect_failure "$tmp_dir/uv-mise.err" run_uv_installer
assert_file_contains "$tmp_dir/uv-mise.err" 'could not resolve the mise-selected Python'
UV_TEST_EXECUTABLE="$tmp_dir/missing-uv" expect_failure "$tmp_dir/uv-mise.err" run_uv_installer
assert_file_contains "$tmp_dir/uv-mise.err" 'could not resolve the mise-selected uv'

smoke_phase "Checking Bash 3.2 compatibility..."
# All Bash code must run on macOS /bin/bash 3.2. Bash sources are discovered:
# files with a Bash shebang or ShellCheck directive, Bash dotfiles, and Bash
# overlay examples. `bash -n` rejects newer syntax; the pattern rejects Bash 4+
# features that parse under Bash 3.2 and fail only when executed, which
# ShellCheck does not flag: mapfile/readarray/coproc, wait -n, declare/typeset/
# local attributes -A -g -l -n -u, case-modifying and @ transformations,
# negative subscripts, and [[ -v ]]. Bracketed letters keep the pattern from
# matching its own definition.
bash4_pattern='(^|[^[:alnum:]_])(ma[p]file|rea[d]array|co[p]roc)([^[:alnum:]_]|$)|wa[i]t +-n|(de[c]lare|ty[p]eset|lo[c]al) +-[a-zA-Z]*[Aglnu]|\$\{#?[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?([\^,]|@[QEPAaKk])|\[[ ]*-[0-9]+[ ]*\]\}|\[\[ +-[v] '
bash_sources="$(
  {
    grep -rlE --exclude-dir=.git --exclude='*.md' '^#!.*bash|^# shellcheck shell=bash' "$repo_root"
    find "$repo_root" -path "$repo_root/.git" -prune -o -type f \
      \( -name 'dot_bash*' -o -path '*/dot_bash/*' -o -name dot_profile \
      -o -name '*.bash' -o -name '*.bash.example' \) -print
  } | sort -u
)"
[[ -n "$bash_sources" ]] || fail_test "no Bash sources discovered"
while IFS= read -r bash_source; do
  if [[ "$bash_source" != *.tmpl ]]; then
    syntax_check bash "$bash_source"
  fi
  if grep -nE -- "$bash4_pattern" "$bash_source" | grep -vE '^[0-9]+:[[:space:]]*#'; then
    fail_test "Bash 4+ construct in $bash_source; Bash code must run on Bash 3.2"
  fi
done <<<"$bash_sources"
smoke_phase "Classifying pull request paths for CI..."
ci_needs_checks="$script_dir/ci-needs-checks.sh"
assert_ci_needs_checks() {
  local expected="$1"
  local paths="$2"
  local actual=""

  actual="$(printf '%s' "$paths" | bash "$ci_needs_checks")"
  [[ "$actual" == "$expected" ]] \
    || fail_test "ci-needs-checks.sh printed $actual, expected $expected, for: $paths"
}
assert_ci_needs_checks false $'README.md\ndocs/design/README.md\n'
assert_ci_needs_checks true $'README.md\nbootstrap/scripts/common.sh\n'
assert_ci_needs_checks true $'docs/local-overlay-examples/README.md\n'
assert_ci_needs_checks true $'docs/hook.sh\n'
assert_ci_needs_checks true $'docs/dot_bashrc.md\n'
assert_ci_needs_checks true $'LICENSE\n'
assert_ci_needs_checks true ''
[[ "$(printf '%s\n' README.md bootstrap/manifests/ecosystem/go-tools.txt | bash "$script_dir/ci-needs-agents.sh")" == false ]] \
  || fail_test 'Unrelated pull request paths enabled real agent installs'
for agent_ci_path in bootstrap/manifests/ecosystem/agent-clis.txt bootstrap/windows/install-agent-clis.ps1 \
  bootstrap/scripts/install-agent-clis.sh .chezmoiscripts/run_onchange_after_51-install-agent-clis.sh.tmpl \
  .chezmoiscripts/run_onchange_after_51-install-agent-clis.ps1.tmpl \
  .chezmoiscripts/run_after_60-check.sh.tmpl bootstrap/scripts/check.sh \
  bootstrap/manifests/stacks.txt dot_bash/env.bash.tmpl bootstrap/windows/tests/ci-configuration.ps1 .github/workflows/ci.yml; do
  [[ "$(printf '%s\n' README.md "$agent_ci_path" | bash "$script_dir/ci-needs-agents.sh")" == true ]] \
    || fail_test "Pull request path did not enable real agent installs: $agent_ci_path"
done

smoke_phase "Checking bootstrap Bash output uses renderer helpers..."
# Hooks under .chezmoiscripts/ and Bash scripts under bootstrap/scripts/
# (other than common.sh and this suite) must emit user-facing status lines
# through common.sh helpers rather than bare printf/echo status markers.
# Deliberate pre-source guards are explicitly allowlisted below and must remain
# matched so stale entries fail the suite.
output_lint_allow_files=()
output_lint_allow_substrings=()
output_lint_allow_hits=()
allow_raw_output() {
  output_lint_allow_files+=("$1")
  output_lint_allow_substrings+=("$2")
  output_lint_allow_hits+=(0)
}
# Pre-source XDG_CONFIG_HOME guard before common.sh is loaded.
allow_raw_output ".chezmoiscripts/run_before_00-banner.sh.tmpl" "unsupported XDG_CONFIG_HOME="
# Unsupported-OS branch exits without sourcing common.sh.
allow_raw_output ".chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" "supported systems are macOS, Debian/Ubuntu, and Arch Linux families."
# Unsupported package-manager branch exits without sourcing common.sh.
allow_raw_output ".chezmoiscripts/run_onchange_after_20-install-system-packages.sh.tmpl" "unsupported system package manager"
# Pre-source argument-count guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/check.sh" "[error] %s [chezmoi-config-file]"
# Pre-source XDG_CONFIG_HOME guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/check.sh" "unsupported XDG_CONFIG_HOME="
# Pre-source argument guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/ci-apply.sh" "[error] %s <desktop-baseline: true|false> <agents: true|false>"
# Pre-source CI=true guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/ci-apply.sh" "applies to and uninstalls from the home directory."

# Derive the renderer's plain bracketed status labels from the golden fixture
# so the lint stays in sync with common.sh and does not flag TOML/INI section
# headers such as [tools].
output_lint_plain_labels="$(
  LC_ALL=C awk -F '\t' '
    $1 == "plain" {
      s = $4
      sub(/^[[:space:]]+/, "", s)
      if (s ~ /^\[[a-z][a-z-]*\]/) {
        sub(/\].*$/, "", s)
        sub(/^\[/, "", s)
        if (!seen[s]++) {
          out = (out == "" ? s : out "|" s)
        }
      }
    }
    END { print out }
  ' "$output_fixtures/cli-output.tsv"
)"
[[ -n "$output_lint_plain_labels" ]] \
  || fail_test "no plain status labels derived from $output_fixtures/cli-output.tsv"

# Match printf/echo logical lines (joining backslash continuations and reporting
# the first physical line number) whose printed text starts with a plain
# renderer label, phase/warning marker (==>, ! ), renderer glyph (✓, ✗, ❯, ›,
# ▸), or emoji (UTF-8 F0 9F.. or E2 98..9E). Using LC_ALL=C with octal byte
# ranges keeps matching identical across macOS BSD awk and Linux gawk
# regardless of locale.
find_raw_status_output() {
  LC_ALL=C awk -v labels="$output_lint_plain_labels" '
    function ends_with_continuation(line,    n, i) {
      n = 0
      for (i = length(line); i >= 1 && substr(line, i, 1) == "\\"; i--) {
        n++
      }
      return (n % 2) == 1
    }
    function flush_line() {
      if (buf != "" && buf ~ pat) {
        printf "%d:%s\n", start_nr, buf
      }
      buf = ""
    }
    BEGIN {
      emoji = "(\360\237|\342[\230-\236]|\342\200\272|\342\226\270)"
      marker = "(\\[(" labels ")\\]|==>|[!] |" emoji ")"
      fmt = "([\"'\''][[:space:]]*%[sb][^\"'\'']*[\"'\''][[:space:]]+)?"
      esc = "(\\\\n|\\\\r|\\\\033\\[[0-9;]*m|\\\\e\\[[0-9;]*m|\\\\x1b\\[[0-9;]*m)"
      pat = "(^|[[:space:];|&`(])(printf|echo)([[:space:]]+-[neE]+|[[:space:]]+--)*[[:space:]]+" fmt "\\$?[\"'\'']?[[:space:]]*" esc "*[[:space:]]*" marker
      buf = ""
      start_nr = 0
    }
    {
      if (buf == "") {
        if ($0 ~ /^[[:space:]]*#/) next
        start_nr = NR
        buf = $0
      } else {
        buf = substr(buf, 1, length(buf) - 1) $0
      }
      if (ends_with_continuation(buf)) next
      flush_line()
    }
    END { flush_line() }
  ' "$1"
}

# Self-check the matcher on synthetic cases: TOML/INI section headers are data
# writes (must pass), while backslash-continued status lines must fail on their
# first physical line number.
cat >"$tmp_dir/output-lint-toml.sh" <<'EOF'
#!/usr/bin/env bash
printf '[tools]\n' >"$config"
EOF
if [[ -n "$(find_raw_status_output "$tmp_dir/output-lint-toml.sh")" ]]; then
  fail_test "output lint must not flag TOML section data writes"
fi
cat >"$tmp_dir/output-lint-continued.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' \
  '[ok] installed'
EOF
output_lint_continued_match="$(find_raw_status_output "$tmp_dir/output-lint-continued.sh")"
if [[ "$output_lint_continued_match" != 2:* ]]; then
  fail_test "output lint must catch backslash-continued status lines on their first line (got: $output_lint_continued_match)"
fi

output_lint_violations=()
for output_lint_file in "$repo_root"/.chezmoiscripts/*.sh.tmpl "$repo_root"/bootstrap/scripts/*.sh; do
  output_lint_rel="${output_lint_file#"$repo_root"/}"
  case "$output_lint_rel" in
    bootstrap/scripts/common.sh|bootstrap/scripts/run-smoke-tests.sh) continue ;;
  esac
  output_lint_matches="$(find_raw_status_output "$output_lint_file")"
  [[ -n "$output_lint_matches" ]] || continue
  while IFS= read -r output_lint_match; do
    [[ -n "$output_lint_match" ]] || continue
    output_lint_line_no="${output_lint_match%%:*}"
    output_lint_line_text="${output_lint_match#*:}"
    output_lint_allowed=0
    output_lint_idx=0
    while [[ "$output_lint_idx" -lt "${#output_lint_allow_files[@]}" ]]; do
      if [[ "${output_lint_allow_files[$output_lint_idx]}" == "$output_lint_rel" \
        && "$output_lint_line_text" == *"${output_lint_allow_substrings[$output_lint_idx]}"* ]]; then
        output_lint_allow_hits[output_lint_idx]=$((output_lint_allow_hits[output_lint_idx] + 1))
        output_lint_allowed=1
      fi
      output_lint_idx=$((output_lint_idx + 1))
    done
    if [[ "$output_lint_allowed" -eq 0 ]]; then
      output_lint_violations+=("$output_lint_rel:$output_lint_line_no: $output_lint_line_text")
    fi
  done <<<"$output_lint_matches"
done
if [[ "${#output_lint_violations[@]}" -gt 0 ]]; then
  for output_lint_violation in "${output_lint_violations[@]}"; do
    log_detail "$output_lint_violation"
  done
  fail_test "hand-written status output found in bootstrap Bash code; use common.sh renderer helpers"
fi
output_lint_stale=()
output_lint_idx=0
while [[ "$output_lint_idx" -lt "${#output_lint_allow_files[@]}" ]]; do
  if [[ "${output_lint_allow_hits[$output_lint_idx]}" -eq 0 ]]; then
    output_lint_stale+=("${output_lint_allow_files[$output_lint_idx]} (${output_lint_allow_substrings[$output_lint_idx]})")
  fi
  output_lint_idx=$((output_lint_idx + 1))
done
if [[ "${#output_lint_stale[@]}" -gt 0 ]]; then
  for output_lint_entry in "${output_lint_stale[@]}"; do
    log_detail "$output_lint_entry"
  done
  fail_test "stale output-lint allowlist entries matched no violating line"
fi

smoke_phase "Running shellcheck on bootstrap scripts..."
shellcheck "$repo_root"/bootstrap/scripts/*.sh \
  "$repo_root/docs/local-overlay-examples/git-pre-push.example"

log_phase_done
log_summary "Smoke tests passed."
