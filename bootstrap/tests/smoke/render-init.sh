#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Initial configuration and completion of partial saved stack selections.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

assert_toml_section_contains() {
  local file_path="$1"
  local section_name="$2"
  local expected="$3"
  local section_header="[$section_name]"

  if ! awk -v section_header="$section_header" -v expected="$expected" '
    $0 == section_header { in_section = 1; next }
    /^\[[^]]+\]/ && in_section { exit }
    in_section {
      sub(/^[[:space:]]+/, "")
      if ($0 == expected) { found = 1 }
    }
    END { exit found ? 0 : 1 }
  ' "$file_path"; then
    fail_test "$file_path section [$section_name] is missing expected content: $expected"
  fi
}

smoke_phase "Verifying the chezmoi init template..."
# Saved identity values take precedence over the supplied prompt answers.
tmp_chezmoi_toml="$tmp_dir/saved-init.toml"
chezmoi execute-template --init \
  --source="$repo_root" \
  --override-data-file "$tmp_data_file" \
  --promptString 'Git author name=Prompted Again,Git author email address=prompted@example.com' \
  --file "$repo_root/.chezmoi.toml.tmpl" >"$tmp_chezmoi_toml"
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'name = "Smoke Tests"'
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'email = "smoke@example.com"'
assert_file_not_contains "$tmp_chezmoi_toml" '[interpreters.ps1]'

assert_init_choices() {
  local config="$1" desktop="$2" default_stack_value="$3" expected
  shift 3
  expected="$(stack_fixture_data json "$default_stack_value" "$@")"
  assert_init_data "$config" "$desktop" "$expected"
}

