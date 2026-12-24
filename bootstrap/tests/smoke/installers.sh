# shellcheck shell=bash
# Stubbed agent, apt, pacman and uv installers, plus uv grammar.

smoke_phase "Exercising the agent installer with stub downloads..."
bash "$bootstrap_dir/tests/agent-clis.sh" "$script_dir/install-agent-clis.sh"

smoke_phase "Exercising apt and pacman installers as root and non-root..."
package_source="$tmp_dir/package-source"
package_bin="$tmp_dir/package-bin"
package_sudo_bin="$tmp_dir/package-sudo-bin"
package_home="$tmp_dir/package-home"
package_manifest="$tmp_dir/fixture-packages.txt"
package_log="$tmp_dir/package-calls"
mkdir -p "$package_source/bootstrap/scripts" "$package_source/bootstrap/manifests" \
  "$package_source/dot_local/share/oh-my-devenv" "$package_bin" "$package_sudo_bin" "$package_home"
cp "$script_dir/local-overlays.sh" "$package_source/bootstrap/scripts/"
cp "$smoke_xdg_resolver" "$package_source/dot_local/share/oh-my-devenv/xdg.sh"
cp "$repo_root/bootstrap/manifests/local-overlays.tsv" "$package_source/bootstrap/manifests/"
# Bash fixes EUID at startup. Substitute a fixture value in the disposable
# copies so both branches can run without changing the process's privileges.
for package_script in common install-apt-packages install-pacman-packages; do
  # shellcheck disable=SC2016
  sed 's/${EUID:-/${FIXTURE_EUID:-/g' "$script_dir/$package_script.sh" \
    >"$package_source/bootstrap/scripts/$package_script.sh"
done
for fixture_command in awk bash dirname env sed; do
  ln -s "$(command -v "$fixture_command")" "$package_bin/$fixture_command"
done
cat >"$package_sudo_bin/sudo" <<'STUB'
#!/bin/sh
{
  printf 'sudo %d\n' "$#"
  printf '[%s]\n' "$@"
} >>"$PACKAGE_TEST_LOG"
if [ "${1:-}" = -n ] && [ "${2:-}" = true ] && [ "$#" -eq 2 ]; then
  exit "${PACKAGE_SUDO_N_EXIT:-1}"
fi
if [ "${1:-}" = -v ] && [ "$#" -eq 1 ]; then
  exit "${PACKAGE_SUDO_V_EXIT:-0}"
fi
exec "$@"
STUB
cat >"$package_bin/package-manager" <<'STUB'
#!/bin/sh
cmd="${0##*/}"
if [ "$cmd" = apt-get ] && [ "${DEBIAN_FRONTEND:-}" != noninteractive ]; then
  exit 98
