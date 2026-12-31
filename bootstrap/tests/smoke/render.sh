# shellcheck shell=bash
# Stack guard, XDG, shell templates and platform hook renders.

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
    assert_file_contains "$tmp_dir/stack-guard.err" "requires a boolean stacks.$guard_key. Set it with 'chezmoi edit-config'"
    assert_file_contains "$tmp_dir/stack-guard.err" "Save a private config copy before using 'chezmoi init'"
    [[ ! -e "$guard_home/.stack-guard" && ! -e "$guard_home/.hook-ran" ]] \
      || fail_test "invalid stacks.$guard_key reached managed writes or a before hook"
  done
done

for guard_desktop in missing nonboolean; do
  for guard_agents in true false; do
    {
      printf '[data]\n'
      if [[ "$guard_desktop" == nonboolean ]]; then
        printf 'desktopBaseline = "false"\n'
      fi
      stack_fixture_data toml false "agents=$guard_agents"
    } >"$guard_config"
    expect_failure "$tmp_dir/desktop-guard.err" chezmoi --config="$guard_config" --source="$guard_source" \
      --destination="$guard_home" --persistent-state="$tmp_dir/stack-guard.boltdb" apply
    assert_file_contains "$tmp_dir/desktop-guard.err" "requires a boolean desktopBaseline. Set it with 'chezmoi edit-config'"
    [[ ! -e "$guard_home/.stack-guard" && ! -e "$guard_home/.hook-ran" ]] \
      || fail_test "$guard_desktop desktopBaseline reached managed writes or a before hook with agents=$guard_agents"
  done
done

# Synthetic chezmoi platform data for boundary renders. --override-data merges
# into the host data, so every osRelease field the templates read is explicit.
darwin_chezmoi_data='{"os":"darwin","osRelease":null,"kernel":null}'
windows_chezmoi_data='{"os":"windows","osRelease":null,"kernel":null}'
supported_linux_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"linux"}}'
wsl_chezmoi_data='{"os":"linux","osRelease":{"id":"ubuntu","versionID":"99.04","idLike":""},"kernel":{"osrelease":"microsoft-standard-WSL2"}}'
unsupported_chezmoi_data='{"os":"linux","osRelease":{"id":"unsupported-smoke-distro","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'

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

# Literal strings asserted against rendered templates.
shared_secrets_literal="$(shell_secret_location secrets unix)"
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
ghostty_overlay_path="$(local_overlay_expand "$ghostty_overlay_literal" exact)"
ghostty_config_dir="$XDG_CONFIG_HOME/ghostty"
powershell_profile_source=dot_config/oh-my-devenv/powershell/profile.ps1
powershell_overlay_literal="$(local_overlay_location powershell_profile)"
powershell_overlay_path="$(local_overlay_expand "$powershell_overlay_literal" exact)"
powershell_secrets_path="$(local_overlay_expand "$(shell_secret_location powershell_secrets windows)" exact)"
powershell_loader_dir="$HOME/.${powershell_profile_source#dot_}"
powershell_loader_dir="${powershell_loader_dir%/*}"
# shellcheck disable=SC2016
xdg_source_literal='source "$HOME/.local/share/oh-my-devenv/xdg.sh"'

# The renderer test closed its own phase.
unset log_phase_started
smoke_phase "Checking unsupported XDG_CONFIG_HOME rejection..."
chezmoi --source="$smoke_source" execute-template \
  --file "$smoke_source/.chezmoiscripts/run_before_00-banner.sh.tmpl" >"$tmp_dir/xdg-banner.sh"
for unsupported_xdg in "$tmp_dir/custom-config" "relative/config" "" "$tmp_dir/home/.config/"; do
  for xdg_entrypoint in "$tmp_dir/xdg-banner.sh" "$script_dir/check.sh"; do
    expect_failure "$tmp_dir/unsupported-xdg.err" env -i PATH="$PATH" HOME="$tmp_dir/home" \
      XDG_CONFIG_HOME="$unsupported_xdg" bash "$xdg_entrypoint"
    assert_file_contains "$tmp_dir/unsupported-xdg.err" "unsupported XDG_CONFIG_HOME='$unsupported_xdg'"
    assert_file_contains "$tmp_dir/unsupported-xdg.err" "$tmp_dir/home/.config"
  done
done

xdg_guard="$tmp_dir/xdg-guard"
mkdir -p "$xdg_guard/home" "$xdg_guard/bin"
for xdg_command in chezmoi mise uv; do
  cat >"$xdg_guard/bin/$xdg_command" <<'STUB'
#!/bin/sh
echo "$0" >>"$GUARD_CALLS"
exit 1
STUB
  chmod +x "$xdg_guard/bin/$xdg_command"
done
for unsupported_xdg in "" ".config" "/other"; do
  for xdg_entrypoint in install-uv-tools.sh uninstall.sh; do
    xdg_args=()
    if [[ "$xdg_entrypoint" == install-uv-tools.sh ]]; then
      xdg_args=("$repo_root/bootstrap/manifests/ecosystem/uv-tools.txt")
    fi
    expect_failure "$xdg_guard/error" env -i PATH="$xdg_guard/bin:$PATH" HOME="$xdg_guard/home" \
      XDG_CONFIG_HOME="$unsupported_xdg" GUARD_CALLS="$xdg_guard/calls" \
      bash "$script_dir/$xdg_entrypoint" ${xdg_args[@]+"${xdg_args[@]}"}
    assert_file_contains "$xdg_guard/error" "unsupported XDG_CONFIG_HOME='$unsupported_xdg'"
    assert_file_contains "$xdg_guard/error" "unset it or set it to $xdg_guard/home/.config"
    [[ ! -e "$xdg_guard/calls" && -z "$(ls -A "$xdg_guard/home")" ]] \
      || fail_test "$xdg_entrypoint used an unsupported XDG_CONFIG_HOME"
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

smoke_phase "Checking the Git preflight before managed writes..."
# shellcheck source=/dev/null
source "$script_dir/git-version.sh"
git_guard_bin="$tmp_dir/git-guard-bin"
git_guard_manifest="$tmp_dir/git-guard-minimum.txt"
git_guard_error="$tmp_dir/git-guard.err"
mkdir -p "$git_guard_bin"
for fixture_command in mktemp rm; do
  ln -s "$(command -v "$fixture_command")" "$git_guard_bin/$fixture_command"
done
printf '2.35\n' >"$git_guard_manifest"
PATH="$git_guard_bin" expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
assert_file_contains "$git_guard_error" 'Git was not found on PATH.'
assert_file_contains "$git_guard_error" 'Git 2.35 or newer is required for merge.conflictstyle = zdiff3.'
cat >"$git_guard_bin/git" <<'EOF'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = --version ] || exit 99
printf '%s\n' "$GIT_GUARD_OUTPUT"
exit "${GIT_GUARD_EXIT:-0}"
EOF
chmod +x "$git_guard_bin/git"
for invalid_git_version in 2.34.1 2.9.0 1.9.5; do
  PATH="$git_guard_bin" GIT_GUARD_OUTPUT="git version $invalid_git_version" \
    expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
  assert_file_contains "$git_guard_error" "Found 'git version $invalid_git_version'."
  assert_file_contains "$git_guard_error" 'Git 2.35 or newer is required for merge.conflictstyle = zdiff3.'
done
for valid_git_version in 2.35 2.35.0 '2.39.5 (Apple Git-154)' 2.47.0 2.54.0.windows.1 2.43.0-1ubuntu7 3.0; do
  actual_git_version="$(PATH="$git_guard_bin" GIT_GUARD_OUTPUT="git version $valid_git_version" \
    confirm_git_version "$git_guard_manifest")"
  [[ "$actual_git_version" == "${valid_git_version%% *}" ]] \
    || fail_test "Unexpected parsed Git version: $actual_git_version"
done
for invalid_git_output in 'fixture version 99.0' 'git version 2.35oops' 'git version 2.35.0 garbage'; do
  PATH="$git_guard_bin" GIT_GUARD_OUTPUT="$invalid_git_output" \
    expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
  assert_file_contains "$git_guard_error" "Could not parse 'git --version'."
  assert_file_contains "$git_guard_error" "$invalid_git_output"
done
PATH="$git_guard_bin" GIT_GUARD_OUTPUT='fixture Git failed' GIT_GUARD_EXIT=7 \
  expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
assert_file_contains "$git_guard_error" "Could not run 'git --version'."
assert_file_contains "$git_guard_error" 'fixture Git failed'
printf '3.1.10\n' >"$git_guard_manifest"
PATH="$git_guard_bin" GIT_GUARD_OUTPUT='git version 3.1.9' \
  expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
assert_file_contains "$git_guard_error" 'Git 3.1.10 or newer'
PATH="$git_guard_bin" GIT_GUARD_OUTPUT='git version 3.1.10' confirm_git_version "$git_guard_manifest" >/dev/null
for invalid_git_minimum in '' '2' '2.35 # comment' $'2.35\n\n' $'2.35\n3.0'; do
  printf '%s' "$invalid_git_minimum" >"$git_guard_manifest"
  expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
  assert_file_contains "$git_guard_error" "Invalid Git minimum version manifest '$git_guard_manifest'."
done
printf '2.35\0\n' >"$git_guard_manifest"
expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
assert_file_contains "$git_guard_error" "Invalid Git minimum version manifest '$git_guard_manifest'."
rm "$git_guard_manifest"
expect_failure "$git_guard_error" confirm_git_version "$git_guard_manifest"
assert_file_contains "$git_guard_error" "Invalid Git minimum version manifest '$git_guard_manifest'."

expect_failure "$git_guard_error" env -i PATH="$git_guard_bin:$PATH" HOME="$banner_home" \
  GIT_GUARD_OUTPUT='git version 0.0' chezmoi --config="$banner_config" \
  --source="$banner_source" --destination="$banner_home" \
  --persistent-state="$tmp_dir/banner-state.boltdb" apply --force
assert_file_contains "$git_guard_error" "Found 'git version 0.0'. Git $git_minimum or newer"
[[ "$(cat "$banner_home/.existing")" == original && ! -e "$banner_home/.new" && ! -e "$banner_home/later-hook" ]] \
  || fail_test 'An unsupported Git version changed targets or ran a later hook'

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
syntax_check bash "$xdg_resolver"
syntax_check zsh "$xdg_resolver"
shellcheck -s bash "$xdg_resolver"
# shellcheck disable=SC2016
resolve_xdg_command='source "$1"; oh_my_devenv_setup_xdg_config_home; printf "%s\n" "$XDG_CONFIG_HOME"'

default_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  bash -c "$resolve_xdg_command" \
  _ "$smoke_xdg_resolver")"
