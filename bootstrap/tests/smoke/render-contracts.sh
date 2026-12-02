# shellcheck shell=bash
# Manifest and template contracts with synthetic sources.

assert_desktop_platform_support() {
  local override_data="$1"
  local expected="$2"
  local actual=""

  actual="$(
    chezmoi --source="$repo_root" \
      --override-data "$override_data" \
      execute-template '{{ includeTemplate "desktop-platform-supported" . }}'
  )"
  if [[ "$actual" != "$expected" ]]; then
    fail_test "desktop platform detection returned '$actual'; expected '$expected' for $override_data"
  fi
}

# The zsh-completions fallback must sit after user completions and before
# oh-my-zsh runs compinit.
check_zsh_completions_fpath_order() {
  local rendered_zshrc="$1"
  local fallback_path="$2"
  local user_fpath_line=""
  local fallback_fpath_line=""
  local omz_source_line=""

  # shellcheck disable=SC2016
  user_fpath_line="$(grep -nF 'fpath=("$XDG_DATA_HOME/zsh/site-functions" $fpath)' "$rendered_zshrc" | cut -d: -f1)"
  fallback_fpath_line="$(grep -nF "$fallback_path" "$rendered_zshrc" | cut -d: -f1)"
  # shellcheck disable=SC2016
  omz_source_line="$(grep -nF 'source "$ZSH/oh-my-zsh.sh"' "$rendered_zshrc" | cut -d: -f1)"
  if [[ -z "$user_fpath_line" || -z "$fallback_fpath_line" || -z "$omz_source_line" \
    || "$user_fpath_line" -ge "$fallback_fpath_line" || "$fallback_fpath_line" -ge "$omz_source_line" ]]; then
    fail_test "Zsh completion fpath precedence must be user, system/oh-my-zsh, then zsh-completions fallback"
  fi
}

check_oh_my_zsh_manifest_contract() {
  local manifest="$1"
  local rendered_zshrc="$2"
  local entry=""
  local plugin_repo=""
  local plugin_path=""
  local extra_field=""
  local plugin_name=""

  while IFS= read -r entry; do
    read -r plugin_repo plugin_path extra_field <<<"$entry"

    if [[ -z "$plugin_repo" || -z "$plugin_path" || -n "$extra_field" ]]; then
      fail_test "Invalid oh-my-zsh plugin entry in $manifest: $entry"
    fi

    plugin_name="${plugin_path##*/}"

    if [[ "$plugin_name" == "zsh-completions" ]]; then
      assert_file_not_contains "$rendered_zshrc" "    zsh-completions"
      check_zsh_completions_fpath_order "$rendered_zshrc" "$plugin_path/src"
      continue
    fi

    assert_file_contains "$rendered_zshrc" "    $plugin_name"
  done < <(manifest_entries "$manifest")
}

smoke_phase "Running manifest and template contract checks..."
# The real desktop support rule. Ubuntu versions sit far on either side of the
# release floor, so these cases check that the floor exists, not its value.
# WSL never receives the desktop baseline, whatever the distribution.
while IFS='|' read -r desktop_support_expected desktop_support_platform; do
  assert_desktop_platform_support "{\"chezmoi\":$desktop_support_platform}" "$desktop_support_expected"
done <<EOF
true|$darwin_chezmoi_data
true|$supported_linux_chezmoi_data
true|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}
true|{"os":"linux","osRelease":{"id":"smoke-arch-derivative","idLike":"smoke arch","versionID":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"ubuntu","versionID":"20.04","idLike":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"ubuntu","versionID":"","idLike":""},"kernel":{"osrelease":"linux"}}
|{"os":"linux","osRelease":{"id":"debian","versionID":"13","idLike":""},"kernel":{"osrelease":"linux"}}
|$wsl_chezmoi_data
|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"microsoft-standard-WSL2"}}
|$unsupported_chezmoi_data
EOF