fi
{
  printf '%s %d\n' "$cmd" "$#"
  printf '[%s]\n' "$@"
} >>"$PACKAGE_TEST_LOG"
exit "${PACKAGE_TEST_EXIT:-0}"
STUB
chmod +x "$package_sudo_bin/sudo" "$package_bin/package-manager"
ln -s package-manager "$package_bin/apt-get"
ln -s package-manager "$package_bin/pacman"
run_package_installer() {
  local uid="$1" installer="$2" sudo_n_exit="${3:-1}" sudo_v_exit="${4:-0}" test_path="$package_bin"
  if [[ "$uid" != 0 ]]; then test_path="$package_sudo_bin:$test_path"; fi
  env -i PATH="$test_path" HOME="$package_home" NO_COLOR=1 FIXTURE_EUID="$uid" \
    PACKAGE_TEST_LOG="$package_log" PACKAGE_TEST_EXIT="${PACKAGE_TEST_EXIT:-0}" \
    PACKAGE_SUDO_N_EXIT="$sudo_n_exit" PACKAGE_SUDO_V_EXIT="$sudo_v_exit" \
    bash "$package_source/bootstrap/scripts/install-$installer-packages.sh" "$package_manifest"
}
record_expected_package_call() {
  printf '%s %d\n' "$1" "$(($# - 1))"
  shift
  printf '[%s]\n' "$@"
}
for package_manager in apt pacman; do
  printf '# test inventory\nexample-one\n\nexample-two\n' >"$package_manifest"
  if [[ "$package_manager" == pacman ]]; then
    printf '# test inventory\nexample-one\n\nexample-two # inline comment\n' >"$package_manifest"
  fi
  for package_uid in 0 1000; do
    : >"$package_log"
    run_package_installer "$package_uid" "$package_manager"
    {
      if [[ "$package_uid" != 0 ]]; then
        record_expected_package_call sudo -n true
        record_expected_package_call sudo -v
      fi
      case "$package_manager" in
        apt)
          apt_install_args=(install -y --no-install-recommends example-one example-two)
          if [[ "$package_uid" != 0 ]]; then
            record_expected_package_call sudo env DEBIAN_FRONTEND=noninteractive apt-get update -qq
          fi
          record_expected_package_call apt-get update -qq
          if [[ "$package_uid" != 0 ]]; then
            record_expected_package_call sudo env DEBIAN_FRONTEND=noninteractive apt-get "${apt_install_args[@]}"
          fi
          record_expected_package_call apt-get "${apt_install_args[@]}"
          ;;
        pacman)
          pacman_args=(pacman -S --needed --noconfirm -- example-one example-two)
          if [[ "$package_uid" != 0 ]]; then record_expected_package_call sudo "${pacman_args[@]}"; fi
          record_expected_package_call "${pacman_args[@]}"
          ;;
      esac
    } >"$tmp_dir/package-expected"
    cmp -s "$tmp_dir/package-expected" "$package_log" \
      || fail_test "$package_manager installer passed unexpected arguments as UID $package_uid: $(<"$package_log")"
  done
  # Passwordless sudo (e.g. NOPASSWD: ALL alongside a password-gated %sudo rule
  # where sudo -v still fails non-interactively) must short-circuit on sudo -n true.
  : >"$package_log"
  run_package_installer 1000 "$package_manager" 0 1
  {
    record_expected_package_call sudo -n true
    case "$package_manager" in
      apt)
        apt_install_args=(install -y --no-install-recommends example-one example-two)
        record_expected_package_call sudo env DEBIAN_FRONTEND=noninteractive apt-get update -qq
        record_expected_package_call apt-get update -qq
        record_expected_package_call sudo env DEBIAN_FRONTEND=noninteractive apt-get "${apt_install_args[@]}"
        record_expected_package_call apt-get "${apt_install_args[@]}"
        ;;
      pacman)
        pacman_args=(pacman -S --needed --noconfirm -- example-one example-two)
        record_expected_package_call sudo "${pacman_args[@]}"
        record_expected_package_call "${pacman_args[@]}"
        ;;
    esac
  } >"$tmp_dir/package-expected"
  cmp -s "$tmp_dir/package-expected" "$package_log" \
    || fail_test "$package_manager installer did not short-circuit passwordless sudo: $(<"$package_log")"
done
: >"$package_log"
printf '# test inventory\nexample-one\n\nexample-two\n' >"$package_manifest"
expect_failure "$tmp_dir/sudo.err" run_package_installer 1000 apt 1 1
assert_file_contains "$tmp_dir/sudo.err" "failed to acquire sudo credentials to install apt packages"
{
  record_expected_package_call sudo -n true
  record_expected_package_call sudo -v
} >"$tmp_dir/package-expected"
cmp -s "$tmp_dir/package-expected" "$package_log" \
  || fail_test "apt installer ran past failed sudo preflight: $(<"$package_log")"
package_status=0
PACKAGE_TEST_EXIT=42 run_package_installer 1000 pacman >/dev/null 2>&1 || package_status=$?
[[ "$package_status" == 42 ]] || fail_test "pacman installer must propagate package manager failures"
printf '%s\n' '--bad-option' >"$package_manifest"
expect_failure "$tmp_dir/pacman.err" run_package_installer 1000 pacman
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
      bash "$script_dir/install-uv-tools.sh" "$uv_manifest" "" >/dev/null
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
{
  printf '%s\n' 'tool list' 'tool dir'
  cat "$tmp_dir/uv-expected"
} >"$tmp_dir/uv-selected-expected"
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

