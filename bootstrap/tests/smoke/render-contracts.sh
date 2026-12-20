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

# Find scripts by literal basename, then follow mentions of sourced helpers.
# Comments count as mentions. Match whole names so font-path-check.sh
# does not also count as a mention of check.sh.
# A helper filename assembled dynamically is outside this contract.
# The first line declares the file role. Check for duplicate declarations in
# the header as well, where an entry point could also claim to be a library.
hash_dependencies="$tmp_dir/hook-source-dependencies"
hash_script_files=()
for hash_script in "$script_dir"/*; do
  if [[ -f "$hash_script" ]]; then hash_script_files+=("$hash_script"); fi
done
awk '
  BEGIN {
    for (i = 1; i < ARGC; i++) {
      script = ARGV[i]
      sub(/^.*\//, "", script)
      scripts[script] = 1
    }
  }
  FNR == 1 {
    script = FILENAME
    sub(/^.*\//, "", script)
    in_header = 1
    if (/^#!/) entrypoint[script] = 1
    if ($0 == "# shellcheck shell=bash") library[script] = 1
  }
  in_header && !/^[[:blank:]]*(#|$)/ { in_header = 0 }
  in_header && (/^#!/ || $0 == "# shellcheck shell=bash") { declarations[script]++ }
  { body[script] = body[script] $0 "\n" }
  END {
    for (script in scripts) {
      if ((!(script in entrypoint) && !(script in library)) || declarations[script] != 1) {
        print script " must start with one role header (#! or # shellcheck shell=bash)" > "/dev/stderr"
        invalid = 1
      }
    }
    if (invalid) exit 1

    for (script in scripts) {
      gsub(/[^[:alnum:]_.-]+/, " ", body[script])
      body[script] = " " body[script] " "
      for (other in scripts) {
        if ((other in library) && (script == other || index(body[script], " " other " "))) {
          reaches[script, other] = 1
        }
      }
    }
    for (via in scripts) {
      for (script in scripts) {
        if ((script, via) in reaches) {
          for (other in scripts) {
            if ((via, other) in reaches) reaches[script, other] = 1
          }
        }
      }
    }
    for (script in scripts) {
      print script
      for (helper in scripts) {
        if ((script, helper) in reaches) {
          printf "%s\t%s\n", script, helper
        }
      }
    }
  }
' "${hash_script_files[@]}" >"$hash_dependencies" || fail_test "Invalid bootstrap script role headers"

# Check direct scripts, transitive helpers, and manifest inputs in the template.
shared_hash_template="$repo_root/.chezmoitemplates/common-bootstrap-hashes"
for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
  hash_scripts="$(awk -F '\t' '
    FILENAME == ARGV[1] { template = template $0 "\n"; next }
    FNR == 1 {
      gsub(/[^[:alnum:]_.-]+/, " ", template)
      template = " " template " "
    }
    index(template, " " $1 " ") {
      print $1
      if (NF == 2) print $2
    }
  ' "$hook_template" "$hash_dependencies" | sort -u)"
  while IFS= read -r hash_script; do
    [[ -n "$hash_script" ]] || continue
    hash_expression="include \"bootstrap/scripts/$hash_script\" | sha256sum"
    if grep -Fq -- "$hash_expression" "$shared_hash_template"; then
      assert_file_contains "$hook_template" 'includeTemplate "common-bootstrap-hashes" .'
    else
      assert_file_contains "$hook_template" "$hash_expression"
    fi
  done <<<"$hash_scripts"

  # shellcheck disable=SC2016
  hook_manifests="$(
    (grep -oE '"\$manifests_dir/[^"]+"' "$hook_template" || [[ $? == 1 ]]) \
      | sed -E 's~^"\$manifests_dir/~bootstrap/manifests/~; s/"$//' \
      | sort -u
  )"
  while IFS= read -r hook_manifest; do
    case "$hook_manifest" in
      "") continue ;;
      */uv-tools.txt) manifest_rows=uvRows ;;
      */completions.txt) manifest_rows=completionRows ;;
      *)
        assert_file_contains "$hook_template" "include \"$hook_manifest\" | sha256sum"
        continue
        ;;
    esac
    assert_file_contains "$hook_template" "\$$manifest_rows := includeTemplate \"selected-manifest-rows\" (dict \"path\" \"$hook_manifest\" \"enabled\" \$enabled)"
    assert_file_contains "$hook_template" "{{ \$$manifest_rows | sha256sum }}"
  done <<<"$hook_manifests"