if [[ "$default_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "unset XDG_CONFIG_HOME resolved to '$default_xdg'"
fi

# A trailing slash in HOME must survive the resolver-to-bootstrap handoff.
trailing_home="$tmp_dir/xdg-trailing-home/"
mkdir -p "$trailing_home"
# shellcheck disable=SC2016
env -i PATH="$PATH" HOME="$trailing_home" bash -euc '
  source "$1"
  oh_my_devenv_setup_xdg_config_home
  source "$2"
  [[ "$XDG_CONFIG_HOME" == "$HOME/.config" ]]
' _ "$smoke_xdg_resolver" "$script_dir/common.sh"
env -i PATH="$PATH" HOME="$trailing_home" bash "$script_dir/omd.sh" restore >"$tmp_dir/xdg-restore.out"
assert_file_contains "$tmp_dir/xdg-restore.out" 'No first-run backups found at '

empty_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="" \
  bash -c "$resolve_xdg_command" \
  _ "$smoke_xdg_resolver" 2>"$tmp_dir/empty-xdg.err")"
if [[ "$empty_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "empty XDG_CONFIG_HOME resolved to '$empty_xdg'"
fi
assert_file_contains "$tmp_dir/empty-xdg.err" "ignoring unsupported XDG_CONFIG_HOME=''"

custom_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  XDG_CONFIG_HOME="$tmp_dir/custom-config" \
  bash -c "$resolve_xdg_command" \
  _ "$smoke_xdg_resolver" 2>"$tmp_dir/custom-xdg.err")"
if [[ "$custom_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "absolute XDG_CONFIG_HOME resolved to '$custom_xdg'"
fi

assert_file_contains "$tmp_dir/custom-xdg.err" "ignoring unsupported XDG_CONFIG_HOME='$tmp_dir/custom-config'"

relative_xdg="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  XDG_CONFIG_HOME="relative/config" \
  bash -c "$resolve_xdg_command" \
  _ "$smoke_xdg_resolver" 2>"$tmp_dir/relative-xdg.err")"
if [[ "$relative_xdg" != "$tmp_dir/home/.config" ]]; then
  fail_test "relative XDG_CONFIG_HOME resolved to '$relative_xdg'"
fi
assert_file_contains "$tmp_dir/relative-xdg.err" "ignoring unsupported XDG_CONFIG_HOME='relative/config'"

for resolver_shell in bash zsh; do
  # shellcheck disable=SC2016
  env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/custom-config" \
    "$resolver_shell" -c 'source "$1"; oh_my_devenv_setup_xdg_config_home; oh_my_devenv_setup_xdg_config_home' \
    _ "$smoke_xdg_resolver" 2>"$tmp_dir/xdg-once.err"
  [[ "$(wc -l <"$tmp_dir/xdg-once.err")" -eq 1 ]] || fail_test "$resolver_shell must warn once after normalizing XDG_CONFIG_HOME"
done

# shellcheck disable=SC2016
resolve_xdg_data_command='source "$1"; oh_my_devenv_setup_xdg_data_home; printf "%s\n" "$XDG_DATA_HOME"'
default_xdg_data="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" \
  bash -c "$resolve_xdg_data_command" _ "$smoke_xdg_resolver")"
if [[ "$default_xdg_data" != "$tmp_dir/home/.local/share" ]]; then
  fail_test "unset XDG_DATA_HOME resolved to '$default_xdg_data'"
fi
relative_xdg_data="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_DATA_HOME="relative/data" \
  bash -c "$resolve_xdg_data_command" _ "$smoke_xdg_resolver" 2>"$tmp_dir/relative-xdg-data.err")"
if [[ "$relative_xdg_data" != "$tmp_dir/home/.local/share" ]]; then
  fail_test "relative XDG_DATA_HOME resolved to '$relative_xdg_data'"
fi
assert_file_contains "$tmp_dir/relative-xdg-data.err" "ignoring relative XDG_DATA_HOME=relative/data"

mkdir -p "$tmp_dir/home/.config/oh-my-devenv"
printf '%s\n' 'export OH_MY_DEVENV_SMOKE_SHELL=loaded' >"$tmp_dir/home/.config/oh-my-devenv/env.sh"
bootstrap_env_fixture="$(fixture_bootstrap_env "$tmp_dir/home")"
mkdir -p "${bootstrap_env_fixture%/*}"
# Use a public bootstrap input and verify each entry point's load boundary.
printf '%s\n' 'DOTFILES_FORCE_REINSTALL=1' >"$bootstrap_env_fixture"
# shellcheck disable=SC2016
source_env_command='source "$1"; oh_my_devenv_setup_xdg_dirs; oh_my_devenv_source_env_file "$XDG_CONFIG_HOME/oh-my-devenv/env.sh"; printf "%s:%s\n" "${OH_MY_DEVENV_SMOKE_SHELL:-unset}" "${DOTFILES_FORCE_REINSTALL:-unset}"'
loaded_env="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/home/.config" \
  bash -c "$source_env_command" \
  _ "$smoke_xdg_resolver")"
if [[ "$loaded_env" != "loaded:unset" ]]; then
  fail_test "shell env consumer boundary returned '$loaded_env'"
fi

# shellcheck disable=SC2016
source_bootstrap_command='source "$1"; printf "%s:%s\n" "${OH_MY_DEVENV_SMOKE_SHELL:-unset}" "${DOTFILES_FORCE_REINSTALL:-unset}"'
loaded_bootstrap="$(env -i PATH="/usr/bin:/bin" HOME="$tmp_dir/home" XDG_CONFIG_HOME="$tmp_dir/home/.config" \
  bash -c "$source_bootstrap_command" \
  _ "$script_dir/common.sh")"
if [[ "$loaded_bootstrap" != "unset:1" ]]; then
  fail_test "bootstrap env consumer boundary returned '$loaded_bootstrap'"
fi

(
  guarded_env_name=env.sh
  guarded_env_home="$tmp_dir/$guarded_env_name-must-not-move-xdg"
  guarded_env_root="$guarded_env_home/.config"
  mkdir -p "$guarded_env_root/oh-my-devenv"
  printf '%s\n' 'unset XDG_CONFIG_HOME' >"$guarded_env_root/oh-my-devenv/$guarded_env_name"
  # shellcheck disable=SC2016
  source_moving_env_command='source "$1"; oh_my_devenv_setup_xdg_dirs; if oh_my_devenv_source_env_file "$XDG_CONFIG_HOME/oh-my-devenv/$2"; then exit 1; fi; printf "%s\n" "$XDG_CONFIG_HOME"'
  restored_xdg="$(HOME="$guarded_env_home" XDG_CONFIG_HOME="$guarded_env_root" \
    bash -c "$source_moving_env_command" \
    _ "$smoke_xdg_resolver" "$guarded_env_name" 2>"$tmp_dir/$guarded_env_name-moved-xdg.err")"
  if [[ "$restored_xdg" != "$guarded_env_root" ]]; then
    fail_test "$guarded_env_name changed XDG_CONFIG_HOME to '$restored_xdg' despite the guard"
  fi
  assert_file_contains "$tmp_dir/$guarded_env_name-moved-xdg.err" "must not change XDG_CONFIG_HOME"
)
rm "$bootstrap_env_fixture"

smoke_phase "Rendering and checking shell templates..."
render_template dot_zshrc.tmpl "$tmp_dir/dot_zshrc"
syntax_check zsh "$tmp_dir/dot_zshrc"
assert_file_contains "$tmp_dir/dot_zshrc" "if oh_my_devenv_can_source_overlay \"$shared_secrets_literal\" secret; then"
assert_file_contains "$tmp_dir/dot_zshrc" "if oh_my_devenv_can_source_overlay \"$zsh_overlay_literal\" standard; then"
assert_file_contains "$tmp_dir/dot_zshrc" "source \"$zsh_overlay_literal\""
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
assert_file_contains "$tmp_dir/env.zsh" "oh_my_devenv_source_env_file \"$env_overlay_literal\""
assert_file_not_contains "$tmp_dir/env.zsh" "$bootstrap_overlay_literal"
assert_file_not_contains "$tmp_dir/env.zsh" "$shared_secrets_literal"
assert_file_not_contains "$tmp_dir/env.zsh" "$zsh_overlay_literal"

# The oh-my-zsh location comes from the shared resolver; inherited ZSH and
# ZSH_CUSTOM values must not redirect the zshrc or the installer.
omz_home="$tmp_dir/omz-home"
omz_elsewhere="$tmp_dir/omz-elsewhere"
mkdir -p "$omz_home/.zsh" "$omz_home/.local/share/oh-my-devenv" "$tmp_dir/omz-empty-config"
stage_smoke_shell_resolver "$omz_home" "$xdg_resolver"
cp "$tmp_dir/env.zsh" "$omz_home/.zsh/env.zsh"
cp "$tmp_dir/dot_zshrc" "$omz_home/.zshrc"
omz_dir="$(HOME="$omz_home" bash -c 'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$smoke_xdg_resolver")"
mkdir -p "$omz_dir"
# The stub stops the shell after reporting, so the rest of the zshrc never
# initializes host tools such as mise or fzf.
# shellcheck disable=SC2016
printf 'print -r -- "$ZSH|$ZSH_CUSTOM"\nexit 0\n' >"$omz_dir/oh-my-zsh.sh"
# shellcheck disable=SC2016
omz_loaded="$(run_smoke_shell "$omz_home" env -i HOME="$omz_home" PATH=/usr/bin:/bin XDG_CONFIG_HOME="$omz_home/.config" \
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
  bash "$script_dir/install-oh-my-zsh-assets.sh" "$tmp_dir/omz-plugins.txt" >/dev/null
printf '%s\n' "$omz_dir/custom/plugins/example-plugin" >"$tmp_dir/omz-git.expected"
# The fixture oh-my-zsh directory already exists without .git, so only the
# plugin is cloned; the installer must target the resolved custom directory.
cmp -s "$tmp_dir/omz-git.expected" "$omz_git_log" \
  || fail_test "oh-my-zsh installer cloned into: $(<"$omz_git_log")"
[[ ! -e "$omz_elsewhere" ]] || fail_test "oh-my-zsh installer followed an inherited ZSH or ZSH_CUSTOM"

# Render the Go-enabled Bash startup files once per OS. Use the host's
# render in runtime fixtures and check the syntax for both systems.
for bash_platform in "macos|$darwin_chezmoi_data" "ubuntu|$supported_linux_chezmoi_data"; do
  for bash_template in dot_bashrc.tmpl dot_bash/env.bash.tmpl; do
    rendered_bash="$tmp_dir/bash-${bash_platform%%|*}-$(basename "$bash_template" .tmpl)"
    chezmoi --source="$repo_root" --override-data-file "$tmp_data_file" \
      --override-data "{\"chezmoi\":${bash_platform#*|}}" \
      execute-template --file "$repo_root/$bash_template" >"$rendered_bash"
    syntax_check bash "$rendered_bash"
    shellcheck_rendered_bash "$rendered_bash"
  done
done
bash_startup_platform=ubuntu
if [[ "$(uname -s)" == Darwin ]]; then
  bash_startup_platform=macos
fi
cp "$tmp_dir/bash-$bash_startup_platform-dot_bashrc" "$tmp_dir/dot_bashrc"
cp "$tmp_dir/bash-$bash_startup_platform-env.bash" "$tmp_dir/env.bash"
assert_file_contains "$tmp_dir/dot_bashrc" "if oh_my_devenv_can_source_overlay \"$shared_secrets_literal\" secret; then"
assert_file_contains "$tmp_dir/dot_bashrc" "if oh_my_devenv_can_source_overlay \"$bash_overlay_literal\" standard; then"
assert_file_contains "$tmp_dir/dot_bashrc" "source \"$bash_overlay_literal\""

# Exercise guarded zoxide and direnv initialization in both interactive shells with stubs.
zoxide_bin="$tmp_dir/zoxide-bin"
zoxide_home="$tmp_dir/zoxide-home"
mkdir -p "$zoxide_bin" "$zoxide_home"
cat >"$zoxide_bin/zoxide" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$ZOXIDE_FIXTURE_LOG"
printf 'ZOXIDE_FIXTURE_LOADED=yes\n'
EOF
cat >"$zoxide_bin/direnv" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$ZOXIDE_FIXTURE_LOG.direnv"
printf 'DIRENV_FIXTURE_LOADED=yes\n'
EOF
chmod +x "$zoxide_bin/zoxide" "$zoxide_bin/direnv"
# Bash can invoke dircolors when /usr/bin/dircolors exists on the host.
printf '#!/bin/sh\nexit 0\n' >"$zoxide_bin/dircolors"
chmod +x "$zoxide_bin/dircolors"
for zoxide_shell in bash zsh; do
  zoxide_shell_path="$(command -v "$zoxide_shell")"
  zoxide_log="$tmp_dir/zoxide-$zoxide_shell.log"
  zoxide_rc="$tmp_dir/dot_${zoxide_shell}rc"
  if [[ "$zoxide_shell" == zsh ]]; then
    # shellcheck disable=SC2016
    zoxide_command='oh_my_devenv_oh_my_zsh_dir() { print -r -- "$HOME/missing"; }; source "$1"; print -r -- "${ZOXIDE_FIXTURE_LOADED:-missing} ${DIRENV_FIXTURE_LOADED:-missing}"'
    zoxide_result="$(env -i HOME="$zoxide_home" ZDOTDIR="$zoxide_home" PATH="$zoxide_bin" \
      XDG_CONFIG_HOME="$zoxide_home/.config" XDG_DATA_HOME="$zoxide_home/.local/share" \
      ZOXIDE_FIXTURE_LOG="$zoxide_log" "$zoxide_shell_path" -f -i -c "$zoxide_command" _ "$zoxide_rc" </dev/null 2>/dev/null)"
  else
    # shellcheck disable=SC2016
    zoxide_command='source "$1"; printf "%s\n" "${ZOXIDE_FIXTURE_LOADED:-missing} ${DIRENV_FIXTURE_LOADED:-missing}"'
    zoxide_result="$(env -i HOME="$zoxide_home" PATH="$zoxide_bin" TERM=dumb \
      XDG_CONFIG_HOME="$zoxide_home/.config" ZOXIDE_FIXTURE_LOG="$zoxide_log" \
      "$zoxide_shell_path" --noprofile --norc -i -c "$zoxide_command" _ "$zoxide_rc" </dev/null 2>/dev/null)"
  fi
  [[ "$zoxide_result" == 'yes yes' && "$(cat "$zoxide_log")" == "init $zoxide_shell" ]] \
    || fail_test "$zoxide_shell did not initialize zoxide once"
  [[ "$(cat "$zoxide_log.direnv")" == "hook $zoxide_shell" ]] \
    || fail_test "$zoxide_shell did not initialize direnv once"
done
zoxide_noninteractive_log="$tmp_dir/zoxide-noninteractive.log"
zoxide_bash_path="$(command -v bash)"
# shellcheck disable=SC2016
zoxide_noninteractive_result="$(env -i HOME="$zoxide_home" PATH="$zoxide_bin" \
  ZOXIDE_FIXTURE_LOG="$zoxide_noninteractive_log" "$zoxide_bash_path" --noprofile --norc -c \
  'source "$1"; printf "%s\n" "${ZOXIDE_FIXTURE_LOADED:-skipped}"' _ "$tmp_dir/dot_bashrc" </dev/null)"
[[ "$zoxide_noninteractive_result" == skipped && ! -e "$zoxide_noninteractive_log" && ! -e "$zoxide_noninteractive_log.direnv" ]] \
  || fail_test 'non-interactive bash initialized zoxide or direnv'
if grep -Eq '^[[:space:]]+z[[:space:]]*$' "$tmp_dir/dot_zshrc"; then
  fail_test 'oh-my-zsh z plugin conflicts with zoxide'
fi

assert_file_contains "$tmp_dir/env.bash" "$xdg_source_literal"
assert_file_contains "$tmp_dir/env.bash" "oh_my_devenv_setup_xdg_dirs"
assert_file_contains "$tmp_dir/env.bash" "oh_my_devenv_source_env_file"
assert_file_contains "$tmp_dir/env.bash" "oh_my_devenv_source_env_file \"$env_overlay_literal\""
if [[ "$powershell_overlay_path" != "$powershell_loader_dir/"* ]]; then
  fail_test "PowerShell profile loader directory does not match the overlay inventory: $powershell_overlay_path"
fi
# shellcheck disable=SC2016
powershell_loader_line='$ohMyDevenvLocalProfile = Join-Path $PSScriptRoot'
grep -Fxq "$powershell_loader_line '${powershell_overlay_path#"$powershell_loader_dir/"}'" "$repo_root/$powershell_profile_source" \
  || fail_test "PowerShell profile loader does not use the inventory path: $powershell_overlay_path"
if [[ "${powershell_secrets_path%/*}" != "$powershell_loader_dir" ]]; then
  fail_test "PowerShell secrets loader directory does not match the overlay inventory: $powershell_secrets_path"
fi
assert_file_contains "$repo_root/$powershell_profile_source" \
  "\$ohMyDevenvLocalSecrets = Join-Path \$PSScriptRoot '${powershell_secrets_path##*/}'"
assert_file_not_contains "$tmp_dir/env.bash" "$bootstrap_overlay_literal"
assert_file_not_contains "$tmp_dir/env.bash" "$shared_secrets_literal"
assert_file_not_contains "$tmp_dir/env.bash" "$bash_overlay_literal"

# Exercise the actual interactive rc files with a marker at the inventory path.
secrets_home="$tmp_dir/secrets-home"
secrets_fixture="$(HOME="$secrets_home" XDG_CONFIG_HOME="$secrets_home/.config" \
  local_overlay_expand "$shared_secrets_literal" exact)"
mkdir -p "${secrets_fixture%/*}" "$secrets_home"/{.bash,.zsh,.local/share/oh-my-devenv,bin}
stage_smoke_shell_resolver "$secrets_home" "$xdg_resolver"
shell_overlay_log="$tmp_dir/shell-overlay.err"
check_shell_overlays() {
  local markers=""
  # shellcheck disable=SC2016
  markers="$(run_smoke_shell "$secrets_home" env -i HOME="$secrets_home" PATH="$secrets_home/bin" TERM=dumb \
    "$(command -v "$shell_name")" "${shell_flags[@]}" -c \
    '. "$1" && printf "%s:%s:%s\n" "${SECRET_PROBE:-}" "${ENV_PROBE:-}" "${RC_PROBE:-}"' \
    _ "$tmp_dir/dot_${shell_name}rc" </dev/null 2>"$shell_overlay_log")"
  [[ "$markers" == "$1" ]] || fail_test "$shell_name loaded '$markers', expected '$1'"
  assert_file_not_contains "$shell_overlay_log" 'private-sentinel'
}
for shell_name in bash zsh; do
  cp "$tmp_dir/env.$shell_name" "$secrets_home/.$shell_name/env.$shell_name"
  shell_flags=(-fi)
  if [[ "$shell_name" == bash ]]; then
    shell_flags=(--noprofile --norc -i)
  fi
  shell_env="$(HOME="$secrets_home" XDG_CONFIG_HOME="$secrets_home/.config" local_overlay_expand "$env_overlay_literal" exact)"
  shell_rc="$(HOME="$secrets_home" XDG_CONFIG_HOME="$secrets_home/.config" local_overlay_expand "$(local_overlay_location "${shell_name}rc")" exact)"
  mkdir -p "${shell_env%/*}" "${shell_rc%/*}"
  printf 'ENV_PROBE=loaded\n' >"$secrets_home/env-target"
  printf 'RC_PROBE=loaded\n' >"$secrets_home/rc-target"
  ln -s "$secrets_home/env-target" "$shell_env"
  ln -s "$secrets_home/rc-target" "$shell_rc"
  printf 'SECRET_PROBE=private-sentinel\n' >"$secrets_fixture"
  chmod 0600 "$secrets_fixture"
  check_shell_overlays 'private-sentinel:loaded:loaded'
  for unsafe_mode in 0644 1600; do
    chmod "$unsafe_mode" "$secrets_fixture"
    check_shell_overlays ':loaded:loaded'
    assert_file_contains "$shell_overlay_log" "$secrets_fixture"
  done
  chmod 0600 "$secrets_fixture"
  mv "$secrets_fixture" "$secrets_home/secret-target"
  ln -s "$secrets_home/secret-target" "$secrets_fixture"
  check_shell_overlays ':loaded:loaded'
  assert_file_contains "$shell_overlay_log" "$secrets_fixture"
  rm "$secrets_fixture"
  mv "$secrets_home/secret-target" "$secrets_fixture"
  mv "$secrets_home/.config" "$secrets_home/linked-config"
  ln -s "$secrets_home/linked-config" "$secrets_home/.config"
  check_shell_overlays '::'
  for overlay_path in "$secrets_fixture" "$shell_env" "$shell_rc"; do
    assert_file_contains "$shell_overlay_log" "$overlay_path"
  done
  rm "$secrets_home/.config"
  mv "$secrets_home/linked-config" "$secrets_home/.config"
  rm "$shell_env" "$shell_rc" "$secrets_fixture"
  mkdir "$secrets_fixture"
  ln -s "$secrets_home/missing" "$shell_rc"
  check_shell_overlays '::'
  assert_file_contains "$shell_overlay_log" "$secrets_fixture"
  assert_file_contains "$shell_overlay_log" "$shell_rc"
  rmdir "$secrets_fixture"
  rm "$shell_rc"
done

smoke_phase "Checking shared Unix shell choices..."
shared_choice_root="$tmp_dir/shared-shell-choices"
shared_choice_scripts="$shared_choice_root/bootstrap/scripts"
shared_choice_manifests="$shared_choice_root/bootstrap/manifests"
shared_choice_xdg="$shared_choice_root/dot_local/share/oh-my-devenv/xdg.sh"
shared_choice_home="$shared_choice_root/home"
shared_choice_shell_xdg="$shared_choice_home/.local/share/oh-my-devenv/xdg.sh"
shared_choice_path="$shared_choice_root/path"
mkdir -p "$shared_choice_scripts" "$shared_choice_manifests" "${shared_choice_xdg%/*}" \
  "${shared_choice_shell_xdg%/*}" "$shared_choice_path" "$shared_choice_home/.config"

map_smoke_brew_prefixes "$script_dir/common.sh" "$shared_choice_root" >"$shared_choice_scripts/common.sh"
cp "$script_dir/local-overlays.sh" "$shared_choice_scripts/"
# shellcheck disable=SC2016
printf '%s\t%s\t%s\t%s\t%s\t%s\n' bootstrap_env bootstrap.env.example '$XDG_CONFIG_HOME/fixture.env' exact both standard \
  >"$shared_choice_manifests/local-overlays.tsv"
printf 'BOOTSTRAP_FIXTURE\tflag\tboth\n' >"$shared_choice_manifests/bootstrap-env.tsv"
printf 'BOOTSTRAP_FIXTURE=1\n' >"$shared_choice_home/.config/fixture.env"
map_smoke_brew_prefixes "$xdg_resolver" "$shared_choice_root" >"$shared_choice_xdg"
cp "$shared_choice_xdg" "$shared_choice_shell_xdg"

for shell_name in bash zsh; do
  mkdir -p "$shared_choice_home/.$shell_name"
  chezmoi --source="$repo_root" --override-data-file "$tmp_data_file" \
    --override-data "{\"chezmoi\":$darwin_chezmoi_data}" execute-template \
    --file "$repo_root/dot_$shell_name/env.$shell_name.tmpl" >"$tmp_dir/shared-choice-$shell_name"
  map_smoke_brew_prefixes "$tmp_dir/shared-choice-$shell_name" "$shared_choice_root" \
    >"$shared_choice_home/.$shell_name/env.$shell_name"
done

# Invoke the resolved executable in each shell. A bare name would dispatch to
# a function when an empty PATH entry refers to the current directory.
for shell_name in bash zsh; do
  brew_path_root="$shared_choice_root/brew-path-$shell_name"
  mkdir -p "$brew_path_root"/{cache,"second bin",directory/brew,non-executable}
  for brew_path_stub in brew cache/brew "second bin/brew"; do
    printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$brew_path_stub" >"$brew_path_root/$brew_path_stub"
    chmod +x "$brew_path_root/$brew_path_stub"
  done
  : >"$brew_path_root/non-executable/brew"
  for brew_path_case in empty trailing function version ordered stale missing unset; do
    brew_path_expected='second bin/brew'
    brew_path_status=0
    # shellcheck disable=SC2016
    brew_path_actual="$(env -i HOME="$brew_path_root" ZSH_VERSION=fixture "$(command -v "$shell_name")" -c '
      source "$1"
      cd "$HOME" || exit 2
      case "$2" in
        empty) PATH=:/usr/bin:/bin ;;
        trailing) PATH=missing: ;;
        function | version) PATH="second bin" ;;
        ordered | stale)
          PATH="$HOME/cache:$HOME/second bin"
          if [[ "$2" == stale ]]; then
            hash brew || exit 2
            /bin/mv cache/brew cache/absent || exit 2
          fi
          ;;
        missing) PATH=directory:non-executable:missing ;;
        unset) unset PATH ;;
      esac
      if [[ "$2" != stale && "$2" != version ]]; then
        brew() { printf "function\n"; }
      fi
      if [[ "$2" != version && -n ${BASH_VERSION:-} ]]; then
        unset ZSH_VERSION
      fi
      IFS=,
      flags=$-
      oh_my_devenv_brew_command >resolved
      lookup_rc=$?
      [[ "$IFS" == , && "$-" == "$flags" ]] || exit 3
      (( lookup_rc == 0 )) || exit "$lookup_rc"
      IFS= read -r selected <resolved
      "$selected"
    ' _ "$shared_choice_xdg" "$brew_path_case")" || brew_path_status=$?
    case "$brew_path_case" in
      empty | trailing) brew_path_expected=brew ;;
      ordered) brew_path_expected=cache/brew ;;
      missing | unset) brew_path_expected='' ;;
    esac
    if [[ "$brew_path_case" == missing || "$brew_path_case" == unset ]]; then
      [[ "$brew_path_status" == 1 && -z "$brew_path_actual" ]] \
        || fail_test "$shell_name Homebrew lookup returned $brew_path_status and '$brew_path_actual' with no executable"
    else
      [[ "$brew_path_status" == 0 && "$brew_path_actual" == "$brew_path_expected" ]] \
        || fail_test "$shell_name Homebrew lookup ($brew_path_case) invoked '$brew_path_actual', exit $brew_path_status"
    fi
  done
