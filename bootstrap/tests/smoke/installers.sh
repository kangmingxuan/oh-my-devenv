#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Stubbed agent, apt, pacman and uv installers, plus uv grammar.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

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
  local manifest_arg="${PACKAGE_MANIFEST_ARG-$package_manifest}"
  local -a manifest_args=()
  if [[ "$uid" != 0 ]]; then test_path="$package_sudo_bin:$test_path"; fi
  if [[ -n "$manifest_arg" ]]; then manifest_args=("$manifest_arg"); fi
  env -i PATH="$test_path" HOME="$package_home" NO_COLOR=1 FIXTURE_EUID="$uid" \
    PACKAGE_TEST_LOG="$package_log" PACKAGE_TEST_EXIT="${PACKAGE_TEST_EXIT:-0}" \
    PACKAGE_SUDO_N_EXIT="$sudo_n_exit" PACKAGE_SUDO_V_EXIT="$sudo_v_exit" \
    bash "$package_source/bootstrap/scripts/install-$installer-packages.sh" ${manifest_args[@]+"${manifest_args[@]}"}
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
          apt_install_args=(install -y --no-install-recommends -- example-one example-two)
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
        apt_install_args=(install -y --no-install-recommends -- example-one example-two)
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
assert_package_rejected() {
  local manager="$1" diagnostic="$2" status=0
  : >"$package_log"
  run_package_installer 1000 "$manager" >"$tmp_dir/package.out" 2>"$tmp_dir/package.err" || status=$?
  [[ "$status" == 1 ]] || fail_test "$manager installer should refuse the input with exit 1, got $status"
  assert_file_contains "$tmp_dir/package.err" "$diagnostic"
  [[ ! -s "$package_log" ]] || fail_test "$manager installer invoked sudo or the package manager on invalid input"
}
for package_manager in apt pacman; do
  : >"$package_log"
  printf '# No packages\n\n' >"$package_manifest"
  run_package_installer 1000 "$package_manager"
  [[ ! -s "$package_log" ]] || fail_test "$package_manager installer invoked a command on an empty manifest"
  for package_operand in --bad-option 'bad token' 'bad*token'; do
    printf '%s\n' example-one "$package_operand" >"$package_manifest"
    assert_package_rejected "$package_manager" "invalid $package_manager package: $package_operand"
  done
  rm "$package_manifest"
  case "$package_manager" in
    apt)
      assert_package_rejected apt "$package_manifest not found"
      PACKAGE_MANIFEST_ARG='' assert_package_rejected apt '<manifest-path>'
      ;;
    pacman)
      assert_package_rejected pacman '<existing-manifest-path>'
      PACKAGE_MANIFEST_ARG='' assert_package_rejected pacman '<existing-manifest-path>'
      ;;
  esac