done

# Generate stack data once per combination and reuse it on each platform.
hash_stack_cases="$tmp_dir/hook-stack-cases"
hash_selections=('')
for hash_stack in $full_stacks; do
  hash_next_selections=()
  for hash_selection in "${hash_selections[@]}"; do
    hash_next_selections+=("${hash_selection:+$hash_selection }$hash_stack=false"
      "${hash_selection:+$hash_selection }$hash_stack=true")
  done
  hash_selections=("${hash_next_selections[@]}")
done
{
  for hash_selection in "${hash_selections[@]}"; do
    IFS=' ' read -r -a hash_overrides <<<"$hash_selection"
    printf '%s\t%s\n' "$hash_selection" \
      "$(stack_fixture_data json false ${hash_overrides[@]+"${hash_overrides[@]}"})"
  done
} >"$hash_stack_cases"

# Batch each fixture state into one render. Compare digests of the full
# renders, but remove dependency hash annotations from reachability text.
# This prevents an annotation from counting as evidence for its own hash.
hash_matrix_template="$tmp_dir/hook-hash-matrix.tmpl"
# These dollar expressions belong to the Go template.
# shellcheck disable=SC2016
{
  for hook_platform in "${hook_platforms[@]}"; do
    for hash_desktop in false true; do
      while IFS=$'\t' read -r hash_stack_case hash_stacks; do
        printf '{{ with (mergeOverwrite (deepCopy .) (mustFromJson `%s`)) -}}\n' \
          "{\"chezmoi\":${hook_platform#*|},\"desktopBaseline\":$hash_desktop,\"stacks\":$hash_stacks}"
        for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
          printf '{{ $body := includeTemplate ".chezmoiscripts/%s" . -}}' "${hook_template##*/}"
          printf '%s' '{{ $mentions := regexReplaceAll `(?m)^[[:blank:]]*#[^\n]* hash:[^\n]*\n?` $body "" -}}'
          printf '%s' '{{ $names := regexReplaceAll `[^[:alnum:]_.-]+` $mentions " " -}}'
          printf '{{ printf "%s\\t%%s\\t%%s\\n" ($body | sha256sum) $names -}}\n' \
            "${hook_template##*/} ${hook_platform%%|*} desktop=$hash_desktop $hash_stack_case"
        done
        printf '{{ end -}}\n'
      done <"$hash_stack_cases"
    done
  done
} >"$hash_matrix_template"

hash_source="$tmp_dir/hook-hash-source"
mkdir -p "$hash_source/dot_config" "$hash_source/dot_local/share/oh-my-devenv"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/.chezmoiscripts" "$repo_root/bootstrap" "$hash_source/"
cp -R "$repo_root/dot_config/mise" "$hash_source/dot_config/"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" "$hash_source/dot_local/share/oh-my-devenv/"
chezmoi --source="$hash_source" execute-template --file "$hash_matrix_template" >"$tmp_dir/hook-hash.before"
while IFS= read -r hash_helper; do
  hash_helper_path="$hash_source/bootstrap/scripts/$hash_helper"
  cp "$hash_helper_path" "$tmp_dir/hook-hash-helper"
  printf '\n# smoke hash change\n' >>"$hash_helper_path"
  chezmoi --source="$hash_source" execute-template --file "$hash_matrix_template" >"$tmp_dir/hook-hash.after"
  mv "$tmp_dir/hook-hash-helper" "$hash_helper_path"

  hash_errors="$(awk -F '\t' -v helper="$hash_helper" '
    FILENAME == ARGV[1] {
      if ($2 == helper) callers[$1] = 1
      next
    }
    FILENAME == ARGV[2] {
      before[$1] = $2
      for (script in callers) {
        if (index(" " $3 " ", " " script " ")) {
          uses_helper[$1] = 1
          break
        }
      }
      next
    }
    ($1 in uses_helper) != ($2 != before[$1]) {
      print $1 ($1 in uses_helper ? " must change when " : " must stay identical when ") helper " changes"
    }
  ' "$hash_dependencies" "$tmp_dir/hook-hash.before" "$tmp_dir/hook-hash.after")"
  [[ -z "$hash_errors" ]] || fail_test "$hash_errors"
