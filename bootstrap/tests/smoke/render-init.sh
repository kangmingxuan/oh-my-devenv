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
tmp_chezmoi_toml="$tmp_dir/chezmoi-toml.rendered"
chezmoi execute-template --init \
  --source="$repo_root" \
  --override-data-file "$tmp_data_file" \
  --promptString 'Git author name=Prompted Again,Git author email address=prompted@example.com' \
  --file "$repo_root/.chezmoi.toml.tmpl" >"$tmp_chezmoi_toml"
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'name = "Smoke Tests"'
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'email = "smoke@example.com"'
assert_file_not_contains "$tmp_chezmoi_toml" '[interpreters.ps1]'

assert_init_booleans() {
  local config="$1" choice="${2:-}" stack_name key
  local -a keys
  keys=('data:desktopBaseline')
  for stack_name in $full_stacks; do
    keys+=("data.stacks:$stack_name")
  done
  for key in "${keys[@]}"; do
    if [[ -n "$choice" ]]; then
      assert_toml_section_contains "$config" "${key%:*}" "${key#*:} = $choice"
    elif ! awk -v section="[${key%:*}]" -v key="${key#*:}" '
      $0 == section { in_section = 1; next }
      /^\[/ && in_section { exit }
      in_section && $1 == key && $2 == "=" && ($3 == "true" || $3 == "false") { found = 1 }
      END { exit found ? 0 : 1 }
    ' "$config"; then
      fail_test "$config requires a boolean ${key%:*}.${key#*:}"
    fi
  done
}
assert_init_booleans "$tmp_chezmoi_toml"

render_fresh_init() {
  local platform="$1" output="$2"
  shift 2
  local override="{\"name\":\"Smoke Tests\",\"email\":\"smoke@example.com\",\"chezmoi\":$platform}"
  chezmoi --source="$repo_root" --override-data "$override" \
    execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" "$@" >"$output"
}
render_fresh_init "$windows_chezmoi_data" "$tmp_dir/windows-init.toml"
assert_init_booleans "$tmp_dir/windows-init.toml"
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'command = "pwsh"'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'args = ["-NoLogo", "-NoProfile", "-File"]'

stack_inventory="$(read_stack_inventory)"
all_off_answers='Install desktop baseline=false'
while IFS=$'\t' read -r _ stack_prompt; do
  all_off_answers="$all_off_answers,$stack_prompt=false"
done <<<"$stack_inventory"
for platform in "$darwin_chezmoi_data" "$windows_chezmoi_data" "$supported_linux_chezmoi_data"; do
  XDG_CURRENT_DESKTOP=fixture render_fresh_init "$platform" "$tmp_dir/explicit-init.toml" \
    --promptBool "$all_off_answers"
  assert_init_booleans "$tmp_dir/explicit-init.toml" false
done

# Omit one inventory choice. Saved choices must win over conflicting answers.
IFS=$'\t' read -r missing_stack _ <<<"$stack_inventory"
partial_config="$tmp_dir/partial.toml"
partial_source="$tmp_dir/partial-source"
mkdir -p "$tmp_dir/partial-home" "$partial_source"
cp "$repo_root/.chezmoi.toml.tmpl" "$repo_root/.chezmoiignore" "$partial_source/"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/bootstrap" "$partial_source/"
{
  printf '[data]\nname = "Smoke Tests"\nemail = "smoke@example.com"\ndesktopBaseline = true\n'
  stack_fixture_data toml true "$missing_stack="
} >"$partial_config"
partial_chezmoi() {
  chezmoi --config="$partial_config" --source="$partial_source" --destination="$tmp_dir/partial-home" \
    --persistent-state="$tmp_dir/partial.boltdb" "$@"
}
expect_failure "$tmp_dir/partial-managed.err" partial_chezmoi managed
assert_file_contains "$tmp_dir/partial-managed.err" "stacks.$missing_stack"
partial_chezmoi init --promptBool "$all_off_answers"
assert_toml_section_contains "$partial_config" data 'desktopBaseline = true'
for stack_name in $full_stacks; do
  value=true
  if [[ "$stack_name" == "$missing_stack" ]]; then value=false; fi
  assert_toml_section_contains "$partial_config" data.stacks "$stack_name = $value"
done
partial_chezmoi managed >/dev/null

# Reject malformed inventories at both Unix reader entry points.
for bad_stack_rows in \
  $'fixture\n' \
  $'fixture\tInstall fixture\textra\n' \
  $'bad.name\tInstall fixture\n' \
  $'fixture\t   \n' \
  $'fixture\tInstall, fixture\n' \
  $'fixture\tInstall=fixture\n' \
  $'fixture\tInstall fixture\nfixture\tOther prompt\n' \
  $'fixture\tInstall fixture\nother\tInstall fixture\n'; do
  printf '%s' "$bad_stack_rows" >"$partial_source/bootstrap/manifests/stacks.txt"
  expect_failure "$tmp_dir/invalid-stack-inventory.err" partial_chezmoi execute-template --init \
    --file "$partial_source/.chezmoi.toml.tmpl"
  assert_file_contains "$tmp_dir/invalid-stack-inventory.err" 'bootstrap/manifests/stacks.txt'
  # shellcheck disable=SC2016
  expect_failure "$tmp_dir/invalid-stack-inventory.err" bash -c '
    source "$1/bootstrap/scripts/common.sh"
    source "$1/bootstrap/scripts/stack-selection.sh"
    read_known_stacks
  ' _ "$partial_source"
  assert_file_contains "$tmp_dir/invalid-stack-inventory.err" '/manifests/stacks.txt'
done
