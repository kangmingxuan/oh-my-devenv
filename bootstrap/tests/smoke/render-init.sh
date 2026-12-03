# shellcheck shell=bash
# Initial configuration and upgrades from partial saved stack selections.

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
# Values stored by an earlier init are reused; the prompt answers below would
# only appear if the template asked again.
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

render_fresh_init() {
  local platform="$1" output="$2" answers="$3"
  local override="{\"name\":\"Smoke Tests\",\"email\":\"smoke@example.com\",\"chezmoi\":$platform}"
  XDG_CURRENT_DESKTOP=fixture chezmoi --source="$repo_root" --override-data "$override" \
    execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" --promptBool "$answers" >"$output"
}

stack_inventory="$(read_stack_inventory)"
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

for platform in "${hook_platforms[@]}" "windows|$windows_chezmoi_data"; do
  explicit_config="$tmp_dir/${platform%%|*}-init.toml"
  for value in true false; do
    render_fresh_init "${platform#*|}" "$explicit_config" "$(init_answers "$value" "$value")"
    assert_init_choices "$explicit_config" "$value" "$value"
  done
  for stack_name in $full_stacks; do
    render_fresh_init "${platform#*|}" "$explicit_config" "$(init_answers false false "$stack_name=true")"
    assert_init_choices "$explicit_config" false false "$stack_name=true"
  done
done
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'command = "pwsh"'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'args = ["-NoLogo", "-NoProfile", "-File"]'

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
  ' _ "$repo_root/bootstrap/scripts/common.sh" "$partial_source/bootstrap/scripts/stack-selection.sh" |
    paste -sd ',' -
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