done < <(awk -F '\t' 'NF == 2 && $2 != "common.sh" { print $2 }' "$hash_dependencies" | sort -u)

# Changes to shared bootstrap source files must change a rendered hook. Use a
# minimal source fixture so the working tree remains untouched.
shared_hash_source="$tmp_dir/shared-hash-source"
shared_hash_hook=.chezmoiscripts/run_onchange_after_30-install-mise.sh.tmpl
mkdir -p "$shared_hash_source/.chezmoiscripts" "$shared_hash_source/.chezmoitemplates" \
  "$shared_hash_source/bootstrap/scripts" "$shared_hash_source/bootstrap/manifests" \
  "$shared_hash_source/dot_local/share/oh-my-devenv"
cp "$repo_root/$shared_hash_hook" "$shared_hash_source/$shared_hash_hook"
cp "$repo_root"/.chezmoitemplates/{common-bootstrap-hashes,shell-literal} \
  "$shared_hash_source/.chezmoitemplates/"
cp "$repo_root"/bootstrap/scripts/{common,local-overlays}.sh "$shared_hash_source/bootstrap/scripts/"
cp "$repo_root"/bootstrap/manifests/{local-overlays,bootstrap-env}.tsv "$shared_hash_source/bootstrap/manifests/"
cp "$repo_root/dot_local/share/oh-my-devenv/xdg.sh" \
  "$shared_hash_source/dot_local/share/oh-my-devenv/xdg.sh"
shared_hash_before="$tmp_dir/shared-hash.before"
chezmoi --source="$shared_hash_source" execute-template \
  --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_before"
for shared_hash_input in bootstrap/scripts/common.sh bootstrap/scripts/local-overlays.sh \
  bootstrap/manifests/{local-overlays,bootstrap-env}.tsv dot_local/share/oh-my-devenv/xdg.sh; do
  printf '\n# smoke hash change\n' >>"$shared_hash_source/$shared_hash_input"
  shared_hash_after="$tmp_dir/shared-hash.$(basename "$shared_hash_input").after"
  chezmoi --source="$shared_hash_source" execute-template \
    --file "$shared_hash_source/$shared_hash_hook" >"$shared_hash_after"
  if cmp -s "$shared_hash_before" "$shared_hash_after"; then
    fail_test "changing $shared_hash_input did not change the rendered hook"
  fi
  shared_hash_before="$shared_hash_after"
done

# Verify the Windows consuming hook renders change for each loader dependency.
windows_env_hash_hooks=()
for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.ps1.tmpl; do
  if grep -Fq '"bootstrap/windows/bootstrap-env.ps1"' "$hook_template"; then
    windows_env_hash_hooks+=("${hook_template##*/}")
  fi