done

cp "$repo_root/dot_bash_profile" "$shared_choice_home/.bash_profile"
cp "$repo_root/dot_profile" "$shared_choice_home/.profile"
cp "$repo_root/dot_zprofile" "$shared_choice_home/.zprofile"

run_shared_choice_shell() {
  local shell_name="$1" report="$2"
  shift 2
  local entry
  local -a shell_options=()

  case "$shell_name" in
    bash)
      shell_options=(--noprofile --norc)
      entry=.bash_profile
      ;;
    zsh)
      shell_options=(-f)
      entry=.zprofile
      ;;
  esac
  # shellcheck disable=SC2016
  env -i HOME="$shared_choice_home" PATH="$shared_choice_path:/usr/bin:/bin" "$@" \
    "$(command -v "$shell_name")" ${shell_options[@]+"${shell_options[@]}"} -c \
    'if [[ -n ${BREW_FUNCTION_FIXTURE:-} ]]; then eval "$BREW_FUNCTION_FIXTURE"; fi; . "$1"; eval "$2"' \
    _ "$shared_choice_home/$entry" "$report"
}

run_shared_choice_bootstrap() {
  local report="$1"
  shift
  # shellcheck disable=SC2016
  env -i HOME="$shared_choice_home" PATH="$shared_choice_path:/usr/bin:/bin" "$@" \
    bash -eu -c '. "$1"; eval "$2"' _ "$shared_choice_scripts/common.sh" "$report"
}