done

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
uv_grammar_source="$tmp_dir/uv-grammar-source"
uv_grammar_manifest="$uv_grammar_source/bootstrap/manifests/ecosystem/uv-tools.txt"
copy_writable_smoke_source "$smoke_source" "$uv_grammar_source"
printf 'fixture-stack\tInstall fixture stack\n' >"$uv_grammar_source/bootstrap/manifests/stacks.txt"
render_uv_grammar() {
  chezmoi --source="$uv_grammar_source" execute-template \
    '{{ includeTemplate "selected-manifest-rows" (dict "path" "bootstrap/manifests/ecosystem/uv-tools.txt" "enabled" "'"$1"'") }}'
}
read_uv_grammar() (
  # shellcheck source=/dev/null
  source "$uv_grammar_source/bootstrap/scripts/stack-selection.sh"
  # shellcheck source=/dev/null
  source "$uv_grammar_source/bootstrap/scripts/uv-tools.sh"
  read_uv_tool_requirements "$uv_grammar_manifest" "$1"
)
run_uv_grammar_installer() {
  : >"$uv_log"
  (
    cd "$tmp_dir/uv-project"
    PATH="$uv_stub_bin:$tmp_dir/uv-shims:$PATH" UV_TEST_TOOL_DIR="$uv_tool_dir" UV_TEST_LOG="$uv_log" \
      UV_TEST_PYTHON="$tmp_dir/uv-python/python" \
      bash "$uv_grammar_source/bootstrap/scripts/install-uv-tools.sh" "$uv_grammar_manifest" "" >/dev/null
  )
}
while IFS=$'\t' read -r grammar_case requirement; do
  printf 'healthy==1.0\n \t \r\n%s\tfixture-stack # optional fixture\n' "$requirement" >"$uv_grammar_manifest"
  if [[ "$grammar_case" == valid ]]; then
    [[ "$(read_uv_grammar "")" == 'healthy==1.0' ]] \
      || fail_test "Bash reader selected disabled requirement $requirement"
    [[ "$(read_uv_grammar fixture-stack)" == "$(printf 'healthy==1.0\n%s' "$requirement")" ]] \
      || fail_test "Bash reader changed requirement $requirement"
    [[ "$(render_uv_grammar "")" == 'healthy==1.0' ]] \
      || fail_test "Template selected disabled requirement $requirement"
    [[ "$(render_uv_grammar fixture-stack)" == "$(printf 'healthy==1.0\n%s\tfixture-stack' "$requirement")" ]] \
      || fail_test "Template changed requirement $requirement"
  else
    # Keep the invalid requirement test independent of the blank-line case.
    printf 'healthy==1.0\n%s\tfixture-stack\n' "$requirement" >"$uv_grammar_manifest"
    : >"$uv_trace"
    UV_TEST_TRACE="$uv_trace" DOTFILES_FORCE_REINSTALL=1 expect_failure "$tmp_dir/uv-grammar.err" run_uv_grammar_installer
    assert_file_contains "$tmp_dir/uv-grammar.err" 'invalid uv tool entry'
    [[ ! -s "$uv_trace" ]] || fail_test "Invalid requirement reached uv: $requirement"
    expect_failure "$tmp_dir/uv-render.err" render_uv_grammar ""
    assert_file_contains "$tmp_dir/uv-render.err" 'invalid uv tool entry'
  fi
done <"$uv_grammar_cases"
printf 'healthy==1.0\noptional\t\r\n' >"$uv_grammar_manifest"
expect_failure "$tmp_dir/uv-render.err" render_uv_grammar ""
assert_file_contains "$tmp_dir/uv-render.err" 'unknown stack'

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
# Snapshot files present in the worktree, including untracked files, in an isolated Git fixture.
# The fixture commit never changes the working repository or its index.
# The checkout can belong to a different user in a CI container.
git -c safe.directory="$repo_root" -C "$repo_root" ls-files -z --cached --others --exclude-standard \
  | while IFS= read -r -d '' bootstrap_entry; do
    if [[ -e "$repo_root/$bootstrap_entry" || -L "$repo_root/$bootstrap_entry" ]]; then
      printf '%s\0' "$bootstrap_entry"
    fi
  done >"$bootstrap_fixture/files"
