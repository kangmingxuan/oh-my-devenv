#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Synthetic CI apply, uninstall, restore, and evidence validation.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Checking the CI recovery probe..."
# Exercise the desktop round trip and the fresh-shell PATH probe with stubbed
# apply, checker, uninstall, and env commands.
ci_probe="$tmp_dir/ci-probe"
ci_probe_scripts="$ci_probe/bootstrap/scripts"
ci_probe_bin="$ci_probe/bin"
ci_probe_home="$ci_probe/home"
mkdir -p "$ci_probe_scripts" "$ci_probe_bin" "$ci_probe_home"/{go,custom-go}/bin
cp "$script_dir"/{ci-apply,check-report,common,go-path,install-agent-clis,local-overlays,stack-selection,uv-tools}.sh "$ci_probe_scripts/"
cp -R "$repo_root/bootstrap/manifests" "$ci_probe/bootstrap/"
printf '%s\n' 'fixture-uv-tool' >"$ci_probe/bootstrap/manifests/ecosystem/uv-tools.txt"
mkdir -p "$ci_probe/dot_local/share/oh-my-devenv"
map_smoke_brew_prefixes "$xdg_resolver" "$ci_probe" >"$ci_probe/dot_local/share/oh-my-devenv/xdg.sh"
printf '%s\n' $'fixture-core\thttps://installer.invalid/sh\thttps://installer.invalid/ps1\talways' \
  $'fixture-ui\thttps://installer.invalid/sh\thttps://installer.invalid/ps1\tdesktop' \
  >"$ci_probe/bootstrap/manifests/ecosystem/agent-clis.txt"
cat >"$ci_probe_scripts/omd.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ "${3:-}" == uninstall ]]; then
  [[ "$4 $5" == '--confirm --no-backup' ]]
  rm "$HOME/.zshrc" "$HOME/.config/mise/config.toml"
  : >"$HOME/uninstalled"
  exit 0
fi
if [[ "${3:-}" == restore ]]; then
  [[ "$4" == fixture && -f "$HOME/uninstalled" ]]
  if [[ "${5:-}" == --apply ]]; then
    source "${0%/*}/common.sh"
    backup="$(oh_my_devenv_first_run_backup_root)/$4$HOME"
    cp "$backup/.zshrc" "$HOME/"
    cp "$backup/.config/mise/config.toml" "$HOME/.config/mise/"
    if [[ "$CI_PROBE_BAD_REPORT" == corrupt ]]; then printf 'extra\n' >>"$HOME/.zshrc"; fi
    if [[ "$CI_PROBE_BAD_REPORT" == corrupt-mise ]]; then printf 'extra\n' >>"$HOME/.config/mise/config.toml"; fi
    printf '  restored %q\n' "$HOME/.zshrc" "$HOME/.config/mise/config.toml"
  else
    case "$CI_PROBE_BAD_REPORT" in
      valid)
        mkdir -p "${RUNNER_WORKSPACE%/*}/_temp"
        printf 'step output\n' >"${RUNNER_WORKSPACE%/*}/_temp/output"
        ln -s output "${RUNNER_WORKSPACE%/*}/_temp/link"
        printf 'worker log\n' >>"$HOME/actions-runner/_diag/Worker.log"
        ;;
      writes) : >"$HOME/.config/mise/config.toml" ;;
      new-directory) mkdir "$HOME/.unexpected" ;;
      edits-unmanaged) printf 'edited\n' >"$HOME/unmanaged file" ;;
    esac
    printf '  restore %q\n' "$HOME/.zshrc" "$HOME/.config/mise/config.toml"
  fi
  exit 0