# Render real hook templates from a source path that needs shell quoting.
quoted_suffix=$'\' $HOME `:`'
quoted_source="$tmp_dir/source$quoted_suffix"
quoted_config="$tmp_dir/config$quoted_suffix.toml"
quoted_home="$tmp_dir/home$quoted_suffix"
quoted_executable="$tmp_dir/chezmoi$quoted_suffix"
quoted_hook_bin="$tmp_dir/quoted-hook-bin"
mkdir -p "$quoted_source/dot_config" "$quoted_home" "$quoted_hook_bin"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/.chezmoiscripts" \
  "$repo_root/bootstrap" "$repo_root/dot_local" "$quoted_source/"
cp -R "$repo_root/dot_config/mise" "$quoted_source/dot_config/"
printf '[data]\ndesktopBaseline = true\n' >"$quoted_config"
stack_fixture_data toml true >>"$quoted_config"
quoted_platform="${supported_linux_chezmoi_data%\}},\"executable\":\"$quoted_executable\"}"
for quoted_template in "$quoted_source"/.chezmoiscripts/*.sh.tmpl; do
  quoted_hook="$tmp_dir/quoted-${quoted_template##*/}"
  chezmoi --source="$quoted_source" --config="$quoted_config" --destination="$quoted_home" \
    --override-data "{\"chezmoi\":$quoted_platform}" \
    execute-template --file "$quoted_template" >"$quoted_hook"
  if ! bash -n "$quoted_hook"; then
    fail_test "shell syntax failed for ${quoted_template##*/} with a special-character source path"
  fi
  quoted_assignment="$(sed -n '/^bootstrap_dir=/p' "$quoted_hook")"
  # shellcheck disable=SC2016
  quoted_bootstrap_dir="$(bash -c "$quoted_assignment"$'\n''printf "%s" "$bootstrap_dir"')"
  [[ "$quoted_bootstrap_dir" == "$quoted_source/bootstrap" ]] \
    || fail_test "${quoted_template##*/} did not preserve bootstrap_dir"
done

# Run only the two wrappers that pass paths. Stub their external entry points.
for quoted_command in bash basename dirname mkdir mktemp rm; do
  ln -s "$(command -v "$quoted_command")" "$quoted_hook_bin/$quoted_command"
done
ln -s /usr/bin/true "$quoted_hook_bin/git"
ln -s /usr/bin/true "$quoted_hook_bin/curl"
cat >"$quoted_executable" <<'STUB'
#!/bin/bash
printf '%s\n' "$1" "$2" "$3" >"$HOOK_ARGV"
STUB
chmod +x "$quoted_executable"
cat >"$quoted_source/bootstrap/scripts/check.sh" <<'STUB'
#!/bin/bash
printf '%s\n' "$1" >"$HOOK_ARGV"
STUB
run_quoted_hook() {
  env -i HOME="$quoted_home" PATH="$quoted_hook_bin" TMPDIR="$tmp_dir" \
    HOOK_ARGV="$tmp_dir/quoted-hook-argv" bash "$tmp_dir/quoted-$1.sh.tmpl"
}
run_quoted_hook run_once_before_10-bootstrap >/dev/null
printf '%s\n' "--config=$quoted_config" "--source=$quoted_source" "--destination=$quoted_home" \
  >"$tmp_dir/quoted-hook-expected"
cmp -s "$tmp_dir/quoted-hook-expected" "$tmp_dir/quoted-hook-argv" \
  || fail_test "hook 10 did not preserve the managed-listing path arguments"
run_quoted_hook run_after_60-check >/dev/null
[[ "$(<"$tmp_dir/quoted-hook-argv")" == "$quoted_config" ]] \
  || fail_test "hook 60 did not preserve the checker config path"