tar -C "$repo_root" -cf "$bootstrap_fixture/source.tar" --null -T "$bootstrap_fixture/files"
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
    exit "${BOOTSTRAP_TEST_CHILD_EXIT:-0}"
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
    BOOTSTRAP_TEST_CHILD_EXIT="${BOOTSTRAP_TEST_CHILD_EXIT:-0}" \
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
for identity_option in --name --email; do
  for invalid_identity in 'one,two' $'one\ntwo'; do
    assert_bootstrap_status 2 "$identity_option" "$invalid_identity"
    assert_file_contains "$bootstrap_fixture/command.err" 'Name and email cannot contain commas or line breaks.'
    [[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Rejected identity reached chezmoi init or apply'
  done
done
assert_bootstrap_status 2 --name first --name second
assert_file_contains "$bootstrap_fixture/command.err" 'Duplicate option: --name'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Duplicate option reached chezmoi init or apply'
assert_bootstrap_status 2 --email
assert_file_contains "$bootstrap_fixture/command.err" 'Missing or invalid value for --email'
[[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Missing option value reached chezmoi init or apply'

assert_bootstrap_checkout_rejected() {
  assert_bootstrap_status 1 --repo "$bootstrap_remote" "$@"
  assert_file_contains "$bootstrap_fixture/command.err" "Checkout $bootstrap_checkout has a different origin, branch, or uncommitted changes."
  [[ ! -e "$bootstrap_fixture/init.log" ]] || fail_test 'Rejected checkout reached chezmoi init or apply'
}
printf '\nfixture change\n' >>"$bootstrap_checkout/bootstrap/manifests/git-min-version.txt"
assert_bootstrap_checkout_rejected
git -C "$bootstrap_checkout" show HEAD:bootstrap/manifests/git-min-version.txt >"$bootstrap_checkout/bootstrap/manifests/git-min-version.txt"
: >"$bootstrap_checkout/fixture-untracked"
assert_bootstrap_checkout_rejected
rm "$bootstrap_checkout/fixture-untracked"
assert_bootstrap_checkout_rejected --branch fixture-other

BOOTSTRAP_TEST_CHILD_EXIT=37 assert_bootstrap_status 37 --repo "$bootstrap_remote"
[[ "$(cat "$bootstrap_fixture/init.log")" == "init|--source=$bootstrap_checkout|--apply|LC_ALL=$bootstrap_locale" ]] \
  || fail_test 'First-time bootstrap did not forward the exit from its only init call'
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
BOOTSTRAP_TEST_CHILD_EXIT=37 assert_bootstrap_status 37 --repo "$bootstrap_remote"
[[ "$(cat "$bootstrap_fixture/init.log")" == "apply|--source=$bootstrap_checkout|" ]] \
  || fail_test 'Bootstrap did not forward the exit from its only apply call'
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
bootstrap_brew_order="$(smoke_brew_lookup_order "$bootstrap_dir/install.sh")"
[[ "$bootstrap_brew_order" == "$(smoke_brew_lookup_order "$xdg_resolver")" ]] || fail_test 'Bootstrap Homebrew lookup order differs from the XDG owner'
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

smoke_phase "Exercising bootstrap prerequisite installation with isolated package managers..."
prerequisite_template="$bootstrap_fixture/prerequisites"
mkdir -p "$prerequisite_template"
cat >"$prerequisite_template/git" <<'STUB'
#!/bin/sh
exec "$PREREQUISITE_GIT" "$@"
STUB
cat >"$prerequisite_template/manager" <<'STUB'
#!/bin/sh
command_name="${0##*/}"
{
  printf '%s' "$command_name"
  printf ' [%s]' "$@"
  printf '\n'
} >>"$PREREQUISITE_LOG"
case "$command_name" in
  brew)
    cp "$PREREQUISITE_GIT_STUB" "${0%/*}/git"
    cp "$PREREQUISITE_CHEZMOI" "${0%/*}/chezmoi"
    ;;
  curl)
    case "$2" in
      https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)
        printf '%s\n' 'printf "homebrew installer\n" >>"$PREREQUISITE_LOG"; cp "$PREREQUISITE_MANAGER" "$PREREQUISITE_BREW"'
        ;;
      https://get.chezmoi.io)
        printf '%s\n' 'printf "chezmoi installer [%s] [%s]\n" "$1" "$2" >>"$PREREQUISITE_LOG"; cp "$PREREQUISITE_CHEZMOI" "$2/chezmoi"'
        ;;
      *) exit 91 ;;
    esac
    ;;
  apt-get)
    [ "${DEBIAN_FRONTEND:-}" = noninteractive ] || exit 92
    if [ "$1" = install ]; then cp "$PREREQUISITE_GIT_STUB" "$PREREQUISITE_BIN/git"; fi
    ;;
  pacman)
    cp "$PREREQUISITE_GIT_STUB" "$PREREQUISITE_BIN/git"
    cp "$PREREQUISITE_CHEZMOI" "$PREREQUISITE_BIN/chezmoi"
    ;;
  sudo) exec "$@" ;;
  *) exit 93 ;;
