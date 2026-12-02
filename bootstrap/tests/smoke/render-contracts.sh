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

# Accept literal sibling sources and reject other command forms rather than
# silently dropping their dependencies.
assert_hook_script_hashes() {
  local hook="$1" script="$2" ancestors="$3" root="$4"
  local commands line_number line dependency
  local source_command="(^|[;&|(){}\`])[[:blank:]]*((if|elif|then|else|do|!|time|builtin|command|--|[A-Za-z_][A-Za-z0-9_]*=[^[:blank:]]+)[[:blank:]]+)*(source|[.]|'(source|[.])'|\"(source|[.])\")([[:blank:]]|$)"
  # shellcheck disable=SC2016
  local sibling_source='^(source|[.])[[:blank:]]+"\$(scripts?_dir|\{scripts?_dir\}|\{BASH_SOURCE\[0\]%/\*\})/([a-zA-Z0-9_.-]+\.sh)"([[:blank:]]+#.*|[[:blank:]]*)$'

  [[ "$ancestors" != *" $script "* ]] || return 0
  if [[ "$script" == bootstrap/scripts/common.sh ]]; then
    assert_file_contains "$hook" 'includeTemplate "common-bootstrap-hashes" .'
  else
    assert_file_contains "$hook" "include \"$script\" | sha256sum"
    if [[ "$script" != "$root" ]]; then
      printf '%s\t%s\n' "$root" "$script" >>"$hash_dependencies"
    fi
  fi
  commands="$(grep -nE "$source_command" "$repo_root/$script")" \
    || [[ $? == 1 ]] || fail_test "Could not scan $script for source statements"
  while IFS=: read -r line_number line; do
    line="${line#"${line%%[![:blank:]]*}"}"
    [[ -n "$line" && "$line" != \#* ]] || continue
    # shellcheck disable=SC2016
    case "$script:$line" in
      'bootstrap/scripts/common.sh:source "$common_repo_root/dot_local/share/oh-my-devenv/xdg.sh"')
        # The shared partial hashes xdg.sh. It can load machine-local env files.
        continue
        ;;
      'bootstrap/scripts/desktop-font.sh:source "$manifest"')
        # The caller passes the manifest. Its hash is checked as a hook input.
        continue
        ;;
    esac
    [[ "$line" =~ $sibling_source ]] \
      || fail_test "$script:$line_number has an unrecognized source statement: $line"
    dependency="bootstrap/scripts/${BASH_REMATCH[3]}"
    assert_hook_script_hashes "$hook" "$dependency" "$ancestors$script " "$root"
  done <<<"$commands"
}

# A run_onchange hook reruns only when its rendered text changes, so it must
# hash every script it runs or sources and every manifest it passes to a script.
hash_dependencies="$tmp_dir/hook-source-dependencies"
: >"$hash_dependencies"
for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
  # The patterns match the literal $scripts_dir and $manifests_dir hook text.
  # shellcheck disable=SC2016
  hook_inputs="$(
    grep -oE '((bash|source|[.]) "\$scripts_dir|"\$manifests_dir)/[^"]+"' "$hook_template" \
      | sed -E 's#^(bash|source|[.]) "\$scripts_dir/#bootstrap/scripts/#; s|^"\$manifests_dir/|bootstrap/manifests/|; s|"$||' \
      | sort -u
  )" || true
  while IFS= read -r hook_input; do
    [[ -n "$hook_input" ]] || continue
    case "$hook_input" in
      bootstrap/scripts/*)
        assert_hook_script_hashes "$hook_template" "$hook_input" ' ' "$hook_input"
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

# Render all cases in one chezmoi process per fixture edit. Each row contains
# a case label, a digest of the full render, and its Bash lines for dependency
# detection. Use the actual child invocations to determine which renders should
# change, even when a hook contains several platform or option branches.
hash_matrix_template="$tmp_dir/hook-hash-matrix.tmpl"
# These dollar expressions belong to the Go template.
# shellcheck disable=SC2016
{
  for hook_platform in "${hook_platforms[@]}"; do
    for hash_desktop in false true; do
      for hash_go in false true; do
        for hash_agents in false true; do
          hash_stacks="$(stack_fixture_data json true "go=$hash_go" "agents=$hash_agents")"
          printf '{{ with (mergeOverwrite (deepCopy .) (mustFromJson `%s`)) -}}\n' \
            "{\"chezmoi\":${hook_platform#*|},\"desktopBaseline\":$hash_desktop,\"stacks\":$hash_stacks}"
          for hook_template in "$repo_root"/.chezmoiscripts/run_onchange_*.sh.tmpl; do
            printf '{{ $body := includeTemplate ".chezmoiscripts/%s" . -}}' "${hook_template##*/}"
            printf '{{ printf "%s\\t%%s\\t%%s\\n" ($body | sha256sum) ($body | replace "\\n" "\\t") -}}\n' \
              "${hook_template##*/} ${hook_platform%%|*} desktop=$hash_desktop go=$hash_go agents=$hash_agents"
          done
          printf '{{ end -}}\n'
        done
      done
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
  cp "$hash_source/$hash_helper" "$tmp_dir/hook-hash-helper"
  printf '\n# smoke hash change\n' >>"$hash_source/$hash_helper"
  chezmoi --source="$hash_source" execute-template --file "$hash_matrix_template" >"$tmp_dir/hook-hash.after"
  mv "$tmp_dir/hook-hash-helper" "$hash_source/$hash_helper"

  # shellcheck disable=SC2016
  hash_errors="$(awk -F '\t' -v helper="$hash_helper" '
    FILENAME == ARGV[1] {
      if ($2 == helper) callers[$1] = 1
      next
    }
    FILENAME == ARGV[2] {
      before[$1] = $2
      for (i = 3; i <= NF; i++) {
        line = $i
        if (sub(/^[[:blank:]]*(bash|source|[.])[[:blank:]]+"\$scripts_dir\//, "", line) && line ~ /"/) {
          sub(/".*$/, "", line)
          path = "bootstrap/scripts/" line
          if (path in callers || path == helper) uses_helper[$1] = 1
        }
      }
      next
    }
    ($1 in uses_helper) != ($2 != before[$1]) {
      print $1 ( $1 in uses_helper ? " must change when " : " must stay identical when " ) helper " changes"
    }
  ' "$hash_dependencies" "$tmp_dir/hook-hash.before" "$tmp_dir/hook-hash.after")"
  [[ -z "$hash_errors" ]] || fail_test "$hash_errors"
done < <(cut -f 2 "$hash_dependencies" | sort -u)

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