# Start with Intel and PATH installations. Add Apple Silicon, then check the
# PATH-only case. The stubs report the executable each startup actually used.
for brew_fixture in "$shared_choice_path/brew" "$shared_choice_root/usr/local/bin/brew" \
  "$shared_choice_root/opt/homebrew/bin/brew"; do
  mkdir -p "${brew_fixture%/*}"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n[ "$1" = shellenv ] || exit 1\nprintf "export BREW_FIXTURE=%%s\\n" "$0"\n' >"$brew_fixture"
  chmod +x "$brew_fixture"
done
mv "$shared_choice_root/opt/homebrew/bin/brew" "$shared_choice_root/arm-brew"
for brew_choice in intel arm path; do
  case "$brew_choice" in
    intel) expected_brew="$shared_choice_root/usr/local/bin/brew" ;;
    arm)
      expected_brew="$shared_choice_root/opt/homebrew/bin/brew"
      mv "$shared_choice_root/arm-brew" "$expected_brew"
      ;;
    path)
      rm "$shared_choice_root"/{opt/homebrew,usr/local}/bin/brew
      expected_brew="$shared_choice_path/brew"
      ;;
  esac
  bootstrap_brew="$(run_shared_choice_bootstrap brew_command)"
  [[ "$bootstrap_brew" == "$expected_brew" ]] \
    || fail_test "bootstrap chose $bootstrap_brew for $brew_choice Homebrew; expected $expected_brew"
  for shell_name in bash zsh; do
    # shellcheck disable=SC2016
    shell_brew="$(run_shared_choice_shell "$shell_name" 'printf "%s\n" "${BREW_FIXTURE:-}"' \
      'BREW_FUNCTION_FIXTURE=brew() { printf "export BREW_FIXTURE=function\n"; }')"
    [[ "$shell_brew" == "$expected_brew" ]] \
      || fail_test "$shell_name chose $shell_brew for $brew_choice Homebrew; expected $expected_brew"
  done
done

# The synthetic manifest carries the only overlay this bootstrap fixture reads.
# shellcheck disable=SC2016
bootstrap_fixture="$(run_shared_choice_bootstrap 'printf "%s\n" "${BOOTSTRAP_FIXTURE:-}"')"
[[ "$bootstrap_fixture" == 1 ]] || fail_test "bootstrap.env did not follow the overlay inventory"

restricted_bootstrap_bin="$shared_choice_root/restricted-bin"
mkdir -p "$restricted_bootstrap_bin"
for fixture_command in bash dirname; do
  ln -s "$(command -v "$fixture_command")" "$restricted_bootstrap_bin/$fixture_command"
done
# shellcheck disable=SC2016
bootstrap_fixture="$(run_shared_choice_bootstrap 'printf "%s\n" "${BOOTSTRAP_FIXTURE:-}"' \
  PATH="$restricted_bootstrap_bin")" || fail_test 'bootstrap overlay requires awk on incoming PATH'
[[ "$bootstrap_fixture" == 1 ]] || fail_test 'restricted PATH prevented bootstrap overlay loading'

bootstrap_fixture_manifest="$shared_choice_manifests/local-overlays.tsv"
cp "$bootstrap_fixture_manifest" "$bootstrap_fixture_manifest.exact"
# shellcheck disable=SC2016
bootstrap_fixture_glob='$XDG_CONFIG_HOME/fixture*.env'
printf '%s\t%s\t%s\t%s\t%s\t%s\n' bootstrap_env bootstrap.env.example "$bootstrap_fixture_glob" glob both standard \
  >"$bootstrap_fixture_manifest"
expect_failure "$tmp_dir/bootstrap-glob.err" run_shared_choice_bootstrap ':'
assert_file_contains "$tmp_dir/bootstrap-glob.err" "bootstrap_env"
assert_file_contains "$tmp_dir/bootstrap-glob.err" "$bootstrap_fixture_glob"
sed $'s/\tboth\tstandard$/\twindows\tstandard/' "$bootstrap_fixture_manifest.exact" >"$bootstrap_fixture_manifest"
expect_failure "$tmp_dir/bootstrap-platform.err" run_shared_choice_bootstrap ':'
assert_file_contains "$tmp_dir/bootstrap-platform.err" 'local overlay bootstrap_env is unavailable on unix'
mv "$bootstrap_fixture_manifest.exact" "$bootstrap_fixture_manifest"

# shellcheck disable=SC2016
printf '%s\n' 'BOOTSTRAP_FIXTURE=$(false)' >"$shared_choice_home/.config/fixture.env"
# shellcheck disable=SC2016
expect_failure "$tmp_dir/bootstrap-errexit.err" env -i HOME="$shared_choice_home" PATH=/usr/bin:/bin \
  bash -eu -c '. "$1"; : >"$HOME/bootstrap-continued"' _ "$shared_choice_scripts/common.sh"
[[ ! -e "$shared_choice_home/bootstrap-continued" ]] || fail_test 'bootstrap continued after an overlay failure'
rm "$shared_choice_home/.config/fixture.env"

syntax_check bash "$script_dir/go-path.sh"
syntax_check zsh "$script_dir/go-path.sh"
shellcheck -s bash "$script_dir/go-path.sh"
# The startup entries use the environment and must work without invoking Go.
go_startup_log="$shared_choice_home/go-invoked"
cat >"$shared_choice_path/go" <<'EOF'
#!/bin/sh
touch "$HOME/go-invoked"
exit 99
EOF
chmod +x "$shared_choice_path/go"
go_fixture_first="$shared_choice_home/first-go"
go_fixture_second="$shared_choice_home/second-go"
go_fixture_explicit="$shared_choice_home/explicit go bin"
go_fixture_overlay="$shared_choice_home/overlay first"
go_fixture_overlay_gobin="$shared_choice_home/overlay go bin"
mkdir -p "$shared_choice_home/go/bin" "$go_fixture_first/bin" "$go_fixture_second/bin" \
  "$go_fixture_explicit" "$go_fixture_overlay" "$go_fixture_overlay_gobin"