smoke_phase "Exercising clean-home bootstrap with a local Git fixture..."
bootstrap_fixture="$tmp_dir/bootstrap-fixture"
bootstrap_home="$bootstrap_fixture/home"
bootstrap_bin="$bootstrap_fixture/bin"
bootstrap_remote="$bootstrap_fixture/remote.git"
bootstrap_snapshot="$bootstrap_fixture/snapshot"
mkdir -p "$bootstrap_home" "$bootstrap_bin" "$bootstrap_snapshot"
# Snapshot the current source, including untracked files, in an isolated Git fixture.
# The fixture commit never changes the working repository or its index.
# The checkout can belong to a different user in a CI container.
git -c safe.directory="$repo_root" -C "$repo_root" ls-files --cached --others --exclude-standard >"$bootstrap_fixture/files"
tar -C "$repo_root" -cf "$bootstrap_fixture/source.tar" -T "$bootstrap_fixture/files"
tar -C "$bootstrap_snapshot" -xf "$bootstrap_fixture/source.tar"
fixture_preset='fixture-desktop-test'
while awk -F '\t' -v id="$fixture_preset" '$1 == id { found=1 } END { exit !found }' "$bootstrap_snapshot/bootstrap/manifests/presets.tsv"; do
  fixture_preset="${fixture_preset}x"
done
fixture_preset_row="$(awk -F '\t' -v id="$fixture_preset" '$1 == "preset" { printf "%s\ttrue", id; for (i=3; i<=NF; i++) printf "\tfalse"; printf "\n"; exit }' \
  "$bootstrap_snapshot/bootstrap/manifests/presets.tsv")"
printf '%s\n' "$fixture_preset_row" >>"$bootstrap_snapshot/bootstrap/manifests/presets.tsv"
bootstrap_preset="$(awk -F '\t' '!/^#/ && $1 != "preset" { print $1; exit }' "$bootstrap_dir/manifests/presets.tsv")"
bootstrap_headless="$(awk -F '\t' '!/^#/ && $2 == "false" { print $1; exit }' "$bootstrap_dir/manifests/presets.tsv")"
[[ -n "$bootstrap_preset" ]] || fail_test 'Need at least one preset for the bootstrap fixture'
if [[ -z "$bootstrap_headless" ]]; then
  bootstrap_headless="${fixture_preset}-headless"
  fixture_preset_row="$(awk -F '\t' -v id="$bootstrap_headless" '$1 == "preset" { printf "%s", id; for (i=2; i<=NF; i++) printf "\tfalse"; printf "\n"; exit }' \
    "$bootstrap_snapshot/bootstrap/manifests/presets.tsv")"
  printf '%s\n' "$fixture_preset_row" >>"$bootstrap_snapshot/bootstrap/manifests/presets.tsv"
fi
mkdir -p "$bootstrap_fixture/empty-template"
env HOME="$bootstrap_home" GIT_CONFIG_NOSYSTEM=1 git -c init.templateDir="$bootstrap_fixture/empty-template" -C "$bootstrap_snapshot" init -q
git -C "$bootstrap_snapshot" symbolic-ref HEAD refs/heads/stable
git -C "$bootstrap_snapshot" add -A
git -C "$bootstrap_snapshot" -c user.name='Smoke Fixture' -c user.email=fixture@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm 'test: snapshot fixture'
git clone --bare --quiet "$bootstrap_snapshot" "$bootstrap_remote"
cat >"$bootstrap_bin/chezmoi" <<'STUB'
#!/bin/bash
set -euo pipefail
case "$1" in
  source-path) printf '%s\n' "$HOME/.local/share/chezmoi" ;;
  execute-template) printf '%s\n' "$HOME/.config/chezmoi/chezmoi.toml" ;;
  --source=*) [[ "$2" == execute-template ]] || exit 1; printf '%s\n' "${BOOTSTRAP_TEST_DESKTOP:-true}" ;;
  init | apply)
    {
      printf '%s|' "$@"
      if [[ "$1" == init ]]; then printf 'LC_ALL=%s' "${LC_ALL-unset}"; fi
      printf '\n'
    } >>"$BOOTSTRAP_LOG"
    ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$bootstrap_bin/chezmoi"