esac
STUB
chmod +x "$prerequisite_template/"{git,manager}
run_bootstrap_prerequisite_case() {
  local scenario="$1" os="$2" expected="$3" status=0 fixture bin brew
  shift 3
  fixture="$prerequisite_template/$scenario"
  bin="$fixture/bin"
  brew="$fixture/opt/homebrew/bin/brew"
  mkdir -p "$bin" "${brew%/*}" "$fixture/home"
  # Map absolute Homebrew prefixes and set the read-only Bash EUID in the fixture only.
  map_smoke_brew_prefixes "$bootstrap_dir/install.sh" "$fixture" \
    | sed 's/((EUID != 0))/((FIXTURE_EUID != 0))/g' >"$fixture/install.sh"
  [[ "$(grep -Fc '((FIXTURE_EUID != 0))' "$fixture/install.sh")" == 2 ]] \
    || fail_test 'Expected to substitute EUID in both Linux bootstrap prerequisite branches'
  for prerequisite_command in awk cp dirname env mkdir mktemp rm sed sh; do
    ln -s "$(command -v "$prerequisite_command")" "$bin/$prerequisite_command"
  done
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$os" >"$bin/uname"
  chmod +x "$bin/uname"
  for prerequisite_stub in "$@"; do
    case "$prerequisite_stub" in
      brew) cp "$prerequisite_template/manager" "$brew" ;;
      *) ln -s "$prerequisite_template/manager" "$bin/$prerequisite_stub" ;;
    esac
  done
  : >"$fixture/prerequisites.log"
  env -i HOME="$fixture/home" PATH="$bin" TMPDIR="$fixture" FIXTURE_EUID=1000 OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO=1 \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null BOOTSTRAP_LOG="$fixture/init.log" \
    PREREQUISITE_LOG="$fixture/prerequisites.log" PREREQUISITE_BIN="$bin" PREREQUISITE_BREW="$brew" \
    PREREQUISITE_MANAGER="$prerequisite_template/manager" PREREQUISITE_GIT="$(command -v git)" \
    PREREQUISITE_GIT_STUB="$prerequisite_template/git" \
    PREREQUISITE_CHEZMOI="$bootstrap_bin/chezmoi" /bin/bash "$fixture/install.sh" --repo "$bootstrap_remote" \
    >"$fixture/out" 2>"$fixture/err" || status=$?
  [[ "$status" == "$expected" ]] || fail_test "$scenario exited $status, expected $expected: $(<"$fixture/err")"
  if [[ "$expected" == 0 ]]; then
    [[ "$(cat "$fixture/init.log")" == "init|--source=$fixture/home/.local/share/chezmoi|--apply|LC_ALL=unset" ]] \
      || fail_test "$scenario failed to find the installed tools and run init once"
  else
    [[ ! -e "$fixture/init.log" && ! -s "$fixture/prerequisites.log" ]] \
      || fail_test "$scenario invoked a prerequisite installer or chezmoi"
  fi
}

run_bootstrap_prerequisite_case brew-present Darwin 0 brew curl
run_bootstrap_prerequisite_case brew-missing Darwin 0 curl
run_bootstrap_prerequisite_case apt-sudo Linux 0 apt-get sudo curl
run_bootstrap_prerequisite_case apt-no-sudo Linux 1 apt-get curl
run_bootstrap_prerequisite_case pacman-sudo Linux 0 pacman sudo curl
run_bootstrap_prerequisite_case no-manager Linux 1
run_bootstrap_prerequisite_case unsupported FreeBSD 1
assert_file_contains "$prerequisite_template/apt-no-sudo/err" 'sudo is required'
assert_file_contains "$prerequisite_template/no-manager/err" 'Unsupported Linux package manager; apt-get or pacman is required.'
assert_file_contains "$prerequisite_template/unsupported/err" 'Unsupported operating system.'