for go_fixture_dir in "$shared_choice_home/go/bin" "$go_fixture_first/bin" "$go_fixture_second/bin" \
  "$go_fixture_explicit" "$go_fixture_overlay"; do
  printf '#!/bin/sh\nexit 0\n' >"$go_fixture_dir/fixture-go-tool"
  chmod +x "$go_fixture_dir/fixture-go-tool"
done
# shellcheck disable=SC2016
go_env_report='sh -c '\''printf "%s|%s\n" "${GOPATH-unset}" "${GOBIN-unset}"'\'''
for shell_name in bash zsh; do
  shell_go_env="$(run_shared_choice_shell "$shell_name" "$go_env_report")"
  [[ "$shell_go_env" == 'unset|unset' ]] || fail_test "$shell_name exported Go defaults: $shell_go_env"
  for go_case in default list explicit; do
    go_inputs=()
    case "$go_case" in
      default) expected_go_dir="$shared_choice_home/go/bin" ;;
      list)
        go_inputs=(GOPATH="$go_fixture_first:$go_fixture_second")
        expected_go_dir="$go_fixture_first/bin"
        ;;
      explicit)
        go_inputs=(GOPATH="$go_fixture_first:$go_fixture_second" GOBIN="$go_fixture_explicit")
        expected_go_dir="$go_fixture_explicit"
        ;;
    esac
    startup_go_tool="$(run_shared_choice_shell "$shell_name" 'command -v fixture-go-tool' ${go_inputs[@]+"${go_inputs[@]}"} || true)"
    [[ "$startup_go_tool" == "$expected_go_dir/fixture-go-tool" ]] \
      || fail_test "$shell_name did not select '$expected_go_dir' for $go_case Go paths"
  done
done
go_env_overlay="$(HOME="$shared_choice_home" XDG_CONFIG_HOME="$shared_choice_home/.config" \
  local_overlay_expand "$env_overlay_literal" exact)"
mkdir -p "${go_env_overlay%/*}"
printf 'export GOBIN=%q\npath_reorder_front %q\n' "$go_fixture_overlay_gobin" "$go_fixture_overlay" >"$go_env_overlay"
for shell_name in bash zsh; do
  # shellcheck disable=SC2016
  startup_go_path="$(run_shared_choice_shell "$shell_name" 'printf "%s\n" "$PATH"')"
  [[ "$startup_go_path" == "$go_fixture_overlay:"* && ":$startup_go_path:" == *":$shared_choice_home/go/bin:"* ]] \
    || fail_test "$shell_name env overlay PATH prefix did not stay ahead of the baseline Go entry"
  [[ ":$startup_go_path:" != *":$go_fixture_overlay_gobin:"* ]] \
    || fail_test "$shell_name startup added the overlay GOBIN to PATH"
done
[[ ! -e "$go_startup_log" ]] || fail_test 'shell startup invoked Go'

syntax_check sh "$repo_root/dot_profile"
syntax_check bash "$repo_root/dot_bash_profile"

# Login shells must load the shared overlay even though .bashrc returns early
# for non-interactive shells. Source the exact login entry in a clean Bash
# without host /etc/profile or dotfiles; every managed dependency is a fixture.
login_home="$tmp_dir/login-home"
mkdir -p "$login_home/.bash" "$login_home/.config/oh-my-devenv" "$login_home/.local/share/oh-my-devenv"
cp "$repo_root/dot_bash_profile" "$login_home/.bash_profile"
cp "$repo_root/dot_profile" "$login_home/.profile"
stage_smoke_shell_resolver "$login_home" "$xdg_resolver"
cp "$tmp_dir/env.bash" "$login_home/.bash/env.bash"
cp "$tmp_dir/dot_bashrc" "$login_home/.bashrc"
printf 'overlay_probe() { printf "loaded"; }\n' >"$login_home/.config/oh-my-devenv/env.sh"
# shellcheck disable=SC2016
login_overlay="$(run_smoke_shell "$login_home" env -i HOME="$login_home" PATH=/usr/bin:/bin XDG_CONFIG_HOME="$login_home/.config" \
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
report child "$(SMOKE_BREW_LOG="$HOME/child-brew.calls" \
  "$OH_MY_DEVENV_SMOKE_SHELL" "$OH_MY_DEVENV_SMOKE_SHELL_FLAG" -c '. "$HOME/$1"; printf "%s" "$PATH"' _ "$OH_MY_DEVENV_SMOKE_ENTRY")"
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
  stage_smoke_shell_resolver "$path_home" "$xdg_resolver"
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
  path_output="$(run_smoke_shell "$path_home" env -i HOME="$path_home" PATH="$path_inherited" \
    OH_MY_DEVENV_SMOKE_PATH_ROOT="$path_root" OH_MY_DEVENV_SMOKE_SHELL="$path_shell_bin" \
    OH_MY_DEVENV_SMOKE_SHELL_FLAG="$path_shell_flag" \
    OH_MY_DEVENV_SMOKE_ENTRY="$path_entry" OH_MY_DEVENV_SMOKE_ENV="$path_env" \
    "$path_shell_bin" "$path_shell_flag" -c "$path_command" _ "$path_scenario" 2>"$tmp_dir/path-$path_shell.err")" \
    || fail_test "$path_shell path_reorder_front scenario exited with status $?"
  [[ ! -s "$tmp_dir/path-$path_shell.err" ]] \
    || fail_test "$path_shell path_reorder_front scenario wrote to stderr: $(cat "$tmp_dir/path-$path_shell.err")"
  assert_smoke_brew_call "$path_home/child-brew.calls"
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
  run_smoke_shell "$tmp_dir/path-home-bash" env -i HOME="$tmp_dir/path-home-bash" PATH="$path_inherited" \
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
mise_default_data="$(env -i HOME="$mise_home" bash -c 'source "$1"; oh_my_devenv_resolve_xdg_data_home' _ "$smoke_xdg_resolver")"
mkdir -p "$mise_default_data/mise/shims" "$mise_root/xdg-data/mise/shims" \
  "$mise_root/mise-data/shims" "$mise_root/shims-override" "$mise_root/empty-config"
cp "$tmp_dir/env.bash" "$mise_root/env.bash"
cp "$tmp_dir/env.zsh" "$mise_root/env.zsh"
mkdir -p "$mise_home/.local/share/oh-my-devenv"
stage_smoke_shell_resolver "$mise_home" "$xdg_resolver"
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
    actual_shims="$(run_smoke_shell "$mise_home" env -i HOME="$mise_home" PATH=/usr/bin:/bin XDG_CONFIG_HOME="$mise_home/.config" \
      ${mise_env[@]+"${mise_env[@]}"} \
      "$mise_shell" -c '. "$1"; printf "%s\n" "${PATH%%:*}"' _ "$mise_root/env.$mise_shell")"
    [[ "$actual_shims" == "$expected_shims" ]] \
      || fail_test "$mise_shell mise shims for $mise_case resolved to '$actual_shims'; expected '$expected_shims'"
  done
done

smoke_phase "Rendering and checking chezmoi hooks..."
render_stack_template_cases() {
  local template="$1" output="$2" chezmoi_data="$3"
  shift 3
  local state value stacks_json override

  for state in "$@"; do
    value="$state"
    if [[ "$state" == missing ]]; then
      value=''
    fi
    stacks_json="$(stack_fixture_data json true "go=$value")" || return 1
    override="{\"desktopBaseline\":true,\"stacks\":$stacks_json,\"chezmoi\":$chezmoi_data}"
    case "$state" in
      true | false)
        chezmoi --source="$repo_root" --override-data "$override" execute-template \
          --file "$repo_root/$template" >"$output.$state"
        ;;
      *)
        expect_failure "$output.err" chezmoi --source="$repo_root" --override-data "$override" \
          execute-template --file "$repo_root/$template"
        assert_file_contains "$output.err" 'chezmoi edit-config'
        ;;
    esac
  done
}

check_rendered_toml() {
  local rendered="$1" description="$2"
  # shellcheck disable=SC2016
  chezmoi --source="$repo_root" execute-template --with-stdin '{{ .chezmoi.stdin | fromToml | toJson }}' \
    <"$rendered" >/dev/null || fail_test "invalid TOML in $description"
}

mise_template=dot_config/mise/config.toml.tmpl
render_stack_template_cases "$mise_template" "$tmp_dir/mise-config" "$supported_linux_chezmoi_data" true false missing '"false"'
render_stack_template_cases "$mise_template" "$tmp_dir/windows-mise-config" "$windows_chezmoi_data" true false missing '"false"'
assert_file_contains "$tmp_dir/mise-config.true" 'go = '
assert_file_not_contains "$tmp_dir/mise-config.false" 'go = '
for mise_config in "$tmp_dir"/{mise-config,windows-mise-config}.{true,false}; do
  go_gobin_setting="$(chezmoi --source="$repo_root" execute-template --with-stdin \
    '{{ .chezmoi.stdin | fromToml | dig "settings" "go" "set_gobin" nil | toJson }}' <"$mise_config")"
  expected_go_gobin_setting=null
  if [[ "$mise_config" == *.true ]]; then
    expected_go_gobin_setting=false
  fi
  [[ "$go_gobin_setting" == "$expected_go_gobin_setting" ]] \
    || fail_test "settings.go.set_gobin in ${mise_config##*/} is $go_gobin_setting; expected $expected_go_gobin_setting"
done
mise_sha256=(sha256sum)
if ! command -v sha256sum >/dev/null 2>&1; then
  require_command shasum
  mise_sha256=(shasum -a 256)