ln -s "$(command -v uname)" "$bootstrap_bin/uname"
printf '#!/bin/sh\nexit 97\n' >"$bootstrap_bin/apt-get"
chmod +x "$bootstrap_bin/apt-get"
run_bootstrap_options() {
  rm -f "$bootstrap_fixture/init.log"
  env HOME="$bootstrap_home" XDG_CONFIG_HOME="$bootstrap_home/.config" \
    PATH="$bootstrap_bin:$PATH" BOOTSTRAP_LOG="$bootstrap_fixture/init.log" \
    BOOTSTRAP_TEST_DESKTOP="${BOOTSTRAP_TEST_DESKTOP:-true}" OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO=1 \
    bash "$bootstrap_dir/install.sh" "$@"
}
run_bootstrap_fixture() { run_bootstrap_options --repo "$bootstrap_remote" "$@"; }
assert_bootstrap_status() {
  local expected="$1" status=0
  shift
  run_bootstrap_options "$@" >"$bootstrap_fixture/command.out" 2>"$bootstrap_fixture/command.err" || status=$?
  [[ "$status" -eq "$expected" ]] || fail_test "bootstrap exit $status, expected $expected: $*"
}
cat >"$bootstrap_bin/git" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$HOME/git.log"
exit 1
STUB
printf '#!/bin/sh\nexit 98\n' >"$bootstrap_bin/curl"
chmod +x "$bootstrap_bin/git" "$bootstrap_bin/curl"
assert_bootstrap_status 2 --branch bad..branch
assert_file_contains "$bootstrap_fixture/command.err" 'Invalid branch: bad..branch'
assert_bootstrap_status 0 --dry-run
[[ ! -e "$bootstrap_home/git.log" ]] || fail_test 'Bootstrap invoked Git before installing prerequisites'
assert_bootstrap_status 1
assert_file_contains "$bootstrap_fixture/command.err" 'Git failed to run'
assert_file_not_contains "$bootstrap_fixture/command.err" 'Invalid branch'
[[ "$(cat "$bootstrap_home/git.log")" == '--version' ]] || fail_test 'Bootstrap checked the branch with a broken Git'
rm "$bootstrap_home/git.log"

shim_bin="$bootstrap_fixture/shim-bin"
mkdir -p "$shim_bin"
printf '#!/bin/sh\nprintf "Darwin\\n"\n' >"$shim_bin/uname"
printf '#!/bin/sh\nexit 1\n' >"$shim_bin/xcode-select"
chmod +x "$shim_bin/uname" "$shim_bin/xcode-select"
# Substitute only the system Git path to exercise the shim check on any host.
sed "s|/usr/bin/git|$bootstrap_bin/git|g" "$bootstrap_dir/install.sh" >"$bootstrap_fixture/shim-install.sh"
env HOME="$bootstrap_home" XDG_CONFIG_HOME="$bootstrap_home/.config" \
  PATH="$shim_bin:$bootstrap_bin:$PATH" bash "$bootstrap_fixture/shim-install.sh" --dry-run >"$bootstrap_fixture/shim.log"
assert_file_contains "$bootstrap_fixture/shim.log" 'Missing bootstrap tools: git'
[[ ! -e "$bootstrap_home/git.log" ]] || fail_test 'Dry run invoked the Git shim without CLT'
rm "$bootstrap_bin/git" "$bootstrap_bin/curl"
run_bootstrap_fixture --preset "$bootstrap_preset" --dry-run >"$bootstrap_fixture/dry-run.log"
assert_find_empty 'Bootstrap dry run wrote to HOME' "$bootstrap_home" -mindepth 1 -print -quit
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap dry run invoked init or apply'
mkdir -p "$bootstrap_home/.config/chezmoi"
printf 'sentinel\n' >"$bootstrap_home/.config/chezmoi/chezmoi.toml"
expect_failure "$bootstrap_fixture/preclone.err" run_bootstrap_fixture --preset "$bootstrap_headless"
assert_file_contains "$bootstrap_fixture/preclone.err" 'seeds first-time initialization only'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap preset refusal invoked init or apply before clone'
expect_failure "$bootstrap_fixture/preinstall.err" env HOME="$bootstrap_home" XDG_CONFIG_HOME="$bootstrap_home/.config" \
  PATH="$bootstrap_bin" BOOTSTRAP_LOG="$bootstrap_fixture/init.log" OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO=1 \
  /bin/bash "$bootstrap_dir/install.sh" --repo "$bootstrap_remote" --preset "$bootstrap_headless"
assert_file_contains "$bootstrap_fixture/preinstall.err" 'seeds first-time initialization only'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap preset refusal invoked init or apply before install'
[[ ! -e "$bootstrap_home/.local/share/chezmoi" ]] || fail_test 'Existing config caused a clone'
rm "$bootstrap_home/.config/chezmoi/chezmoi.toml"
run_bootstrap_fixture --preset "$bootstrap_headless" --name 'Fixture 测试' --email fixture@example.invalid </dev/null >"$bootstrap_fixture/run.log"
bootstrap_calls="$(cat "$bootstrap_fixture/init.log")"
[[ "$bootstrap_calls" == init\|*\|--apply\|* && "$bootstrap_calls" != *$'\n'* ]] \
  || fail_test 'First install did not call init --apply exactly once'