assert_init_data() {
  local config="$1" desktop="$2" expected="$3"
  # Load the rendered TOML with the production parser, then compare every
  # saved key and the JSON types. JSON serialization sorts the map keys.
  chezmoi --source="$repo_root" --config="$config" execute-template "
    {{- \$actualDesktop := mustToJson .desktopBaseline -}}
    {{- if ne \$actualDesktop \`$desktop\` -}}
      {{- fail (printf \"desktopBaseline = %s, expected $desktop\" \$actualDesktop) -}}
    {{- end -}}
    {{- \$expected := mustFromJson \`$expected\` | mustToJson -}}
    {{- \$actual := mustToJson .stacks -}}
    {{- if ne \$actual \$expected -}}
      {{- fail (printf \"stacks = %s, expected %s\" \$actual \$expected) -}}
    {{- end -}}"
}
assert_init_choices "$tmp_chezmoi_toml" true true

default_init_home="$tmp_dir/default-init"
default_init_expected="$tmp_dir/default-init-expected.toml"
default_init_identity='Git author name=Smoke Tests,Git author email address=smoke@example.com'
mkdir -p "$default_init_home"
chezmoi --config="$tmp_dir/default-init-empty.toml" --source="$repo_root" --destination="$default_init_home" \
  execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" \
  --promptString "$default_init_identity" --promptBool 'Install desktop baseline=false' >"$default_init_expected"
expected_default_stacks="$(chezmoi --source="$repo_root" --config="$default_init_expected" execute-template \
  "{{- range \$name, \$value := .stacks -}}{{- if kindIs \"bool\" \$value -}}{{ println \$name }}{{- end -}}{{- end -}}")"
[[ "$expected_default_stacks" == "$(read_known_stacks | LC_ALL=C sort)" ]] \
  || fail_test 'The init template defaults did not cover the complete stack inventory'
HOME="$default_init_home" XDG_CONFIG_HOME="$default_init_home/.config" XDG_DATA_HOME="$default_init_home/.local/share" \
  XDG_STATE_HOME="$default_init_home/.local/state" XDG_CACHE_HOME="$default_init_home/.cache" \
  chezmoi --source="$repo_root" --destination="$default_init_home" init --no-tty --promptDefaults \
  --promptString "$default_init_identity" \
  --promptBool 'Install desktop baseline=false' </dev/null
diff -u "$default_init_expected" "$default_init_home/.config/chezmoi/chezmoi.toml" \
  || fail_test 'Unattended init did not save the defaults from the init template'

render_fresh_init() {
  local platform="$1" output="$2" answers="$3"
  local prompt_args=()
  if [[ -n "$answers" ]]; then prompt_args=(--promptBool "$answers"); fi
  XDG_CURRENT_DESKTOP=fixture chezmoi --source="$repo_root" --override-data "{\"chezmoi\":$platform}" \
    execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" ${prompt_args[@]+"${prompt_args[@]}"} \
    --promptString 'Git author name=Smoke Tests,Git author email address=smoke@example.com' >"$output"
}

stack_inventory="$(read_stack_inventory)"

smoke_phase "Verifying unattended init from both READMEs..."
init_template="$repo_root/.chezmoi.toml.tmpl"
expected_string_keys="$(sed -n 's/.*promptStringOnce \. "[^"]*" "\([^"]*\)".*/\1/p' "$init_template" | LC_ALL=C sort)"
expected_bool_keys="$(
  {
    sed -n 's/.*[$]desktopPrompt := "\([^"]*\)".*/\1/p' "$init_template"
    printf '%s\n' "$stack_inventory" | cut -f2
  } | LC_ALL=C sort
)"
for init_doc in README.md README.zh.md; do
  init_example="$(awk '
    /^chezmoi init --no-tty / { count++; active = 1 }
    /^```$/ { active = 0 }
    active { print }
    END { if (count != 1) exit 1 }
  ' "$repo_root/$init_doc")" || fail_test "$init_doc must document one unattended init command"
  string_answers="$(printf '%s\n' "$init_example" | sed -n "s/^  --promptString '\([^']*\)' \\\\$/\1/p")"
  bool_answers="$(printf '%s\n' "$init_example" | sed -n "s/^  --promptBool '\([^']*\)' \\\\$/\1/p")"
  documented_string_keys="$(printf '%s\n' "$string_answers" | tr ',' '\n' | sed 's/=.*//' | LC_ALL=C sort)"
  documented_bool_keys="$(printf '%s\n' "$bool_answers" | tr ',' '\n' | sed 's/=false$//' | LC_ALL=C sort)"
  [[ "$documented_string_keys" == "$expected_string_keys" ]] \
    || fail_test "$init_doc unattended --promptString keys differ from $init_template"
  [[ "$documented_bool_keys" == "$expected_bool_keys" ]] \
    || fail_test "$init_doc must answer false for the desktop and each stack prompt"

  init_home="$tmp_dir/unattended-$init_doc"
  init_config="$init_home/.config/chezmoi/chezmoi.toml"
  mkdir -p "$init_home"
  # Use the current source checkout and replace the author placeholders.
  string_answers="${string_answers//<name>/Smoke Tests}"
  string_answers="${string_answers//<email>/smoke@example.com}"
  HOME="$init_home" XDG_CONFIG_HOME="$init_home/.config" XDG_DATA_HOME="$init_home/.local/share" \
    XDG_STATE_HOME="$init_home/.local/state" XDG_CACHE_HOME="$init_home/.cache" \
    chezmoi --source="$repo_root" --destination="$init_home" init --no-tty \
    --promptString "$string_answers" --promptBool "$bool_answers" </dev/null \
    || fail_test "Could not initialize from $init_doc with stdin closed"
  assert_toml_section_contains "$init_config" "data" 'name = "Smoke Tests"'
  assert_toml_section_contains "$init_config" "data" 'email = "smoke@example.com"'
  assert_init_choices "$init_config" false false
done

init_answers() {
  local desktop="$1" default_value="$2" answers name prompt answer override
  shift 2
  answers="Install desktop baseline=$desktop"
  while IFS=$'\t' read -r name prompt; do
    answer="$default_value"
    for override in "$@"; do
      if [[ "${override%%=*}" == "$name" ]]; then
        answer="${override#*=}"
        break
      fi
    done
    answers="$answers,$prompt=$answer"
  done <<<"$stack_inventory"
  printf '%s\n' "$answers"
}