done
[[ "${#windows_env_hash_hooks[@]}" == 2 ]] || fail_test 'Expected the Windows desktop and ecosystem hooks to load bootstrap.env'
render_windows_env_hash_hook() {
  chezmoi --source="$smoke_source" --override-data "$(desktop_override_data "$windows_chezmoi_data")" \
    execute-template --file "$smoke_source/.chezmoiscripts/$1"
}
for hash_input in bootstrap/windows/{bootstrap-env,backup,local-overlays}.ps1 bootstrap/manifests/{bootstrap-env,local-overlays}.tsv; do
  for hash_hook in "${windows_env_hash_hooks[@]}"; do
    render_windows_env_hash_hook "$hash_hook" >"$tmp_dir/$hash_hook.before"
  done
  cp "$smoke_source/$hash_input" "$tmp_dir/windows-hash-original"
  printf '\n# smoke hash change\n' >>"$smoke_source/$hash_input"
  for hash_hook in "${windows_env_hash_hooks[@]}"; do
    render_windows_env_hash_hook "$hash_hook" >"$tmp_dir/$hash_hook.after"
    if cmp -s "$tmp_dir/$hash_hook.before" "$tmp_dir/$hash_hook.after"; then
      fail_test "$hash_hook did not change when $hash_input changed"
    fi
  done
  cp "$tmp_dir/windows-hash-original" "$smoke_source/$hash_input"
done

# The template parser must read the manifest rather than a duplicate default.
font_template_source="$tmp_dir/font-template-source"
mkdir -p "$font_template_source/.chezmoitemplates" "$font_template_source/bootstrap/manifests/desktop" \
  "$font_template_source/dot_config/ghostty" "$font_template_source/dot_config/fontconfig/conf.d"
cp "$repo_root/.chezmoitemplates/desktop-font-family" \
  "$repo_root/.chezmoitemplates/desktop-baseline" \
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
for invalid_template_family in missing duplicate malformed unquoted; do
  case "$invalid_template_family" in
    missing) : >"$font_template_manifest" ;;
    duplicate) printf 'MAPLE_MONO_FAMILY="Smoke One"\nMAPLE_MONO_FAMILY="Smoke Two"\n' >"$font_template_manifest" ;;
    unquoted) printf 'MAPLE_MONO_FAMILY=Fixture\n' >"$font_template_manifest" ;;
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
  # Ghostty resolves this include relative to the containing config file.
  ghostty_include="$(sed -n 's/^config-file = ?//p' "$synthetic_ghostty")"
  [[ -n "$ghostty_include" && "$ghostty_config_dir/$ghostty_include" == "$ghostty_overlay_path" ]] \
    || fail_test "Ghostty config does not include the inventory path: $ghostty_overlay_path"
  if [[ "$(grep -Ec '^font-family = ' "$synthetic_ghostty")" != 1 ]]; then
    fail_test "$synthetic_ghostty must set font-family exactly once"
  fi
done
if grep -Eq '^macos-' "$synthetic_linux_ghostty"; then
  fail_test "Linux Ghostty render must not contain macOS-only options"
fi
go_requirements="$(read_go_tool_manifest "$repo_root/bootstrap/manifests/ecosystem/go-tools.txt")" \
  || fail_test 'Could not read the Go tool manifest'
if [[ -n "$go_requirements" ]]; then
  while IFS= read -r go_requirement; do
    [[ -n "$(go_tool_binary_name "$go_requirement")" ]] \
      || fail_test "Could not derive a command name from Go tool entry: $go_requirement"
  done <<<"$go_requirements"
fi
uv_requirements="$(read_uv_tool_requirements "$repo_root/bootstrap/manifests/ecosystem/uv-tools.txt" "$full_stacks")" \
  || fail_test 'the uv reader rejected the production manifest'
[[ -n "$uv_requirements" ]] || fail_test 'the uv manifest declares no tools'
while IFS= read -r requirement; do
  [[ "$(uv_tool_binary_name "$requirement")" == "${requirement%%==*}" ]] \
    || fail_test "Could not extract the uv tool name from: $requirement"
done <<<"$uv_requirements"
while IFS='|' read -r uv_spec expected_name; do
  [[ "$(uv_tool_binary_name "$uv_spec")" == "$expected_name" ]] \
    || fail_test "uv_tool_binary_name must return $expected_name for $uv_spec"