# Follow the repository's literal sibling source forms. Common's XDG
# dependency is covered by the shared hash render check below.
assert_hook_script_hashes() {
  local hook="$1" script="$2" ancestors="$3" dependency

  [[ "$ancestors" != *" $script "* ]] || return 0
  if [[ "$script" == bootstrap/scripts/common.sh ]]; then
    assert_file_contains "$hook" 'includeTemplate "common-bootstrap-hashes" .'
  else
    assert_file_contains "$hook" "include \"$script\" | sha256sum"
  fi
  # Match literal Bash variables in source statements.
  # shellcheck disable=SC2016
  while IFS= read -r dependency; do
    assert_hook_script_hashes "$hook" "bootstrap/scripts/$dependency" "$ancestors$script "
  done < <(sed -nE 's~^[[:blank:]]*source "\$(script_dir|\{BASH_SOURCE\[0\]%/\*\})/([^"]+)".*$~\2~p' \
    "$repo_root/$script")
}

# A run_onchange hook reruns only when its rendered text changes, so it must
# hash every script it runs or sources and every manifest it passes to a script.
for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
  # The patterns match the literal $scripts_dir and $manifests_dir hook text.
  # shellcheck disable=SC2016
  hook_inputs="$(
    grep -oE '((bash|source) "\$scripts_dir|"\$manifests_dir)/[^"]+"' "$hook_template" \
      | sed -E 's#^(bash|source) "\$scripts_dir/#bootstrap/scripts/#; s|^"\$manifests_dir/|bootstrap/manifests/|; s|"$||' \
      | sort -u
  )" || true
  while IFS= read -r hook_input; do
    [[ -n "$hook_input" ]] || continue
    case "$hook_input" in
      bootstrap/scripts/*)
        assert_hook_script_hashes "$hook_template" "$hook_input" ' '
        continue
        ;;
      */uv-tools.txt) manifest_rows=uvRows ;;
      */completions.txt) manifest_rows=completionRows ;;
      *)
        assert_file_contains "$hook_template" "include \"$hook_input\" | sha256sum"
        continue
        ;;
    esac
    assert_file_contains "$hook_template" "\$$manifest_rows := includeTemplate \"selected-manifest-rows\" (dict \"path\" \"$hook_input\" \"enabled\" \$enabled)"
    assert_file_contains "$hook_template" "{{ \$$manifest_rows | sha256sum }}"
  done <<<"$hook_inputs"
done

# Changes to either shared source file must change a rendered hook. Use a
# minimal source fixture so the working tree remains untouched.
shared_hash_source="$tmp_dir/shared-hash-source"
shared_hash_hook=.chezmoiscripts/run_onchange_after_30-install-mise.sh.tmpl
mkdir -p "$shared_hash_source/.chezmoiscripts" "$shared_hash_source/.chezmoitemplates" \
  "$shared_hash_source/bootstrap/scripts" "$shared_hash_source/dot_local/share/oh-my-devenv"
cp "$repo_root/$shared_hash_hook" "$shared_hash_source/$shared_hash_hook"
cp "$repo_root"/.chezmoitemplates/{common-bootstrap-hashes,shell-literal} \
  "$shared_hash_source/.chezmoitemplates/"
cp "$repo_root/bootstrap/scripts/common.sh" "$shared_hash_source/bootstrap/scripts/common.sh"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" \
  "$shared_hash_source/dot_local/share/oh-my-devenv/xdg.sh"
shared_hash_before="$tmp_dir/shared-hash.before"
chezmoi --source="$shared_hash_source" execute-template \
  --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_before"
for shared_hash_input in bootstrap/scripts/common.sh dot_local/share/oh-my-devenv/xdg.sh; do
  printf '\n# smoke hash change\n' >>"$shared_hash_source/$shared_hash_input"
  shared_hash_after="$tmp_dir/shared-hash.$(basename "$shared_hash_input").after"
  chezmoi --source="$shared_hash_source" execute-template \
    --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_after"
  if cmp -s "$shared_hash_before" "$shared_hash_after"; then
    fail_test "changing $shared_hash_input did not change the rendered hook"
  fi
  shared_hash_before="$shared_hash_after"
done

