#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# XDG, Homebrew, and shell startup behavior against isolated fixtures.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

# Literal strings asserted against rendered templates.
shared_secrets_literal="$(shell_secret_location secrets unix)"
env_overlay_literal="$(local_overlay_location env)"
bootstrap_overlay_literal="$(local_overlay_location bootstrap_env)"
zsh_overlay_literal="$(local_overlay_location zshrc)"
bash_overlay_literal="$(local_overlay_location bashrc)"
# shellcheck disable=SC2016
xdg_source_literal='source "$HOME/.local/share/oh-my-devenv/xdg.sh"'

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
stage_banner_fixture "$tmp_dir/xdg-banner.sh"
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
stage_omz_git_stub "$omz_stub_bin"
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
rendered_bash_files=()
for bash_platform in "macos|$darwin_chezmoi_data" "ubuntu|$supported_linux_chezmoi_data"; do
  for bash_template in dot_bashrc.tmpl dot_bash/env.bash.tmpl; do
    rendered_bash="$tmp_dir/bash-${bash_platform%%|*}-$(basename "$bash_template" .tmpl)"
    chezmoi --source="$repo_root" --override-data-file "$tmp_data_file" \
      --override-data "{\"chezmoi\":${bash_platform#*|}}" \
      execute-template --file "$repo_root/$bash_template" >"$rendered_bash"
    syntax_check bash "$rendered_bash"
    rendered_bash_files+=("$rendered_bash")
  done
done
smoke_shellcheck -s bash -e SC1091 "${rendered_bash_files[@]}"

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
smoke_shellcheck -s bash "$xdg_resolver" "$script_dir/go-path.sh"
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

smoke_phase "Checking bootstrap error handling and Homebrew PATH..."
# The top-level call reports an explicit function failure without errtrace.
# Bash 3.2 errtrace would also report guarded command substitutions, so verify
# both the diagnostic and the absence of that false positive.
error_trap_env=(
  HOME="$HOME"
  PATH=/usr/bin:/bin
  XDG_CONFIG_HOME="$XDG_CONFIG_HOME"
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

log_phase_done