done <<'EOF'
Bare.Tool|Bare.Tool
Fixture_Name==1.0|Fixture_Name
EOF
go_pin_manifest="$tmp_dir/go-pin.txt"
for valid_go_pin in \
  'example.com/tool/cmd/tool@v1.2.3' \
  'example.com/tool@v1.2.3-rc.1' \
  'example.com/tool@v0.0.0-20240101000000-abcdef123456'; do
  printf '%s\n' "$valid_go_pin" >"$go_pin_manifest"
  if [[ "$(read_go_tool_manifest "$go_pin_manifest")" != "$valid_go_pin" ]]; then
    fail_test "read_go_tool_manifest rejected a valid pin: $valid_go_pin"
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
  printf '%s\n' "$invalid_go_pin" >"$go_pin_manifest"
  expect_failure "$go_pin_errors" read_go_tool_manifest "$go_pin_manifest"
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
without-completions|  # comment\n example/one\tplugins/one # inline comment
vendor-completions|example/one plugins/one\nzsh-users/zsh-completions vendor/zsh-completions
OMZ_CASES
assert_file_not_contains "$tmp_dir/dot_zshrc.without-completions" '/src")'
omz_invalid_home="$tmp_dir/omz-invalid-home"
mkdir -p "$omz_invalid_home"
for invalid_plugin in 'example/one' 'example/one plugins/one extra'; do
  printf '%s\n' 'example/valid plugins/valid' "$invalid_plugin" >"$omz_contract_manifest"
  expect_failure "$tmp_dir/omz-render.err" chezmoi --source="$omz_contract_source" execute-template \
    --file "$omz_contract_source/dot_zshrc.tmpl"
  assert_file_contains "$tmp_dir/omz-render.err" "$invalid_plugin"
  expect_failure "$tmp_dir/omz-install.err" env -i HOME="$omz_invalid_home" PATH="$omz_stub_bin:/usr/bin:/bin" \
    OMZ_GIT_LOG="$tmp_dir/omz-invalid.calls" bash "$script_dir/install-oh-my-zsh-assets.sh" "$omz_contract_manifest"
  assert_file_contains "$tmp_dir/omz-install.err" "invalid plugin entry '$invalid_plugin'"
  [[ ! -e "$tmp_dir/omz-invalid.calls" && -z "$(ls -A "$omz_invalid_home")" ]] \
    || fail_test 'Invalid plugin manifest started Git or changed the fixture home'
done

# The desktop font manifest already passed schema validation while loading the
# smoke data; the loader must reject missing and malformed manifests.
font_manifest_errors="$tmp_dir/font-manifest.err"
# shellcheck disable=SC2016
font_manifest_load_command='source "$1/common.sh"; source "$1/desktop-font.sh"; desktop_font_manifest_load "$2"'
missing_font_manifest="$tmp_dir/missing-font.env"
expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$missing_font_manifest"
assert_file_contains "$font_manifest_errors" "$missing_font_manifest not found"
unreadable_font_manifest="$tmp_dir/unreadable-font.env"
cp "$desktop_font_manifest" "$unreadable_font_manifest"
chmod a-r "$unreadable_font_manifest"
if [[ ! -r "$unreadable_font_manifest" ]]; then
  expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$unreadable_font_manifest"
  assert_file_contains "$font_manifest_errors" "Could not read desktop font manifest: $unreadable_font_manifest"
fi
invalid_font_manifest="$tmp_dir/font-manifest.invalid.env"
while IFS= read -r font_assignment; do
  {
    cat "$desktop_font_manifest"
    printf '\n%s\n' "$font_assignment"
  } >"$invalid_font_manifest"
  expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
  assert_file_contains "$font_manifest_errors" "Duplicate assignment for ${font_assignment%%=*}"
done < <(grep '^MAPLE_MONO_[A-Z0-9_]*=' "$desktop_font_manifest")

sed 's/^MAPLE_MONO_VERSION=.*/& MAPLE_MONO_FAMILY="Fixture Typeface"/' "$desktop_font_manifest" >"$invalid_font_manifest"
expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
assert_file_contains "$font_manifest_errors" 'Invalid assignment'