# The template parser must read the manifest rather than a duplicate default.
font_template_source="$tmp_dir/font-template-source"
mkdir -p "$font_template_source/.chezmoitemplates" "$font_template_source/bootstrap/manifests/desktop" \
  "$font_template_source/dot_config/ghostty" "$font_template_source/dot_config/fontconfig/conf.d"
cp "$repo_root/.chezmoitemplates/desktop-font-family" \
  "$repo_root/.chezmoitemplates/desktop-platform-supported" \
  "$repo_root/.chezmoitemplates/system-package-manager" "$font_template_source/.chezmoitemplates/"
cp "$repo_root/dot_config/ghostty/config.ghostty.tmpl" "$font_template_source/dot_config/ghostty/"
cp "$repo_root/dot_config/fontconfig/conf.d/"*.tmpl "$font_template_source/dot_config/fontconfig/conf.d/"
font_template_manifest="$font_template_source/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
sed 's/^MAPLE_MONO_FAMILY=.*/MAPLE_MONO_FAMILY="Smoke Font Family"/' "$desktop_font_manifest" >"$font_template_manifest"
for font_template in "$font_template_source"/dot_config/ghostty/*.tmpl "$font_template_source"/dot_config/fontconfig/conf.d/*.tmpl; do
  chezmoi --source="$font_template_source" --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
    execute-template --file "$font_template" >"$tmp_dir/font-template-rendered"
  assert_file_contains "$tmp_dir/font-template-rendered" 'Smoke Font Family'
  assert_file_not_contains "$tmp_dir/font-template-rendered" "$MAPLE_MONO_FAMILY"
done
for invalid_template_family in missing duplicate malformed; do
  case "$invalid_template_family" in
    missing) : >"$font_template_manifest" ;;
    duplicate) printf 'MAPLE_MONO_FAMILY="Smoke One"\nMAPLE_MONO_FAMILY="Smoke Two"\n' >"$font_template_manifest" ;;
    malformed) printf 'MAPLE_MONO_FAMILY="<invalid>"\n' >"$font_template_manifest" ;;
  esac
  expect_failure "$tmp_dir/font-template.err" chezmoi --source="$font_template_source" \
    execute-template '{{ includeTemplate "desktop-font-family" . }}'
  assert_file_contains "$tmp_dir/font-template.err" 'desktop font manifest must declare one quoted MAPLE_MONO_FAMILY'
done

# The Ghostty font workaround renders only for the supported Ubuntu desktop.
synthetic_fontconfig_template="$repo_root/dot_config/fontconfig/conf.d/99-oh-my-devenv-maple-mono-nf-cn.conf.tmpl"
synthetic_supported_fontconfig="$tmp_dir/fontconfig-supported-linux.conf"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
  execute-template --file "$synthetic_fontconfig_template" \
  >"$synthetic_supported_fontconfig"
assert_file_contains "$synthetic_supported_fontconfig" '<edit name="family" mode="prepend" binding="strong">'
assert_file_contains "$synthetic_supported_fontconfig" "<string>$MAPLE_MONO_FAMILY</string>"
for platform_data in \
  "$darwin_chezmoi_data" \
  '{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'; do
  synthetic_inactive_fontconfig="$tmp_dir/fontconfig-inactive.conf"
  chezmoi --source="$repo_root" \
    --override-data "$(desktop_override_data "$platform_data")" \
    execute-template --file "$synthetic_fontconfig_template" >"$synthetic_inactive_fontconfig"
  if [[ -s "$synthetic_inactive_fontconfig" ]]; then
    fail_test "Ghostty font workaround must render empty outside Ubuntu: $platform_data"
  fi
done

# Exercise Fontconfig substitutions without installed fonts or the host's rules.
# Linux CI installs Fontconfig; macOS only needs the cross-platform render checks.
if [[ "$(uname -s)" != Darwin ]]; then
  require_command fc-pattern
  for program in ghostty foot chromium; do
    actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" \
      fc-pattern -c -f '%{family}' "monospace:prgname=$program")"
    if [[ "$program" == ghostty ]]; then
      [[ "$actual_family" == "$MAPLE_MONO_FAMILY,monospace" ]] || fail_test "Ghostty workaround did not prefer the manifest font"
    else
      [[ "$actual_family" == monospace ]] || fail_test "Ghostty workaround changed $program fonts"
    fi
  done
  actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" fc-pattern -c -f '%{family}' monospace)"
  [[ "$actual_family" == monospace ]] || fail_test "Ghostty workaround changed the default monospace preference"
  actual_family="$(FONTCONFIG_FILE="$synthetic_supported_fontconfig" \
    fc-pattern -c -f '%{family}' 'Smoke Explicit Font,monospace:prgname=ghostty')"
  [[ "$actual_family" == "Smoke Explicit Font,$MAPLE_MONO_FAMILY,monospace" ]] || fail_test "Ghostty workaround displaced an explicitly selected font"
fi

synthetic_macos_ghostty="$tmp_dir/ghostty-macos.conf"
synthetic_linux_ghostty="$tmp_dir/ghostty-linux.conf"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$darwin_chezmoi_data")" \
  execute-template --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$synthetic_macos_ghostty"
chezmoi --source="$repo_root" \
  --override-data "$(desktop_override_data "$supported_linux_chezmoi_data")" \
  execute-template --file "$repo_root/dot_config/ghostty/config.ghostty.tmpl" \
  >"$synthetic_linux_ghostty"
# Both platforms share the manifest font and the local overlay hook; macOS-only
# options must never leak into the Linux render. The remaining preferences are
# owned by the template.
for synthetic_ghostty in "$synthetic_macos_ghostty" "$synthetic_linux_ghostty"; do
  assert_file_contains "$synthetic_ghostty" "font-family = $MAPLE_MONO_FAMILY"
  assert_file_contains "$synthetic_ghostty" "$ghostty_include_literal"
  if [[ "$(grep -Ec '^font-family = ' "$synthetic_ghostty")" != 1 ]]; then
    fail_test "$synthetic_ghostty must set font-family exactly once"
  fi
done
if grep -Eq '^macos-' "$synthetic_linux_ghostty"; then
  fail_test "Linux Ghostty render must not contain macOS-only options"
fi
go_requirements="$(manifest_entries "$repo_root/bootstrap/manifests/ecosystem/go-tools.txt")" \
  || fail_test 'Could not read the Go tool manifest'
if [[ -n "$go_requirements" ]]; then
  while IFS= read -r go_requirement; do
    [[ -n "$(go_tool_binary_name "$go_requirement")" ]] \
      || fail_test "Could not derive a command name from Go tool entry: $go_requirement"
    go_tool_version "$go_requirement" >/dev/null \
      || fail_test "Invalid pin in the Go tool manifest: $go_requirement"
  done <<<"$go_requirements"
fi
uv_requirements="$(read_uv_tool_requirements "$repo_root/bootstrap/manifests/ecosystem/uv-tools.txt" "$full_stacks")" \
  || fail_test 'the uv reader rejected the production manifest'
[[ -n "$uv_requirements" ]] || fail_test 'the uv manifest declares no tools'
while IFS= read -r requirement; do
  [[ -n "$(uv_tool_binary_name "$requirement")" ]] || fail_test "Could not parse uv requirement: $requirement"
done <<<"$uv_requirements"
for valid_go_pin in \
  'example.com/tool/cmd/tool@v1.2.3' \
  'example.com/tool@v1.2.3-rc.1' \
  'example.com/tool@v0.0.0-20240101000000-abcdef123456'; do
  if [[ "$(go_tool_version "$valid_go_pin")" != "${valid_go_pin##*@}" ]]; then
    fail_test "go_tool_version rejected a valid pin: $valid_go_pin"
  fi
  if [[ "$(go_tool_binary_name "$valid_go_pin")" != tool ]]; then
    fail_test "go_tool_binary_name derived the wrong binary for $valid_go_pin"
  fi
done
while IFS='|' read -r go_name_spec expected_name; do
  [[ "$(go_tool_binary_name "$go_name_spec")" == "$expected_name" ]] \
    || fail_test "go_tool_binary_name must return $expected_name for $go_name_spec"
done <<'EOF'
example.com/foo/v2@v2.1.0|foo
example.com/foo/v12@v12.1.0|foo
example.com/foo/cmd/tool@v1.2.3|tool
example.com/foo/v1@v1.2.3|v1
example.com/foo/v2tool@v1.2.3|v2tool
EOF
go_pin_errors="$tmp_dir/go-pin.err"
for invalid_go_pin in 'example.com/tool@latest' 'example.com/tool' 'example.com/tool@v1.2' 'example.com/tool@1.2.3'; do
  expect_failure "$go_pin_errors" go_tool_version "$invalid_go_pin"
  assert_file_contains "$go_pin_errors" "must pin an exact module version"
done

check_oh_my_zsh_manifest_contract "$repo_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt" "$tmp_dir/dot_zshrc"
# Synthetic manifests render the zshrc from a minimal source copy: one without
# zsh-completions, and one that keeps it under a different parent directory.
omz_contract_source="$tmp_dir/omz-contract-source"
mkdir -p "$omz_contract_source/bootstrap/manifests/shell"
cp "$repo_root/dot_zshrc.tmpl" "$omz_contract_source/dot_zshrc.tmpl"
omz_contract_manifest="$omz_contract_source/bootstrap/manifests/shell/oh-my-zsh-plugins.txt"
while IFS='|' read -r omz_contract_case omz_contract_rows; do
  printf '%b\n' "$omz_contract_rows" >"$omz_contract_manifest"
  chezmoi --source="$omz_contract_source" execute-template \
    --file "$omz_contract_source/dot_zshrc.tmpl" >"$tmp_dir/dot_zshrc.$omz_contract_case"
  syntax_check zsh "$tmp_dir/dot_zshrc.$omz_contract_case"
  check_oh_my_zsh_manifest_contract "$omz_contract_manifest" "$tmp_dir/dot_zshrc.$omz_contract_case"
done <<'OMZ_CASES'
without-completions|example/one plugins/one
vendor-completions|example/one plugins/one\nzsh-users/zsh-completions vendor/zsh-completions
OMZ_CASES
assert_file_not_contains "$tmp_dir/dot_zshrc.without-completions" '/src")'
# The desktop font manifest already passed schema validation while loading the
# smoke data; the loader must reject missing and malformed manifests.
font_manifest_errors="$tmp_dir/font-manifest.err"
# shellcheck disable=SC2016
font_manifest_load_command='source "$1/common.sh"; source "$1/desktop-font.sh"; desktop_font_manifest_load "$2"'
expect_failure "$font_manifest_errors" bash -c "$font_manifest_load_command" _ "$script_dir" "$tmp_dir/missing-font.env"
assert_file_contains "$font_manifest_errors" "not found"
invalid_font_manifest="$tmp_dir/font-manifest.invalid.env"
while IFS='|' read -r invalid_assignment expected_error; do
  {
    sed -e "/^${invalid_assignment%%=*}=/d" "$desktop_font_manifest"
    printf '%s\n' "$invalid_assignment"
  } >"$invalid_font_manifest"
  expect_failure "$font_manifest_errors" bash -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
  assert_file_contains "$font_manifest_errors" "$expected_error"
done <<'EOF'
MAPLE_MONO_FAMILY=|does not define MAPLE_MONO_FAMILY
MAPLE_MONO_FAMILY="Bad; Family"|must contain only letters, digits, spaces, and hyphens
MAPLE_MONO_POSTSCRIPT_NAMES="Good-Face bad.face"|invalid PostScript name
MAPLE_MONO_SHA256=ABC|not a lowercase SHA-256 digest
EOF