assert_file_contains "$bootstrap_fixture/init.log" '--promptBool'
assert_file_contains "$bootstrap_fixture/init.log" '--no-tty'
bootstrap_locale="$(printenv LC_ALL || printf unset)"
assert_file_contains "$bootstrap_fixture/init.log" "LC_ALL=$bootstrap_locale"
bootstrap_expected_answers="$(
  log_error() { printf '%s\n' "$*" >&2; }
  # shellcheck source=stack-selection.sh
  source "$bootstrap_snapshot/bootstrap/scripts/stack-selection.sh"
  # shellcheck source=presets.sh
  source "$bootstrap_snapshot/bootstrap/scripts/presets.sh"
  preset_answers "$bootstrap_headless"
)"
assert_file_contains "$bootstrap_fixture/init.log" "$bootstrap_expected_answers"
bootstrap_string_keys="$(sed -n 's/.*promptStringOnce \. "[^"]*" "\([^"]*\)".*/\1/p' "$repo_root/.chezmoi.toml.tmpl")"
while IFS= read -r bootstrap_string_key; do
  assert_file_contains "$bootstrap_fixture/init.log" "$bootstrap_string_key="
done <<<"$bootstrap_string_keys"
bootstrap_checkout="$bootstrap_home/.local/share/chezmoi"
mkdir -p "$bootstrap_home/.config/oh-my-devenv"
printf 'touch "%s"\n' "$bootstrap_fixture/overlay-ran" >"$bootstrap_home/.config/oh-my-devenv/bootstrap.env"
run_bootstrap_fixture --preset "$bootstrap_preset" --dry-run >"$bootstrap_fixture/dry-existing.log"
[[ ! -e "$bootstrap_fixture/overlay-ran" ]] || fail_test 'Dry run executed bootstrap.env'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap dry run with checkout invoked init or apply'
rm "$bootstrap_home/.config/oh-my-devenv/bootstrap.env"
BOOTSTRAP_TEST_DESKTOP=false expect_failure "$bootstrap_fixture/desktop.err" run_bootstrap_fixture --preset "$fixture_preset"
assert_file_contains "$bootstrap_fixture/desktop.err" 'supported desktop platform'
assert_file_contains "$bootstrap_fixture/desktop.err" "$bootstrap_headless"
BOOTSTRAP_TEST_DESKTOP=true run_bootstrap_fixture --preset "$fixture_preset" </dev/null >"$bootstrap_fixture/desktop-ok.log"
assert_file_contains "$bootstrap_fixture/init.log" '--promptBool'
assert_bootstrap_status 2 --repo "$bootstrap_remote" --preset invalid-preset
assert_file_contains "$bootstrap_fixture/command.err" 'Unknown preset'
assert_bootstrap_status 2 --help --bogus
assert_bootstrap_status 2 -h --help
assert_bootstrap_status 2 --branch bad..branch --dry-run
assert_bootstrap_status 2 --repo 'git@example.invalid:../evil.git' --dry-run
assert_bootstrap_status 2 --repo 'git@example.invalid:.hidden/repo.git' --dry-run
assert_bootstrap_status 2 --repo 'https://user:secret@example.invalid/repo' --dry-run
assert_file_not_contains "$bootstrap_fixture/command.err" 'secret'
assert_bootstrap_status 2 '--repo=https://user:secret@example.invalid/repo' --dry-run
assert_file_not_contains "$bootstrap_fixture/command.err" 'secret'
assert_bootstrap_status 2 --repo 'https://example.invalid/repo?query=1' --dry-run
printf '[scriptEnv]\nFIXTURE_KEEP = "sentinel"\n' >"$bootstrap_home/.config/chezmoi/chezmoi.toml"
expect_failure "$bootstrap_fixture/refusal.err" run_bootstrap_fixture --preset "$bootstrap_headless"
assert_file_contains "$bootstrap_fixture/refusal.err" 'seeds first-time initialization only'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap preset refusal invoked init or apply'
run_bootstrap_fixture --dry-run >"$bootstrap_fixture/dry-apply.log"
assert_file_contains "$bootstrap_fixture/dry-apply.log" 'Planned: chezmoi apply'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Bootstrap apply preview invoked init or apply'
run_bootstrap_fixture --name 'Ignored on apply' >"$bootstrap_fixture/apply.log"
[[ "$(cat "$bootstrap_fixture/init.log")" == "apply|--source=$bootstrap_checkout|" ]] \
  || fail_test 'Bootstrap did not use apply without init for an existing config'