# Check default choices and interpreter setup on every platform. Explicit
# stack and preset answers use the same logic across platforms.
default_stacks_json="$(chezmoi --source="$repo_root" --config="$default_init_expected" execute-template '{{ mustToJson .stacks }}')"
for platform in "${hook_platforms[@]}" "windows|$windows_chezmoi_data"; do
  platform_name="${platform%%|*}"
  platform_data="${platform#*|}"
  platform_config="$tmp_dir/$platform_name-init.toml"
  render_fresh_init "$platform_data" "$platform_config" ''
  # shellcheck disable=SC2016
  platform_desktop="$(chezmoi --source="$repo_root" --override-data "{\"chezmoi\":$platform_data}" \
    execute-template '{{ if eq (includeTemplate "desktop-platform-supported" .) "true" }}true{{ else }}false{{ end }}')"
  assert_init_data "$platform_config" "$platform_desktop" "$default_stacks_json"
  if [[ "$platform_name" == windows ]]; then
    assert_toml_section_contains "$platform_config" "interpreters.ps1" 'command = "pwsh"'
    assert_toml_section_contains "$platform_config" "interpreters.ps1" 'args = ["-NoLogo", "-NoProfile", "-File"]'
  else
    assert_file_not_contains "$platform_config" '[interpreters.ps1]'
  fi
done

explicit_config="$tmp_dir/explicit-init.toml"
for explicit_platform_data in "$supported_linux_chezmoi_data" "$wsl_chezmoi_data"; do
  for value in true false; do
    render_fresh_init "$explicit_platform_data" "$explicit_config" "$(init_answers "$value" "$value")"
    assert_init_choices "$explicit_config" "$value" "$value"
  done
done
for stack_name in $full_stacks; do
  render_fresh_init "$supported_linux_chezmoi_data" "$explicit_config" "$(init_answers false false "$stack_name=true")"
  assert_init_choices "$explicit_config" false false "$stack_name=true"
done