assert_prerequisite_calls() {
  local scenario="$1"
  shift
  printf '%s\n' "$@" | cmp -s - "$prerequisite_template/$scenario/prerequisites.log" \
    || fail_test "Unexpected prerequisite call sequence for $scenario: $(<"$prerequisite_template/$scenario/prerequisites.log")"
}
assert_prerequisite_calls brew-present 'brew [install] [git] [chezmoi]'
assert_prerequisite_calls brew-missing \
  'curl [-fsSL] [https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh]' \
  'homebrew installer' 'brew [install] [git] [chezmoi]'
assert_prerequisite_calls apt-sudo \
  'sudo [env] [DEBIAN_FRONTEND=noninteractive] [apt-get] [update]' 'apt-get [update]' \
  'sudo [env] [DEBIAN_FRONTEND=noninteractive] [apt-get] [install] [-y] [--no-install-recommends] [git] [ca-certificates]' \
  'apt-get [install] [-y] [--no-install-recommends] [git] [ca-certificates]' \
  'curl [-fsSL] [https://get.chezmoi.io]' "chezmoi installer [-b] [$prerequisite_template/apt-sudo/home/.local/bin]"
assert_prerequisite_calls pacman-sudo \
  'sudo [pacman] [-S] [--needed] [--noconfirm] [git] [chezmoi]' 'pacman [-S] [--needed] [--noconfirm] [git] [chezmoi]'

smoke_phase "Checking the Go installer and the CI-only apply guard..."
# The Go installer must parse and execute on Bash 3.2 through its normal CLI.
installer_fixture="$tmp_dir/installer-output"
mkdir -p "$installer_fixture/bin" "$installer_fixture/home" \
  "$installer_fixture/old-go/bin" "$installer_fixture/selected-go/bin"
for fixture_command in awk bash dirname mkdir mktemp rm sed; do
  ln -s "$(command -v "$fixture_command")" "$installer_fixture/bin/$fixture_command"
