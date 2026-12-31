#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Stack guard and rendered hook and configuration contracts.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Checking stack selection before managed writes..."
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

gitconfig_overlay_literal="$(local_overlay_location gitconfig)"
ssh_overlay_literal="$(local_overlay_location ssh_config)"
gitconfig_include_path="$(local_overlay_expand "$gitconfig_overlay_literal" exact)"
gitconfig_include_literal="path = \"$gitconfig_include_path\""
ssh_include_literal="Include ~/${ssh_overlay_literal#\$HOME/}"
powershell_profile_source=dot_config/oh-my-devenv/powershell/profile.ps1
powershell_overlay_literal="$(local_overlay_location powershell_profile)"
powershell_overlay_path="$(local_overlay_expand "$powershell_overlay_literal" exact)"
powershell_secrets_path="$(local_overlay_expand "$(shell_secret_location powershell_secrets windows)" exact)"
powershell_loader_dir="$HOME/.${powershell_profile_source#dot_}"
powershell_loader_dir="${powershell_loader_dir%/*}"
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

smoke_phase "Rendering and checking chezmoi hooks..."
# execute-template concatenates its file arguments. Insert a record separator
# after each template to preserve empty files and exact trailing newlines.
render_separator=$'\036'
printf '%s' "$render_separator" >"$tmp_dir/render-separator"
render_template_batch() {
  local prefix="$1" overrides="$2" template rendered relative
  shift 2
  local inputs=() output_dirs=()
  for template in "$@"; do
    inputs+=("$template" "$tmp_dir/render-separator")
    relative="${template#"$smoke_source/"}"
    output_dirs+=("$tmp_dir/$prefix/${relative%/*}")
  done
  # Preserve source directories so same-named files are checked separately.
  mkdir -p "${output_dirs[@]}"
  chezmoi --source="$smoke_source" --destination="$HOME" --override-data "$overrides" \
    execute-template --file "${inputs[@]}" >"$tmp_dir/render-batch" \
    || fail_test "Could not render $prefix templates"
  {
    for template in "$@"; do
      IFS= read -r -d "$render_separator" rendered || fail_test "Missing render for $template"
      relative="${template#"$smoke_source/"}"
      printf '%s' "$rendered" >"$tmp_dir/$prefix/${relative%.tmpl}"
    done
    if IFS= read -r -d "$render_separator" rendered || [[ -n "$rendered" ]]; then
      fail_test "Unexpected extra output in $prefix template batch"
    fi
  } <"$tmp_dir/render-batch"
}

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
rendered_bash_files=()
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
    render_stack_template_cases "$stack_template" "$stack_render" "$platform_data" "${stack_states[@]}"
    [[ -f "$stack_true_render" && -f "$stack_render.false" ]] \
      || fail_test "Missing Go-on/off render outputs for $stack_template ($hook_platform_name)"
    cmp_status=0
    cmp -s "$stack_true_render" "$stack_render.false" || cmp_status=$?
    if [[ "$cmp_status" -eq 0 ]]; then
      fail_test "$stack_template rendered identically with Go on and off for $hook_platform_name"
    elif [[ "$cmp_status" -ne 1 ]]; then
      fail_test "Could not compare Go-on and Go-off renders for $stack_template ($hook_platform_name)"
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
        rendered_bash_files+=("$stack_render.false")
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
    windows_hooks=("$smoke_source"/.chezmoiscripts/*.ps1.tmpl)
    render_template_batch hook-windows "$platform_override" "${windows_hooks[@]}"
    for hook_template in "${windows_hooks[@]}"; do
      hook_filename="${hook_template##*/}"
      rendered_hook="$tmp_dir/hook-windows/.chezmoiscripts/${hook_filename%.tmpl}"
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
  unix_hooks=("$smoke_source"/.chezmoiscripts/*.sh.tmpl)
  render_template_batch "hook-$hook_platform_name" "$platform_override" "${unix_hooks[@]}"
  for hook_template in "${unix_hooks[@]}"; do
    hook_filename="${hook_template##*/}"
    rendered_hook="$tmp_dir/hook-$hook_platform_name/.chezmoiscripts/${hook_filename%.tmpl}"
    syntax_check bash "$rendered_hook"
    rendered_bash_files+=("$rendered_hook")
  done
  # Register each main-source application template for every platform arm.
  config_templates=()
  for config_template in "$smoke_source"/dot_config/*/*.tmpl "$smoke_source"/dot_config/fontconfig/conf.d/*.tmpl; do
    [[ "$config_template" != "$smoke_source/$mise_template" ]] || continue
    config_templates+=("$config_template")
  done
  render_template_batch "config-$hook_platform_name" "$platform_override" "${config_templates[@]}"
  for config_template in "${config_templates[@]}"; do
    config_relative="${config_template#"$smoke_source/"}"
    rendered_config="$tmp_dir/config-$hook_platform_name/${config_relative%.tmpl}"
    if [[ "$config_template" == *.toml.tmpl ]]; then
      check_rendered_toml "$rendered_config" "$config_template for $hook_platform_name"
    fi
  done
done

smoke_shellcheck -s bash -e SC1091 "${rendered_bash_files[@]}"

# Rendered hooks run below with only these commands on PATH, so a hook that
# unexpectedly reaches an installer fails instead of touching the host.
hook_stub_bin="$tmp_dir/hook-stub-bin"
mkdir -p "$hook_stub_bin" "$tmp_dir/hook-home"
for fixture_command in awk bash dirname; do
  ln -s "$(command -v "$fixture_command")" "$hook_stub_bin/$fixture_command"
done
run_rendered_hook() {
  env -i PATH="$hook_stub_bin" HOME="$tmp_dir/hook-home" XDG_CONFIG_HOME="$tmp_dir/hook-home/.config" \
    bash "$tmp_dir/hook-$1/.chezmoiscripts/$2.sh"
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

# The runtime hook finds mise through the resolved shim directory before any
# runtime exists and without GOBIN.
hook_mise_data="$tmp_dir/hook-mise-data"
mkdir -p "$hook_mise_data/shims"
printf '#!/bin/sh\necho "mise stub: $*"\n' >"$hook_mise_data/shims/mise"
chmod +x "$hook_mise_data/shims/mise"
env -i PATH="$hook_stub_bin" HOME="$tmp_dir/hook-home" XDG_CONFIG_HOME="$tmp_dir/hook-home/.config" \
  MISE_DATA_DIR="$hook_mise_data" \
  bash "$tmp_dir/hook-ubuntu/.chezmoiscripts/run_onchange_after_40-install-runtimes.sh" >"$tmp_dir/hook-mise.out" 2>&1 \
  || fail_test "runtime hook did not find mise in the resolved shim directory: $(<"$tmp_dir/hook-mise.out")"
assert_file_contains "$tmp_dir/hook-mise.out" "mise stub: install --yes"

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

log_phase_done