smoke_phase "Checking preset schema and first-init answers..."
# shellcheck source=presets.sh
source "$script_dir/presets.sh"
desktop_prompt="$(sed -n 's/.*[$]desktopPrompt := "\([^"]*\)".*/\1/p' "$init_template")"
[[ "$(preset_answers "$(awk -F '\t' '!/^#/ && NR > 1 && $1 != "preset" { print $1; exit }' "$bootstrap_dir/manifests/presets.tsv")")" == "$desktop_prompt="* ]] || fail_test 'Preset desktop prompt differs from the init template'
while IFS= read -r preset_row; do
  case "$preset_row" in \#* | preset$'\t'*) continue ;; esac
  preset_id="${preset_row%%$'\t'*}"
  answers="$(preset_answers "$preset_id")" || fail_test "Cannot read preset $preset_id"
  preset_values="${preset_row#*$'\t'}"
  preset_desktop="${preset_values%%$'\t'*}"
  preset_values="${preset_values#*$'\t'}"
  preset_overrides=()
  for stack_name in $full_stacks; do
    preset_overrides+=("$stack_name=${preset_values%%$'\t'*}")
    if [[ "$preset_values" == *$'\t'* ]]; then preset_values="${preset_values#*$'\t'}"; fi
  done
  preset_config="$tmp_dir/preset-$preset_id.toml"
  chezmoi --config="$preset_config" --source="$repo_root" --destination="$tmp_dir" \
    --persistent-state="$tmp_dir/preset-state.boltdb" --override-data "{\"chezmoi\":$supported_linux_chezmoi_data}" \
    --no-tty init --promptBool "$answers" \
    --promptString 'Git author name=Smoke Tests,Git author email address=smoke@example.com' </dev/null
  assert_init_choices "$preset_config" "$preset_desktop" false "${preset_overrides[@]}"
  if grep -Eq '^[[:space:]]*(preset|profile)[[:space:]]*=' "$preset_config"; then
    fail_test 'Preset or profile was persisted in the init configuration'
  fi
done <"$bootstrap_dir/manifests/presets.tsv"
preset_status=0
preset_answers invalid-preset >/dev/null 2>&1 || preset_status=$?
[[ "$preset_status" -eq 2 ]] || fail_test 'Unknown preset must return status 2'
preset_status=0
uppercase_preset="$(awk -F '\t' '!/^#/ && $1 != "preset" { print toupper($1); exit }' "$bootstrap_dir/manifests/presets.tsv")"
(
  shopt -s nocasematch nocaseglob
  preset_answers "$uppercase_preset"
) >/dev/null 2>&1 || preset_status=$?
[[ "$preset_status" -eq 2 ]] || fail_test 'Preset reader accepted a case-insensitive ID'
preset_fixture="$tmp_dir/preset-source"
mkdir -p "$preset_fixture/bootstrap/scripts" "$preset_fixture/bootstrap/manifests"
cp "$script_dir/presets.sh" "$script_dir/stack-selection.sh" "$preset_fixture/bootstrap/scripts/"
cp "$bootstrap_dir/manifests/presets.tsv" "$preset_fixture/bootstrap/manifests/"
for drift in added removed reordered; do
  case "$drift" in
    added) {
      cat "$bootstrap_dir/manifests/stacks.txt"
      printf 'fixture-stack\tInstall fixture stack\n'
    } >"$preset_fixture/bootstrap/manifests/stacks.txt" ;;
    removed) sed '$d' "$bootstrap_dir/manifests/stacks.txt" >"$preset_fixture/bootstrap/manifests/stacks.txt" ;;
    reordered) awk 'NR==1 { first=$0; next } NR==2 { print; print first; next } { print }' "$bootstrap_dir/manifests/stacks.txt" >"$preset_fixture/bootstrap/manifests/stacks.txt" ;;
  esac
  preset_status=0
  (
    # shellcheck source=stack-selection.sh
    source "$preset_fixture/bootstrap/scripts/stack-selection.sh"
    # shellcheck source=presets.sh
    source "$preset_fixture/bootstrap/scripts/presets.sh"
    preset_answers invalid-preset
  ) >/dev/null 2>"$tmp_dir/preset-drift.err" || preset_status=$?
  [[ "$preset_status" -eq 1 ]] || fail_test "Preset reader did not reject $drift stack inventory as invalid"
  assert_file_contains "$tmp_dir/preset-drift.err" 'header does not match'
done
cp "$bootstrap_dir/manifests/stacks.txt" "$preset_fixture/bootstrap/manifests/stacks.txt"
for invalid_kind in cr nul blank duplicate boolean; do
  cp "$bootstrap_dir/manifests/presets.tsv" "$preset_fixture/bootstrap/manifests/presets.tsv"
  case "$invalid_kind" in
    cr) printf '\r\n' >>"$preset_fixture/bootstrap/manifests/presets.tsv" ;;
    nul) printf '\000' >>"$preset_fixture/bootstrap/manifests/presets.tsv" ;;
    blank) printf '\n' >>"$preset_fixture/bootstrap/manifests/presets.tsv" ;;
    duplicate) awk -F '\t' '!/^#/ && $1 != "preset" { print; exit }' "$bootstrap_dir/manifests/presets.tsv" >>"$preset_fixture/bootstrap/manifests/presets.tsv" ;;
    boolean) awk -F '\t' 'BEGIN { OFS="\t" } !/^#/ && $1 != "preset" { $1="fixture"; $2="maybe"; print; exit }' "$bootstrap_dir/manifests/presets.tsv" >>"$preset_fixture/bootstrap/manifests/presets.tsv" ;;
  esac
  preset_status=0
  (
    # shellcheck source=stack-selection.sh
    source "$preset_fixture/bootstrap/scripts/stack-selection.sh"
    # shellcheck source=presets.sh
    source "$preset_fixture/bootstrap/scripts/presets.sh"
    preset_answers invalid-preset
  ) >/dev/null 2>"$tmp_dir/preset-$invalid_kind.err" || preset_status=$?
  [[ "$preset_status" -eq 1 ]] || fail_test "Expected preset reader to reject $invalid_kind data with exit 1, got $preset_status"
  case "$invalid_kind" in
    cr) preset_diagnostic='unexpected CR byte' ;;
    nul) preset_diagnostic='unexpected NUL byte' ;;
    blank) preset_diagnostic='invalid or duplicate preset ID' ;;
    duplicate) preset_diagnostic='invalid or duplicate preset ID' ;;
    boolean) preset_diagnostic='invalid boolean in fixture' ;;
  esac
  assert_file_contains "$tmp_dir/preset-$invalid_kind.err" "$preset_diagnostic"