fi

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
gitconfig_portable_reference=''
ssh_shared_settings="$tmp_dir/ssh-shared-settings"
ssh_unix_settings="$tmp_dir/ssh-unix-settings"
: >"$ssh_shared_settings"
: >"$ssh_unix_settings"
awk -v shared="$ssh_shared_settings" -v unix="$ssh_unix_settings" '
  /^Host \*$/ { host++; in_host = 1; next }
  !in_host || /^[[:space:]]*(#|$)/ { next }
  /^\{\{- if ne \.chezmoi\.os "windows" \}\}$/ { blocks++; in_unix = 1; next }
  /^\{\{- end \}\}$/ { if (!in_unix) exit 1; in_unix = 0; next }
  /\{\{|^[^[:space:]]/ { exit 1 }
  {
    if ($1 !~ /^[[:alnum:]]+$/ || NF < 2) exit 1
    if (in_unix) { print > unix; unix_count++ }
    else { print > shared; shared_count++ }
  }
  END { if (host != 1 || blocks != 1 || in_unix || !shared_count || !unix_count) exit 1 }
' "$repo_root/private_dot_ssh/private_config.tmpl" \
  || fail_test 'SSH config template has an unsupported global policy structure'
for hook_platform in "${hook_platforms[@]}" "windows|$windows_chezmoi_data"; do
  hook_platform_name="${hook_platform%%|*}"
  platform_data="${hook_platform#*|}"
  platform_override="$(desktop_override_data "$platform_data")"

  agent_extension='sh'
  if [[ "$hook_platform_name" == windows ]]; then agent_extension=ps1; fi
  for agent_enabled in true false; do
    agent_stacks="$(stack_fixture_data json true "agents=$agent_enabled")"
    for desktop_requested in true false; do
      agent_render="$tmp_dir/agent-$hook_platform_name-$agent_enabled-$desktop_requested"
      chezmoi --source="$repo_root" --override-data "{\"stacks\":$agent_stacks,\"desktopBaseline\":$desktop_requested,\"chezmoi\":$platform_data}" \
        execute-template --file "$repo_root/.chezmoiscripts/run_onchange_after_51-install-agent-clis.$agent_extension.tmpl" >"$agent_render"
      if [[ "$agent_enabled" == false ]]; then
        [[ ! -s "$agent_render" ]] || fail_test "Hook 51 rendered for agents-off $hook_platform_name"
      elif [[ "$hook_platform_name" == windows ]]; then
        assert_file_contains "$agent_render" "-IncludeDesktop:\$$desktop_requested"
      else
        effective=false
        case "$hook_platform_name" in ubuntu | arch | macos) effective="$desktop_requested" ;; esac
        assert_file_contains "$agent_render" "# Requested desktopBaseline=$desktop_requested"
        assert_file_contains "$agent_render" "agent-clis.txt\" '$effective'"
      fi
    done
  done
  if [[ "$hook_platform_name" == ubuntu || "$hook_platform_name" == windows ]]; then
    expect_failure "$tmp_dir/invalid-agent-desktop.err" chezmoi --source="$repo_root" \
      --override-data "{\"stacks\":$full_stacks_json,\"desktopBaseline\":\"false\",\"chezmoi\":$platform_data}" \
      execute-template --file "$repo_root/.chezmoiscripts/run_onchange_after_51-install-agent-clis.$agent_extension.tmpl"
    assert_file_contains "$tmp_dir/invalid-agent-desktop.err" 'boolean desktopBaseline'
  fi

  if [[ "$hook_platform_name" == windows ]]; then
    mise_hash_label='mise config'
    stack_templates=(
      dot_config/oh-my-devenv/powershell/stack-go.txt.tmpl
      .chezmoiscripts/run_after_15-profile.ps1.tmpl
      .chezmoiscripts/run_onchange_after_40-install-runtimes.ps1.tmpl
      .chezmoiscripts/run_onchange_after_50-sync-ecosystem-tools.ps1.tmpl
      .chezmoiscripts/run_onchange_after_51-install-agent-clis.ps1.tmpl
      .chezmoiscripts/run_after_55-install-shell-completions.ps1.tmpl
      .chezmoiscripts/run_after_60-check.ps1.tmpl
    )
  else
    mise_hash_label='mise config hash'
    stack_templates=(
      dot_zsh/env.zsh.tmpl
      .chezmoiscripts/run_onchange_after_40-install-runtimes.sh.tmpl
      .chezmoiscripts/run_onchange_after_50-sync-ecosystem-tools.sh.tmpl
      .chezmoiscripts/run_onchange_after_51-install-agent-clis.sh.tmpl
      .chezmoiscripts/run_after_55-install-shell-completions.sh.tmpl
      .chezmoiscripts/run_after_60-check.sh.tmpl
    )
    if [[ "$hook_platform_name" == macos || "$hook_platform_name" == ubuntu ]]; then
      stack_templates+=(dot_bash/env.bash.tmpl)
    fi
  fi
  for stack_template in "${stack_templates[@]}"; do
    stack_render="$tmp_dir/$hook_platform_name-${stack_template##*/}"
    stack_true_render="$stack_render.true"
    stack_states=(true false)
    # Test invalid stack data on one platform per family for templates
    # without OS branches. The shell environments retain their OS cases.
    if [[ "$hook_platform_name" == macos || "$hook_platform_name" == windows || "$stack_template" == dot_*/env.*.tmpl ]]; then
      stack_states+=(missing '"false"')
    fi
    if [[ "$stack_template" == dot_bash/env.bash.tmpl ]]; then
      stack_true_render="$tmp_dir/bash-$hook_platform_name-env.bash"
      stack_states=(false missing '"false"')
    fi
    render_stack_template_cases "$stack_template" "$stack_render" "$platform_data" "${stack_states[@]}"
    if cmp -s "$stack_true_render" "$stack_render.false"; then
      fail_test "$stack_template rendered identically with Go on and off for $hook_platform_name"
    fi
    if [[ "$stack_template" == */run_onchange_after_40-install-runtimes.*.tmpl ]]; then
      # Use the reference configuration from the same platform family.
      mise_reference="$tmp_dir/mise-config"
      if [[ "$hook_platform_name" == windows ]]; then
        mise_reference="$tmp_dir/windows-mise-config"
      fi
      mise_hash_on="$("${mise_sha256[@]}" <"$mise_reference.true" | cut -d ' ' -f 1)"
      mise_hash_off="$("${mise_sha256[@]}" <"$mise_reference.false" | cut -d ' ' -f 1)"
      [[ "$(sed -n "s/^# $mise_hash_label: //p" "$stack_true_render")" == "$mise_hash_on" ]] \
        || fail_test "$hook_platform_name mise config differs from the reference with Go on"
      [[ "$(sed -n "s/^# $mise_hash_label: //p" "$stack_render.false")" == "$mise_hash_off" ]] \
        || fail_test "$hook_platform_name mise config differs from the reference with Go off"
    fi
    case "$stack_template" in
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

  for shared_template in dot_gitconfig.tmpl private_dot_ssh/private_config.tmpl; do
    shared_render="$tmp_dir/$hook_platform_name-$(basename "$shared_template" .tmpl)"
    chezmoi --source="$repo_root" --destination="$HOME" \
      --override-data-file "$tmp_data_file" --override-data "$platform_override" \
      execute-template --file "$repo_root/$shared_template" >"$shared_render"
  done
  gitconfig_render="$tmp_dir/$hook_platform_name-dot_gitconfig"
  assert_file_contains "$gitconfig_render" "$gitconfig_include_literal"
  gitconfig_keys="$(git config --no-includes --file "$gitconfig_render" --list | cut -d= -f1)"
  [[ "$(tail -n 1 <<<"$gitconfig_keys")" == 'include.path' && "$(grep -Fxc 'include.path' <<<"$gitconfig_keys")" == 1 ]] \
    || fail_test "$hook_platform_name gitconfig must define include.path once as its last key"
  gitconfig_portable_defaults=''
  for gitconfig_key in diff.algorithm fetch.prune merge.conflictstyle; do
    gitconfig_value="$(git config --no-includes --file "$gitconfig_render" --get-all "$gitconfig_key")" \
      || fail_test "$hook_platform_name gitconfig does not define $gitconfig_key"
    [[ -n "$gitconfig_value" && "$gitconfig_value" != *$'\n'* ]] \
      || fail_test "$hook_platform_name gitconfig must define one value for $gitconfig_key"
    gitconfig_portable_defaults+="$gitconfig_key=$gitconfig_value"$'\n'
  done
  if [[ -z "$gitconfig_portable_reference" ]]; then
    gitconfig_portable_reference="$gitconfig_portable_defaults"
  fi
  [[ "$gitconfig_portable_defaults" == "$gitconfig_portable_reference" ]] \
    || fail_test "$hook_platform_name gitconfig differs from the shared Git defaults"
  gitconfig_custom_xdg_render="$tmp_dir/$hook_platform_name-dot_gitconfig-custom-xdg"
  XDG_CONFIG_HOME="$tmp_dir/custom-config" chezmoi --source="$repo_root" --destination="$HOME" \
    --override-data-file "$tmp_data_file" --override-data "$platform_override" \
    execute-template --file "$repo_root/dot_gitconfig.tmpl" >"$gitconfig_custom_xdg_render"
  gitconfig_custom_xdg_paths="$gitconfig_custom_xdg_render.paths"
  git config --no-includes -f "$gitconfig_custom_xdg_render" --get-all include.path >"$gitconfig_custom_xdg_paths" \
    || fail_test 'Git config rendered with a custom XDG root must define include.path'
  diff -u <(printf '%s\n' "$gitconfig_include_path") "$gitconfig_custom_xdg_paths" \
    || fail_test 'Git config rendered with a custom XDG root must define only the fixed include path'
  grep -Fxq "$ssh_include_literal" "$tmp_dir/$hook_platform_name-private_config" \
    || fail_test "SSH config does not use the inventory include: $ssh_include_literal"

  ssh_render="$tmp_dir/$hook_platform_name-private_config"
  while IFS= read -r ssh_setting; do
    grep -Fxq "$ssh_setting" "$ssh_render" \
      || fail_test "$hook_platform_name SSH config lacks $ssh_setting"
  done <"$ssh_shared_settings"
  if grep -Eq '^[[:space:]]*IdentitiesOnly[[:space:]]+' "$ssh_render"; then
    fail_test "$hook_platform_name SSH config must not set IdentitiesOnly globally"
  fi
  while IFS= read -r ssh_setting; do
    if [[ "$hook_platform_name" == windows ]]; then
      ssh_option="$(awk '{print $1}' <<<"$ssh_setting")"
      if grep -Eiq "^[[:space:]]*${ssh_option}[[:space:]]+" "$ssh_render"; then
        fail_test "$hook_platform_name SSH config must not set $ssh_option"
      fi
    else
      grep -Fxq "$ssh_setting" "$ssh_render" \
        || fail_test "$hook_platform_name SSH config lacks $ssh_setting"
    fi
  done <"$ssh_unix_settings"

  managed_platform="$(chezmoi --source="$repo_root" --destination="$HOME" \
    --override-data-file "$tmp_data_file" --override-data "$platform_override" managed --format=)"
  [[ "$managed_platform" != *devenv-doctor* ]] || fail_test "$hook_platform_name manages the doctor skill"
  if [[ "$hook_platform_name" == windows ]]; then
    grep -Fxq 'core.autocrlf' <<<"$gitconfig_keys" \
      || fail_test 'Windows gitconfig does not define core.autocrlf'
    grep -Fxq 'core.longpaths' <<<"$gitconfig_keys" \
      || fail_test 'Windows gitconfig does not define core.longpaths'
    windows_core_line="$(grep -n '^\[core\]$' "$gitconfig_render" | head -n 1 | cut -d: -f1)"
    windows_include_line="$(grep -n '^\[include\]$' "$gitconfig_render" | head -n 1 | cut -d: -f1)"
    [[ -n "$windows_core_line" && -n "$windows_include_line" && "$windows_core_line" -lt "$windows_include_line" ]] \
      || fail_test 'Windows gitconfig must place [core] before [include]'
    windows_dispatch="$(chezmoi --source="$repo_root" --override-data "$platform_override" \
      execute-template '{{ includeTemplate "system-package-manager" . }} {{ includeTemplate "desktop-platform-supported" . }}')"
    [[ "$windows_dispatch" == 'winget true' ]] || fail_test "unexpected Windows dispatch: $windows_dispatch"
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
    if grep -Eq '^([.]chezmoiscripts/.*[.]sh$|[.](bash|zsh)(/|$)|[.]local/share(/|$)|[.]config/(fontconfig|ghostty)(/|$))' <<<"$managed_platform"; then
      fail_test 'Windows manages a Unix-only target'
    fi
    [[ "$(grep -E '^\.local/bin/' <<<"$managed_platform" | LC_ALL=C sort)" == $'.local/bin/omd.cmd\n.local/bin/omd.ps1' ]] \
      || fail_test 'Windows must manage only the two Windows omd launchers under .local/bin'
    terminal_fragment_dir='AppData/Local/Microsoft/Windows Terminal/Fragments/oh-my-devenv'
    terminal_fragment="$terminal_fragment_dir/desktop.json"
    grep -Fxq "$terminal_fragment" <<<"$managed_platform" \
      || fail_test 'Windows desktop baseline does not manage the Terminal fragment'
    while IFS= read -r managed_path; do
      case "$managed_path" in
        .* | "$terminal_fragment_dir" | "$terminal_fragment_dir/"*) ;;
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
    chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
      --override-data "$platform_override" apply --exclude=scripts "$windows_desktop_home/AppData"
    [[ -s "$windows_desktop_target" ]] || fail_test 'Windows desktop apply did not write its Terminal fragment'
    windows_without_desktop="{\"stacks\":$full_stacks_json,\"chezmoi\":$windows_chezmoi_data}"
    expect_failure "$tmp_dir/windows-desktop-guard.err" chezmoi --source="$repo_root" \
      --destination="$windows_desktop_home" --override-data "$windows_without_desktop" \
      apply --exclude=scripts "$windows_desktop_home/AppData"
    assert_file_contains "$tmp_dir/windows-desktop-guard.err" "requires a boolean desktopBaseline. Set it with 'chezmoi edit-config'"
    cmp -s "$windows_desktop_target" "$tmp_dir/windows-desktop.json" \
      || fail_test 'Missing Windows desktop choice changed the Terminal fragment'

    windows_minimal_override="{\"desktopBaseline\":false,\"stacks\":$full_stacks_json,\"chezmoi\":$windows_chezmoi_data}"
    managed_windows_minimal="$(chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
      --override-data "$windows_minimal_override" managed --format=)"
    if grep -Fxq '.chezmoiscripts/22-install-desktop-assets.ps1' <<<"$managed_windows_minimal"; then
      fail_test 'Windows manages the desktop installer with the baseline disabled'
    fi
    grep -Fxq '.chezmoiscripts/20-install-system-packages.ps1' <<<"$managed_windows_minimal" \
      || fail_test 'Windows disables system packages with the desktop baseline'
    grep -Fxq "$windows_prompt_theme" <<<"$managed_windows_minimal" \
      || fail_test 'Windows does not manage the prompt theme with the desktop baseline disabled'
    chezmoi --source="$repo_root" --destination="$windows_desktop_home" \
      --override-data "$windows_minimal_override" apply --exclude=scripts "$windows_desktop_home/AppData"
    [[ ! -e "$windows_desktop_target" ]] || fail_test 'Windows desktop opt-out left the Terminal fragment in place'
    [[ "$(cat "$windows_desktop_neighbor")" == keep ]] || fail_test 'Windows desktop opt-out changed another Terminal fragment'
    chezmoi --source="$repo_root" --destination="$windows_desktop_home" --override-data "$windows_minimal_override" \
      execute-template --file "$repo_root/.chezmoiscripts/run_after_60-check.ps1.tmpl" >"$tmp_dir/windows-check-disabled.ps1"
    # shellcheck disable=SC2016
    assert_file_contains "$tmp_dir/windows-check-disabled.ps1" '-EffectiveSelection'
    assert_file_contains "$tmp_dir/windows-check-disabled.ps1" '"false"]'
    # Native syntax and lint checks of the rendered hooks run in Windows CI.
    for runtime_hook in 30-install-mise 40-install-runtimes 50-sync-ecosystem-tools; do
      grep -Fxq ".chezmoiscripts/$runtime_hook.ps1" <<<"$managed_platform" \
        || fail_test "Windows does not manage runtime hook $runtime_hook"
    done
    grep -Fxq '.chezmoiscripts/55-install-shell-completions.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell completion hook'
    [[ -f "$repo_root/.chezmoiscripts/run_after_55-install-shell-completions.ps1.tmpl" ]] \
      || fail_test 'The Windows completion hook must run on every apply'
    grep -Fxq '.config/oh-my-devenv/powershell/completions.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell completion loader'
    grep -Fxq '.config/oh-my-devenv/powershell/init-cache.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell init cache helper'
    grep -Fxq '.config/oh-my-devenv/powershell/overlay-audit.ps1' <<<"$managed_platform" \
      || fail_test 'Windows does not manage the PowerShell overlay audit helper'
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
  assert_file_not_contains "$gitconfig_render" '[core]'
  if grep -Eq '^core\.' <<<"$gitconfig_keys"; then
    fail_test "Unix $hook_platform_name gitconfig unexpectedly defines core.* settings"
  fi
  if grep -Eq '^([.]chezmoiscripts/.*[.]ps1|[.]config/oh-my-devenv(/|$)|AppData(/|$))' <<<"$managed_platform"; then
    fail_test "$hook_platform_name manages a Windows-only target, including the PowerShell profile and theme"
  fi
  [[ "$(grep -E '^\.local/bin/' <<<"$managed_platform")" == '.local/bin/omd' ]] \
    || fail_test "$hook_platform_name must manage only the Unix omd launcher under .local/bin"
  for hook_template in "$repo_root"/.chezmoiscripts/*.sh.tmpl; do
    rendered_hook="$tmp_dir/hook-$hook_platform_name-$(basename "$hook_template" .tmpl)"
    chezmoi --source="$smoke_source" \
      --override-data "$platform_override" \
      execute-template --file "$hook_template" >"$rendered_hook"
    syntax_check bash "$rendered_hook"
    shellcheck_rendered_bash "$rendered_hook"
  done
  # Register each main-source application template for every platform arm.
  for config_template in "$repo_root"/dot_config/*/*.tmpl "$repo_root"/dot_config/fontconfig/conf.d/*.tmpl; do
    [[ "$config_template" != "$repo_root/$mise_template" ]] || continue
    rendered_config="$tmp_dir/config-$hook_platform_name-$(basename "$config_template" .tmpl)"
    chezmoi --source="$repo_root" \
      --override-data "$platform_override" \
      execute-template --file "$config_template" >"$rendered_config"
    if [[ "$config_template" == *.toml.tmpl ]]; then
      check_rendered_toml "$rendered_config" "$config_template for $hook_platform_name"
    fi
  done
done

# Rendered hooks run below with only these commands on PATH, so a hook that
# unexpectedly reaches an installer fails instead of touching the host.
hook_stub_bin="$tmp_dir/hook-stub-bin"
mkdir -p "$hook_stub_bin" "$tmp_dir/hook-home"
for fixture_command in awk bash dirname; do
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

# Run phase wrappers with only fixture commands on PATH. Capture the full
# argument list and the executable path so quoted values reach the child intact.
quoted_suffix=$'\' $HOME `true`'
quoted_source="$tmp_dir/source$quoted_suffix"
quoted_config="$tmp_dir/config$quoted_suffix.toml"
quoted_home="$tmp_dir/home$quoted_suffix"
quoted_executable="$tmp_dir/chezmoi$quoted_suffix"
quoted_bin="$tmp_dir/bin$quoted_suffix"
quoted_tmp="$tmp_dir/temp$quoted_suffix"
quoted_scripts="$quoted_source/bootstrap/scripts"
quoted_manifests="$quoted_source/bootstrap/manifests"
quoted_record="$quoted_tmp/record-argv.sh"
quoted_argv="$tmp_dir/quoted-argv"
quoted_expected="$tmp_dir/quoted-expected"
mkdir -p "$quoted_source/dot_config" "$quoted_home" "$quoted_bin" "$quoted_tmp"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/bootstrap" "$repo_root/dot_local" "$quoted_source/"
cp -R "$repo_root/dot_config/mise" "$quoted_source/dot_config/"
map_smoke_brew_prefixes "$xdg_resolver" "$tmp_dir/quoted-prefixes" \
  >"$quoted_source/dot_local/share/oh-my-devenv/xdg.sh"
printf '[data]\ndesktopBaseline = true\n' >"$quoted_config"
stack_fixture_data toml true >>"$quoted_config"
printf 'fixture-uv\tpython-tools\n' >"$quoted_manifests/ecosystem/uv-tools.txt"
printf 'fixture-completion\tgo\n' >"$quoted_manifests/shell/completions.txt"

for quoted_command in awk bash basename dirname mkdir rm; do
  ln -s "$(command -v "$quoted_command")" "$quoted_bin/$quoted_command"
done
cat >"$quoted_bin/mktemp" <<'STUB'
#!/bin/bash
set -eu
case "$*" in
  '-d') mkdir "$TMPDIR/listing"; printf '%s\n' "$TMPDIR/listing" ;;
  '') : >"$TMPDIR/probe"; printf '%s\n' "$TMPDIR/probe" ;;
  *) exit 99 ;;
esac
STUB
cat >"$quoted_record" <<'STUB'
record_quoted_invocation() {
  local executable="$1"
  shift
  printf '%s\0' "$#" "$executable" "$@"
}
STUB
# shellcheck source=/dev/null
source "$quoted_record"
cat >"$quoted_executable" <<'STUB'
#!/bin/bash
set -eu
source "$HOOK_RECORD"
record_quoted_invocation "$0" "$@" >>"$HOOK_ARGV"
case "${0##*/}:$*" in
  git:--version) printf 'git version %s\n' "$HOOK_GIT_VERSION" ;;
  curl:* | git:*) exit 99 ;;
  mise:--version) printf 'fixture mise\n' ;;
  mise:which\ go) printf '%s/go\n' "${0%/*}" ;;
  go:env\ GOBIN) printf '%s/go tools\n' "$HOME" ;;