assert_file_contains "$bootstrap_home/.config/chezmoi/chezmoi.toml" 'FIXTURE_KEEP = "sentinel"'
expect_failure "$bootstrap_fixture/origin.err" run_bootstrap_options --repo "$bootstrap_fixture/other.git"
assert_file_contains "$bootstrap_fixture/origin.err" 'different origin'
expect_failure "$bootstrap_fixture/xdg.err" env HOME="$bootstrap_home" XDG_CONFIG_HOME='' bash "$bootstrap_dir/install.sh" --dry-run
assert_file_contains "$bootstrap_fixture/xdg.err" 'Unsupported XDG_CONFIG_HOME'
expect_failure "$bootstrap_fixture/xdg.err" env HOME="$bootstrap_home" XDG_CONFIG_HOME="$bootstrap_fixture/other" bash "$bootstrap_dir/install.sh" --dry-run
assert_file_contains "$bootstrap_fixture/xdg.err" 'Unsupported XDG_CONFIG_HOME'
rm "$bootstrap_home/.config/chezmoi/chezmoi.toml"
mv "$bootstrap_checkout" "$bootstrap_checkout-real"
ln -s "$bootstrap_checkout-real" "$bootstrap_checkout"
expect_failure "$bootstrap_fixture/symlink.err" run_bootstrap_fixture
assert_file_contains "$bootstrap_fixture/symlink.err" 'symlink'
rm "$bootstrap_checkout"
mv "$bootstrap_checkout-real" "$bootstrap_checkout"
git --git-dir="$bootstrap_remote" tag fixture-tag stable
mv "$bootstrap_checkout" "$bootstrap_checkout-real"
expect_failure "$bootstrap_fixture/tag.err" run_bootstrap_fixture --branch fixture-tag
assert_file_contains "$bootstrap_fixture/tag.err" 'no current branch'
rm -rf "$bootstrap_checkout"
mv "$bootstrap_checkout-real" "$bootstrap_checkout"
bootstrap_brew_order="$(grep -oE '/opt/homebrew/bin/brew|/usr/local/bin/brew' "$bootstrap_dir/install.sh" | head -2)"
[[ "$bootstrap_brew_order" == "$owner_brew_order" ]] || fail_test 'Bootstrap Homebrew lookup order differs from the XDG owner'
brew_fixture="$bootstrap_fixture/brew"
mkdir -p "$brew_fixture/opt/homebrew/bin" "$brew_fixture/usr/local/bin" "$brew_fixture/path-one" "$brew_fixture/path-two"
for brew_fixture_file in "$brew_fixture/opt/homebrew/bin/brew" "$brew_fixture/usr/local/bin/brew" "$brew_fixture/path-one/brew" "$brew_fixture/path-two/brew"; do
  printf '#!/bin/sh\n' >"$brew_fixture_file"
  chmod +x "$brew_fixture_file"
done
awk '/^find_brew\(\)/ { print_it=1 } print_it { print } print_it && /^}/ { exit }' "$bootstrap_dir/install.sh" >"$brew_fixture/installer-function"
map_smoke_brew_prefixes "$brew_fixture/installer-function" "$brew_fixture" >"$brew_fixture/installer-mapped"
map_smoke_brew_prefixes "$xdg_resolver" "$brew_fixture" >"$brew_fixture/owner-mapped"
for brew_scenario in both intel path; do
  case "$brew_scenario" in
    intel) chmod -x "$brew_fixture/opt/homebrew/bin/brew" ;;
    path) chmod -x "$brew_fixture/usr/local/bin/brew" ;;
  esac
  installer_brew="$(
    PATH="$brew_fixture/path-one:$brew_fixture/path-two"
    # shellcheck source=/dev/null
    source "$brew_fixture/installer-mapped"
    find_brew
  )"
  owner_brew="$(
    PATH="$brew_fixture/path-one:$brew_fixture/path-two"
    # shellcheck source=/dev/null
    source "$brew_fixture/owner-mapped"
    oh_my_devenv_brew_command
  )"
  [[ "$installer_brew" == "$owner_brew" ]] || fail_test "Homebrew lookup differs for $brew_scenario"
done