done

# Omit one choice and save both boolean values for the others.
IFS=' ' read -r missing_stack saved_off_stack _ <<<"$full_stacks"
partial_config="$tmp_dir/partial.toml"
partial_source="$tmp_dir/partial-source"
mkdir -p "$tmp_dir/partial-home" "$partial_source"
cp "$repo_root/.chezmoi.toml.tmpl" "$repo_root/.chezmoiignore" "$partial_source/"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/bootstrap" "$partial_source/"
{
  printf '[data]\nname = "Smoke Tests"\nemail = "smoke@example.com"\ndesktopBaseline = false\n'
  stack_fixture_data toml true "$missing_stack=" "$saved_off_stack=false"
} >"$partial_config.seed"
partial_chezmoi() {
  local config="$1"
  shift
  chezmoi --config="$config" --source="$partial_source" --destination="$tmp_dir/partial-home" \
    --persistent-state="$tmp_dir/partial.boltdb" "$@"
}
fresh_identity_config="$tmp_dir/fresh-identity.toml"
saved_identity_config="$tmp_dir/saved-identity.toml"
fresh_init_choices="$(init_answers false false)"
for blank_git_value in '' '   '; do
  for blank_git_field in 'Git author name' 'Git author email address'; do
    git_name_answer='Smoke Tests'
    git_email_answer='smoke@example.com'
    if [[ "$blank_git_field" == 'Git author name' ]]; then
      git_name_answer="$blank_git_value"
      blank_git_key=data.name
    else
      git_email_answer="$blank_git_value"
      blank_git_key=data.email
    fi
    expect_failure "$tmp_dir/invalid-identity.err" partial_chezmoi "$fresh_identity_config" --no-tty init \
      --promptBool "$fresh_init_choices" \
      --promptString "Git author name=$git_name_answer,Git author email address=$git_email_answer" </dev/null
    assert_file_contains "$tmp_dir/invalid-identity.err" "$blank_git_field is required."
    [[ ! -e "$fresh_identity_config" ]] || fail_test "init wrote a configuration with a blank $blank_git_field"

    printf '[data]\nname = "%s"\nemail = "%s"\ndesktopBaseline = false\n' \
      "$git_name_answer" "$git_email_answer" >"$saved_identity_config"
    cp "$saved_identity_config" "$saved_identity_config.before"
    expect_failure "$tmp_dir/invalid-identity.err" partial_chezmoi "$saved_identity_config" --no-tty init \
      --promptBool "$fresh_init_choices" \
      --promptString 'Git author name=Smoke Tests,Git author email address=smoke@example.com' </dev/null
    assert_file_contains "$tmp_dir/invalid-identity.err" "set $blank_git_key with 'chezmoi edit-config'"
    cmp -s "$saved_identity_config.before" "$saved_identity_config" \
      || fail_test "init changed a configuration with a blank $blank_git_field"
  done
done
partial_chezmoi "$fresh_identity_config" --no-tty init --promptBool "$fresh_init_choices" \
  --promptString 'Git author name=  Smoke Tests  ,Git author email address=  smoke@example.com  ' </dev/null
assert_toml_section_contains "$fresh_identity_config" data 'name = "Smoke Tests"'
assert_toml_section_contains "$fresh_identity_config" data 'email = "smoke@example.com"'
assert_init_choices "$fresh_identity_config" false false
partial_chezmoi "$fresh_identity_config" managed >/dev/null