done
cat >"$installer_fixture/bin/mise" <<'EOF'
#!/bin/bash
[[ "$PWD" == / && "$*" == "which go" ]] || exit 1
printf '%s\n' "${GO_EXECUTABLE_FIXTURE:-$HOME/../selected-go/bin/go}"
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
printf '%s\n' "$*" >>"$HOME/go.calls"
case "$*" in
  'env GOBIN')
    [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} ]] || exit 1
    case "${GO_QUERY_FIXTURE:-explicit}" in
      explicit) printf '%s\n' "$HOME/install tools" ;;
      failure) printf 'fixture GOBIN query failed\n' >&2; exit 7 ;;
    esac
    ;;
  'env GOPATH')
    [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} ]] || exit 1
    if [[ "$GO_QUERY_FIXTURE" == gopath-failure ]]; then
      printf 'fixture GOPATH query failed\n' >&2
      exit 7
    fi
    printf '%s\n' "$HOME/first Go path:$HOME/second Go path"
    ;;
  'env GOVERSION')
    [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} ]] || exit 1
    printf '%s\n' "${GOVERSION-go1.99.0}"
    ;;
  'env GOOS')
    [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} ]] || exit 1
    printf '%s\n' "${GOOS-darwin}"
    ;;
  'env GOARCH')
    [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} ]] || exit 1
    printf '%s\n' "${GOARCH-arm64}"
    ;;
  'version -m '*)
    [[ "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} && "$3" == "$HOME/install tools/fixture" ]] || exit 1
    cat "$HOME/go.build-info"
    exit "${GO_BUILD_INFO_STATUS:-0}"
    ;;
  *)
    printf 'stub go: %s\n' "$*"
    [[ ! ${GOBIN+x} && ! ${GOPATH+x} ]] || exit 1
    ;;
esac
EOF
chmod +x "$installer_fixture/bin/mise" \
  "$installer_fixture/old-go/bin/go" "$installer_fixture/selected-go/bin/go"
printf '  example.com/fixture@v1.2.3  # pinned\n' >"$installer_fixture/go.txt"
for path_go in old-go selected-go; do
  : >"$installer_fixture/home/go.calls"
  env -i PATH="$installer_fixture/$path_go/bin:$installer_fixture/bin" HOME="$installer_fixture/home" \
    GOROOT="$installer_fixture/old-go" NO_COLOR=1 \
    bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt" >"$installer_fixture/go.out" 2>&1 \
    || fail_test "Go installer failed with $path_go first on PATH: $(<"$installer_fixture/go.out")"
  assert_file_contains "$installer_fixture/go.out" 'stub go: install example.com/fixture@v1.2.3'
  [[ -d "$installer_fixture/home/install tools" && ! -e "$installer_fixture/home/go/bin" ]] \
    || fail_test 'Go installer did not create the directory from go env GOBIN'
  [[ "$(grep -Fxc 'env GOBIN' "$installer_fixture/home/go.calls")" == 1 ]] \
    || fail_test 'Go installer must query the selected Go for GOBIN once'
  assert_file_not_contains "$installer_fixture/home/go.calls" 'version -m '
done
go_fixture_home="$installer_fixture/home"
go_fixture_binary="$go_fixture_home/install tools/fixture"
go_fixture_spec='example.com/fixture@v1.2.3'
ln -s "$(command -v cat)" "$installer_fixture/bin/cat"
touch "$go_fixture_binary"
for go_case in current toolchain version path os arch missing-os missing-arch duplicate-os duplicate-arch \
  unreadable duplicate-path duplicate-module non-executable; do
  fixture_toolchain='go1.99.0'
  fixture_version='v1.2.3'
  fixture_import='example.com/fixture'
  fixture_os=darwin
  fixture_arch=arm64
  fixture_status=0
  chmod +x "$go_fixture_binary"
  case "$go_case" in
    toolchain) fixture_toolchain='go1.98.0' ;;
    version) fixture_version='v1.2.2' ;;
    path) fixture_import='example.com/other' ;;
    os) fixture_os=linux ;;
    arch) fixture_arch=amd64 ;;
    unreadable) fixture_status=1 ;;
    non-executable) chmod -x "$go_fixture_binary" ;;
  esac
  {
    printf '%s: %s\n\tpath\t%s\n\tmod\texample.com/fixture\t%s\th1:fixture\n' \
      "$go_fixture_binary" "$fixture_toolchain" "$fixture_import" "$fixture_version"
    if [[ "$go_case" != missing-os ]]; then
      printf '\tbuild\tGOOS=%s\n' "$fixture_os"
    fi
    if [[ "$go_case" != missing-arch ]]; then
      printf '\tbuild\tGOARCH=%s\n' "$fixture_arch"
    fi
    case "$go_case" in
      duplicate-os) printf '\tbuild\tGOOS=%s\n' "$fixture_os" ;;
      duplicate-arch) printf '\tbuild\tGOARCH=%s\n' "$fixture_arch" ;;
      duplicate-path) printf '\tpath\texample.com/other\n' ;;
      duplicate-module) printf '\tmod\texample.com/other\tv1.2.2\n' ;;
    esac
  } >"$go_fixture_home/go.build-info"
  : >"$go_fixture_home/go.calls"
  env -i PATH="$installer_fixture/bin" HOME="$go_fixture_home" NO_COLOR=1 \
    GOFLAGS=-json GOROOT=/stale-go GOTOOLCHAIN=auto GO_BUILD_INFO_STATUS="$fixture_status" \
    bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt" >"$installer_fixture/go.out" 2>&1 \
    || fail_test "Go installer failed for $go_case: $(<"$installer_fixture/go.out")"
  for fixture_go_key in GOVERSION GOOS GOARCH; do
    [[ "$(grep -Fxc "env $fixture_go_key" "$go_fixture_home/go.calls")" == 1 ]] \
      || fail_test "Go installer must query the selected Go for $fixture_go_key once"
  done
  if [[ "$go_case" == non-executable ]]; then
    assert_file_not_contains "$go_fixture_home/go.calls" 'version -m '
  else
    assert_file_contains "$go_fixture_home/go.calls" "version -m $go_fixture_binary"
  fi
  if [[ "$go_case" == current ]]; then
    assert_file_contains "$installer_fixture/go.out" "$go_fixture_spec is already up to date (go1.99.0)"
    assert_file_not_contains "$go_fixture_home/go.calls" "install $go_fixture_spec"
  else
    assert_file_contains "$go_fixture_home/go.calls" "install $go_fixture_spec"
    assert_file_not_contains "$installer_fixture/go.out" 'is already up to date'
  fi
