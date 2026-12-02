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
    in_section && index($0, expected) { found = 1 }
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
assert_toml_section_contains "$tmp_chezmoi_toml" "data" 'desktopBaseline = true'
assert_toml_section_contains "$tmp_chezmoi_toml" "data.stacks" 'go = true'
assert_file_not_contains "$tmp_chezmoi_toml" '[interpreters.ps1]'
assert_toml_section_contains "$tmp_chezmoi_toml" "data.stacks" 'agents = true'

windows_init_override="{\"name\":\"Smoke Tests\",\"email\":\"smoke@example.com\",\"chezmoi\":$windows_chezmoi_data}"
chezmoi --source="$repo_root" --override-data "$windows_init_override" \
  execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" >"$tmp_dir/windows-init.toml"
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data" 'desktopBaseline = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'go = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'node = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'python-tools = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'agents = true'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'command = "pwsh"'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "interpreters.ps1" 'args = ["-NoLogo", "-NoProfile", "-File"]'
chezmoi --source="$repo_root" --override-data "$windows_init_override" \
  execute-template --init --file "$repo_root/.chezmoi.toml.tmpl" \
  --promptBool 'Install Windows desktop baseline (PowerToys + Windows Terminal settings + Maple Mono NF CN)=false,Install Go toolchain stack=false,Install Node.js toolchain stack=false,Install Python tools stack=false,Install AI agent CLI stack=false' >"$tmp_dir/windows-init.toml"
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data" 'desktopBaseline = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'go = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'node = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'python-tools = false'
assert_toml_section_contains "$tmp_dir/windows-init.toml" "data.stacks" 'agents = false'
# Upgrade an actual v0.6.0-format config with the old saved choice off.
upgrade_config="$tmp_dir/upgrade.toml"
upgrade_source="$tmp_dir/upgrade-source"
mkdir -p "$tmp_dir/upgrade-home" "$upgrade_source"
cp "$repo_root/.chezmoi.toml.tmpl" "$repo_root/.chezmoiignore" "$upgrade_source/"
cp -R "$repo_root/.chezmoitemplates" "$repo_root/bootstrap" "$upgrade_source/"
cat >"$upgrade_config" <<'EOF'
[data]
name = "Smoke Tests"
email = "smoke@example.com"
desktopBaseline = false
[data.stacks]
go = false
EOF
upgrade_chezmoi() {
  chezmoi --config="$upgrade_config" --source="$upgrade_source" --destination="$tmp_dir/upgrade-home" \
    --persistent-state="$tmp_dir/upgrade.boltdb" "$@"
}
expect_failure "$tmp_dir/upgrade-managed.err" upgrade_chezmoi managed
assert_file_contains "$tmp_dir/upgrade-managed.err" 'stacks.node'
upgrade_chezmoi init --promptBool \
  'Install Go toolchain stack=true,Install Node.js toolchain stack=true,Install Python tools stack=true,Install AI agent CLI stack=true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'go = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'node = true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'python-tools = true'
upgrade_chezmoi managed >/dev/null
# Upgrade a v0.7.0/v0.8.0 configuration with all three old keys saved.
sed -e '/^[[:space:]]*agents =/d' -e 's/^[[:space:]]*node = .*/    node = false/' "$upgrade_config" >"$upgrade_config.old"
mv "$upgrade_config.old" "$upgrade_config"
expect_failure "$tmp_dir/upgrade-managed.err" upgrade_chezmoi managed
assert_file_contains "$tmp_dir/upgrade-managed.err" 'stacks.agents'
upgrade_chezmoi init --promptBool \
  'Install Go toolchain stack=true,Install Node.js toolchain stack=true,Install Python tools stack=false,Install AI agent CLI stack=false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'go = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'node = false'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'python-tools = true'
assert_toml_section_contains "$upgrade_config" 'data.stacks' 'agents = false'
upgrade_chezmoi managed >/dev/null
