# shellcheck shell=bash

smoke_phase "Testing the Unix omd launcher and dispatcher..."
# Reuse the healthy checker fixture for both ways into the real checker.
(
  # The dispatcher uses pwd -P. Match its spelling in the literal path stubs.
  check_root="$(cd "$check_root" && pwd -P)"
  cp "$script_dir"/{omd,backup-root}.sh "$check_root/bootstrap/scripts/"
  mkdir -p "$check_root/home/.local/share/oh-my-devenv"
  cp "$check_root/dot_local/share/oh-my-devenv/xdg.sh" "$check_root/home/.local/share/oh-my-devenv/"
  ln -s "$check_root/data/mise" "$check_root/home/.local/share/mise"
  printf 'sourceDir = "%s"\n' "$check_root" >"$check_root/omd.toml"
  cat "$check_config" >>"$check_root/omd.toml"
  check_config="$check_root/omd.toml"
  for entry in direct launcher; do
    if [[ "$entry" == direct ]]; then
      check_args=(bash "$check_root/bootstrap/scripts/check.sh" --format json "$check_config")
    else
      check_args=("$checker_omd" --config "$check_config" check --format json)
    fi
    for data_case in unset absolute relative; do
      case "$data_case" in
        unset) data_args=(-u XDG_DATA_HOME) ;;
        absolute) data_args=("XDG_DATA_HOME=$check_root/data") ;;
        relative) data_args=(XDG_DATA_HOME=relative/data) ;;
      esac
      result=0
      run_check_fixture "$darwin_chezmoi_data" env "${data_args[@]}" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
      if [[ "$result" != 0 ]] || ! validate_check_fixture_rows; then
        cat "$check_stderr" >&2
        fail_test "$entry $data_case XDG_DATA_HOME returned $result or invalid JSON"
      fi
      diagnostics="$(awk -F '\t' '$4=="warn" || $4=="error" {print $1, $4}' "$check_root/check.tsv")"
      if [[ "$data_case" == relative ]]; then
        [[ "$diagnostics" == 'config.xdg warn' ]] || fail_test "$entry unexpected findings: $diagnostics"
        printf 'WARNING: ignoring relative XDG_DATA_HOME=relative/data; using %s/.local/share\n' "$check_root/home" \
          | cmp - "$check_stderr"
      else
        [[ -z "$diagnostics" && ! -s "$check_stderr" ]] || fail_test "$entry $data_case produced diagnostics"
      fi
      if [[ "$entry" == direct ]]; then
        cp "$check_json" "$check_root/$data_case.json"
      else
        cmp "$check_json" "$check_root/$data_case.json"
      fi
    done
    managed_target="$check_root/home/.fixture-last"
    mv "$managed_target" "$managed_target.saved"
    for kind in missing symlink dangling directory; do
      case "$kind" in
        symlink) ln -s "$managed_target.saved" "$managed_target" ;;
        dangling) ln -s "$managed_target.absent" "$managed_target" ;;
        directory) mkdir "$managed_target" ;;
      esac
      result=0
      run_check_fixture "$darwin_chezmoi_data" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
      if [[ "$result" != 1 ]] || ! validate_check_fixture_rows; then
        fail_test "$entry missed $kind managed file or returned invalid JSON"
      fi
      assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\t'
      # shellcheck disable=SC2016
      managed_repair="$(chezmoi --config="$check_config" execute-template --with-stdin \
        '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if and (eq .id "managed.files") (eq .status "error") }}{{ .repair | mustToJson }}{{ end }}{{ end }}' <"$check_json")"
      if [[ "$kind" == missing ]]; then
        managed_diagnostic="Missing managed file '.fixture-last'. Run chezmoi apply."
        assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\tmissing'
        printf -v expected_managed_repair '%q apply %q %q' "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config"
        [[ "$managed_repair" == "$(json_string "$expected_managed_repair")" ]] \
          || fail_test "$entry missing managed file emitted wrong repair: $managed_repair"
      else
        managed_diagnostic="Managed file '.fixture-last' is not a regular file. Move any conflicting entry aside before applying."
        [[ "$managed_repair" == null ]] \
          || fail_test "$entry $kind managed file emitted unexpected repair: $managed_repair"
        if [[ "$entry" == direct ]]; then
          text_exit=0
          run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$check_config" \
            >"$check_root/managed-$kind.log" 2>&1 || text_exit=$?
          [[ "$text_exit" == 1 ]] || fail_test "direct text check accepted $kind managed file"
          assert_file_not_contains "$check_root/managed-$kind.log" 'Repair commands for failed checks'
        fi
      fi
      assert_file_contains "$check_json" "$managed_diagnostic"
      assert_file_contains "$check_stderr" "$managed_diagnostic"
      case "$kind" in
        symlink | dangling) rm "$managed_target" ;;
        directory) rmdir "$managed_target" ;;
      esac
    done
    mv "$managed_target.saved" "$managed_target"
  done
  for kind in invalid linked; do
    if [[ "$kind" == invalid ]]; then
      printf 'bad assignment\n' >"$checker_bootstrap_path"
    else ln -s "$check_root/bootstrap-target" "$checker_bootstrap_path"; fi
    result=0
    run_check_fixture "$darwin_chezmoi_data" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
    [[ "$result" == 1 && -s "$check_stderr" ]] || fail_test "Launcher missed $kind bootstrap.env"
    validate_check_fixture_rows || fail_test "Invalid report for $kind bootstrap.env"
    assert_file_contains "$check_root/check.tsv" $'overlay.audit\toverlay\tuser\terror\t'
    assert_file_contains "$check_json" 'Overlay bootstrap_env:'
    rm "$checker_bootstrap_path"
  done
)

test_omd_update_config() (
  fixture="$tmp_dir/omd update"
  publisher="$fixture/publisher"
  upstream="$fixture/upstream.git"
  checkout="$fixture/checkout"
  config="$fixture/selected.toml"
  update_home="$fixture/home"
  update_env() {
    env HOME="$update_home" XDG_CONFIG_HOME="$update_home/.config" XDG_DATA_HOME="$update_home/.local/share" \
      XDG_STATE_HOME="$update_home/.local/state" XDG_CACHE_HOME="$update_home/.cache" "$@"
  }
  export GIT_ALLOW_PROTOCOL=file
  CHEZMOI_EXECUTABLE="$(command -v chezmoi)"
  export CHEZMOI_EXECUTABLE

  mkdir -p "$update_home/.local/bin" "$update_home/.local/share/oh-my-devenv" "$publisher/bootstrap"
  cp -R "$repo_root"/{.chezmoi.toml.tmpl,.chezmoiignore,.chezmoitemplates,dot_local} "$publisher/"
  cp -R "$repo_root"/bootstrap/{scripts,manifests} "$publisher/bootstrap/"
  inventory="$publisher/bootstrap/manifests/stacks.txt"
  printf 'first\tInstall first stack\n' >"$inventory"
  printf 'before\n' >"$publisher/dot_update-probe"
  git init --quiet -b fixture "$publisher"
  git -C "$publisher" add .
  git -C "$publisher" -c user.name=Fixture -c user.email=test@example.invalid commit -qm initial
  git clone --quiet --bare "$publisher" "$upstream"
  git clone --quiet "$upstream" "$checkout"

  update_env chezmoi --source="$checkout" --config="$config" init --no-tty \
    --promptString 'Git author name=Fixture,Git author email address=test@example.invalid' \
    --promptBool 'Install desktop baseline=false,Install first stack=false'
  {
    printf 'sourceDir = "%s"\n' "$checkout"
    cat "$config"
    printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s/custom state"\n' "$fixture"
  } >"$fixture/expected.toml"
  cp "$fixture/expected.toml" "$config"
  launcher="$update_home/.local/bin/omd"
  update_env chezmoi --config="$config" apply --exclude=scripts "$launcher" "$update_home/.local/share/oh-my-devenv/xdg.sh"
  # Plain update can execute hooks. Keep the publisher free of bootstrap hooks.
  [[ ! -e "$publisher/.chezmoiscripts" ]] || fail_test 'update fixture contains bootstrap hooks'
  update_env "$launcher" --config "$config" update
  cmp "$fixture/expected.toml" "$config" || fail_test 'omd update changed the selected config'
  update_env "$launcher" --config "$config" where >"$fixture/where"
  assert_file_contains "$fixture/where" "backup_root: $fixture/custom state/chezmoi-first-run-backup"
  cmp "$publisher/dot_update-probe" "$update_home/.update-probe"

  printf 'updated\n' >"$publisher/dot_update-probe"
  git -C "$publisher" -c user.name=Fixture -c user.email=test@example.invalid commit -qam 'update probe'
  git -C "$upstream" fetch --quiet "$publisher" fixture:fixture
  update_env "$launcher" --config "$config" update
  cmp "$fixture/expected.toml" "$config"
  cmp "$publisher/dot_update-probe" "$update_home/.update-probe"

  printf 'second\tInstall second stack\n' >>"$inventory"
  printf 'after\n' >"$publisher/dot_update-probe"
  git -C "$publisher" -c user.name=Fixture -c user.email=test@example.invalid commit -qam 'require second stack'
  git -C "$upstream" fetch --quiet "$publisher" fixture:fixture
  expect_failure "$fixture/error" update_env "$launcher" --config "$config" update
  assert_file_contains "$fixture/error" 'requires a boolean stacks.second'
  cmp "$publisher/dot_update-probe" "$checkout/dot_update-probe"
  cmp "$fixture/expected.toml" "$config"
  [[ "$(cat "$update_home/.update-probe")" == updated ]] || fail_test 'guard changed the managed target'
)
test_omd_update_config