fi
[[ "$#" == 5 && "$1" == --config && -f "$2" && "$3 $4 $5" == 'check --format json' ]]
if [[ "${CI_PROBE_BAD_REPORT:-}" == invalid ]]; then printf '{}\n'; exit 0; fi
source "${0%/*}/check-report.sh"
check_format=json
check_has_error=false
check_records=()
check_catalog="$(read_check_catalog "${0%/*}/../manifests/checks.tsv")"
if [[ -f "$HOME/uninstalled" ]]; then
  report_check system.version error 'Unrelated failure.'
  if [[ "$CI_PROBE_BAD_REPORT" == managed-files-enum-error ]]; then
    report_check managed.files error 'Could not list managed files. Check the source and configuration.'
  elif [[ "$CI_PROBE_BAD_REPORT" != missing-files-error ]]; then
    report_check managed.files error "Missing managed file '.fixture'. Run chezmoi apply."
  fi
  if [[ "$CI_PROBE_BAD_REPORT" != wrong-id ]]; then report_check managed.omd error 'Missing launcher.'; fi
  if [[ "$CI_PROBE_BAD_REPORT" == wrong-status ]]; then
    report_check runtime.mise warn 'mise toolchain: missing config.'
  elif [[ "$CI_PROBE_BAD_REPORT" == wrong-subject ]]; then
    report_check runtime.mise ok 'mise toolchain: synthetic success.'
    report_check runtime.mise error 'mise current: version probe failed.'
  else
    report_check runtime.mise error 'mise toolchain: missing config.'
  fi
  if [[ "$CI_PROBE_BAD_REPORT" != empty ]]; then write_check_report; fi
  if [[ "$CI_PROBE_BAD_REPORT" == wrong-exit ]]; then exit 0; fi
  exit 1
fi
for id in config.selection system.packages managed.files managed.omd shell.assets shell.completions ecosystem.go ecosystem.uv; do
  if [[ "${CI_PROBE_BAD_REPORT:-}" != "$id" ]]; then report_check "$id" ok 'Synthetic required check.'; fi
done
if [[ "${CI_PROBE_BAD_REPORT:-}" == skipped-required ]]; then report_check ecosystem.uv skip 'Synthetic skipped probe.'; fi
report_check runtime.mise ok 'mise toolchain: synthetic probe.'
if [[ "${CI_PROBE_BAD_REPORT:-}" != missing-mise-current ]]; then report_check runtime.mise ok 'mise current: synthetic probe.'; fi
if [[ "${CI_PROBE_BAD_REPORT:-}" == duplicate-mise ]]; then report_check runtime.mise ok 'mise current: duplicate probe.'; fi
report_check system.version ok 'chezmoi: synthetic version probe.'
if [[ "${CI_PROBE_BAD_REPORT:-}" != missing-git ]]; then report_check system.version ok 'git: synthetic version probe.'; fi
report_check system.version ok 'mise: synthetic version probe.'
if [[ "${CI_PROBE_BAD_REPORT:-}" == duplicate-version ]]; then report_check system.version warn 'chezmoi: duplicate version probe.'; fi
if [[ "$CI_PROBE_DESKTOP" == true ]]; then
  if [[ "${CI_PROBE_BAD_REPORT:-}" != missing-ghostty ]]; then report_check system.version ok 'ghostty: synthetic version probe.'; fi
  report_check desktop.packages ok 'Synthetic desktop packages.'
  report_check desktop.assets ok 'Synthetic desktop assets.'
fi
if [[ -n "${CI_PROBE_AGENT_LOG:-}" ]]; then
  if [[ "${CI_PROBE_BAD_REPORT:-}" != core ]]; then report_check agents.cli ok 'Agent CLI fixture-core: synthetic version.'; fi
  if [[ "$CI_PROBE_DESKTOP" != true ]]; then
    report_check agents.cli skip 'Agent CLI fixture-ui: desktop is disabled.'
  elif [[ "${CI_PROBE_BAD_REPORT:-}" != ui ]]; then
    report_check agents.cli ok 'Agent CLI fixture-ui: synthetic version.'
  fi
  if grep -q herdr-app "${0%/*}/../manifests/ecosystem/agent-clis.txt" &&
    [[ "${CI_PROBE_BAD_REPORT:-}" != arch ]]; then
    report_check agents.cli skip 'Agent CLI herdr-app: architecture is unsupported.'
  fi
fi
case "${CI_PROBE_BAD_REPORT:-}" in
  schema-*) write_check_report | sed "s/\"schemaVersion\":1/\"schemaVersion\":${CI_PROBE_BAD_REPORT#schema-}/" ;;
  *) write_check_report ;;
esac
if [[ "${CI_PROBE_BAD_REPORT:-}" == exit ]]; then exit 1; fi
EOF
cat >"$ci_probe_scripts/uninstall.sh" <<'EOF'
#!/bin/bash
: >"$HOME/uninstalled"
EOF
cat >"$ci_probe_bin/chezmoi" <<'EOF'
#!/bin/bash
set -euo pipefail
case "$1" in
  execute-template) exit 0 ;;
  apply)
    [[ $# == 2 && "$2" == --source=* ]]
    backup="$HOME/.local/state/chezmoi-first-run-backup/fixture$HOME"
    if [[ -f "$HOME/uninstalled" || ! -d "$backup" ]]; then
      if [[ ! -f "$HOME/uninstalled" || "${CI_PROBE_SKIP_RESTORE:-}" != true ]]; then
        cat "${CI_PROBE_DESKTOP_LOG:-/dev/null}"
      fi
      rm -f "$HOME/uninstalled"
      mkdir -p "$backup/.config/mise"
      cp "$HOME/.zshrc" "$backup/"
      cp "$HOME/.config/mise/config.toml" "$backup/.config/mise/"
      cat "${CI_PROBE_AGENT_LOG:-/dev/null}"
    fi
    printf '%s\n' 'Installing shell completions...'
    ;;
  --config=*)
    exec "$REAL_CI_CHEZMOI" "$@"
    ;;
  --source=*)
    [[ "$2 $3" == 'state get-bucket' && -f "$HOME/uninstalled" ]]
    printf '{}\n'
    ;;
  *) exit 1 ;;
esac
EOF
cat >"$ci_probe_bin/env" <<'EOF'
#!/bin/bash
[[ "$1" == -i && "$2" == HOME=* && "$3" == PATH=* ]] || exit 1
printf '%s\n' "${3#PATH=}" >"$HOME/probe-path"
printf '%s\n' "${!#}" >>"$HOME/probe-names"
EOF
chmod +x "$ci_probe_bin"/{chezmoi,env}
run_ci_recovery_probe() {
  local probe_home="$ci_probe/recovery-$1"
  mkdir -p "$probe_home/work/repo" "$probe_home/actions-runner/_diag"
  printf 'seeded\n' >"$probe_home/unmanaged file"
  env -i CI=true HOME="$probe_home" TMPDIR="$ci_probe" PATH="$ci_probe_bin:/usr/bin:/bin" \
    RUNNER_WORKSPACE="$probe_home/work/repo" \
    REAL_CI_CHEZMOI="$(command -v chezmoi)" CI_PROBE_BAD_REPORT="$1" CI_PROBE_DESKTOP=false \
    CI_RECOVERY_DRILL=true GITHUB_OUTPUT="$ci_probe/$1.evidence" bash "$ci_probe_scripts/ci-apply.sh" false false
}
run_ci_recovery_probe valid >"$ci_probe/recovery.log" 2>&1 \
  || fail_test "Synthetic recovery failed: $(<"$ci_probe/recovery.log")"
assert_file_contains "$ci_probe/recovery-valid/work/_temp/output" 'step output'
assert_file_contains "$ci_probe/recovery-valid/actions-runner/_diag/Worker.log" 'worker log'
recovery_phases="$(cut -d= -f1 "$ci_probe/valid.evidence" | paste -sd ' ' -)"
[[ "$recovery_phases" == 'healthy uninstall diagnosis preview restore reapply final' ]] \
  || fail_test "Incomplete recovery phases: $recovery_phases"
recovery_summary() {
  env -i PATH="$PATH" GITHUB_STEP_SUMMARY="$ci_probe/summary-$1" HEALTHY=pass UNINSTALL=pass \
    DIAGNOSIS=pass PREVIEW=pass RESTORE=pass REAPPLY=pass FINAL="$1" \
    bash "$script_dir/ci-recovery-summary.sh" fixture
}
recovery_summary pass
assert_file_contains "$ci_probe/summary-pass" '| fixture | pass | pass | pass | pass | pass | pass | pass |'
expect_failure "$ci_probe/summary.err" recovery_summary ''
assert_file_contains "$ci_probe/summary-" '| missing |'
for invalid in wrong-id missing-files-error managed-files-enum-error wrong-status wrong-subject empty wrong-exit writes new-directory edits-unmanaged corrupt; do
  expect_failure "$ci_probe/$invalid.err" run_ci_recovery_probe "$invalid"
  case "$invalid" in
    writes | new-directory | edits-unmanaged)
      assert_file_contains "$ci_probe/$invalid.err" 'Restore preview changed the destination'
      assert_file_not_contains "$ci_probe/$invalid.evidence" 'preview=pass'
      case "$invalid" in
        writes) assert_file_contains "$ci_probe/$invalid.err" '/.config/mise/config.toml' ;;
        new-directory) assert_file_contains "$ci_probe/$invalid.err" '/.unexpected' ;;
        edits-unmanaged) assert_file_contains "$ci_probe/$invalid.err" '/unmanaged file' ;;
      esac
      ;;
    corrupt)
      assert_file_contains "$ci_probe/$invalid.err" 'Restore bytes do not match the seed and snapshot:'
      assert_file_contains "$ci_probe/$invalid.evidence" 'preview=pass'
      ;;
    *) assert_file_contains "$ci_probe/$invalid.err" 'Expected exit 1' ;;
  esac
done
recovery_status=0
run_ci_recovery_probe corrupt-mise >"$ci_probe/corrupt-mise.out" 2>"$ci_probe/corrupt-mise.err" || recovery_status=$?
[[ "$recovery_status" == 1 ]] || fail_test "Expected corrupt mise restore to exit 1, got $recovery_status"
assert_file_contains "$ci_probe/corrupt-mise.err" 'Restore bytes do not match the seed and snapshot:'
assert_file_contains "$ci_probe/corrupt-mise.err" '/.config/mise/config.toml'
assert_file_contains "$ci_probe/corrupt-mise.evidence" 'preview=pass'
assert_file_not_contains "$ci_probe/corrupt-mise.evidence" 'restore=pass'
assert_file_not_contains "$ci_probe/corrupt-mise.evidence" 'reapply=pass'
assert_file_not_contains "$ci_probe/corrupt-mise.out" 'Reapply the baseline'
printf '%s\n' '# pre-existing zshrc' | cmp -s - "$ci_probe/recovery-corrupt-mise/.zshrc" \
  || fail_test 'The second-file corruption probe changed the restored zshrc'
run_ci_desktop_probe() {
  local probe_home="$ci_probe/$1"
  mkdir -p "$probe_home"
  env -i CI=true HOME="$probe_home" TMPDIR="$ci_probe" PATH="$ci_probe_bin:/usr/bin:/bin" \
    REAL_CI_CHEZMOI="$(command -v chezmoi)" CI_PROBE_BAD_REPORT="${4:-}" CI_PROBE_DESKTOP=true \
    CI_PROBE_DESKTOP_LOG="$2" CI_PROBE_SKIP_RESTORE="${3:-false}" \
    bash "$ci_probe_scripts/ci-apply.sh" true false
}
# Collect genuine hook evidence while the installers are stubs.
desktop_hook_source="$tmp_dir/desktop-hook-source"
copy_writable_smoke_source "$smoke_source" "$desktop_hook_source"
for installer in install-brew-packages install-apt-packages install-maple-mono-font; do
  rm "$desktop_hook_source/bootstrap/scripts/$installer.sh"
  printf '#!/bin/sh\nexit 0\n' >"$desktop_hook_source/bootstrap/scripts/$installer.sh"
done
desktop_hook=run_onchange_after_22-install-desktop-assets
for desktop_platform in "ubuntu|$supported_linux_chezmoi_data" "macos|$darwin_chezmoi_data" "wsl|$wsl_chezmoi_data"; do
  desktop_hook_render="$tmp_dir/desktop-hook-${desktop_platform%%|*}"
  render_smoke_hook "$desktop_hook" "$desktop_hook_render" "${desktop_platform#*|}" "$desktop_hook_source"
  env -i HOME="$HOME" PATH=/usr/bin:/bin NO_COLOR=1 bash "$desktop_hook_render" >"$desktop_hook_render.log" 2>&1 \
    || fail_test "Desktop hook failed for ${desktop_platform%%|*}: $(<"$desktop_hook_render.log")"
done
for desktop_platform in ubuntu macos; do
  desktop_hook_log="$tmp_dir/desktop-hook-$desktop_platform.log"
  run_ci_desktop_probe "$desktop_platform" "$desktop_hook_log" >"$ci_probe/$desktop_platform.log" 2>&1 \
    || fail_test "$desktop_platform desktop CI round trip failed: $(<"$ci_probe/$desktop_platform.log")"
  assert_file_contains "$ci_probe/$desktop_platform.log" 'Round trip passed.'
done
expect_failure "$ci_probe/desktop-skipped.err" run_ci_desktop_probe skipped "$tmp_dir/desktop-hook-wsl.log"
assert_file_contains "$ci_probe/desktop-skipped.err" 'apply-first.log.'
assert_file_contains "$ci_probe/desktop-skipped.err" 'the desktop installation branch did not run'
expect_failure "$ci_probe/desktop-restore.err" run_ci_desktop_probe restore-skipped \
  "$tmp_dir/desktop-hook-ubuntu.log" true
assert_file_contains "$ci_probe/desktop-restore.err" 'apply-restore.log.'
assert_file_contains "$ci_probe/desktop-restore.err" 'the desktop installation branch did not run'
run_ci_agent_probe() {
  local fixture_home="$ci_probe/$1" desktop="$2" log="$3"
  mkdir -p "$fixture_home/core" "$fixture_home/go/bin" "$fixture_home/custom-go/bin"
  ln -s "$fixture_home/core" "$fixture_home/core-alias"
  env -i CI=true HOME="$fixture_home" TMPDIR="$ci_probe" HC_INSTALL_DIR="$fixture_home/core" GOPATH="$fixture_home/custom-go" \
    PATH="$fixture_home/go/bin:$fixture_home/custom-go/bin:$fixture_home/core:$fixture_home/core-alias:$ci_probe_bin:/usr/bin:/bin" \
    REAL_CI_CHEZMOI="$(command -v chezmoi)" CI_PROBE_BAD_REPORT="${4:-}" CI_PROBE_DESKTOP="$desktop" \
    CI_PROBE_DESKTOP_LOG="$tmp_dir/desktop-hook-ubuntu.log" CI_PROBE_AGENT_LOG="$log" \
    bash "$ci_probe_scripts/ci-apply.sh" "$desktop" true
}
for selection in false true; do
  agent_log="$ci_probe/agents-$selection.log"
  {
    echo '==> Installing agent CLIs...'
    echo '==> Vendor setup...'
    echo '  [ok] Agent CLI fixture-core: installed; launcher fixture-core'
    if [[ "$selection" == true ]]; then echo '  [info] Agent CLI fixture-ui: skipped installer; launcher fixture-ui'; fi
    echo '==> Installing shell completions...'
  } >"$agent_log"
  run_ci_agent_probe "agents-$selection" "$selection" "$agent_log" >"$ci_probe/round-trip-$selection.log" 2>&1
  expected_names='fixture-core'
  if [[ "$selection" == true ]]; then expected_names+=$'\nfixture-ui'; fi
  [[ "$(<"$ci_probe/agents-$selection/probe-path")" == "$ci_probe_bin:/usr/bin:/bin"
    && "$(<"$ci_probe/agents-$selection/probe-names")" == "$expected_names" ]] || fail_test 'Wrong fresh-shell PATH or probe list'
done
expect_failure "$ci_probe/missing-ui.err" run_ci_agent_probe missing-ui true "$ci_probe/agents-true.log" ui
assert_file_contains "$ci_probe/missing-ui.err" 'The standalone check did not confirm fixture-ui.'
expect_failure "$ci_probe/missing-core.err" run_ci_agent_probe missing-core false "$ci_probe/agents-false.log" core
assert_file_contains "$ci_probe/missing-core.err" 'The standalone check did not confirm fixture-core.'
for bad_report in invalid exit managed.files managed.omd ecosystem.go ecosystem.uv skipped-required missing-mise-current duplicate-mise \
  missing-git missing-ghostty duplicate-version missing-files-error managed-files-enum-error schema-1.0 schema-1e0 schema-0.99999999999999999; do
  bad_report_status=0
  run_ci_desktop_probe "$bad_report" "$desktop_hook_log" false "$bad_report" \
    >/dev/null 2>"$ci_probe/$bad_report.err" || bad_report_status=$?
  [[ "$bad_report_status" == 1 ]] || fail_test "Expected $bad_report to exit 1, got $bad_report_status"
  case "$bad_report" in
    exit) report_diagnostic='The standalone environment check failed after apply.' ;;
    invalid | schema-*) report_diagnostic='The standalone environment check did not return a valid report.' ;;
    missing-files-error | managed-files-enum-error) report_diagnostic='Expected exit 1 and errors for managed.files (missing)' ;;
    *) report_diagnostic='The standalone environment check omitted required evidence or returned an invalid finding.' ;;
  esac
  assert_file_contains "$ci_probe/$bad_report.err" "$report_diagnostic"
done
expect_failure "$ci_probe/unexpected-agent.err" run_ci_agent_probe unexpected-agent false "$ci_probe/agents-true.log"
assert_file_contains "$ci_probe/unexpected-agent.err" 'Unexpected desktop exclusion or activity for fixture-ui.'
sed '/fixture-ui: skipped installer/d' "$ci_probe/agents-true.log" >"$ci_probe/no-install.log"
expect_failure "$ci_probe/no-install.err" run_ci_agent_probe no-install true "$ci_probe/no-install.log"
assert_file_contains "$ci_probe/no-install.err" 'Hook 51 did not record an install or skip for fixture-ui.'

# Use the adapter's public command only in a synthetic inventory. Keep the runner's
# desktop branch selected and vary native architecture independently of Hook 22.
printf '%s\n' $'herdr-app\thttps://fixture.invalid/sh\thttps://fixture.invalid/ps1\tdesktop' \
  >>"$ci_probe/bootstrap/manifests/ecosystem/agent-clis.txt"
cat >"$ci_probe_bin/uname" <<'EOF'
#!/bin/bash
case "$1" in -s) echo Darwin ;; -m) echo x86_64 ;; esac
EOF
printf '#!/bin/sh\nexit 1\n' >"$ci_probe_bin/sysctl"
chmod +x "$ci_probe_bin/"{uname,sysctl}
skip_notice='  [skip] Agent CLI herdr-app: skipped (unsupported architecture: macOS Intel x86_64).'
awk -v notice="$skip_notice" '/^==> (Installing agent CLIs)/ { print; print notice; next } { print }' \
  "$ci_probe/agents-true.log" >"$ci_probe/intel.log"
run_ci_agent_probe intel true "$ci_probe/intel.log" >"$ci_probe/intel-round-trip.log" 2>&1
[[ "$(<"$ci_probe/intel/probe-names")" == $'fixture-core\nfixture-ui' ]] || fail_test 'Fresh shell probed the excluded Intel GUI'
expect_failure "$ci_probe/missing-skip.err" run_ci_agent_probe missing-install-skip true "$ci_probe/agents-true.log"
assert_file_contains "$ci_probe/missing-skip.err" 'Unexpected or unconfirmed architecture exclusion for herdr-app'
expect_failure "$ci_probe/missing-skip.err" run_ci_agent_probe missing-json-skip true "$ci_probe/intel.log" arch
assert_file_contains "$ci_probe/missing-skip.err" 'Unexpected or unconfirmed architecture exclusion for herdr-app'

log_phase_done