done
for fixture_go_key in GOVERSION GOOS GOARCH; do
  for fixture_go_value in '' $'first\nsecond'; do
    : >"$go_fixture_home/go.calls"
    expect_failure "$installer_fixture/go.err" env -i PATH="$installer_fixture/bin" HOME="$go_fixture_home" \
      NO_COLOR=1 "$fixture_go_key=$fixture_go_value" \
      bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt"
    assert_file_contains "$installer_fixture/go.err" "could not resolve a single value with 'go env $fixture_go_key'"
    assert_file_not_contains "$go_fixture_home/go.calls" 'install '
  done
done
expect_failure "$installer_fixture/go.err" env -i PATH="$installer_fixture/bin" \
  HOME="$installer_fixture/home" NO_COLOR=1 GO_EXECUTABLE_FIXTURE="$installer_fixture/selected-go/bin" \
  bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt"
assert_file_contains "$installer_fixture/go.err" "could not resolve the mise-selected Go"
: >"$installer_fixture/home/go.calls"
env -i PATH="$installer_fixture/bin" HOME="$installer_fixture/home" NO_COLOR=1 GO_QUERY_FIXTURE=empty GOFLAGS=-json \
  bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt" >"$installer_fixture/go.out" 2>&1 \
  || fail_test "Go installer failed when GOBIN was empty: $(<"$installer_fixture/go.out")"
assert_file_contains "$installer_fixture/go.out" 'stub go: install example.com/fixture@v1.2.3'
[[ -d "$installer_fixture/home/first Go path/bin" && ! -e "$installer_fixture/home/second Go path" ]] \
  || fail_test 'Go installer did not use the first GOPATH entry when GOBIN was empty'
[[ "$(grep -Fxc 'env GOPATH' "$installer_fixture/home/go.calls")" == 1 ]] \
  || fail_test 'Go installer must query the selected Go for GOPATH once when GOBIN is empty'
for go_failed_query in failure gopath-failure; do
  : >"$installer_fixture/home/go.calls"
  expect_failure "$installer_fixture/go.err" env -i PATH="$installer_fixture/bin" \
    HOME="$installer_fixture/home" NO_COLOR=1 GO_QUERY_FIXTURE="$go_failed_query" \
    bash "$script_dir/install-go-tools.sh" "$installer_fixture/go.txt"
  if [[ "$go_failed_query" == failure ]]; then
    assert_file_contains "$installer_fixture/go.err" 'fixture GOBIN query failed'
    assert_file_not_contains "$installer_fixture/home/go.calls" 'env GOPATH'
  else
    assert_file_contains "$installer_fixture/go.err" 'fixture GOPATH query failed'
  fi
  assert_file_not_contains "$installer_fixture/home/go.calls" 'install '
done
installer_bootstrap_env="$(fixture_bootstrap_env "$installer_fixture/home")"
mkdir -p "${installer_bootstrap_env%/*}"
cat >"$installer_bootstrap_env" <<'EOF'
export CI=true
printf 'loaded\n' >"$HOME/ci-overlay-loaded"
EOF
expect_failure "$installer_fixture/ci-guard.err" env -i PATH="$installer_fixture/bin" \
  HOME="$installer_fixture/home" bash "$script_dir/ci-apply.sh" false false