smoke_phase "Checking saved Git identity before apply..."
cp "$repo_root/dot_gitconfig.tmpl" "$partial_source/"
identity_target="$tmp_dir/partial-home/.gitconfig"
identity_sentinel="$tmp_dir/gitconfig-sentinel"
printf '# preserve the existing Git configuration\n' >"$identity_sentinel"
cp "$identity_sentinel" "$identity_target"
for identity_key in name email; do
  for identity_value in '""' '"   "' true missing; do
    {
      printf '[data]\ndesktopBaseline = false\n'
      for saved_key in name email; do
        if [[ "$saved_key" != "$identity_key" ]]; then
          printf '%s = "fixture@example.invalid"\n' "$saved_key"
        elif [[ "$identity_value" != missing ]]; then
          printf '%s = %s\n' "$saved_key" "$identity_value"
        fi
      done
      stack_fixture_data toml false
    } >"$saved_identity_config"
    expect_failure "$tmp_dir/invalid-identity.err" partial_chezmoi "$saved_identity_config" apply --force
    assert_file_contains "$tmp_dir/invalid-identity.err" "Set data.$identity_key to a non-blank string with 'chezmoi edit-config'."
    cmp -s "$identity_sentinel" "$identity_target" \
      || fail_test "Invalid data.$identity_key changed the managed Git configuration"
  done
done
{
  cat <<'EOF'
[data]
name = '  Fixture "Quoted" \ User  '
email = "  fixture@example.invalid  "
desktopBaseline = false
EOF
  stack_fixture_data toml false
} >"$saved_identity_config"
partial_chezmoi "$saved_identity_config" apply --force >/dev/null
[[ "$(git config --file "$identity_target" --get user.name)" == 'Fixture "Quoted" \ User' ]] \
  || fail_test 'Apply did not trim and quote the saved Git author name'
[[ "$(git config --file "$identity_target" --get user.email)" == fixture@example.invalid ]] \
  || fail_test 'Apply did not trim the saved Git author email address'

for missing_value in false true; do
  cp "$partial_config.seed" "$partial_config"
  expect_failure "$tmp_dir/partial-managed.err" partial_chezmoi "$partial_config" managed
  assert_file_contains "$tmp_dir/partial-managed.err" "stacks.$missing_stack"
  partial_chezmoi "$partial_config" init \
    --promptBool "$(init_answers true false "$missing_stack=$missing_value" "$saved_off_stack=true")"
  assert_init_choices "$partial_config" false true "$missing_stack=$missing_value" "$saved_off_stack=false"
  partial_chezmoi "$partial_config" managed >/dev/null
done

fixture_inventory="$partial_source/bootstrap/manifests/stacks.txt"
fixture_default_config="$tmp_dir/fixture-defaults.toml"
fixture_default_expected="$tmp_dir/fixture-defaults-expected.toml"
printf 'go\tInstall fixture Go\nnode\tInstall fixture Node\npython-tools\tInstall fixture Python tools\nagents\tInstall fixture agents\nordinary\tInstall ordinary stack\n' >"$fixture_inventory"
partial_chezmoi "$fixture_default_config" execute-template --init --file "$partial_source/.chezmoi.toml.tmpl" \
  --promptString "$default_init_identity" >"$fixture_default_expected"
partial_chezmoi "$fixture_default_config" --no-tty init --promptDefaults \
  --promptString "$default_init_identity" </dev/null
diff -u "$fixture_default_expected" "$fixture_default_config" \
  || fail_test 'Unattended fixture init did not save the defaults from the init template'

fixture_default_answers=
fixture_opposite_answers=
fixture_opposite_choices=()
while IFS=$'\t' read -r stack_name stack_prompt; do
  stack_default="$(awk -v name="$stack_name" '$1 == name && $2 == "=" { print $3 }' "$fixture_default_expected")"
  case "$stack_default" in
    true) stack_opposite=false ;;
    false) stack_opposite=true ;;
    *) fail_test "Missing boolean fixture default for $stack_name" ;;
  esac
  fixture_default_answers+="${fixture_default_answers:+,}$stack_prompt=$stack_default"
  fixture_opposite_answers+="${fixture_opposite_answers:+,}$stack_prompt=$stack_opposite"
  fixture_opposite_choices+=("$stack_name = $stack_opposite")
