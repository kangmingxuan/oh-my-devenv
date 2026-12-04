# shellcheck shell=bash
# Stubbed agent, pacman and uv installers, plus uv grammar.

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
uv_force_bootstrap_env="$(fixture_bootstrap_env "$uv_force_home")"
mkdir -p "${uv_force_bootstrap_env%/*}"
printf '%s\n' 'DOTFILES_FORCE_REINSTALL=1' >"$uv_force_bootstrap_env"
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