assert_file_contains "$installer_fixture/ci-guard.err" "$plain_error_label $script_dir/ci-apply.sh applies to"
[[ ! -e "$installer_fixture/home/ci-overlay-loaded" ]] || fail_test "CI guard loaded bootstrap.env before refusing"

ci_install_status=0
env -i PATH="$installer_fixture/bin" HOME="$installer_fixture/home" \
  bash "$script_dir/ci-install-linux.sh" 2>"$installer_fixture/ci-install-guard.err" || ci_install_status=$?
[[ "$ci_install_status" == 2 ]] || fail_test "CI installer without CI=true must exit 2, got $ci_install_status"
assert_file_contains "$installer_fixture/ci-install-guard.err" "$plain_error_label $script_dir/ci-install-linux.sh runs a live bootstrap"

ci_install_status=0
env -i PATH="$installer_fixture/bin" HOME="$installer_fixture/home" CI=true \
  bash "$script_dir/ci-install-linux.sh" --unexpected 2>"$installer_fixture/ci-install-args.err" || ci_install_status=$?
[[ "$ci_install_status" == 2 ]] || fail_test "CI installer with an unexpected argument must exit 2, got $ci_install_status"
assert_file_contains "$installer_fixture/ci-install-args.err" "$plain_error_label Usage: $script_dir/ci-install-linux.sh (no arguments)"

smoke_phase 'Mirroring a shallow Git checkout for the public installer...'
ci_mirror_fixture="$tmp_dir/ci-installer-mirror"
mkdir -p "$ci_mirror_fixture/bin" "$ci_mirror_fixture/home"
ci_mirror_tip="$(git -C "$bootstrap_snapshot" \
  -c user.name='Smoke Fixture' -c user.email=fixture@example.invalid \
  -c commit.gpgsign=false commit-tree 'HEAD^{tree}' -p HEAD -m 'test: add a shallow boundary')"
git -C "$bootstrap_snapshot" update-ref refs/heads/ci-mirror-fixture "$ci_mirror_tip"
git clone --quiet --depth 1 --branch ci-mirror-fixture "file://$bootstrap_snapshot" "$ci_mirror_fixture/shallow"
[[ "$(git -C "$ci_mirror_fixture/shallow" rev-parse --is-shallow-repository)" == true ]] \
  || fail_test 'The CI installer mirror fixture is not a shallow clone'
cat >"$ci_mirror_fixture/bin/docker" <<'STUB'
#!/bin/bash
set -euo pipefail
for argument in "$@"; do
  case "$argument" in
    *:/mnt/ci-repo.git:ro)
      git -C "${argument%:/mnt/ci-repo.git:ro}" rev-parse --verify refs/heads/ci-tested >"$CI_MIRROR_HEAD_FILE"
      exit
      ;;
  esac
done
exit 1
STUB
chmod +x "$ci_mirror_fixture/bin/docker"
ln -s "$(type -P git)" "$ci_mirror_fixture/bin/git"
env -i PATH="$ci_mirror_fixture/bin:/usr/bin:/bin" HOME="$ci_mirror_fixture/home" GIT_CONFIG_NOSYSTEM=1 \
  CI=true TMPDIR="$ci_mirror_fixture" CI_MIRROR_HEAD_FILE="$ci_mirror_fixture/mirror-head" \
  bash "$ci_mirror_fixture/shallow/bootstrap/scripts/ci-install-linux.sh" \
  || fail_test 'The CI installer could not mirror the shallow checkout'
[[ "$(<"$ci_mirror_fixture/mirror-head")" == "$(git -C "$ci_mirror_fixture/shallow" rev-parse HEAD)" ]] \
  || fail_test 'The installer mirror differs from the shallow checkout HEAD'

log_phase_done