{
  cat "$desktop_font_manifest"
  printf '\n%s\n' 'UNKNOWN_KEY=fixture'
} >"$invalid_font_manifest"
expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
assert_file_contains "$font_manifest_errors" 'Unknown key UNKNOWN_KEY'

valid_font_manifest="$tmp_dir/font-manifest.valid.env"
cat >"$valid_font_manifest" <<'EOF'
MAPLE_MONO_FAMILY="Fixture Typeface"
MAPLE_MONO_POSTSCRIPT_NAMES="Fixture-Regular Fixture-Bold"
MAPLE_MONO_VERSION=12.3
MAPLE_MONO_ARCHIVE=Fixture_Font-12.3.zip
MAPLE_MONO_RELEASES_URL="https://example.com/releases"
MAPLE_MONO_SHA256=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
EOF

while IFS= read -r invalid_assignment; do
  {
    printf '%b\n' "$invalid_assignment"
    sed -e "/^${invalid_assignment%%=*}=/d" "$valid_font_manifest"
  } >"$invalid_font_manifest"
  expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
  assert_file_contains "$font_manifest_errors" "Invalid assignment in desktop font manifest: $invalid_font_manifest:1"
done <<'EOF'
MAPLE_MONO_VERSION=7.9;MAPLE_MONO_VERSION=8.0
MAPLE_MONO_ARCHIVE=Fixture'.zip
MAPLE_MONO_RELEASES_URL='https://example.com/releases'
MAPLE_MONO_FAMILY="Bad; Family"
MAPLE_MONO_POSTSCRIPT_NAMES="\t\t"
EOF

while IFS='|' read -r invalid_assignment expected_error; do
  {
    sed -e "/^${invalid_assignment%%=*}=/d" "$valid_font_manifest"
    printf '%s\n' "$invalid_assignment"
  } >"$invalid_font_manifest"
  expect_failure "$font_manifest_errors" bash -euo pipefail -c "$font_manifest_load_command" _ "$script_dir" "$invalid_font_manifest"
  assert_file_contains "$font_manifest_errors" "$expected_error"
done <<'EOF'
MAPLE_MONO_FAMILY=""|does not define MAPLE_MONO_FAMILY
MAPLE_MONO_FAMILY=Fixture|must be double-quoted
MAPLE_MONO_FAMILY="Bad.Family"|must contain only letters, digits, spaces, and hyphens
MAPLE_MONO_POSTSCRIPT_NAMES="Fixture-Regular Fixture-Regular"|duplicate PostScript name
MAPLE_MONO_POSTSCRIPT_NAMES="Good-Face bad.face"|invalid PostScript name
MAPLE_MONO_POSTSCRIPT_NAMES="  "|MAPLE_MONO_POSTSCRIPT_NAMES must contain at least one name
MAPLE_MONO_SHA256=ABC|not a lowercase SHA-256 digest
MAPLE_MONO_VERSION=12.3/extra|must be a single release path segment
MAPLE_MONO_ARCHIVE=../Fixture.zip|must be a single release path segment
MAPLE_MONO_RELEASES_URL=http://example.com/releases|must be an HTTPS release base URL
MAPLE_MONO_RELEASES_URL=https://example.com/releases/|must be an HTTPS release base URL
MAPLE_MONO_RELEASES_URL=https://mirror.example:1/releases|must be an HTTPS release base URL
MAPLE_MONO_RELEASES_URL=https://mirror.example:65535/releases|must be an HTTPS release base URL
MAPLE_MONO_RELEASES_URL=https://mirror.example:65536/releases|must be an HTTPS release base URL
MAPLE_MONO_RELEASES_URL=https://mirror..example/releases|must be an HTTPS release base URL
EOF