esac
STUB
chmod +x "$quoted_bin/mktemp" "$quoted_executable"
for quoted_command in brew curl git go mise; do
  ln -s "$quoted_executable" "$quoted_bin/$quoted_command"
done
for quoted_child in check install-{apt,pacman,brew}-packages install-maple-mono-font \
  install-oh-my-zsh-assets install-go-tools install-uv-tools install-shell-completions; do
  rm "$quoted_scripts/$quoted_child.sh"
  ln -s "$quoted_executable" "$quoted_scripts/$quoted_child.sh"
done
# Hook 51 runs the installer. Hook 60 sources its real manifest helpers.
mv "$quoted_scripts/install-agent-clis.sh" "$quoted_scripts/agent-library.sh"
cat >"$quoted_scripts/install-agent-clis.sh" <<'STUB'
#!/bin/bash
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  source "$HOOK_RECORD"
  record_quoted_invocation "$0" "$@" >>"$HOOK_ARGV"
else
  source "${BASH_SOURCE[0]%/*}/agent-library.sh"
fi
STUB
chmod +x "$quoted_scripts/install-agent-clis.sh"
cat >"$quoted_scripts/startup-banner.sh" <<'STUB'
source "$HOOK_RECORD"
print_startup_banner() {
  record_quoted_invocation "${BASH_SOURCE[0]}" "$@" >>"$HOOK_ARGV"
}
STUB