done <"$fixture_inventory"

rm "$fixture_default_config"
partial_chezmoi "$fixture_default_config" --no-tty init --promptDefaults \
  --promptString "$default_init_identity" --promptBool "$fixture_opposite_answers" </dev/null
for fixture_choice in "${fixture_opposite_choices[@]}"; do
  assert_toml_section_contains "$fixture_default_config" data.stacks "$fixture_choice"
done
partial_chezmoi "$fixture_default_config" --no-tty init --promptDefaults \
  --promptBool "$fixture_default_answers" </dev/null
for fixture_choice in "${fixture_opposite_choices[@]}"; do
  assert_toml_section_contains "$fixture_default_config" data.stacks "$fixture_choice"
done

printf 'ordinary\tInstall ordinary stack\ncollision\tInstall desktop baseline\n' >"$fixture_inventory"
expect_failure "$tmp_dir/desktop-prompt-collision.err" partial_chezmoi "$tmp_dir/collision.toml" --no-tty init </dev/null
assert_file_contains "$tmp_dir/desktop-prompt-collision.err" 'bootstrap/manifests/stacks.txt:2:'
assert_file_contains "$tmp_dir/desktop-prompt-collision.err" 'Install desktop baseline'

# Use the same byte fixtures and expected names as the Windows reader.
stack_fixtures="$bootstrap_dir/tests/fixtures/stack-inventory"
read_fixture_template() {
  partial_chezmoi "$partial_config" execute-template \
    '{{ printf "[%s]" (includeTemplate "known-stacks" . | mustFromJson | join ",") }}'
}
read_fixture_bash() {
  # shellcheck disable=SC2016
  bash -euo pipefail -c '
    source "$1"
    source "$2"
    shopt -s nocasematch nocaseglob
    result=0
    read_known_stacks || result=$?
    if ! shopt -q nocasematch nocaseglob; then
      printf "%s\n" "read_stack_inventory changed caller case-matching options" >&2
      exit 2
    fi
    exit "$result"
  ' _ "$script_dir/common.sh" "$partial_source/bootstrap/scripts/stack-selection.sh" \
    | paste -sd ',' -
}
while IFS=$'\t' read -r fixture expected; do
  cp "$stack_fixtures/$fixture" "$fixture_inventory"
  if [[ "$expected" == - ]]; then
    for reader in read_fixture_template read_fixture_bash; do
      expect_failure "$tmp_dir/invalid-stack-inventory.err" "$reader" "$fixture"
      assert_file_contains "$tmp_dir/invalid-stack-inventory.err" '/manifests/stacks.txt'
      assert_file_not_contains "$tmp_dir/invalid-stack-inventory.err" 'read_stack_inventory changed caller case-matching options'
    done
  else
    actual="$(read_fixture_template)"
    [[ "$actual" == "$expected" ]] || fail_test "template $fixture: expected $expected, got $actual"
    actual="[$(read_fixture_bash)]"
    [[ "$actual" == "$expected" ]] || fail_test "Bash $fixture: expected $expected, got $actual"
  fi
done <"$stack_fixtures/cases.tsv"

# Verify the README demo tape uses the stack and desktop font manifests.
demo_tape_template="$repo_root/docs/assets/demo/demo.tape.tmpl"
rendered_demo_tape="$tmp_dir/demo-real.tape"
chezmoi --source="$repo_root" execute-template --file "$demo_tape_template" >"$rendered_demo_tape"
expected_demo_prompts=$'Wait+Screen /Install desktop baseline/\nSleep 350ms\nEnter'
while IFS=$'\t' read -r stack_name stack_prompt; do
  [[ -n "$stack_name" ]] || continue
  escaped_prompt="$(awk 'BEGIN { s = ARGV[1]; gsub("[][^$.*+?(){}|\\\\/]", "\\\\&", s); print s }' "$stack_prompt")"
  expected_demo_prompts="$expected_demo_prompts"$'\n\n'"Wait+Screen /$escaped_prompt/"$'\n'"Sleep 300ms"$'\n'"Enter"