# Check all public values after success and after rejection.
# shellcheck disable=SC2016
font_manifest_publication_command='
  source "$1/common.sh"
  source "$1/desktop-font.sh"
  MAPLE_MONO_FAMILY="Previous Font"
  MAPLE_MONO_POSTSCRIPT_NAMES="Previous-Regular Previous-Bold"
  MAPLE_MONO_VERSION=0.1
  MAPLE_MONO_ARCHIVE=previous.zip
  MAPLE_MONO_RELEASES_URL=https://example.com/previous
  MAPLE_MONO_URL=https://example.com/previous.zip
  MAPLE_MONO_SHA256="previous-digest"
  load_status=0
  desktop_font_manifest_load "$2" || load_status=$?
  [[ "$load_status" == "$3" ]] || exit 1
  printf "%s\n" "$MAPLE_MONO_FAMILY" "$MAPLE_MONO_POSTSCRIPT_NAMES" "$MAPLE_MONO_VERSION" \
    "$MAPLE_MONO_ARCHIVE" "$MAPLE_MONO_RELEASES_URL" "$MAPLE_MONO_URL" "$MAPLE_MONO_SHA256"
'
font_manifest_output="$tmp_dir/font-manifest.out"
bash -euo pipefail -c "$font_manifest_publication_command" _ "$script_dir" "$valid_font_manifest" 0 >"$font_manifest_output"
diff -u - "$font_manifest_output" <<'EOF' || fail_test 'The font manifest published incorrect values'
Fixture Typeface
Fixture-Regular Fixture-Bold
12.3
Fixture_Font-12.3.zip
https://example.com/releases
https://example.com/releases/v12.3/Fixture_Font-12.3.zip
0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
EOF
version_bump_font_manifest="$tmp_dir/font-manifest.version-bump.env"
sed 's/^MAPLE_MONO_VERSION=12\.3$/MAPLE_MONO_VERSION=12.4/' "$valid_font_manifest" >"$version_bump_font_manifest"
bash -euo pipefail -c "$font_manifest_publication_command" _ "$script_dir" "$version_bump_font_manifest" 0 >"$font_manifest_output"
assert_file_contains "$font_manifest_output" 'https://example.com/releases/v12.4/Fixture_Font-12.3.zip'

previous_font_manifest_output="$tmp_dir/font-manifest.previous"
cat >"$previous_font_manifest_output" <<'EOF'
Previous Font
Previous-Regular Previous-Bold
0.1
previous.zip
https://example.com/previous
https://example.com/previous.zip
previous-digest
EOF
late_failure_font_manifest="$tmp_dir/font-manifest.bad-digest.env"
sed 's/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=ABC/' "$valid_font_manifest" >"$late_failure_font_manifest"
bash -euo pipefail -c "$font_manifest_publication_command" _ "$script_dir" "$late_failure_font_manifest" 1 \
  >"$font_manifest_output" 2>"$font_manifest_errors" || fail_test 'The font manifest must reject an invalid digest'
assert_file_contains "$font_manifest_errors" 'MAPLE_MONO_SHA256 is not a lowercase SHA-256 digest'
diff -u "$previous_font_manifest_output" "$font_manifest_output" \
  || fail_test 'Rejecting an invalid digest must preserve previously loaded font values'

nul_font_manifest="$tmp_dir/font-manifest.nul.env"
{
  sed '/^MAPLE_MONO_VERSION=/d' "$valid_font_manifest"
  printf 'MAPLE_MONO_VERSION=12.\0003\n'
} >"$nul_font_manifest"
bash -euo pipefail -c "$font_manifest_publication_command" _ "$script_dir" "$nul_font_manifest" 1 \
  >"$font_manifest_output" 2>"$font_manifest_errors" || fail_test 'The font manifest must reject a NUL byte'
assert_file_contains "$font_manifest_errors" "Invalid data in desktop font manifest: $nul_font_manifest:6"
diff -u "$previous_font_manifest_output" "$font_manifest_output" \
  || fail_test 'Rejecting a NUL byte must preserve previously loaded font values'