check_quoted_hook() {
  local platform="$1" data="$2" template="$3" hook_name="${3##*/}"
  local rendered="$tmp_dir/quoted-$platform-$hook_name" assignment bootstrap_path
  local package_script package_manifest phase_message="" platform_label=Linux
  case "$platform" in
    macos)
      package_script=brew
      package_manifest=Brewfile
      platform_label=macOS
      ;;
    arch)
      package_script=pacman
      package_manifest=pacman-packages.txt
      ;;
    ubuntu)
      package_script=apt
      package_manifest=apt-packages.txt
      ;;
  esac
  data="${data%\}},\"executable\":\"$quoted_executable\",\"arch\":\"fixture-arch\"}"
  chezmoi --source="$quoted_source" --config="$quoted_config" --destination="$quoted_home" \
    --override-data "{\"chezmoi\":$data}" execute-template --file "$template" >"$rendered"
  syntax_check bash "$rendered"
  assignment="$(sed -n '/^bootstrap_dir=/p' "$rendered")"
  # shellcheck disable=SC2016
  bootstrap_path="$(bash -c "$assignment"$'\n''printf "%s" "$bootstrap_dir"')"
  [[ "$bootstrap_path" == "$quoted_source/bootstrap" ]] \
    || fail_test "$platform $hook_name did not preserve bootstrap_dir"

  case "${hook_name##*_}" in
    00-*)
      record_quoted_invocation "$quoted_bin/git" --version
      record_quoted_invocation "$quoted_scripts/startup-banner.sh" "$platform_label, fixture-arch"
      ;;
    10-*) record_quoted_invocation "$quoted_executable" "--config=$quoted_config" "--source=$quoted_source" \
      "--destination=$quoted_home" "--persistent-state=$quoted_tmp/listing/chezmoistate.boltdb" \
      managed --include=files,symlinks --path-style=absolute --format= ;;
    20-*) record_quoted_invocation "$quoted_scripts/install-$package_script-packages.sh" "$quoted_manifests/system/$package_manifest" ;;
    22-*)
      record_quoted_invocation "$quoted_scripts/install-$package_script-packages.sh" "$quoted_manifests/desktop/$package_manifest"
      if [[ "$platform" != macos ]]; then
        record_quoted_invocation "$quoted_scripts/install-maple-mono-font.sh" "$quoted_manifests/desktop/maple-mono-nf-cn.env"
      fi
      ;;
    25-*)
      phase_message='Installing shell assets...'
      record_quoted_invocation "$quoted_scripts/install-oh-my-zsh-assets.sh" "$quoted_manifests/shell/oh-my-zsh-plugins.txt"
      ;;
    30-*)
      if [[ "$platform" == macos ]]; then record_quoted_invocation "$quoted_bin/brew" shellenv; fi
      record_quoted_invocation "$quoted_bin/mise" --version
      ;;
    40-*) record_quoted_invocation "$quoted_bin/mise" install --yes ;;
    50-*)
      phase_message='Syncing ecosystem tools...'
      record_quoted_invocation "$quoted_scripts/install-go-tools.sh" "$quoted_manifests/ecosystem/go-tools.txt"
      record_quoted_invocation "$quoted_scripts/install-uv-tools.sh" "$quoted_manifests/ecosystem/uv-tools.txt" python-tools
      ;;
    51-*)
      record_quoted_invocation "$quoted_bin/mise" which go
      record_quoted_invocation "$quoted_bin/go" env GOBIN
      phase_message='Installing agent CLIs...'
      record_quoted_invocation "$quoted_scripts/install-agent-clis.sh" "$quoted_manifests/ecosystem/agent-clis.txt" true
      ;;
    55-*)
      record_quoted_invocation "$quoted_bin/mise" which go
      record_quoted_invocation "$quoted_bin/go" env GOBIN
      phase_message='Installing shell completions...'
      record_quoted_invocation "$quoted_scripts/install-shell-completions.sh" install linux "$quoted_manifests/shell/completions.txt" go
      ;;
    60-*) record_quoted_invocation "$quoted_scripts/check.sh" "$quoted_config" "$full_stacks" true ;;
    *) fail_test "no expected child arguments for $hook_name" ;;
  esac >"$quoted_expected"

  : >"$quoted_argv"
  env -i HOME="$quoted_home" PATH="$quoted_bin" TMPDIR="$quoted_tmp" NO_COLOR=1 \
    HOOK_ARGV="$quoted_argv" HOOK_RECORD="$quoted_record" HOOK_GIT_VERSION="$git_minimum" \
    bash "$rendered" >"$rendered.out" \
    || fail_test "$platform $hook_name failed with special-character paths"
  cmp -s "$quoted_expected" "$quoted_argv" \
    || fail_test "$platform $hook_name changed child paths or arguments"
  if [[ -n "$phase_message" ]]; then
    assert_file_contains "$rendered.out" "$(output_label stdout phase) $phase_message"
  fi
}

for quoted_template in "$repo_root"/.chezmoiscripts/*.sh.tmpl; do
  check_quoted_hook ubuntu "$supported_linux_chezmoi_data" "$quoted_template"
done
# Exercise the other package branches and the Homebrew shellenv call as well.
for hook_platform in "${hook_platforms[@]}"; do
  case "${hook_platform%%|*}" in
    macos) quoted_hook_numbers=(10 20 22 30) ;;
    arch) quoted_hook_numbers=(10 20 22) ;;
    *) continue ;;
  esac
  for quoted_hook_number in "${quoted_hook_numbers[@]}"; do
    for quoted_template in "$repo_root"/.chezmoiscripts/run_*_"$quoted_hook_number"-*.sh.tmpl; do
      check_quoted_hook "${hook_platform%%|*}" "${hook_platform#*|}" "$quoted_template"
    done
  done
done

# Darwin hook 10 must accept an Intel-prefix installation outside PATH.
quoted_intel_brew="$tmp_dir/quoted-prefixes/usr/local/bin/brew"
mkdir -p "${quoted_intel_brew%/*}"
mv "$quoted_bin/brew" "$quoted_intel_brew"
check_quoted_hook macos "$darwin_chezmoi_data" "$repo_root/.chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl"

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
desktop_hook_template=run_onchange_after_22-install-desktop-assets.sh.tmpl
for desktop_platform in ubuntu macos; do
  desktop_hook_log="$tmp_dir/quoted-$desktop_platform-$desktop_hook_template.out"
  run_ci_desktop_probe "$desktop_platform" "$desktop_hook_log" >"$ci_probe/$desktop_platform.log" 2>&1 \
    || fail_test "$desktop_platform desktop CI round trip failed: $(<"$ci_probe/$desktop_platform.log")"
  assert_file_contains "$ci_probe/$desktop_platform.log" 'Round trip passed.'
done
expect_failure "$ci_probe/desktop-skipped.err" run_ci_desktop_probe skipped "$tmp_dir/wsl-desktop.err"
assert_file_contains "$ci_probe/desktop-skipped.err" 'apply-first.log.'
assert_file_contains "$ci_probe/desktop-skipped.err" 'the desktop installation branch did not run'
expect_failure "$ci_probe/desktop-restore.err" run_ci_desktop_probe restore-skipped \
  "$tmp_dir/quoted-ubuntu-$desktop_hook_template.out" true
assert_file_contains "$ci_probe/desktop-restore.err" 'apply-restore.log.'
assert_file_contains "$ci_probe/desktop-restore.err" 'the desktop installation branch did not run'
run_ci_agent_probe() {
  local fixture_home="$ci_probe/$1" desktop="$2" log="$3"
  mkdir -p "$fixture_home/core" "$fixture_home/go/bin" "$fixture_home/custom-go/bin"
  ln -s "$fixture_home/core" "$fixture_home/core-alias"
  env -i CI=true HOME="$fixture_home" TMPDIR="$ci_probe" HC_INSTALL_DIR="$fixture_home/core" GOPATH="$fixture_home/custom-go" \
    PATH="$fixture_home/go/bin:$fixture_home/custom-go/bin:$fixture_home/core:$fixture_home/core-alias:$ci_probe_bin:/usr/bin:/bin" \
    REAL_CI_CHEZMOI="$(command -v chezmoi)" CI_PROBE_BAD_REPORT="${4:-}" CI_PROBE_DESKTOP="$desktop" \
    CI_PROBE_DESKTOP_LOG="$tmp_dir/quoted-ubuntu-$desktop_hook_template.out" CI_PROBE_AGENT_LOG="$log" \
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
  /bin/bash -c 'set -euo pipefail; source "$1"; oh_my_devenv_brew_command() { printf "%s/brew\n" "$HOMEBREW_FIXTURE_BIN"; }; export_tool_path; command -v brew; command -v mise' \
  _ "$script_dir/common.sh" >"$tmp_dir/homebrew-tool-path.out" \
  || fail_test "export_tool_path did not expose the resolved Homebrew bin directory"
printf '%s/brew\n%s/mise\n' "$homebrew_fixture_bin" "$homebrew_fixture_bin" >"$tmp_dir/homebrew-tool-path.expected"
cmp -s "$tmp_dir/homebrew-tool-path.expected" "$tmp_dir/homebrew-tool-path.out" \
  || fail_test "export_tool_path resolved unexpected Homebrew tools: $(<"$tmp_dir/homebrew-tool-path.out")"
# shellcheck disable=SC2016
env -i "${error_trap_env[@]}" OSTYPE=darwin /bin/bash -c \
  'set -euo pipefail; source "$1"; oh_my_devenv_brew_command() { return 1; }; export_tool_path' \
  _ "$script_dir/common.sh" || fail_test "export_tool_path must succeed when Homebrew is absent"
# shellcheck disable=SC2016
env -i "${error_trap_env[@]}" OSTYPE=linux HOMEBREW_FIXTURE_BIN="$homebrew_fixture_bin" \
  /bin/bash -c 'set -euo pipefail; source "$1"; oh_my_devenv_brew_command() { printf "%s/brew\n" "$HOMEBREW_FIXTURE_BIN"; }; export_tool_path; [[ "$PATH" == "$HOME/.local/bin:$(oh_my_devenv_mise_shims_dir):/usr/bin:/bin" ]]' \
  _ "$script_dir/common.sh" || fail_test "export_tool_path changed Linux PATH construction"

desktop_disabled_override="{\"desktopBaseline\":false,\"stacks\":$full_stacks_json}"
disabled_desktop_hook="$tmp_dir/run_onchange_after_22-install-desktop-assets.disabled"
disabled_ghostty_config="$tmp_dir/config.ghostty.disabled"
disabled_fontconfig_fragment="$tmp_dir/99-oh-my-devenv-maple-mono-nf-cn.disabled.conf"
chezmoi --source="$repo_root" \
  --override-data "$desktop_disabled_override" \
  execute-template \
  --file "$repo_root/.chezmoiscripts/run_onchange_after_22-install-desktop-assets.sh.tmpl" \
  >"$disabled_desktop_hook"
chezmoi --source="$repo_root" \
  --override-data "$desktop_disabled_override" \
  execute-template \
  --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$disabled_ghostty_config"
chezmoi --source="$repo_root" \
  --override-data "$desktop_disabled_override" \
  execute-template \
  --file "$repo_root/dot_config/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl" \
  >"$disabled_fontconfig_fragment"
if [[ -s "$disabled_desktop_hook" || -s "$disabled_ghostty_config" || -s "$disabled_fontconfig_fragment" ]]; then
  fail_test "desktop templates must render zero bytes when desktopBaseline is disabled"
fi