test_omd() (
  omd_fixture="$tmp_dir/omd fixture"
  omd_source="$omd_fixture/source checkout"
  real_omd_chezmoi="$(command -v chezmoi)"
  omd_home="$omd_fixture/home [test]"
  omd_xdg_config="$omd_home/.config"
  omd_xdg_data="$omd_home/.local/share"
  omd_xdg_state="$omd_home/.local/state"
  omd_bin="$omd_home/.local/bin"
  launcher="$omd_bin/omd"
  omd_config="$omd_xdg_config/chezmoi/chezmoi.toml"
  omd_calls="$omd_fixture/calls"
  omd_env() {
    HOME="$omd_home" XDG_CONFIG_HOME="$omd_xdg_config" XDG_DATA_HOME="$omd_xdg_data" \
      XDG_STATE_HOME="$omd_xdg_state" XDG_CACHE_HOME="$omd_home/.cache" \
      MISE_SHIMS_DIR="$omd_fixture/shims" \
      REAL_OMD_CHEZMOI="$real_omd_chezmoi" OMD_CALLS="$omd_calls" CHEZMOI_EXECUTABLE='' "$@"
  }
  mkdir -p "$omd_bin" "${omd_config%/*}"
  git clone --quiet --shared "$repo_root" "$omd_source"
  git -C "$omd_source" checkout --quiet -B omd-fixture HEAD
  git -C "$omd_source" update-ref refs/remotes/origin/omd-fixture HEAD
  git -C "$omd_source" branch --set-upstream-to=origin/omd-fixture >/dev/null
  cp "$repo_root"/bootstrap/scripts/{omd,common,uninstall}.sh "$omd_source/bootstrap/scripts/"
  cp "$repo_root/bootstrap/scripts/backup-root.sh" "$omd_source/bootstrap/scripts/"
  cp "$repo_root/.chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" "$omd_source/.chezmoiscripts/"
  cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$omd_source/dot_local/share/oh-my-devenv/"
  mkdir -p "$omd_source/dot_local/bin"
  cp "$repo_root"/dot_local/bin/* "$omd_source/dot_local/bin/"
  # Exercise worktree code. Test update's dirty check with other tracked files.
  git -C "$omd_source" update-index --assume-unchanged bootstrap/scripts/{omd,common,uninstall}.sh \
    .chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl dot_local/bin/executable_omd dot_local/share/oh-my-devenv/xdg.sh
  {
    printf 'sourceDir = "%s"\npersistentState = "%s/state.boltdb"\n' "$omd_source" "$omd_fixture"
    printf '[data]\ndesktopBaseline = false\n'
    stack_fixture_data toml false
  } >"$omd_config"
  omd_env "$real_omd_chezmoi" --config="$omd_config" apply "$launcher"
  case "$(uname -s)" in
    Darwin) omd_stat=(/usr/bin/stat -f %Lp) ;;
    *) omd_stat=(stat -c %a) ;;
  esac
  [[ "$("${omd_stat[@]}" "$launcher")" == 755 ]] || fail_test 'omd must deploy with mode 0755'
  mkdir -p "$omd_xdg_data/oh-my-devenv"
  map_smoke_brew_prefixes "$xdg_resolver" "$omd_fixture" >"$omd_xdg_data/oh-my-devenv/xdg.sh"
  cat >"$omd_bin/chezmoi" <<'STUB'
#!/bin/bash
case "${2:-} ${3:-}" in
  'dump-config --format=json') setup_probe=script-env ;;
  'execute-template {{ .chezmoi.configFile }}') setup_probe=config-path ;;
  *) setup_probe='' ;;
esac
if [[ -n "$setup_probe" && "${OMD_TEST_CHEZMOI_FAIL:-}" == "$setup_probe" ]]; then
  printf 'fixture chezmoi %s failed\n' "$setup_probe" >&2
  exit 29
fi
if [[ "${OMD_TEST_CHEZMOI_NOTICE:-}" == yes ]]; then
  case "${1:-} ${2:-}" in
    *' dump-config' | *' execute-template') printf 'fixture chezmoi notice\n' >&2 ;;
  esac
fi
for token in "$@"; do
  if [[ "$token" == update ]]; then
    printf '%s\n' "$@" >>"$OMD_CALLS"
    exit 17
  fi
done
exec "$REAL_OMD_CHEZMOI" "$@"
STUB
  chmod +x "$omd_bin/chezmoi"
  # Keep the real chezmoi off PATH. The launcher must prepend its own bin.
  omd_run() {
    PATH="${omd_test_path:-/usr/bin:/bin}" omd_env "$launcher" "$@"
  }
  omd_expect() {
    local expected="$1" actual=0
    shift
    omd_run "$@" >"$omd_fixture/stdout" 2>"$omd_fixture/stderr" || actual=$?
    if [[ "$actual" -ne "$expected" ]]; then
      cat "$omd_fixture/stdout" "$omd_fixture/stderr"
      fail_test "omd $* returned $actual instead of $expected"
    fi
  }

  helper="$omd_xdg_data/oh-my-devenv/xdg.sh"
  mv "$helper" "$helper.saved"
  omd_expect 1 where
  assert_file_contains "$omd_fixture/stderr" "$helper"
  assert_file_contains "$omd_fixture/stderr" 'chezmoi apply'
  mkdir "$helper"
  omd_expect 1 where
  assert_file_contains "$omd_fixture/stderr" "$helper"
  rmdir "$helper"
  mv "$helper.saved" "$helper"

  omd_expect 0 --help
  assert_file_contains "$omd_fixture/stdout" 'omd doctor'
  omd_expect 0 help doctor
  grep -Fxq '  omd doctor' "$omd_fixture/stdout"
  doctor_skill=.agents/skills/devenv-doctor/SKILL.md
  mkdir -p "$omd_source/${doctor_skill%/*}"
  cp "$repo_root/$doctor_skill" "$omd_source/$doctor_skill"
  (
    # The dispatcher must need only the skill, even without a checker.
    mv "$omd_source/bootstrap/scripts/check.sh" "$omd_fixture/check.saved"
    cp -R "$omd_home" "$omd_fixture/before-doctor"
    omd_expect 0 doctor
    cmp "$repo_root/$doctor_skill" "$omd_fixture/stdout"
    [[ ! -s "$omd_fixture/stderr" ]] || fail_test 'doctor wrote diagnostics'
    diff -r "$omd_fixture/before-doctor" "$omd_home"
    omd_expect 2 doctor --format json
    [[ ! -s "$omd_fixture/stdout" ]] || fail_test 'doctor printed output on usage error'
    mv "$omd_source/$doctor_skill" "$omd_fixture/skill.saved"
    omd_expect 1 doctor
    assert_file_contains "$omd_fixture/stderr" "$doctor_skill"
    [[ ! -s "$omd_fixture/stdout" ]] || fail_test 'doctor printed a missing skill'
    ln -s "$omd_fixture/skill.saved" "$omd_source/$doctor_skill"
    omd_expect 1 doctor
    assert_file_contains "$omd_fixture/stderr" "$doctor_skill"
    [[ ! -s "$omd_fixture/stdout" ]] || fail_test 'doctor printed a linked skill'
    rm "$omd_source/$doctor_skill"
    mv "$omd_fixture/skill.saved" "$omd_source/$doctor_skill"
    mv "$omd_fixture/check.saved" "$omd_source/bootstrap/scripts/check.sh"
  )
  # Restore the tracked fixture before testing the update dirty-check.
  git -C "$omd_source" restore -- "$doctor_skill"
  omd_expect 0 --help
  assert_file_contains "$omd_fixture/stdout" 'omd overlay init <id>'
  assert_file_contains "$omd_fixture/stdout" 'omd restore [<timestamp>] [--apply]'
  omd_expect 0 help update
  assert_file_contains "$omd_fixture/stdout" 'omd update'
  assert_file_not_contains "$omd_fixture/stdout" 'omd check'
  omd_expect 2
  omd_expect 2 Check
  omd_expect 2 --confi "$omd_config" where
  omd_expect 2 --config
  omd_expect 2 --config=
  omd_expect 2 --help update
  omd_expect 2 where --config="$omd_config"
  omd_expect 2 check --format
  omd_expect 2 check --format text
  omd_expect 2 check --format json extra
  [[ ! -s "$omd_fixture/stdout" && -s "$omd_fixture/stderr" ]] \
    || fail_test 'Invalid JSON check arguments violated the stream contract'
  omd_expect 0 help restore
  assert_file_contains "$omd_fixture/stdout" 'omd restore [<timestamp>] [--apply]'
  omd_expect 0 restore --help
  omd_env "$BASH" "$omd_source/bootstrap/scripts/omd.sh" help check >"$omd_fixture/stdout"
  grep -Fxq '  omd check [--format json]' "$omd_fixture/stdout" || fail_test 'Direct dispatcher invocation did not print help'

  dispatcher="$omd_source/bootstrap/scripts/omd.sh"
  manifest="$omd_source/bootstrap/manifests/local-overlays.tsv"
  mv "$dispatcher" "$dispatcher.saved"
  omd_expect 1 where
  assert_file_contains "$omd_fixture/stderr" "$omd_source"
  omd_expect 0 -h
  assert_file_contains "$omd_fixture/stdout" 'Initialize the oh-my-devenv source'
  ln -s "$dispatcher.saved" "$dispatcher"
  omd_expect 1 where
  assert_file_contains "$omd_fixture/stderr" "$omd_source"
  rm "$dispatcher"
  cat >"$dispatcher" <<'STUB'
printf '%s\n' "$@"
exit 23
STUB
  omd_expect 23 --config "$omd_config" fixture-command 'two words'
  [[ "$(cat "$omd_fixture/stdout")" == '--config'$'\n'"$omd_config"$'\nfixture-command\ntwo words' ]] \
    || fail_test 'Thin launcher changed the argument vector for a dispatcher-only command'
  mv "$manifest" "$manifest.saved"
  ln -s "$manifest.saved" "$manifest"
  omd_expect 1 fixture-command
  assert_file_contains "$omd_fixture/stderr" "$omd_source"
  mv "$manifest.saved" "$manifest"
  mv "$dispatcher.saved" "$dispatcher"

  mkdir "$omd_fixture/bash-only"
  ln -s "$BASH" "$omd_fixture/bash-only/bash"
  mv "$omd_bin/chezmoi" "$omd_fixture/chezmoi.saved"
  omd_test_path="$omd_fixture/bash-only" omd_expect 1 where
  assert_file_contains "$omd_fixture/stderr" 'unresolved'
  omd_test_path="$omd_fixture/bash-only" omd_expect 0 -h
  assert_file_contains "$omd_fixture/stdout" 'Initialize the oh-my-devenv source'
  mv "$omd_fixture/chezmoi.saved" "$omd_bin/chezmoi"

  omd_expect 0 --config "$omd_config" where
  assert_file_contains "$omd_fixture/stdout" "source: $omd_source"
  assert_file_contains "$omd_fixture/stdout" "config: $omd_config"
  assert_file_contains "$omd_fixture/stdout" 'config_exists: true'
  assert_file_contains "$omd_fixture/stdout" "destination: $omd_home"
  assert_file_contains "$omd_fixture/stdout" "backup_root: $omd_xdg_state/chezmoi-first-run-backup"
  omd_branch="$(git -C "$omd_source" symbolic-ref --short HEAD)"
  assert_file_contains "$omd_fixture/stdout" "branch: $omd_branch"
  assert_file_contains "$omd_fixture/stdout" "$(git -C "$omd_source" rev-parse --short HEAD)"

  printf '\n' >>"$omd_source/README.md"
  omd_expect 1 update
  assert_file_contains "$omd_fixture/stderr" 'release-channels'
  git -C "$omd_source" show HEAD:README.md >"$omd_source/README.md"
  git -C "$omd_source" checkout --quiet --detach
  omd_expect 1 update
  omd_expect 0 where
  assert_file_contains "$omd_fixture/stdout" 'branch: detached'
  git -C "$omd_source" checkout --quiet "$omd_branch"
  git -C "$omd_source" branch --unset-upstream
  omd_expect 1 update
  [[ ! -e "$omd_calls" ]] || fail_test 'update reached chezmoi for an unsafe checkout'
  git -C "$omd_source" branch --set-upstream-to="origin/$omd_branch" >/dev/null
  omd_expect 17 --config="$omd_config" update
  assert_file_contains "$omd_fixture/stdout" "Updating $omd_branch from origin/$omd_branch"
  omd_git_root="$(cd "$omd_source" && pwd -P)"
  [[ "$(cat "$omd_calls")" == "--config=$omd_config"$'\n'"--source=$omd_git_root"$'\nupdate' ]] \
    || fail_test 'omd update did not delegate once with the bound source and config'
  cp "$repo_root/.chezmoiignore" "$omd_source/"
  cp "$repo_root/bootstrap/scripts/local-overlays.sh" "$omd_source/bootstrap/scripts/"

  cat >"$omd_source/bootstrap/scripts/check.sh" <<'STUB'
#!/bin/bash
printf '%s\n' "$#" "$@"
exit 19
STUB
  omd_expect 19 --config "$omd_config" check
  [[ "$(cat "$omd_fixture/stdout")" == 1$'\n'"$omd_config" ]] || fail_test 'omd check changed the config argument'
  omd_expect 19 --config "$omd_config" check --format json
  [[ "$(cat "$omd_fixture/stdout")" == $'3\n--format\njson\n'"$omd_config" ]] \
    || fail_test 'omd check did not forward JSON format and selected config'
  omd_expect 19 check

  cat >"$omd_source/bootstrap/scripts/check.sh" <<'STUB'
#!/bin/bash
[[ "$#" == 3 && "$1" == --format && "$2" == json && -f "$3" ]] || exit 91
printf '%s\n' '{"schemaVersion":1,"checks":[{"id":"config.selection","layer":"config","owner":"user","status":"ok","detail":"Fixture configuration verified.","repair":null}]}'
STUB
  (
    export OMD_TEST_CHEZMOI_NOTICE=yes
    export TMPDIR="$omd_fixture/check temp"
    mkdir "$TMPDIR"
    omd_expect 0 --config "$omd_config" check --format json
    [[ ! -s "$omd_fixture/stderr" ]] || fail_test 'Clean JSON check through omd wrote to stderr'
    [[ "$(wc -l <"$omd_fixture/stdout" | tr -d '[:space:]')" == 1 ]] || fail_test 'omd did not return one JSON line'
    check_report_rows "$omd_config" <"$omd_fixture/stdout" >"$omd_fixture/check.tsv"
    assert_file_contains "$omd_fixture/check.tsv" $'config.selection\tconfig\tuser\tok\t'
    [[ -z "$(ls -A "$TMPDIR")" ]] || fail_test 'Clean JSON check left temporary files'
    for setup_probe in script-env config-path; do
      OMD_TEST_CHEZMOI_FAIL="$setup_probe" omd_expect 1 --config "$omd_config" check --format json
      [[ ! -s "$omd_fixture/stdout" ]] || fail_test 'Failed JSON setup wrote to stdout'
      assert_file_contains "$omd_fixture/stderr" "fixture chezmoi $setup_probe failed"
      if [[ "$setup_probe" == config-path ]]; then
        assert_file_not_contains "$omd_fixture/stderr" 'fixture chezmoi notice'
      fi
      [[ -z "$(ls -A "$TMPDIR")" ]] || fail_test 'Failed JSON setup left temporary files'
    done
  )

  parity_source="$omd_fixture/check fixture"
  mkdir -p "$parity_source/.chezmoitemplates" "$parity_source/bootstrap/scripts" "$parity_source/bootstrap/manifests" \
    "$parity_source/dot_local/share/oh-my-devenv"
  cp "$repo_root/.chezmoiscripts/run_after_60-check.sh.tmpl" "$parity_source/"
  cp "$repo_root/.chezmoitemplates/"{enabled-stacks,desktop-baseline,stack-enabled,known-stacks,stack-inventory,shell-literal} \
    "$parity_source/.chezmoitemplates/"
  cp "$repo_root/bootstrap/manifests/stacks.txt" "$parity_source/bootstrap/manifests/"
  cp "$repo_root/bootstrap/scripts/"{check,omd,backup-root}.sh "$parity_source/bootstrap/scripts/"
  cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$parity_source/dot_local/share/oh-my-devenv/"
  parity_config="$omd_fixture/check.toml"
  cp "$omd_config" "$parity_config"
  printf '\n[scriptEnv]\nXDG_CONFIG_HOME = "%s"\n' "$omd_fixture/unsupported config" >>"$parity_config"
  hook_exit=0
  omd_env "$real_omd_chezmoi" --config="$parity_config" --source="$parity_source" \
    --destination="$omd_home" apply >"$omd_fixture/hook.log" 2>&1 || hook_exit=$?
  standalone_exit=0
  omd_env "$BASH" "$parity_source/bootstrap/scripts/omd.sh" --config "$parity_config" check \
    >"$omd_fixture/standalone.log" 2>&1 || standalone_exit=$?
  [[ "$hook_exit" == 1 && "$standalone_exit" == "$hook_exit" ]] || fail_test 'Checker exits differ with scriptEnv'
  guard="$(grep -F 'unsupported XDG_CONFIG_HOME=' "$omd_fixture/hook.log")"
  grep -Fxq "$guard" "$omd_fixture/standalone.log" || fail_test 'Standalone checker missed the Hook 60 XDG guard'

  cp "$omd_config" "$parity_config"
  cat >>"$parity_config" <<'EOF'
[scriptEnv]
CHECK_FIXTURE_VALUE = "quote \" backslash \\ 日本語\nsecond line"
CHECK_FIXTURE_EMPTY = ""
EOF
  cat >"$parity_source/bootstrap/scripts/check.sh" <<'STUB'
#!/bin/bash
set -euo pipefail
if [[ $# -eq 3 ]]; then
  selection="$2|$3"
else
  selection="$("$CHEZMOI_EXECUTABLE" --config="$1" --source="${0%/bootstrap/scripts/check.sh}" execute-template \
    '{{ includeTemplate "enabled-stacks" . }}|{{ includeTemplate "desktop-baseline" . }}')"
fi
printf '%q\n' "$1" "$selection" "${CHECK_FIXTURE_VALUE-unset}" "${CHECK_FIXTURE_EMPTY-unset}"
exit 19
STUB
  hook_exit=0
  CHECK_FIXTURE_EMPTY=inherited omd_env "$real_omd_chezmoi" --config="$parity_config" --source="$parity_source" \
    --destination="$omd_home" apply >"$omd_fixture/hook.out" 2>"$omd_fixture/hook.err" || hook_exit=$?
  standalone_exit=0
  CHECK_FIXTURE_EMPTY=inherited omd_env "$BASH" "$parity_source/bootstrap/scripts/omd.sh" --config "$parity_config" check \
    >"$omd_fixture/standalone.out" 2>"$omd_fixture/standalone.err" || standalone_exit=$?
  [[ "$hook_exit" == 1 && "$standalone_exit" == 19 ]] || fail_test 'Checker fixture exit did not reach both callers'
  assert_file_contains "$omd_fixture/hook.err" 'exit status 19'
  cmp "$omd_fixture/hook.out" "$omd_fixture/standalone.out" || fail_test 'Checker inputs differ with scriptEnv'
  [[ "$(tail -1 "$omd_fixture/standalone.out")" == "''" ]] || fail_test 'Unix checker did not receive the empty value'

  cat >"$parity_source/bootstrap/scripts/check.sh" <<'STUB'
#!/bin/bash
printf '%s\n' "$PATH" "$@"
STUB
  cp "$omd_config" "$parity_config"
  mkdir -p "$omd_fixture/no-bash"
  printf '\n[scriptEnv]\nPATH = "%s"\n' "$omd_fixture/no-bash" >>"$parity_config"
  # No launcher prepends the managed directory. The checker sees the configured PATH.
  PATH=/usr/bin:/bin omd_env "$BASH" "$parity_source/bootstrap/scripts/omd.sh" --config "$parity_config" check --format json \
    >"$omd_fixture/standalone.out" 2>"$omd_fixture/standalone.err"
  [[ "$(<"$omd_fixture/standalone.out")" == "$omd_fixture/no-bash"$'\n--format\njson\n'"$parity_config" ]] \
    || fail_test 'Managed chezmoi lookup or absolute Bash launch changed the checker inputs'
  printf '#!/bin/sh\nexit 87\n' >"$omd_fixture/no-bash/bash"
  chmod +x "$omd_fixture/no-bash/bash"
  PATH=/usr/bin:/bin omd_env "$BASH" "$parity_source/bootstrap/scripts/omd.sh" --config "$parity_config" check --format json \
    >"$omd_fixture/standalone.out" 2>"$omd_fixture/standalone.err"
  assert_file_contains "$omd_fixture/standalone.out" "$omd_fixture/no-bash"
  rm "$parity_source/bootstrap/scripts/check.sh"
  standalone_exit=0
  PATH=/usr/bin:/bin omd_env "$BASH" "$parity_source/bootstrap/scripts/omd.sh" --config "$parity_config" check --format json \
    >"$omd_fixture/standalone.out" 2>"$omd_fixture/standalone.err" || standalone_exit=$?
  [[ "$standalone_exit" == 1 && ! -s "$omd_fixture/standalone.out" ]] || fail_test 'JSON launcher failure violated the stream or exit contract'
  assert_file_contains "$omd_fixture/standalone.err" 'Could not launch the environment checker.'

  # Use a synthetic inventory to verify that both paths and example names follow its rows.
  manifest="$omd_source/bootstrap/manifests/local-overlays.tsv"
  cp "$repo_root/bootstrap/scripts/local-overlays.sh" "$omd_source/bootstrap/scripts/"
  counterparts="$omd_source/bootstrap/manifests/local-overlay-counterparts.tsv"
  cp "$repo_root/bootstrap/manifests/local-overlays.tsv" "$manifest"
  cp "$repo_root/bootstrap/manifests/local-overlay-counterparts.tsv" "$counterparts"
  # Validate the real inventory and verify the Unix-facing hints in manifest order.
  omd_expect 0 overlay list
  awk -F '\t' '
    FILENAME == ARGV[1] { if ($0 !~ /^#/ && NF) platform[$1] = $5; next }
    FILENAME == ARGV[2] {
      if (FNR == 1) { if ($0 != "unix_id\twindows_id") exit 1; next }
      if (NF != 2 || platform[$1] != "unix" || platform[$2] != "windows" || seen[$0]++) exit 1
      hints[$2] = hints[$2] (hints[$2] ? ", " : "") $1
      count++
      next
    }
    { state[$1] = $6 }
    END {
      if (!count) exit 1
      for (id in hints) if (state[id] != "unavailable (windows). Try " hints[id] ".") exit 1
    }
  ' "$manifest" "$counterparts" "$omd_fixture/stdout" || fail_test 'Invalid overlay counterparts or Unix hints'
  cp "$manifest" "$omd_fixture/manifest.original"
  printf 'unix_id\twindows_id\nfixture\tforeign\n' >"$counterparts"
  printf '\nexport FIXTURE_IGNORED="<T> <foo.bar>"\n' >>"$omd_source/docs/local-overlay-examples/env.sh.example"
  printf '\nexport FIXTURE_TOKEN="<fixture-token>"\n' >>"$omd_source/docs/local-overlay-examples/secrets.sh.example"
  printf '%s\n' \
    $'fixture\tenv.sh.example\t$HOME/.oh-my-devenv-test/sub/custom\texact\tunix\tstandard' \
    $'secrets\tsecrets.sh.example\t$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh\texact\tunix\tsecret' \
    $'ssh_config\tssh-config.d.corp.conf.example\t$HOME/.ssh/config.d/*.conf\tglob\tboth\tstandard' \
    $'git_hooks\tgit-pre-push.example\t$HOME/.oh-my-devenv-test/hooks/*\tglob\tboth\tstandard' \
    $'foreign\tprofile.local.ps1.example\t$HOME/.other\texact\twindows\tstandard' >"$manifest"
  omd_expect 0 overlay list
  [[ "$(cut -f1 "$omd_fixture/stdout")" == $'id\nfixture\nsecrets\nssh_config\ngit_hooks\nforeign' ]] \
    || fail_test 'overlay list changed the inventory order'
  assert_file_contains "$omd_fixture/stdout" 'unavailable (windows)'
  [[ ! -e "$omd_home/.oh-my-devenv-test" && ! -e "$omd_home/.ssh" ]] || fail_test 'overlay list wrote to HOME'
  for unsupported_xdg in "$omd_fixture/another-config" 'relative' ''; do
    omd_xdg_config="$unsupported_xdg" omd_expect 1 --config "$omd_config" overlay init fixture
    assert_file_contains "$omd_fixture/stderr" "Unsupported XDG_CONFIG_HOME='$unsupported_xdg'"
    [[ ! -e "$omd_home/.oh-my-devenv-test" ]] || fail_test 'omd used a fallback XDG config directory'
  done
  omd_expect 2 overlay init absent
  assert_file_contains "$omd_fixture/stderr" 'Unix IDs: fixture, secrets, ssh_config, git_hooks'
  omd_expect 2 overlay init foreign
  assert_file_contains "$omd_fixture/stderr" 'Try fixture.'
  assert_file_contains "$omd_fixture/stderr" 'Usage: omd'
  for pair in $'unknown\tforeign' $'fixture\tsecrets' $'fixture\tssh_config' $'foreign\tfixture' \
    $'fixture\tforeign' $'fixture\tforeign\t' $'fixture\tforeign\r' ''; do
    printf 'unix_id\twindows_id\nfixture\tforeign\n%s\n' "$pair" >"$counterparts"
    omd_expect 1 overlay list
    assert_file_contains "$omd_fixture/stderr" 'local-overlay-counterparts.tsv'
    [[ ! -s "$omd_fixture/stdout" ]] || fail_test 'Invalid counterpart produced a partial listing'
    omd_expect 1 overlay init fixture
    [[ ! -e "$omd_home/.oh-my-devenv-test" ]] || fail_test 'Invalid counterpart allowed an overlay write'
  done
  cp "$manifest" "$omd_fixture/base-manifest"
  printf '%s\n' \
    $'powershell_secrets\tps-secrets.example\t$HOME/.ps-secrets\texact\twindows\tsecret' \
    $'powershell_profile\tps-profile.example\t$HOME/.ps-profile\texact\twindows\tstandard' \
    $'zshrc\tz.example\t$HOME/.z\texact\tunix\tstandard' \
    $'bashrc\tb.example\t$HOME/.b\texact\tunix\tstandard' \
    $'env\te.example\t$HOME/.e\texact\tunix\tstandard' >>"$manifest"
  printf '%s\n' $'unix_id\twindows_id' $'secrets\tpowershell_secrets' $'zshrc\tpowershell_profile' \
    $'bashrc\tpowershell_profile' $'env\tpowershell_profile' >"$counterparts"
  omd_expect 0 overlay list
  [[ "$(awk -F '\t' '$1=="foreign" {print $6}' "$omd_fixture/stdout")" == 'unavailable (windows)' ]] \
    || fail_test 'Unavailable slot without a counterpart changed its state'
  assert_file_contains "$omd_fixture/stdout" 'unavailable (windows). Try secrets.'
  assert_file_contains "$omd_fixture/stdout" 'unavailable (windows). Try zshrc, bashrc, env.'
  omd_expect 2 overlay init powershell_secrets
  assert_file_contains "$omd_fixture/stderr" 'Try secrets.'
  omd_expect 2 overlay init powershell_profile
  assert_file_contains "$omd_fixture/stderr" 'Try zshrc, bashrc, env.'
  mv "$omd_fixture/base-manifest" "$manifest"
  printf 'unix_id\twindows_id\nfixture\tforeign\n' >"$counterparts"
  omd_expect 2 overlay init fixture --name unrelated
  omd_expect 2 overlay init ssh_config
  omd_expect 2 overlay init git_hooks --name '../escape'
  omd_expect 2 overlay init ssh_config --name 'work.'
  omd_expect 2 overlay init ssh_config --Name fragment
  omd_expect 2 overlay init ssh_config --name fragment --name second
  fixture_overlay="$omd_home/.oh-my-devenv-test/sub/custom"
  swap_parent="${fixture_overlay%/sub/custom}"
  mkdir "$omd_fixture/link-target"
  cat >"$omd_bin/mkdir" <<'STUB'
#!/bin/bash
set -e
command -p mkdir "$@"
if [[ "${@: -1}" == "$OMD_SWAP_PARENT" ]]; then
  command -p rmdir "$OMD_SWAP_PARENT"
  command -p ln -s "$OMD_LINK_TARGET" "$OMD_SWAP_PARENT"
fi
STUB
  chmod +x "$omd_bin/mkdir"
  OMD_SWAP_PARENT="$swap_parent" OMD_LINK_TARGET="$omd_fixture/link-target" omd_expect 1 overlay init fixture
  assert_file_contains "$omd_fixture/stderr" 'Expected a non-linked directory'
  [[ ! -e "$omd_fixture/link-target/sub" ]] || fail_test 'omd created a directory through a replacement link'
  rm "$swap_parent" "$omd_bin/mkdir"
  omd_expect 0 overlay init fixture
  assert_file_not_contains "$omd_fixture/stdout" 'Edit the placeholders'
  cmp "$fixture_overlay" "$omd_source/docs/local-overlay-examples/env.sh.example"
  printf '%s\n' 'operator value' >"$fixture_overlay"
  omd_expect 1 overlay init fixture
  grep -Fxq 'operator value' "$fixture_overlay" || fail_test 'omd overwrote an existing overlay'

  umask 000
  omd_expect 0 overlay init secrets
  assert_file_contains "$omd_fixture/stdout" '[next] Edit the placeholders'
  omd_expect 0 overlay init ssh_config --name fragment
  omd_expect 0 overlay init ssh_config --name second.conf
  omd_expect 0 overlay init git_hooks --name pre-push
  assert_file_contains "$omd_fixture/stdout" '[next] Review the hook and register it in your local Git config.'
  [[ "$("${omd_stat[@]}" "$omd_xdg_config/oh-my-devenv/secrets.sh")" == 600
    && "$("${omd_stat[@]}" "$omd_home/.ssh/config.d/fragment.conf")" == 600
    && "$("${omd_stat[@]}" "$omd_home/.ssh/config.d/second.conf")" == 600
    && "$("${omd_stat[@]}" "$omd_home/.ssh")" == 700
    && "$("${omd_stat[@]}" "$omd_home/.ssh/config.d")" == 700
    && "$("${omd_stat[@]}" "$omd_home/.oh-my-devenv-test/hooks/pre-push")" == 755 ]] \
    || fail_test 'omd overlay init used unsafe modes'
  omd_expect 0 overlay list
  assert_file_contains "$omd_fixture/stdout" '2 active'
  assert_file_contains "$omd_fixture/stdout" $'\tpresent'
  assert_overlay_state() {
    awk -F '\t' -v id="$1" -v state="$2" '$1 == id && $NF == state { found = 1 } END { exit !found }' "$omd_fixture/stdout" \
      || fail_test "Expected overlay $1 to be $2"
  }
  assert_overlay_state secrets present
  for unsafe_mode in 0644 1600; do
    chmod "$unsafe_mode" "$omd_xdg_config/oh-my-devenv/secrets.sh"
    omd_expect 0 overlay list
    assert_overlay_state secrets unsafe
  done
  chmod 0600 "$omd_xdg_config/oh-my-devenv/secrets.sh"

  hook_to_swap="$omd_home/.oh-my-devenv-test/hooks/swap"
  outside_hook="$omd_fixture/link-target/outside-hook"
  printf '%s\n' 'keep outside mode' >"$outside_hook"
  chmod 0600 "$outside_hook"
  cat >"$omd_bin/cat" <<'STUB'
#!/bin/bash
set -e
command -p cat "$@"
command -p rm "$OMD_SWAP_HOOK"
command -p ln -s "$OMD_OUTSIDE_HOOK" "$OMD_SWAP_HOOK"
STUB
  chmod +x "$omd_bin/cat"
  OMD_SWAP_HOOK="$hook_to_swap" OMD_OUTSIDE_HOOK="$outside_hook" omd_expect 1 overlay init git_hooks --name swap
  assert_file_contains "$omd_fixture/stderr" 'Expected a non-linked hook file'
  [[ "$("${omd_stat[@]}" "$outside_hook")" == 600 ]] || fail_test 'omd changed a replacement symlink target mode'
  rm "$hook_to_swap" "$omd_bin/cat"

  dangling="$omd_home/.ssh/config.d/dangling.conf"
  ln -s "$omd_fixture/never-created" "$dangling"
  omd_expect 1 overlay init ssh_config --name dangling
  [[ -L "$dangling" && ! -e "$omd_fixture/never-created" ]] || fail_test 'omd followed a dangling overlay'
  omd_expect 0 overlay list
  assert_overlay_state ssh_config unsafe
  mv "$omd_home/.ssh" "$omd_fixture/ssh"
  ln -s "$omd_fixture/ssh" "$omd_home/.ssh"
  omd_expect 0 overlay list
  assert_overlay_state ssh_config unsafe
  omd_expect 1 overlay init ssh_config --name blocked
  [[ ! -e "$omd_fixture/ssh/config.d/blocked.conf" ]] || fail_test 'omd followed a symlink ancestor'
  cp "$repo_root/bootstrap/scripts/overlay-import.sh" "$omd_source/bootstrap/scripts/"
  pack="$omd_fixture/local pack"
  mkdir -p "$pack/ssh_config"
  printf 'operator replacement\n' >"$pack/fixture"
  printf 'bytes\r\n\000end' >"$pack/ssh_config/team.conf"
  team="$omd_home/.ssh/config.d/team.conf"
  omd_expect 1 overlay import "$pack" --apply
  assert_file_contains "$omd_fixture/stderr" 'non-linked directory'
  [[ ! -e "$omd_fixture/ssh/config.d/team.conf" ]] || fail_test 'import followed a linked ancestor'
  rm "$omd_home/.ssh"
  mv "$omd_fixture/ssh" "$omd_home/.ssh"
  rm "$dangling"

  linked_fragment="$omd_home/.ssh/config.d/linked.conf"
  ln -s "$omd_fixture/link-target" "$linked_fragment"
  omd_expect 0 overlay list
  assert_overlay_state ssh_config unsafe
  rm "$linked_fragment"

  mv "$fixture_overlay" "$omd_fixture/overlay-target"
  chmod 600 "$omd_fixture/overlay-target"
  ln -s "$omd_fixture/overlay-target" "$fixture_overlay"
  ln -s "$omd_fixture/overlay-target" "$linked_fragment"
  bootstrap_overlay="$(HOME="$omd_home" XDG_CONFIG_HOME="$omd_xdg_config" \
    local_overlay_expand "$(local_overlay_location bootstrap_env)" exact)"
  awk -F '\t' '$1 == "bootstrap_env"' "$omd_fixture/manifest.original" >>"$manifest"
  mkdir -p "${bootstrap_overlay%/*}"
  ln -s "$omd_fixture/overlay-target" "$bootstrap_overlay"
  secret_overlay="$omd_xdg_config/oh-my-devenv/secrets.sh"
  mv "$secret_overlay" "$omd_fixture/secret-original"
  ln -s "$omd_fixture/overlay-target" "$secret_overlay"
  omd_expect 0 overlay list
  assert_overlay_state fixture present
  assert_overlay_state ssh_config '3 active'
  assert_overlay_state bootstrap_env unsafe
  assert_overlay_state secrets unsafe
  chmod 000 "$omd_fixture/overlay-target"
  if [[ ! -r "$fixture_overlay" ]]; then
    omd_expect 0 overlay list
    assert_overlay_state fixture unsafe
    assert_overlay_state ssh_config unsafe
  fi
  chmod 600 "$omd_fixture/overlay-target"
  omd_expect 1 overlay init fixture
  omd_expect 1 overlay init ssh_config --name linked
  omd_expect 1 overlay import "$pack" --apply
  assert_file_contains "$omd_fixture/stderr" 'reject'
  [[ -L "$fixture_overlay" && -L "$linked_fragment" && ! -e "$team" ]] || fail_test 'Overlay import changed linked fixture state'
  grep -Fxq 'operator value' "$omd_fixture/overlay-target" || fail_test 'Overlay write changed a symlink target'
  rm "$fixture_overlay" "$linked_fragment" "$bootstrap_overlay" "$secret_overlay"
  mv "$omd_fixture/overlay-target" "$fixture_overlay"
  mv "$omd_fixture/secret-original" "$secret_overlay"

  ln -s "$pack" "$omd_fixture/linked-pack"
  omd_expect 1 overlay import "$omd_fixture/linked-pack/." --apply
  assert_file_contains "$omd_fixture/stderr" 'non-linked local pack'
  omd_expect 0 overlay import "$pack"
  assert_file_contains "$omd_fixture/stdout" 'executable configuration'
  assert_file_contains "$omd_fixture/stdout" $'create\tssh_config/team.conf\t'"$team"
  assert_file_contains "$omd_fixture/stdout" $'conflict-skip\tfixture'
  [[ ! -e "$team" ]] || fail_test 'preview wrote a file'
  printf '%s\n' \
    $'netrc\tprivate.example\t$HOME/.private\texact\tboth\tsecret' \
    $'secretary\tpublic.example\t$HOME/.public\texact\tboth\tstandard' >>"$manifest"
  touch "$pack/secretary"
  omd_expect 0 overlay import "$pack"
  assert_file_contains "$omd_fixture/stdout" $'create\tsecretary\t'
  for bad in secrets netrc foreign absent .extra ssh_config/bad ssh_config/a..b.conf ssh_config/NUL.conf; do
    touch "$pack/$bad"
    omd_expect 1 overlay import "$pack" --apply
    assert_file_contains "$omd_fixture/stderr" 'reject'
    [[ ! -e "$team" ]] || fail_test 'an invalid pack published a file'
    rm "$pack/$bad"
  done
  mkdir "$pack/ssh_config/nested"
  omd_expect 1 overlay import "$pack" --apply
  rmdir "$pack/ssh_config/nested"
  mkfifo "$pack/ssh_config/pipe.conf"
  omd_expect 1 overlay import "$pack" --apply
  rm "$pack/ssh_config/pipe.conf"
  ln -s "$pack/fixture" "$pack/ssh_config/link.conf"
  omd_expect 1 overlay import "$pack" --apply
  rm "$pack/ssh_config/link.conf"
  [[ ! -e "$team" ]] || fail_test 'unsafe pack published a file'
  (
    cd "$omd_fixture"
    mkdir reltmp
    TMPDIR=reltmp/ omd_expect 0 overlay import "$pack" --apply
  )
  [[ -f "$omd_home/.public" ]] || fail_test 'import skipped a standard slot containing secret in its ID'
  cmp "$team" "$pack/ssh_config/team.conf"
  grep -Fxq 'operator value' "$fixture_overlay" || fail_test 'import overwrote an existing overlay'
  [[ "$("${omd_stat[@]}" "$team")" == 600 ]] || fail_test 'import used unsafe mode'

  # Inspect a real child environment without invoking a transport.
  (
    scratch="$omd_fixture/git scratch"
    mkdir "$scratch"
    cat >"$scratch/git" <<'STUB'
#!/bin/bash
env
printf '%s\n' "$@"
STUB
    chmod +x "$scratch/git"
    # shellcheck source=/dev/null
    source "$repo_root/bootstrap/scripts/overlay-import.sh"
    allowed='HTTPS_PROXY https_proxy ALL_PROXY all_proxy NO_PROXY no_proxy GIT_SSL_CAINFO GIT_SSL_CAPATH SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE'
    for key in $allowed; do export "$key=fixture $key"; done
    for key in GIT_SSL_NO_VERIFY GIT_ASKPASS SSH_ASKPASS GIT_SSH_COMMAND GIT_CONFIG_COUNT \
      GIT_CONFIG_GLOBAL GIT_CREDENTIAL_HELPER LD_LIBRARY_PATH; do
      export "$key=blocked"
    done
    dump="$omd_fixture/git-child"
    PATH="$scratch:$PATH" overlay_git probe >"$dump"
    for key in $allowed; do assert_file_contains "$dump" "$key=fixture $key"; done
    for setting in "TMPDIR=$scratch" LC_ALL=C GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      GIT_ALLOW_PROTOCOL=https GIT_TERMINAL_PROMPT=0 core.hooksPath=/dev/null probe; do
      assert_file_contains "$dump" "$setting"
    done
    assert_file_not_contains "$dump" blocked
    HTTPS_PROXY='' PATH="$scratch:$PATH" overlay_git probe >"$dump"
    assert_file_not_contains "$dump" 'HTTPS_PROXY='
  )

  # Substitute only the transport in the fixture copy. Run real Git against
  # a local repository, including bare clone, tree validation and raw blobs.
  remote_pack="$omd_fixture/remote"
  git init -q "$remote_pack"
  mkdir "$remote_pack/git_hooks"
  printf '#!/bin/sh\nexit 1\r\n\000' >"$remote_pack/git_hooks/demo"
  commit_pack() {
    git -C "$remote_pack" add -A
    git -C "$remote_pack" -c user.name=Fixture -c user.email=test@example.invalid commit -qm fixture
  }
  commit_pack
  remote_head="$(git -C "$remote_pack" rev-parse HEAD)"
  url=https://example.invalid/team.git
  omd_expect 2 overlay import "file://$remote_pack"
  for bad_url in http://example.invalid/team https://user:pass@example.invalid/team \
    'https://example.invalid/team?q' 'https://example.invalid/team#ref' https://example.invalid/bad%zz; do
    omd_expect 2 overlay import "$bad_url" --apply
    assert_file_contains "$omd_fixture/stderr" 'credential-free HTTPS Git URL'
  done
  for valid_url in https://example.invalid/team%20space/repo.git 'https://[2001:db8::1]:8443/team'; do
    omd_expect 2 overlay import "$valid_url" --apply
    assert_file_contains "$omd_fixture/stderr" 'Remote apply requires --commit'
  done
  omd_expect 2 overlay import "$pack" --commit "$remote_head"
  import_helper="$omd_source/bootstrap/scripts/overlay-import.sh"
  # Keep the Git URL substitution literal until the fixture runs.
  # shellcheck disable=SC2016
  sed -e 's/GIT_ALLOW_PROTOCOL=https/GIT_ALLOW_PROTOCOL=file/' \
    -e 's/-- "$url" repo/-- "file:\/\/$OMD_REMOTE_PACK" repo/' \
    "$repo_root/bootstrap/scripts/overlay-import.sh" >"$import_helper"
  assert_file_contains "$import_helper" 'GIT_ALLOW_PROTOCOL=file'
  # shellcheck disable=SC2016
  assert_file_contains "$import_helper" 'file://$OMD_REMOTE_PACK'
  export OMD_REMOTE_PACK="$remote_pack"
  omd_expect 2 overlay import "$url" --apply
  omd_expect 2 overlay import "$url" --apply --commit 1234
  omd_expect 0 overlay import "$url"
  assert_file_contains "$omd_fixture/stdout" "HEAD $remote_head"
  demo_hook="$omd_home/.oh-my-devenv-test/hooks/demo"
  [[ ! -e "$demo_hook" ]] || fail_test 'remote preview wrote a file'
  touch "$remote_pack/git_hooks/second"
  commit_pack
  omd_expect 1 overlay import "$url" --apply --commit "$remote_head"
  assert_file_contains "$omd_fixture/stderr" 'Preview again'
  [[ ! -e "$demo_hook" ]] || fail_test 'import accepted moved HEAD'
  remote_head="$(git -C "$remote_pack" rev-parse HEAD)"
  # Simulate a competing writer after preflight on the second publication.
  cat >"$omd_bin/ln" <<'STUB'
#!/bin/bash
if [[ "$2" == */second ]]; then printf 'raced\n' >second; fi
command -p ln "$@"
STUB
  chmod +x "$omd_bin/ln"
  omd_expect 1 overlay import "$url" --commit "$remote_head" --apply
  rm "$omd_bin/ln"
  assert_file_contains "$omd_fixture/stdout" $'created\tgit_hooks/demo'
  assert_file_contains "$omd_fixture/stderr" 'Earlier files remain'
  cmp "$demo_hook" "$remote_pack/git_hooks/demo"
  [[ "$("${omd_stat[@]}" "$demo_hook")" == 755 && "$(cat "${demo_hook%/*}/second")" == raced ]] || fail_test 'exclusive publication failed'
  omd_expect 0 overlay import "$url" --apply --commit "$remote_head"
  assert_file_contains "$omd_fixture/stdout" $'conflict-skip\tgit_hooks/demo'
  ln -s demo "$remote_pack/git_hooks/link"
  commit_pack
  omd_expect 1 overlay import "$url"
  assert_file_contains "$omd_fixture/stderr" 'git_hooks/link'
  cp "$omd_fixture/manifest.original" "$manifest"
  cp "$repo_root/bootstrap/manifests/local-overlay-counterparts.tsv" "$counterparts"

  omd_expect 2 uninstall --no-backup
  omd_expect 2 uninstall --confirm --confirm
  omd_expect 2 uninstall --conf
  alternate="$omd_fixture/alternate.toml"
  cp "$omd_config" "$alternate"
  omd_expect 1 --config "$alternate" uninstall --confirm
  [[ -f "$launcher" ]] || fail_test 'omd uninstalled with a different config'
  omd_expect 0 --config "$omd_config" uninstall
  assert_file_contains "$omd_fixture/stdout" 'Uninstall preview'
  assert_file_contains "$omd_fixture/stdout" "$launcher"
  [[ -f "$launcher" ]] || fail_test 'preview removed omd'

  omd_hook_state="$omd_home/state from scriptEnv"
  for unsafe_state in relative "$omd_home/state/../backup" "$omd_home/state/.."; do
    cp "$omd_config" "$omd_fixture/unsafe-state.toml"
    printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s"\n' "$unsafe_state" >>"$omd_fixture/unsafe-state.toml"
    for backup_command in where restore; do
      omd_expect 1 --config "$omd_fixture/unsafe-state.toml" "$backup_command"
      assert_file_contains "$omd_fixture/stderr" "Unsupported XDG_STATE_HOME='$unsafe_state'. Use an absolute path without '..' segments."
      [[ ! -s "$omd_fixture/stdout" ]] || fail_test "omd $backup_command emitted stdout for an invalid backup root"
    done
  done
  ln -s "$omd_fixture" "$omd_home/linked-state"
  for unsafe_state in "$omd_fixture/./${omd_home##*/}/linked-state" "$omd_fixture//${omd_home##*/}/linked-state" \
    "$omd_home/./linked-state" "$omd_home//linked-state"; do
    omd_xdg_state="$unsafe_state" omd_expect 1 restore
    assert_file_contains "$omd_fixture/stderr" "Unsafe backup directory '$omd_home/linked-state'"
  done
  ln -s "$omd_fixture" "$tmp_dir/omd-alias"
  alias_home="$tmp_dir/omd-alias/${omd_home##*/}"
  physical_home="$(cd -P -- "$omd_home" && pwd -P)"
  omd_home="$alias_home" omd_xdg_config="$alias_home/.config" omd_xdg_state="$physical_home/linked-state" omd_expect 1 restore
  assert_file_contains "$omd_fixture/stderr" "Unsafe backup directory '$physical_home/linked-state'"
  rm -- "$omd_home/linked-state" "$tmp_dir/omd-alias"
  trailing_home="$omd_home/"
  omd_home="$trailing_home" omd_xdg_config="$trailing_home/.config" omd_xdg_state="$trailing_home/./empty-state" omd_expect 0 restore
  assert_file_contains "$omd_fixture/stdout" "No first-run backups found at $(printf '%q' "$omd_home/empty-state/chezmoi-first-run-backup")."
  omd_alternate_state="$omd_fixture/alternate state from scriptEnv"
  printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s"\n' "$omd_alternate_state" >>"$alternate"
  omd_expect 0 --config "$alternate" where
  assert_file_contains "$omd_fixture/stdout" "backup_root: $omd_alternate_state/chezmoi-first-run-backup"
  omd_expect 0 --config "$alternate" restore
  assert_file_contains "$omd_fixture/stdout" "No first-run backups found at $(printf '%q' "$omd_alternate_state/chezmoi-first-run-backup")."
  printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s"\n' "$omd_hook_state" >>"$omd_config"
  mkdir -p "$omd_hook_state/chezmoi-first-run-backup"
  omd_expect 0 uninstall
  assert_file_contains "$omd_fixture/stdout" 'First-run backups stay in'
  assert_file_contains "$omd_fixture/stdout" "$(printf '%q' "$omd_hook_state/chezmoi-first-run-backup")"

  # Capture the backup location from its owner, as Hook 10 does.
  # shellcheck disable=SC2016
  restore_root="$(omd_xdg_state="$omd_hook_state" omd_env "$BASH" -c 'source "$1"; oh_my_devenv_first_run_backup_root' _ "$omd_source/bootstrap/scripts/common.sh")"
  omd_expect 0 restore
  assert_file_contains "$omd_fixture/stdout" 'No first-run backups found'
  assert_file_contains "$omd_fixture/stdout" "$(printf '%q' "$restore_root")"
  omd_expect 1 restore --apply
  omd_expect 1 restore 20260101T000000Z
  omd_expect 2 restore ../20260101T000000Z
  omd_expect 2 restore --apply --apply
  omd_expect 2 restore 20260101T000000Z 20260102T000000Z
  omd_expect 2 restore --all
  for unsupported_xdg in "$omd_fixture/another-config" relative ''; do
    omd_xdg_config="$unsupported_xdg" omd_expect 1 --config "$omd_config" where
    assert_file_contains "$omd_fixture/stderr" 'Unsupported XDG_CONFIG_HOME'
    omd_xdg_config="$unsupported_xdg" omd_expect 1 --config "$omd_config" restore
    assert_file_contains "$omd_fixture/stderr" 'Unsupported XDG_CONFIG_HOME'
  done
  {
    printf 'destDir = "%s"\n' "$omd_fixture"
    cat "$omd_config"
  } >"$omd_fixture/alternate-destination.toml"
  omd_expect 1 --config "$omd_fixture/alternate-destination.toml" restore --apply
  assert_file_contains "$omd_fixture/stderr" 'differs from HOME'

  first_stamp=20260101T000000Z
  second_stamp=20260102T000000Z
  first_snapshot="$restore_root/$first_stamp"
  restore_target="$omd_home/restore targets/nested/missing"
  unchanged_target="$omd_home/restore targets/same"
  conflict_target="$omd_home/restore targets/different"
  mkdir -p "$first_snapshot${restore_target%/*}" "${unchanged_target%/*}"
  printf 'original missing\n' >"$first_snapshot$restore_target"
  chmod 0640 "$first_snapshot$restore_target"
  printf 'same\n' >"$unchanged_target"
  cp "$unchanged_target" "$first_snapshot$unchanged_target"
  printf 'original different\n' >"$first_snapshot$conflict_target"
  printf 'current different\n' >"$conflict_target"
  for kind in invalid linked; do
    if [[ "$kind" == invalid ]]; then
      printf 'bad assignment\n' >"$bootstrap_overlay"
    else ln -s "$omd_fixture/overlay-target" "$bootstrap_overlay"; fi
    omd_expect 0 --config "$omd_config" where
    assert_file_contains "$omd_fixture/stdout" "backup_root: $restore_root"
    omd_expect 0 --config "$omd_config" restore
    assert_file_contains "$omd_fixture/stdout" 'Summary: restore=1 unchanged=1 conflict=1'
    rm "$bootstrap_overlay"
  done
  omd_expect 0 --config "$omd_config" restore
  assert_file_contains "$omd_fixture/stdout" 'Summary: restore=1 unchanged=1 conflict=1'
  assert_file_contains "$omd_fixture/stdout" "restore $first_stamp --apply"
  [[ ! -e "${restore_target%/*}" ]] || fail_test 'restore preview created a target directory'
  chmod 0600 "$unchanged_target"
  omd_expect 1 restore --apply
  assert_file_contains "$omd_fixture/stdout" 'Summary: restored=1 unchanged=1 conflict=1'
  restore_physical_home="$(cd "$omd_home" && pwd -P)"
  assert_file_contains "$omd_fixture/stdout" "$(printf '  conflict %q' "$restore_physical_home/${conflict_target#"$omd_home/"}")"
  assert_file_contains "$omd_fixture/stdout" "$(printf '  restored %q' "$restore_physical_home/${restore_target#"$omd_home/"}")"
  cmp "$first_snapshot$restore_target" "$restore_target"
  [[ "$("${omd_stat[@]}" "$restore_target")" == 640 && "$("${omd_stat[@]}" "$unchanged_target")" == 600 ]] \
    || fail_test 'restore changed the backup permissions or an unchanged file'
  assert_file_contains "$conflict_target" 'current different'
  assert_file_contains "$first_snapshot$conflict_target" 'original different'

  second_snapshot="$restore_root/$second_stamp"
  second_target="$omd_home/restore second/file"
  mkdir -p "$second_snapshot${second_target%/*}"
  printf 'second snapshot\n' >"$second_snapshot$second_target"
  omd_expect 0 restore
  [[ "$(sed -n '1,2p' "$omd_fixture/stdout")" == "$first_stamp (3 files)"$'\n'"$second_stamp (1 files)" ]] \
    || fail_test 'restore did not list both snapshots in chronological order'
  omd_expect 2 restore --apply
  [[ ! -e "${second_target%/*}" ]] || fail_test 'restore selected a snapshot without a timestamp'
  omd_expect 0 restore --apply "$second_stamp"
  cmp "$second_snapshot$second_target" "$second_target"
  rm -- "$second_target"

  # A directory and a dangling link both occupy their target paths.
  directory_target="$omd_home/occupied-directory"
  symlink_target="$omd_home/occupied-symlink"
  mkdir "$directory_target"
  ln -s "$omd_fixture/absent" "$symlink_target"
  printf 'original\n' >"$second_snapshot$directory_target"
  printf 'original\n' >"$second_snapshot$symlink_target"
  omd_expect 1 restore "$second_stamp" --apply
  assert_file_contains "$omd_fixture/stdout" 'Summary: restored=1 unchanged=0 conflict=2'
  assert_file_contains "$omd_fixture/stdout" "$(printf '  conflict %q' "$restore_physical_home/occupied-directory")"
  assert_file_contains "$omd_fixture/stdout" "$(printf '  conflict %q' "$restore_physical_home/occupied-symlink")"
  [[ -d "$directory_target" && -z "$(ls -A "$directory_target")" && -L "$symlink_target"
    && ! -e "$omd_fixture/absent" ]] || fail_test 'restore changed an occupied target'
  rm -- "$second_target" "$second_snapshot$second_target" "$second_snapshot$directory_target" "$second_snapshot$symlink_target"

  omd_expect 1 restore "$second_stamp"
  assert_file_contains "$omd_fixture/stderr" 'No regular files'
  [[ ! -e "$second_target" ]] || fail_test 'preview of a directory-only snapshot wrote a target'
  printf 'second snapshot\n' >"$second_snapshot$second_target"

  # Every unsafe sibling prevents writes to the otherwise valid file.
  (
    # Distinct snapshot prefixes map to the same physical HOME. This lets
    # case-insensitive filesystems store both the file and the child.
    ln -s "$omd_fixture" "$tmp_dir/omd-parent-alias"
    alias_home="$tmp_dir/omd-parent-alias/${omd_home##*/}"
    collision_stamp=20260103T000000Z
    collision_snapshot="$restore_root/$collision_stamp"
    mkdir -p "$collision_snapshot$restore_physical_home"
    printf 'safe\n' >"$collision_snapshot$restore_physical_home/safe-sibling"
    for file_prefix in alias physical; do
      file_home="$alias_home"
      child_home="$restore_physical_home"
      if [[ "$file_prefix" == physical ]]; then
        file_home="$restore_physical_home"
        child_home="$alias_home"
      fi
      mkdir -p "$collision_snapshot$file_home" "$collision_snapshot$child_home/collision"
      printf 'file\n' >"$collision_snapshot$file_home/Collision"
      printf 'child\n' >"$collision_snapshot$child_home/collision/child"
      omd_home="$alias_home" omd_xdg_config="$alias_home/.config" \
        omd_expect 1 --config "$omd_config" restore "$collision_stamp" --apply
      assert_file_contains "$omd_fixture/stderr" 'is also a required directory'
      [[ ! -e "$omd_home/Collision" && ! -e "$omd_home/collision" && ! -e "$omd_home/safe-sibling" ]] \
        || fail_test 'restore wrote destinations before rejecting a file and ancestor collision'
      rm -- "$collision_snapshot$file_home/Collision" "$collision_snapshot$child_home/collision/child"
      rmdir "$collision_snapshot$child_home/collision"
    done
    mv "$collision_snapshot" "$omd_fixture/collision-snapshot"
  )
  outside_target="$omd_fixture/outside/file"
  union_target="$omd_home/windows-only"
  linked_target="$omd_home/restore through link/child"
  glob_target="$omd_home/overlay-glob/protected.conf"
  backup_target="$restore_root/unsafe-child"
  printf '%s\n' $'win_test\twin.example\t$HOME/windows-only\texact\twindows\tstandard' \
    $'win_glob\tglob.example\t$HOME/overlay-glob/*.conf\tglob\twindows\tstandard' >>"$manifest"
  mkdir -p "$second_snapshot${outside_target%/*}" "$second_snapshot${linked_target%/*}" "$second_snapshot$restore_root"
  [[ -d "$omd_fixture/link-target" ]] || fail_test 'expected the existing link target directory'
  ln -s "$omd_fixture/link-target" "${linked_target%/*}"
  for unsafe in "$second_snapshot/link" "$second_snapshot/fifo" "$second_snapshot$outside_target" \
    "$second_snapshot$union_target" "$second_snapshot$linked_target" "$second_snapshot$backup_target"; do
    case "$unsafe" in
      */link) ln -s "$first_snapshot$restore_target" "$unsafe" ;;
      */fifo) mkfifo "$unsafe" ;;
      *) printf 'unsafe\n' >"$unsafe" ;;
    esac
    if [[ "$unsafe" == "$second_snapshot$linked_target" ]]; then
      omd_expect 1 restore "$second_stamp"
      assert_file_contains "$omd_fixture/stderr" 'Expected a non-linked directory'
    fi
    omd_expect 1 restore "$second_stamp" --apply
    if [[ "$unsafe" == "$second_snapshot$backup_target" ]]; then
      assert_file_contains "$omd_fixture/stderr" 'overlaps the first-run backup root'
    fi
    [[ ! -e "$second_target" && ! -e "$outside_target" && ! -e "$union_target"
      && ! -e "$omd_fixture/link-target/child" && ! -e "$backup_target" ]] \
      || fail_test "restore wrote files with unsafe entry $unsafe"
    rm -- "$unsafe"
  done
  for protected in "$union_target" "$glob_target"; do
    mkdir -p "$second_snapshot$protected"
    printf 'unsafe\n' >"$second_snapshot$protected/child"
    omd_expect 1 restore "$second_stamp"
    assert_file_contains "$omd_fixture/stderr" 'overlaps a user-owned overlay'
    omd_expect 1 restore "$second_stamp" --apply
    [[ ! -e "$protected" && ! -e "$second_target" ]] || fail_test "restore created the protected directory $protected"
    rm -- "$second_snapshot$protected/child"
  done
  mv "$second_snapshot" "$omd_fixture/snapshot"
  ln -s "$omd_fixture/snapshot" "$second_snapshot"
  omd_expect 1 restore "$second_stamp" --apply
  rm -- "$second_snapshot"
  mv "$omd_hook_state" "$omd_fixture/redirected-state"
  ln -s "$omd_fixture/redirected-state" "$omd_hook_state"
  omd_expect 1 restore
  assert_file_contains "$omd_fixture/stderr" "Unsafe backup directory '$omd_hook_state'"
  assert_file_not_contains "$omd_fixture/stdout" "$first_stamp"
  rm -- "$omd_hook_state"
  mv "$omd_fixture/redirected-state" "$omd_hook_state"
  mv "$restore_root" "$omd_fixture/backup-root"
  ln -s "$omd_fixture/backup-root" "$restore_root"
  omd_expect 1 restore
  rm -- "$restore_root"
  mkdir -p "$restore_root"

  # Exercise the first-run hook and retained-source command around a real
  # fixture uninstall. The deployed launcher removes itself.
  recovery_target="$(omd_env "$real_omd_chezmoi" --config="$omd_config" managed \
    --include=files --path-style=absolute --format= "$omd_home/.config" | sed -n '1p')"
  [[ "$recovery_target" == "$omd_home/.config/"* ]] || fail_test 'Expected a managed file for restore'
  mkdir -p "${recovery_target%/*}" "$omd_fixture/hook-bin" "$omd_fixture/hook-prefixes/opt/homebrew/bin"
  printf 'pre-existing file\n' >"$recovery_target"
  map_smoke_brew_prefixes "$xdg_resolver" "$omd_fixture/hook-prefixes" >"$omd_source/dot_local/share/oh-my-devenv/xdg.sh"
  for prerequisite in "$omd_fixture/hook-bin/git" "$omd_fixture/hook-bin/curl" \
    "$omd_fixture/hook-prefixes/opt/homebrew/bin/brew"; do
    printf '#!/bin/sh\nexit 0\n' >"$prerequisite"
    chmod +x "$prerequisite"
  done
  omd_env "$real_omd_chezmoi" --config="$omd_config" execute-template \
    --file "$omd_source/.chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" >"$omd_fixture/hook.sh"
  mv "$launcher" "$omd_fixture/installed-omd"
  # Running the rendered hook directly needs the environment that chezmoi supplies.
  PATH="$omd_fixture/hook-bin:/usr/bin:/bin" omd_xdg_state="$omd_hook_state" \
    omd_env "$BASH" "$omd_fixture/hook.sh" >"$omd_fixture/hook.log" 2>&1
  mv "$omd_fixture/installed-omd" "$launcher"
  omd_expect 0 where
  assert_file_contains "$omd_fixture/stdout" "backup_root: $restore_root"
  recovery_copy="$(find "$restore_root" -type f -path "*/${recovery_target#"$omd_home/"}")"
  cmp "$recovery_target" "$recovery_copy"
  printf 'managed file\n' >"$recovery_target"
  omd_expect 0 uninstall --no-backup --confirm
  [[ ! -e "$launcher" && -f "$omd_home/.ssh/config.d/fragment.conf" && -x "$omd_bin/chezmoi" ]] \
    || fail_test 'omd uninstall did not remove itself and preserve unowned files'
  assert_file_contains "$omd_fixture/stdout" "bash $(printf '%q' "$omd_git_root/bootstrap/scripts/omd.sh") restore"
  omd_env "$BASH" "$dispatcher" restore >"$omd_fixture/stdout"
  recovery_path="$(cd "${recovery_target%/*}" && pwd -P)/${recovery_target##*/}"
  assert_file_contains "$omd_fixture/stdout" "$(printf '  restore %q' "$recovery_path")"
  [[ ! -e "$recovery_target" ]] || fail_test 'retained-source preview recreated the managed file'
  omd_env "$BASH" "$dispatcher" restore --apply >"$omd_fixture/stdout"
  cmp "$recovery_copy" "$recovery_target"
)
test_omd
