# shellcheck shell=bash
# Helpers and fixture dependencies shared by the sourced smoke phases.
#
# render.sh sets the platform data and overlay expectations. The checker also
# uses its hook_platforms array. installers-mise.sh uses the rendered Debian
# hook in tmp_dir, and render-contracts.sh uses the initial dot_zshrc render.
# stacks-completions.sh creates the completion installer fixture and the owned
# reconcile_zsh_dir/_uv file used by lifecycle.sh. installers.sh uses the
# stack_chezmoi, stack_source and stack_uv_manifest fixture for uv grammar checks.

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

shellcheck_rendered_bash() {
  local file_path="$1"

  shellcheck -s bash -e SC1091 "$file_path"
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

# Run the completion installer against stubbed generators and a fixture data
# directory. stacks-completions.sh sets completion_stub_bin,
# completion_brew_prefix, completion_system_fixture and completion_installer.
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
output_fixtures="$bootstrap_dir/tests/fixtures"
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

plain_ok_label="$(output_label stdout ok)"
plain_skip_label="$(output_label stdout skip)"
plain_would_label="$(output_label stdout would)"
plain_next_label="$(output_label stdout next)"
plain_missing_label="$(output_label stderr missing)"
plain_error_label="$(output_label stderr error)"
plain_failed_label="$(output_label stderr summary_failed)"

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