done <<<"$stack_inventory"
extract_demo_prompts() {
  awk '
    /^Wait\+Screen \/Install desktop baseline\// { capture = 1 }
    capture && /^# Pause briefly/ { exit }
    capture { lines[++n] = $0 }
    END {
      while (n > 0 && lines[n] == "") n--
      i = 1
      while (i <= n && lines[i] == "") i++
      for (; i <= n; i++) print lines[i]
    }
  ' "$1"
}
actual_demo_prompts="$(extract_demo_prompts "$rendered_demo_tape")"
[[ "$actual_demo_prompts" == "$expected_demo_prompts" ]] \
  || fail_test "demo.tape.tmpl prompt sequence did not match bootstrap/manifests/stacks.txt:\n$actual_demo_prompts"

printf 'alpha\tInstall Alpha.js + C++ (v1/v2) stack\nagents\tInstall AI agent CLI stack\nbeta\tInstall Beta stack\n' >"$fixture_inventory"
rendered_synthetic_tape="$tmp_dir/demo-synthetic.tape"
printf 'MAPLE_MONO_FAMILY="Fixture Demo Font"\n' >"$partial_source/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
partial_chezmoi "$partial_config" execute-template --file "$demo_tape_template" >"$rendered_synthetic_tape"
[[ "$(grep '^Set FontFamily ' "$rendered_synthetic_tape")" == 'Set FontFamily "Fixture Demo Font"' ]] \
  || fail_test 'demo.tape.tmpl font family did not follow the desktop font manifest'
expected_synthetic_prompts=$'Wait+Screen /Install desktop baseline/\nSleep 350ms\nEnter\n\nWait+Screen /Install Alpha\\.js \\+ C\\+\\+ \\(v1\\/v2\\) stack/\nSleep 300ms\nEnter\n\nWait+Screen /Install AI agent CLI stack/\nSleep 300ms\nEnter\n\nWait+Screen /Install Beta stack/\nSleep 300ms\nEnter'
actual_synthetic_prompts="$(extract_demo_prompts "$rendered_synthetic_tape")"
[[ "$actual_synthetic_prompts" == "$expected_synthetic_prompts" ]] \
  || fail_test "demo.tape.tmpl synthetic stack sequence mismatch:\n$actual_synthetic_prompts"
grep -Fxq 'Type "python --version && uv --version"' "$rendered_synthetic_tape" \
  || fail_test 'demo.tape.tmpl missing active python + uv version probe'
assert_file_not_contains "$rendered_synthetic_tape" 'node --version'
assert_file_not_contains "$rendered_synthetic_tape" 'go version'

printf 'go\tInstall Go stack\nnode\tInstall Node.js stack\n' >"$fixture_inventory"
partial_chezmoi "$partial_config" execute-template --file "$demo_tape_template" >"$rendered_synthetic_tape"
expected_go_node_prompts=$'Wait+Screen /Install desktop baseline/\nSleep 350ms\nEnter\n\nWait+Screen /Install Go stack/\nSleep 300ms\nEnter\n\nWait+Screen /Install Node\\.js stack/\nSleep 300ms\nEnter'
actual_go_node_prompts="$(extract_demo_prompts "$rendered_synthetic_tape")"
[[ "$actual_go_node_prompts" == "$expected_go_node_prompts" ]] \
  || fail_test "demo.tape.tmpl Go/Node prompt sequence mismatch:\n$actual_go_node_prompts"
grep -Fxq 'Type "python --version && uv --version && node --version"' "$rendered_synthetic_tape" \
  || fail_test 'demo.tape.tmpl missing active python + uv + node version probe'
assert_file_not_contains "$rendered_synthetic_tape" 'go version'

log_phase_done
