# shellcheck shell=bash

smoke_phase "Testing the Unix omd launcher and dispatcher..."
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
  cp "$repo_root/bootstrap/scripts/omd.sh" "$omd_source/bootstrap/scripts/"
  mkdir -p "$omd_source/dot_local/bin"
  cp "$repo_root"/dot_local/bin/* "$omd_source/dot_local/bin/"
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
  assert_file_contains "$omd_fixture/stdout" 'omd overlay init <id>'
  assert_file_not_contains "$omd_fixture/stdout" 'restore'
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
  omd_expect 2 check --format json
  omd_expect 2 help restore
  omd_env "$BASH" "$omd_source/bootstrap/scripts/omd.sh" help check >"$omd_fixture/stdout"
  grep -Fxq '  omd check' "$omd_fixture/stdout" || fail_test 'Direct dispatcher invocation did not print help'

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
  [[ "$(cat "$omd_fixture/stdout")" == '--config'$'\n'"$omd_config"$'\nfixture-command\ntwo words' ]] ||
    fail_test 'Thin launcher changed the argument vector for a dispatcher-only command'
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
  [[ "$(cat "$omd_calls")" == "--config=$omd_config"$'\n'"--source=$omd_git_root"$'\nupdate\n--init' ]] \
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
  omd_expect 19 check
  [[ "$(cat "$omd_fixture/stdout")" == 0 ]] || fail_test 'omd check added an argument'

  # Use a synthetic inventory to verify that both paths and example names follow its rows.
  manifest="$omd_source/bootstrap/manifests/local-overlays.tsv"
  cp "$manifest" "$omd_fixture/manifest.original"
  printf '\nexport FIXTURE_IGNORED="<T> <foo.bar>"\n' >>"$omd_source/docs/local-overlay-examples/env.sh.example"
  printf '\nexport FIXTURE_TOKEN="<fixture-token>"\n' >>"$omd_source/docs/local-overlay-examples/secrets.sh.example"
  printf '%s\n' \
    $'fixture\tenv.sh.example\t$HOME/.oh-my-devenv-test/sub/custom\texact\tunix' \
    $'secrets\tsecrets.sh.example\t$XDG_CONFIG_HOME/oh-my-devenv/secrets.sh\texact\tunix' \
    $'ssh_config\tssh-config.d.corp.conf.example\t$HOME/.ssh/config.d/*.conf\tglob\tboth' \
    $'git_hooks\tgit-pre-push.example\t$HOME/.oh-my-devenv-test/hooks/*\tglob\tboth' \
    $'foreign\tprofile.local.ps1.example\t$HOME/.other\texact\twindows' >"$manifest"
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
  assert_file_contains "$omd_fixture/stdout" '[next] Review the hook'
  [[ "$("${omd_stat[@]}" "$omd_xdg_config/oh-my-devenv/secrets.sh")" == 600 &&
    "$("${omd_stat[@]}" "$omd_home/.ssh/config.d/fragment.conf")" == 600 &&
    "$("${omd_stat[@]}" "$omd_home/.ssh/config.d/second.conf")" == 600 &&
    "$("${omd_stat[@]}" "$omd_home/.ssh")" == 700 &&
    "$("${omd_stat[@]}" "$omd_home/.ssh/config.d")" == 700 &&
    "$("${omd_stat[@]}" "$omd_home/.oh-my-devenv-test/hooks/pre-push")" == 755 ]] \
    || fail_test 'omd overlay init used unsafe modes'
  omd_expect 0 overlay list
  assert_file_contains "$omd_fixture/stdout" '2 active'
  assert_file_contains "$omd_fixture/stdout" $'\tpresent'
  chmod 0644 "$omd_xdg_config/oh-my-devenv/secrets.sh"
  omd_expect 0 overlay list
  awk -F '\t' '$1 == "secrets" && $6 == "unsafe" { found=1 } END { exit !found }' "$omd_fixture/stdout" ||
    fail_test 'omd did not mark a mode-0644 secrets overlay unsafe'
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
  assert_file_contains "$omd_fixture/stdout" $'\tunsafe'
  mv "$omd_home/.ssh" "$omd_fixture/ssh"
  ln -s "$omd_fixture/ssh" "$omd_home/.ssh"
  omd_expect 1 overlay init ssh_config --name blocked
  [[ ! -e "$omd_fixture/ssh/config.d/blocked.conf" ]] || fail_test 'omd followed a symlink ancestor'
  rm "$omd_home/.ssh"
  mv "$omd_fixture/ssh" "$omd_home/.ssh"
  rm "$dangling"
  cp "$omd_fixture/manifest.original" "$manifest"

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

  omd_hook_state="$omd_fixture/state from scriptEnv"
  printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s"\n' "$omd_hook_state" >>"$alternate"
  omd_expect 0 --config "$alternate" where
  assert_file_contains "$omd_fixture/stdout" "backup_root: $omd_hook_state/chezmoi-first-run-backup"
  printf '\n[scriptEnv]\nXDG_STATE_HOME = "%s"\n' "$omd_hook_state" >>"$omd_config"
  mkdir -p "$omd_hook_state/chezmoi-first-run-backup"
  omd_expect 0 uninstall
  assert_file_contains "$omd_fixture/stdout" 'First-run backups stay in'
  assert_file_contains "$omd_fixture/stdout" "$(printf '%q' "$omd_hook_state/chezmoi-first-run-backup")"

  omd_expect 0 uninstall --no-backup --confirm
  [[ ! -e "$launcher" && -f "$omd_home/.ssh/config.d/fragment.conf" && -x "$omd_bin/chezmoi" ]] ||
    fail_test 'omd uninstall did not remove itself and preserve unowned files'
)
test_omd
