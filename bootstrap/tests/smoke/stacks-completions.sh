# shellcheck shell=bash
# Stack transitions and completion generation, ownership and reconciliation.

smoke_phase "Preparing stubbed shell completion assets..."
completion_installer="$script_dir/install-shell-completions.sh"
completion_manifest="$repo_root/bootstrap/manifests/shell/completions.txt"
completion_stub_bin="$tmp_dir/completion-stub-bin"
completion_linux_data="$tmp_dir/completion-linux-data"
completion_macos_data="$tmp_dir/completion-macos-data"
completion_system_fixture="$tmp_dir/completion-system"
completion_brew_prefix="$tmp_dir/completion-brew"
mkdir -p "$completion_stub_bin" "$completion_system_fixture/usr/share/bash-completion/completions" \
  "$completion_system_fixture/usr/share/zsh/vendor-completions" \
  "$completion_system_fixture/usr/share/zsh/site-functions" "$completion_brew_prefix/share/zsh/site-functions"
printf '_bat() { COMPREPLY=(stub); }\ncomplete -F _bat batcat\n' \
  >"$completion_system_fixture/usr/share/bash-completion/completions/batcat"
printf '#compdef batcat\n' >"$completion_system_fixture/usr/share/zsh/vendor-completions/_batcat"
# macOS bat ships a completion. The Linux fixture exercises the batcat adapter.
printf '#compdef bat\n' >"$completion_brew_prefix/share/zsh/site-functions/_bat"
# Resolve a missing HOMEBREW_PREFIX through common.sh's brew_command route.
cat >"$completion_stub_bin/brew" <<'EOF'
#!/bin/sh
[ "$1" = --prefix ] || exit 1
printf '%s\n' "$OH_MY_DEVENV_SMOKE_COMPLETION_ROOT/brew"
EOF
chmod +x "$completion_stub_bin/brew"
cat >"$completion_stub_bin/completion-generator" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
command_name="${0##*/}"
if [[ "$command_name" == gh ]]; then
  [[ $# == 3 && "$1" == completion && "$2" == -s && -d "${GH_CONFIG_DIR:-}" && -z "$(ls -A "$GH_CONFIG_DIR")" ]] || exit 1
  shell_name="$3"
else
  [[ $# == 2 ]] || exit 1
  shell_name="$2"
fi
[[ "$shell_name" == bash || "$shell_name" == zsh ]] || exit 1
case "$command_name:$1" in
  uv:generate-shell-completion | ruff:generate-shell-completion | uvx:--generate-shell-completion | \
  mise:completion | golangci-lint:completion | dlv:completion | chezmoi:completion | gh:completion | codex:completion) ;;
  *)
    printf 'Unexpected completion argv for %s: %s\n' "$command_name" "$*" >&2
    exit 1
    ;;
esac
if [[ "${FAIL_COMPLETION_FOR:-}" == "$command_name" ]]; then
  exit 1
fi
if [[ "$shell_name" == zsh ]]; then
  printf '#compdef %s\n_arguments "*:value:((stub))"\n' "$command_name"
else
  function_name="${command_name//-/_}_completion"
  printf '%s() { COMPREPLY=(stub); }\ncomplete -F %s %s\n' \
    "$function_name" "$function_name" "$command_name"
fi
EOF
chmod +x "$completion_stub_bin/completion-generator"
# Stub every command the production manifest lists. A command without a
# generator adapter fails the install below, which is the documented contract.
production_completion_commands="$(manifest_entries "$completion_manifest" | awk '{ print $1 }')"
if [[ -z "$production_completion_commands" ]]; then
  fail_test "completion manifest declares no commands"
fi
while IFS= read -r completion_command; do
  ln -s completion-generator "$completion_stub_bin/$completion_command"
done <<<"$production_completion_commands"

smoke_phase "Testing Go stack transitions with stubbed installers..."
stack_source="$tmp_dir/stack-source"
stack_home="$tmp_dir/stack-home"
stack_config="$tmp_dir/stack-config.toml"
stack_calls="$tmp_dir/stack-calls"
stack_chezmoi="$(command -v chezmoi)"
mkdir -p "$stack_source"/{.chezmoiscripts,bootstrap/scripts,dot_config/mise,dot_local/share/oh-my-devenv} \
  "$stack_home/.local/bin" "$stack_home/uv-bin" "$stack_source/dot_config/oh-my-devenv"
cp "$repo_root/.chezmoiignore" "$stack_source/"
cp -R "$repo_root/.chezmoitemplates" "$stack_source/"
cp -R "$repo_root/bootstrap/manifests" "$stack_source/bootstrap/"
stack_inventory_path="$stack_source/bootstrap/manifests/stacks.txt"
cat >"$stack_inventory_path" <<'EOF'
go	Install fixture Go
node	Install fixture Node
python-tools	Install fixture Python tools
agents	Install fixture agents
EOF
stack_fixture_names="$(cut -f1 "$stack_inventory_path" | paste -sd ' ' -)"
stack_uv_manifest="$stack_source/bootstrap/manifests/ecosystem/uv-tools.txt"
stack_shell_manifest="$stack_source/bootstrap/manifests/shell/completions.txt"
stack_completion_dir="$stack_home/.local/share/zsh/site-functions"
stack_go_bin_dir="$stack_home/go tool binaries"
printf 'example.invalid/smoke/fixture-tool@v1.2.3\n' >"$stack_source/bootstrap/manifests/ecosystem/go-tools.txt"
cat >"$stack_shell_manifest" <<'EOF'
uv
dlv	go
ruff	python-tools
codex	agents
EOF
stack_completion_rows="$(manifest_entries "$stack_shell_manifest")"
python_completion_paths="$(
  awk -F '\t' -v directory="$stack_completion_dir" '
    $2 ~ /^[[:space:]]*python-tools[[:space:]]*$/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
      print directory "/_" $1
    }
  ' <<<"$stack_completion_rows"
)"
[[ -n "$python_completion_paths" ]] || fail_test 'Stack fixture requires at least one Python-tools-owned completion'
cat >"$stack_uv_manifest" <<'EOF'
ruff==1.2.3	python-tools
basedpyright==2.3.4	python-tools
pre-commit==3.4.5
EOF
cp -R "$repo_root/bootstrap/windows" "$stack_source/bootstrap/"
cp -R "$repo_root/dot_config/oh-my-devenv/powershell" "$stack_source/dot_config/oh-my-devenv/"
cp "$repo_root"/.chezmoiscripts/{run_onchange_after_50-sync-ecosystem-tools,run_onchange_after_51-install-agent-clis,run_after_55-install-shell-completions}.ps1.tmpl \
  "$stack_source/.chezmoiscripts/"
cp "$repo_root"/.chezmoiscripts/run_onchange_after_{40,50,51}-*.sh.tmpl \
  "$repo_root/.chezmoiscripts/run_after_55-install-shell-completions.sh.tmpl" \
  "$repo_root/.chezmoiscripts/run_after_60-check.sh.tmpl" "$stack_source/.chezmoiscripts/"
cp "$repo_root/dot_config/mise/config.toml.tmpl" "$stack_source/dot_config/mise/"
map_smoke_brew_prefixes "$xdg_resolver" "$stack_source" >"$stack_source/dot_local/share/oh-my-devenv/xdg.sh"
cp "$script_dir"/{common,local-overlays,go-tools,stack-selection,uv-tools,install-go-tools,install-shell-completions,install-agent-clis}.sh "$stack_source/bootstrap/scripts/"
stack_agent_manifest="$stack_source/bootstrap/manifests/ecosystem/agent-clis.txt"
printf '%s\n' $'agy\thttps://installer.invalid/unix\thttps://installer.invalid/windows\talways' \
  $'fixture-ui\thttps://installer.invalid/ui\thttps://installer.invalid/windows\tdesktop' >"$stack_agent_manifest"
mkdir -p "$stack_home/stubs"
: >"$stack_calls"
cat >"$stack_home/stubs/curl" <<'EOF'
#!/bin/bash
set -euo pipefail
while [[ "$1" != -o ]]; do shift; done
if [[ "$3" == https://installer.invalid/ui ]]; then
  printf 'desktop agent download\n' >>"$STACK_CALLS"
  cat >"$2" <<'INSTALLER'
printf '#!/bin/sh\nexit 0\n' >"$HOME/.local/bin/fixture-ui"
chmod +x "$HOME/.local/bin/fixture-ui"
INSTALLER
  exit 0
fi
printf 'agent download\n' >>"$STACK_CALLS"
[[ $# == 3 && "$3" == https://installer.invalid/unix ]] || exit 1
cat >"$2" <<'INSTALLER'
#!/bin/bash
set -euo pipefail
for rc in .bashrc .bash_profile .profile .zshrc .zprofile; do
  printf 'vendor wrote profile\n' >>"$HOME/$rc"
done
sed '/^alias agy=/d' "$HOME/.zshrc" >"$HOME/.zshrc.cleaned"
mv "$HOME/.zshrc.cleaned" "$HOME/.zshrc"
[[ "$1" == --dir ]]
printf '#!/bin/bash\n[[ "$1" == --version ]]\n' >"$2/agy"
chmod +x "$2/agy"
INSTALLER
EOF
chmod +x "$stack_home/stubs/curl"
cat >"$stack_home/.local/bin/mise" <<'EOF'
#!/bin/bash
if [[ "$*" == "install --yes" ]]; then
  # The exact 'mise install' line also proves the hook ran it from /.
  if [[ "$PWD" == / ]]; then
    printf 'mise install\n' >>"$STACK_CALLS"
  else
    printf 'mise install from %s\n' "$PWD" >>"$STACK_CALLS"
  fi
elif [[ "$*" == "which go" && "$PWD" == / ]]; then
  printf '%s/stubs/go\n' "$HOME"
else
  printf '#compdef mise\n'
fi
EOF
chmod +x "$stack_home/.local/bin/mise"
cat >"$stack_home/stubs/go" <<'EOF'
#!/bin/bash
set -euo pipefail
[[ ! ${GOBIN+x} && ! ${GOPATH+x} ]]
if [[ "$1" == env ]]; then
  [[ "$PWD" == / && "$GOTOOLCHAIN" == local && ! ${GOFLAGS+x} && ! ${GOROOT+x} ]]
fi
case "$*" in
  'env GOBIN')
    printf '%s\n' "$*" >>"$HOME/go.env.calls"
    printf '%s\n' "$STACK_GO_BIN_DIR"
    ;;
  'env GOVERSION')
    printf '%s\n' 'go1.99.0'
    ;;
  'env GOOS')
    printf '%s\n' 'linux'
    ;;
  'env GOARCH')
    printf '%s\n' 'amd64'
    ;;
  'install example.invalid/smoke/fixture-tool@v1.2.3')
    printf 'go tools\n' >>"$STACK_CALLS"
    printf 'retained binary\n' >"$STACK_GO_BIN_DIR/fixture-tool"
    ;;
  *) exit 99 ;;
esac
EOF
chmod +x "$stack_home/stubs/go"
cat >"$stack_source/bootstrap/scripts/install-uv-tools.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
source "${BASH_SOURCE[0]%/*}/common.sh"
source "${BASH_SOURCE[0]%/*}/stack-selection.sh"
source "${BASH_SOURCE[0]%/*}/uv-tools.sh"
[[ $# == 2 ]]
requirements="$(read_uv_tool_requirements "$1" "$2")"
printf 'uv tools\nuv stacks=<%s>\n' "$2" >>"$STACK_CALLS"
while IFS= read -r spec; do
  printf 'uv requirement %s\n' "$spec" >>"$STACK_CALLS"
  printf '%s\n' "$spec" >"$HOME/uv-bin/$(uv_tool_binary_name "$spec")"
done <<<"$requirements"
EOF
cat >"$stack_source/bootstrap/scripts/check.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
[[ $# == 3 && -f "$1" && ( "$3" == false || "$3" == true ) ]]
printf 'checker\ncheck stacks=<%s>\ncheck desktop=%s\n' "$2" "$3" >>"$STACK_CALLS"
EOF
while IFS= read -r stack_command; do
  ln -s "$completion_stub_bin/completion-generator" "$stack_home/.local/bin/$stack_command"
done <<<"$(awk -F '\t' '{ print $1 }' <<<"$stack_completion_rows")"

apply_stack_fixture() {
  local go_enabled="$1"
  local node_enabled="${2:-true}" python_tools_enabled="${3:-false}"
  local override_stacks="${4:-}" agents_enabled="${5:-false}"
  local downloads_before="" apply_status=0
  {
    printf '[data]\ndesktopBaseline = %s\n' "${6:-false}"
    full_stacks="$stack_fixture_names" stack_fixture_data toml false "go=$go_enabled" "node=$node_enabled" \
      "python-tools=$python_tools_enabled" "agents=$agents_enabled"
  } >"$stack_config"
  if [[ "$agents_enabled" == false ]]; then
    downloads_before="$(grep -Fxc 'agent download' "$stack_calls" || true)"
  fi
  env -i HOME="$stack_home" PATH="$stack_home/stubs:/usr/bin:/bin" NO_COLOR=1 STACK_CALLS="$stack_calls" \
    STACK_GO_BIN_DIR="$stack_go_bin_dir" XDG_DATA_HOME="$stack_home/.local/share" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
    "$stack_chezmoi" --config="$stack_config" --source="$stack_source" --destination="$stack_home" \
    --persistent-state="$stack_home.boltdb" --override-data "{\"chezmoi\":$supported_linux_chezmoi_data$override_stacks}" apply || apply_status=$?
  if [[ "$agents_enabled" == false && "$(grep -Fxc 'agent download' "$stack_calls" || true)" != "$downloads_before" ]]; then
    fail_test 'An agents-off apply attempted an agent download'
  fi
  return "$apply_status"
}

assert_unchanged_tool_calls() {
  local context="$1"
  local selection=""
  selection="$(sed -n 's/^check stacks=<\(.*\)>$/\1/p' "$stack_calls.before" | tail -n 1)"
  printf 'checker\ncheck stacks=<%s>\ncheck desktop=%s\n' "$selection" "${2:-false}" >>"$stack_calls.before"
  cmp -s "$stack_calls.before" "$stack_calls" || fail_test "$context must run hook 60 without syncing tools"
}

# The expected calls are fixed to the fixture rows above. Keep them
# independent of the reader the stub installer uses.
core_uv_specs='pre-commit==3.4.5'
all_uv_specs=$'ruff==1.2.3\nbasedpyright==2.3.4\npre-commit==3.4.5'
assert_uv_sync() {
  local specs="$1" call_start="$2" spec=""
  tail -n "+$((call_start + 1))" "$stack_calls" | sed -n 's/^uv requirement //p' >"$stack_calls.uv"
  [[ "$(<"$stack_calls.uv")" == "$specs" ]] || fail_test 'Apply synced the wrong uv requirements'
  while IFS= read -r spec; do
    assert_file_contains "$stack_home/uv-bin/$(uv_tool_binary_name "$spec")" "$spec"
  done <<<"$specs"
}
assert_python_completions() {
  local state="$1" context="$2" completion_path=""
  while IFS= read -r completion_path; do
    if [[ "$state" == present ]]; then
      [[ -s "$completion_path" ]] || fail_test "$context missed completion $completion_path"
    else
      [[ ! -e "$completion_path" ]] || fail_test "$context kept completion $completion_path"
    fi
  done <<<"$python_completion_paths"
}
apply_stack_fixture false >"$tmp_dir/stack-clean-off.log" 2>&1
[[ ! -e "$stack_go_bin_dir" && ! -e "$stack_home/go.env.calls" ]] \
  || fail_test 'Go-off apply queried Go or created its bin directory'
assert_uv_sync "$core_uv_specs" 0
for optional_uv_tool in ruff basedpyright; do
  [[ ! -e "$stack_home/uv-bin/$optional_uv_tool" ]] || fail_test "Clean Python-tools-off apply installed $optional_uv_tool"
done
assert_python_completions absent 'Clean Python-tools-off apply'
assert_file_not_contains "$stack_calls" 'go tools'
apply_stack_fixture true >"$tmp_dir/stack-on.log" 2>&1
[[ "$(grep -Fxc 'env GOBIN' "$stack_home/go.env.calls")" == 2 && ! -e "$stack_home/go/bin" ]] \
  || fail_test 'Go-on apply must query Go once in the installer and once in hook 55'
printf '# user\n' >"$stack_completion_dir/_stack-neighbor"
apply_stack_fixture false >"$tmp_dir/stack-off.log" 2>&1
assert_file_contains "$stack_go_bin_dir/fixture-tool" 'retained binary'
assert_file_contains "$stack_completion_dir/_stack-neighbor" '# user'
while IFS=$'\t' read -r stack_command stack_owner; do
  if [[ "$stack_owner" == go ]]; then
    [[ ! -e "$stack_completion_dir/_$stack_command" ]] || fail_test "Go-off apply kept completion for $stack_command"
  elif [[ -z "$stack_owner" ]]; then
    [[ -s "$stack_completion_dir/_$stack_command" ]] || fail_test "Go-off apply lost core completion for $stack_command"
  fi
done <<<"$stack_completion_rows"
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture false >"$tmp_dir/stack-off-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged Go-off apply'
# Only Go-enabled renders depend on the Go helpers.
render_unix_hook_50() {
  local stacks
  stacks="$(full_stacks="$stack_fixture_names" stack_fixture_data json false "go=$1")"
  "$stack_chezmoi" --source="$stack_source" --config="$stack_config" \
    --override-data "{\"chezmoi\":$supported_linux_chezmoi_data,\"stacks\":$stacks}" \
    execute-template --file "$stack_source/.chezmoiscripts/run_onchange_after_50-sync-ecosystem-tools.sh.tmpl"
}
for go_enabled in false true; do
  render_unix_hook_50 "$go_enabled" >"$tmp_dir/go-helper-$go_enabled.before"
done
printf '\n# Go-only helper change\n' >>"$stack_source/bootstrap/scripts/go-tools.sh"
for go_enabled in false true; do
  render_unix_hook_50 "$go_enabled" >"$tmp_dir/go-helper-$go_enabled.after"
done
cmp -s "$tmp_dir/go-helper-false.before" "$tmp_dir/go-helper-false.after" \
  || fail_test 'A Go helper edit changed hook 50 with Go off'
if cmp -s "$tmp_dir/go-helper-true.before" "$tmp_dir/go-helper-true.after"; then
  fail_test 'A Go helper edit did not change hook 50 with Go on'
fi

# A change to the disabled stack's version, manifest and installer has no effect
# on the rendered inputs of any hook.
sed 's/^go = .*/go = "fixture-updated-pin"/' "$stack_source/dot_config/mise/config.toml.tmpl" >"$tmp_dir/stack-updated-mise"
mv "$tmp_dir/stack-updated-mise" "$stack_source/dot_config/mise/config.toml.tmpl"
printf '\n# Go-only manifest change\n' >>"$stack_source/bootstrap/manifests/ecosystem/go-tools.txt"
printf '\n# Go-only installer change\n' >>"$stack_source/bootstrap/scripts/install-go-tools.sh"
apply_stack_fixture false >"$tmp_dir/stack-off-updated-go.log" 2>&1
assert_unchanged_tool_calls 'Go-only source updates with Go off'
apply_stack_fixture true >"$tmp_dir/stack-on-again.log" 2>&1
[[ "$(grep -Fxc 'go tools' "$stack_calls")" == 2 && "$(grep -Fxc 'uv tools' "$stack_calls")" == 4
  && "$(grep -Fxc 'mise install' "$stack_calls")" == 4 ]] \
  || fail_test "Unexpected hook calls after Go stack transitions: $(cat "$stack_calls")"
while IFS=$'\t' read -r stack_command stack_owner; do
  [[ "$stack_owner" != go || -s "$stack_completion_dir/_$stack_command" ]] \
    || fail_test "Go-on apply did not restore completion for $stack_command"
done <<<"$stack_completion_rows"
smoke_phase "Testing Python tools and Node stack transitions..."
mise_calls="$(grep -Fxc 'mise install' "$stack_calls")"
call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true true >"$tmp_dir/stack-python-on.log" 2>&1
assert_uv_sync "$all_uv_specs" "$call_start"
assert_python_completions present 'Enabling Python tools'

call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off.log" 2>&1
assert_uv_sync "$core_uv_specs" "$call_start"
assert_python_completions absent 'Disabling Python tools'
for optional_uv_tool in ruff basedpyright; do
  assert_file_contains "$stack_home/uv-bin/$optional_uv_tool" "$optional_uv_tool"
done
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged Python-tools-off apply'

render_windows_stack_hook() {
  "$stack_chezmoi" --source="$stack_source" --config="$stack_config" \
    --override-data '{"chezmoi":{"os":"windows"}}' execute-template \
    --file "$stack_source/.chezmoiscripts/$1.ps1.tmpl"
}
render_windows_stack_hook run_onchange_after_50-sync-ecosystem-tools >"$tmp_dir/windows-hook-50.before"
cp "$stack_uv_manifest" "$stack_uv_manifest.saved"
sed 's/^ruff==[^[:space:]]*/ruff==9999.0/' "$stack_uv_manifest.saved" >"$stack_uv_manifest"
# A fixed mtime proves the enabled completion files were not rewritten.
find "$stack_completion_dir" -type f -exec touch -t 200001010000 {} +
touch -t 200001010000 "$tmp_dir/completion-marker"
apply_stack_fixture true true false >"$tmp_dir/stack-python-off-pin.log" 2>&1
assert_unchanged_tool_calls 'Disabled uv pin bump'
render_windows_stack_hook run_onchange_after_50-sync-ecosystem-tools >"$tmp_dir/windows-hook-50.after"
cmp -s "$tmp_dir/windows-hook-50.before" "$tmp_dir/windows-hook-50.after" \
  || fail_test 'Disabled uv pin bump changed Windows hook 50'
assert_find_empty 'Disabled uv pin bump rewrote completion files' \
  "$stack_completion_dir" -type f -newer "$tmp_dir/completion-marker" -print
mv "$stack_uv_manifest.saved" "$stack_uv_manifest"

for malformed_manifest in "$stack_uv_manifest" "$stack_shell_manifest"; do
  cp "$malformed_manifest" "$malformed_manifest.saved"
  printf 'fixture\tpython-tools\textra\n' >>"$malformed_manifest"
  case "$malformed_manifest" in
    "$stack_uv_manifest") windows_hook=run_onchange_after_50-sync-ecosystem-tools ;;
    "$stack_shell_manifest") windows_hook=run_after_55-install-shell-completions ;;
  esac
  expect_failure "$tmp_dir/stack-malformed.err" apply_stack_fixture true true false
  assert_file_contains "$tmp_dir/stack-malformed.err" "${malformed_manifest##*/}"
  assert_file_contains "$tmp_dir/stack-malformed.err" 'TAB-separated stack'
  cmp -s "$stack_calls.before" "$stack_calls" || fail_test 'Malformed disabled row reached a hook'
  expect_failure "$tmp_dir/stack-windows-malformed.err" render_windows_stack_hook "$windows_hook"
  assert_file_contains "$tmp_dir/stack-windows-malformed.err" "${malformed_manifest##*/}"
  mv "$malformed_manifest.saved" "$malformed_manifest"
done

call_start="$(wc -l <"$stack_calls")"
apply_stack_fixture true true true >"$tmp_dir/stack-python-reenabled.log" 2>&1
assert_uv_sync "$all_uv_specs" "$call_start"
assert_python_completions present 'Re-enabling Python tools'
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$mise_calls" ]] || fail_test 'Python tools toggle reran hook 40'
assert_file_contains "$stack_completion_dir/_stack-neighbor" '# user'

# Hold Go and Python tools fixed while changing only Node.
apply_stack_fixture true false true >"$tmp_dir/stack-node-off.log" 2>&1
assert_file_not_contains "$stack_home/.config/mise/config.toml" 'node = '
assert_file_contains "$stack_home/.config/mise/config.toml" 'python = '
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$((mise_calls + 1))" ]] || fail_test 'Node toggle did not rerun hook 40'
assert_file_not_contains "$tmp_dir/stack-node-off.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/stack-node-off.log" 'Installing shell completions...'
assert_file_contains "$stack_calls" 'uv stacks=<python-tools>'
apply_stack_fixture true true true >"$tmp_dir/stack-node-on.log" 2>&1
assert_file_contains "$stack_home/.config/mise/config.toml" 'node = '

# Exercise differing apply and saved values, including an explicit empty set.
call_start="$(wc -l <"$stack_calls")"
disabled_stacks_json="$(full_stacks="$stack_fixture_names" stack_fixture_data json false)" || exit 1
apply_stack_fixture true true true ",\"stacks\":$disabled_stacks_json" \
  >"$tmp_dir/stack-override-all-off.log" 2>&1
assert_uv_sync "$core_uv_specs" "$call_start"
if ! grep -Fxq 'uv stacks=<>' "$stack_calls" || ! grep -Fxq 'check stacks=<>' "$stack_calls"; then
  fail_test 'Installer and checker disagreed on the explicit all-off override'
fi
assert_python_completions absent 'All-off override'

smoke_phase "Testing agent stack transitions and hook hashes..."
for rc in bashrc bash_profile profile zshrc zprofile; do
  printf '# managed fixture\nalias agy=fixture\n' >"$stack_source/dot_$rc"
  cp "$stack_source/dot_$rc" "$stack_home/.$rc"
done
apply_stack_fixture true true true >"$tmp_dir/agents-off.log" 2>&1
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-off.ps1"
[[ ! -s "$tmp_dir/agents-windows-off.ps1" ]] || fail_test 'Agent-off Windows hook must render empty'
[[ ! -e "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-off apply installed agy'
[[ ! -e "$stack_completion_dir/_codex" ]] || fail_test 'Agent-off apply installed the Codex completion'
find "$stack_completion_dir" -type f | sort >"$tmp_dir/agents-completions-before"
mise_calls="$(grep -Fxc 'mise install' "$stack_calls")"
apply_stack_fixture true true true '' true >"$tmp_dir/agents-on.log" 2>&1
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-on.ps1"
assert_file_contains "$tmp_dir/agents-windows-on.ps1" 'Install-AgentCli'
assert_file_contains "$tmp_dir/agents-windows-on.ps1" '# agent-clis.txt:'
assert_file_contains "$tmp_dir/agents-on.log" 'Installing agent CLIs...'
assert_file_not_contains "$tmp_dir/agents-on.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/agents-on.log" 'Installing shell completions...'
assert_file_not_contains "$tmp_dir/agents-on.log" 'herdr-core --skill'
assert_file_contains "$stack_completion_dir/_codex" '#compdef codex'
[[ -x "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-on apply did not install agy'
for rc in bashrc bash_profile profile zshrc zprofile; do
  cmp -s "$stack_source/dot_$rc" "$stack_home/.$rc" || fail_test "agy changed .$rc during its first apply"
done
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged agent-on apply'
assert_file_not_contains "$tmp_dir/agents-on-unchanged.log" 'Installing agent CLIs...'
printf '%s\n' $'herdr-core\thttps://installer.invalid/herdr\thttps://installer.invalid/windows\tdesktop' >>"$stack_agent_manifest"
cat >"$stack_home/.local/bin/herdr-core" <<'EOF'
#!/bin/sh
[ "$1" = --version ]
EOF
chmod +x "$stack_home/.local/bin/herdr-core"
for selection in true true false; do
  cp "$stack_calls" "$stack_calls.before"
  apply_stack_fixture true true true '' true "$selection" >"$tmp_dir/agent-desktop.log" 2>&1
  [[ "$(tail -n 1 "$stack_calls")" == "check desktop=$selection" && -x "$stack_home/.local/bin/fixture-ui" ]] \
    || fail_test "Desktop transition to $selection lost the GUI or checker choice"
  if [[ "$selection" == true ]]; then
    assert_file_contains "$tmp_dir/agent-desktop.log" 'herdr-core --skill'
  else
    assert_file_not_contains "$tmp_dir/agent-desktop.log" 'herdr-core --skill'
  fi
  if [[ "$(tail -n 1 "$stack_calls.before")" == "check desktop=$selection" ]]; then
    assert_unchanged_tool_calls 'Unchanged desktop choice' "$selection"
    assert_file_not_contains "$tmp_dir/agent-desktop.log" 'Installing agent CLIs...'
  else
    assert_file_contains "$tmp_dir/agent-desktop.log" 'Installing agent CLIs...'
  fi
done
[[ "$(grep -Fxc 'desktop agent download' "$stack_calls")" == 1 ]] || fail_test 'Expected one GUI download'
for agent_input in "$stack_agent_manifest" "$stack_source/bootstrap/scripts/install-agent-clis.sh"; do
  printf '\n# Agent-only edit\n' >>"$agent_input"
  cp "$stack_calls" "$stack_calls.before"
  apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-edit.log" 2>&1
  assert_file_contains "$tmp_dir/agents-on-edit.log" 'Agent CLI agy: skipped installer'
  assert_file_contains "$tmp_dir/agents-on-edit.log" 'Installing shell completions...'
  assert_unchanged_tool_calls "Agent-only edit to ${agent_input##*/}"
done
for tool_manifest in "$stack_source/bootstrap/manifests/ecosystem/go-tools.txt" "$stack_uv_manifest"; do
  case "$tool_manifest" in
    */go-tools.txt) printf '\n# Go-only edit\n' >>"$tool_manifest" ;;
    *) printf '\nfixture-package==1.2.3\n' >>"$tool_manifest" ;;
  esac
  apply_stack_fixture true true true '' true >"$tmp_dir/agents-on-ecosystem-edit.log" 2>&1
  assert_file_contains "$tmp_dir/agents-on-ecosystem-edit.log" 'Syncing ecosystem tools...'
  assert_file_not_contains "$tmp_dir/agents-on-ecosystem-edit.log" 'Installing agent CLIs...'
done
apply_stack_fixture true true true >"$tmp_dir/agents-off-again.log" 2>&1
assert_file_not_contains "$tmp_dir/agents-off-again.log" 'Installing agent CLIs...'
assert_file_not_contains "$tmp_dir/agents-off-again.log" 'Syncing ecosystem tools...'
assert_file_contains "$tmp_dir/agents-off-again.log" 'Installing shell completions...'
[[ -x "$stack_home/.local/bin/agy" ]] || fail_test 'Agent-off apply removed the installed agent'
[[ ! -e "$stack_completion_dir/_codex" ]] || fail_test 'Disabling agents left the owned Codex completion'
[[ -x "$stack_home/.local/bin/codex" ]] || fail_test 'Disabling agents removed the Codex launcher fixture'
assert_file_not_contains "$tmp_dir/agents-off-again.log" 'herdr-core --skill'
apply_stack_fixture true true true '' true >"$tmp_dir/agents-reenabled.log" 2>&1
assert_file_not_contains "$tmp_dir/agents-reenabled.log" 'Installing agent CLIs...'
assert_file_contains "$stack_completion_dir/_codex" '#compdef codex'
apply_stack_fixture true true true >"$tmp_dir/agents-off-for-edit.log" 2>&1
cp "$stack_calls" "$stack_calls.before"
printf '\n# manifest only, stack off\n' >>"$stack_agent_manifest"
render_windows_stack_hook run_onchange_after_51-install-agent-clis >"$tmp_dir/agents-windows-off-edited.ps1"
cmp -s "$tmp_dir/agents-windows-off.ps1" "$tmp_dir/agents-windows-off-edited.ps1" \
  || fail_test 'Agent manifest edit changed Windows hook 51 with the stack off'
apply_stack_fixture true true true >"$tmp_dir/agents-off-manifest.log" 2>&1
assert_unchanged_tool_calls 'Agent manifest edit with the stack off'
[[ "$(grep -Fxc 'agent download' "$stack_calls")" == 1 ]] || fail_test 'Agent installer did not run exactly once'
[[ "$(grep -Fxc 'mise install' "$stack_calls")" == "$mise_calls" ]] || fail_test 'Agent toggle reran hook 40'
find "$stack_completion_dir" -type f | sort >"$tmp_dir/agents-completions-after"
cmp -s "$tmp_dir/agents-completions-before" "$tmp_dir/agents-completions-after" || fail_test 'Agent on/off round trip changed the agents-off targets'

smoke_phase "Testing completion refresh after a generator upgrade..."
stack_native_command="$(awk -F '\t' 'NF == 1 && $1 != "bat" && $1 != "mise" { print $1; exit }' <<<"$stack_completion_rows")"
[[ -n "$stack_native_command" ]] || fail_test 'Completion upgrade fixture needs a core generator'
stack_generated_completion="$stack_completion_dir/_$stack_native_command"
assert_file_contains "$tmp_dir/stack-clean-off.log" "Installed shell completion: $stack_generated_completion"
stack_generator="$stack_home/.local/bin/$stack_native_command"
mv "$stack_generator" "$stack_generator.before"
cat >"$stack_generator" <<'EOF'
#!/bin/bash
printf '#compdef %s\n# upgraded generator\n' "${0##*/}"
EOF
chmod +x "$stack_generator"
assert_file_not_contains "$stack_generated_completion" '# upgraded generator'
apply_stack_fixture true true true >"$tmp_dir/stack-completion-upgrade.log" 2>&1
assert_file_contains "$stack_generated_completion" '# upgraded generator'
assert_file_contains "$tmp_dir/stack-completion-upgrade.log" "Updated shell completion: $stack_generated_completion"

touch -t 200001010000 "$stack_generated_completion"
touch -r "$stack_generated_completion" "$tmp_dir/completion-marker"
stack_completion_inode="$(ls -id "$stack_generated_completion")"
apply_stack_fixture true true true >"$tmp_dir/stack-completion-unchanged.log" 2>&1
assert_file_contains "$tmp_dir/stack-completion-unchanged.log" \
  "$stack_native_command shell completion up to date: $stack_generated_completion"
[[ "$(ls -id "$stack_generated_completion")" == "$stack_completion_inode"
  && ! "$stack_generated_completion" -nt "$tmp_dir/completion-marker"
  && ! "$stack_generated_completion" -ot "$tmp_dir/completion-marker" ]] \
  || fail_test 'An unchanged apply rewrote the generated completion'
mv -f "$stack_generator.before" "$stack_generator"

smoke_phase "Testing completion reconciliation after a system inventory change..."
stack_native_target="$completion_system_fixture/usr/share/zsh/vendor-completions/_$stack_native_command"
[[ -s "$stack_generated_completion" && ! -e "$stack_native_target" ]] \
  || fail_test 'Native replacement fixture needs an existing generated completion'
cp "$repo_root/.chezmoiscripts/run_onchange_after_20-install-system-packages.sh.tmpl" "$stack_source/.chezmoiscripts/"
cat >"$stack_source/bootstrap/scripts/install-apt-packages.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
if grep -Fxq fixture-native-completion "$1"; then
  printf '# native completion\n' >"$OH_MY_DEVENV_SMOKE_COMPLETION_ROOT/usr/share/zsh/vendor-completions/_$(cat "$HOME/native-command")"
fi
EOF
printf '%s\n' "$stack_native_command" >"$stack_home/native-command"
cat >>"$stack_source/bootstrap/scripts/check.sh" <<'EOF'
bootstrap_dir="${BASH_SOURCE[0]%/*}/.."
source "$bootstrap_dir/scripts/common.sh"
source "$bootstrap_dir/scripts/go-tools.sh"
setup_go_tool_path
bash "$bootstrap_dir/scripts/install-shell-completions.sh" check linux \
  "$bootstrap_dir/manifests/shell/completions.txt" "$2"
EOF
apply_stack_fixture true true true >"$tmp_dir/stack-before-native.log" 2>&1
printf '\nfixture-native-completion\n' >>"$stack_source/bootstrap/manifests/system/apt-packages.txt"
if ! apply_stack_fixture true true true >"$tmp_dir/stack-native.log" 2>&1; then
  fail_test "System inventory change did not reconcile before hook 60: $(cat "$tmp_dir/stack-native.log")"
fi
[[ -s "$stack_native_target" && ! -e "$stack_generated_completion" ]] \
  || fail_test 'System inventory change left the generated completion in place'
cp "$stack_calls" "$stack_calls.before"
apply_stack_fixture true true true >"$tmp_dir/stack-native-unchanged.log" 2>&1
assert_unchanged_tool_calls 'Unchanged apply after the native replacement'
assert_file_contains "$tmp_dir/stack-native-unchanged.log" 'Installing shell completions...'
rm "$stack_native_target"

smoke_phase "Checking completion ownership and generator adapters..."

# Use known generators with synthetic owners to exercise Darwin stack transitions.
selection_manifest="$tmp_dir/completions.selection.txt"
printf 'uv\tgo\nruff\tpython-tools\n' >"$selection_manifest"
for selection_command in uv ruff; do
  if [[ ! -e "$completion_stub_bin/$selection_command" ]]; then
    ln -s completion-generator "$completion_stub_bin/$selection_command"
  fi
done
selection_data="$tmp_dir/completion-selection"
selection_errors="$tmp_dir/completion-selection.err"
missing_generator_bin="$tmp_dir/missing-generator-bin"
mkdir -p "$missing_generator_bin"
for fixture_command in bash dirname tr; do
  ln -s "$(command -v "$fixture_command")" "$missing_generator_bin/$fixture_command"
done
PATH="$missing_generator_bin" XDG_DATA_HOME="$selection_data" HOMEBREW_PREFIX="$completion_brew_prefix" \
  expect_failure "$selection_errors" bash "$completion_installer" install darwin "$selection_manifest" go
assert_file_contains "$selection_errors" 'completion generator is not on PATH: uv'
selection_listing="$(run_completion_installer "$selection_data" list darwin "$selection_manifest")"
[[ -z "$selection_listing" ]] \
  || fail_test 'Darwin listed a completion with its generator missing'
FAIL_COMPLETION_FOR=uv expect_failure "$selection_errors" \
  run_completion_installer "$selection_data" install darwin "$selection_manifest" go
assert_file_contains "$selection_errors" 'uv zsh completion generation failed'
selection_listing="$(run_completion_installer "$selection_data" list darwin "$selection_manifest")"
[[ -z "$selection_listing" ]] \
  || fail_test 'Darwin listed a completion after its generator failed'

for completion_selection in go python-tools "go python-tools" ""; do
  run_completion_installer "$selection_data" install darwin "$selection_manifest" "$completion_selection"
  run_completion_installer "$selection_data" check darwin "$selection_manifest" "$completion_selection"
  selection_listing="$(run_completion_installer "$selection_data" list darwin "$selection_manifest")"
  while IFS=$'\t' read -r stack_command stack_owner; do
    selection_file="$selection_data/zsh/site-functions/_$stack_command"
    if [[ " $completion_selection " == *" $stack_owner "* ]]; then
      assert_file_contains "$selection_file" "#compdef $stack_command"
      grep -Fxq "$selection_file" <<<"$selection_listing" \
        || fail_test "Generated completion not listed for $stack_command with '$completion_selection'"
    else
      [[ ! -e "$selection_file" ]] || fail_test "Unexpected completion for $stack_command with '$completion_selection'"
    fi
  done <"$selection_manifest"
done

# `list` reports existing owned assets, not hypothetical manifest targets.
completion_list_data="$tmp_dir/completion-list-data"
for completion_platform in linux darwin; do
  completion_listing="$(run_completion_installer "$completion_list_data" \
    list "$completion_platform" "$completion_manifest")"
  if [[ -n "$completion_listing" ]]; then
    fail_test "completion list must be empty before installation: $completion_listing"
  fi
done

# Exercise both platforms with package paths isolated from the host.
run_completion_installer "$completion_linux_data" install linux "$completion_manifest"
run_completion_installer "$completion_linux_data" check linux "$completion_manifest"
linux_completion_listing="$(run_completion_installer "$completion_linux_data" list linux "$completion_manifest")"
while IFS= read -r completion_target; do
  [[ -s "$completion_target" ]] || fail_test "missing Linux completion asset: $completion_target"
done <<<"$linux_completion_listing"
if grep -Fxq bat <<<"$production_completion_commands"; then
  assert_file_contains "$completion_linux_data/bash-completion/completions/bat.bash" "complete -F _bat bat"
  assert_file_contains "$completion_linux_data/zsh/site-functions/_bat" "#compdef bat"
  assert_file_contains "$completion_linux_data/zsh/site-functions/_bat" 'autoload -Uz _batcat'
  bash -c 'source "$1"; complete -p bat' _ "$completion_linux_data/bash-completion/completions/bat.bash" >/dev/null
fi

check_darwin_inventory() {
  local manifest="$1" data_home="$2"
  local command_name owner rows expected listing installed=""

  rows="$(manifest_entries "$manifest")"
  expected="$(while read -r command_name owner; do
    [[ -n "$command_name" ]] || continue
    [[ -z "$owner" || " $full_stacks " == *" $owner "* ]] || continue
    [[ ! -f "$completion_brew_prefix/share/zsh/site-functions/_$command_name" ]] || continue
    printf '%s/zsh/site-functions/_%s\n' "$data_home" "$command_name"
  done <<<"$rows" | sort)"
  if [[ -n "$expected" ]]; then
    expect_failure "$tmp_dir/darwin-missing-assets.err" run_completion_installer "$data_home" check darwin "$manifest"
  fi

  run_completion_installer "$data_home" install darwin "$manifest"
  run_completion_installer "$data_home" check darwin "$manifest"
  listing="$(run_completion_installer "$data_home" list darwin "$manifest" | sort)"
  if [[ -d "$data_home" ]]; then
    installed="$(find "$data_home" ! -type d -print | sort)"
  fi
  [[ "$installed" == "$expected" ]] \
    || fail_test "Darwin files differ from the selected non-native targets in $manifest"$'\n'"Expected: $expected"$'\n'"Found: $installed"
  [[ "$listing" == "$expected" ]] \
    || fail_test "Darwin listing differs from the selected non-native targets in $manifest"$'\n'"Expected: $expected"$'\n'"Found: $listing"
}

check_darwin_inventory "$completion_manifest" "$completion_macos_data"
native_only_manifest="$tmp_dir/completions.native-only.txt"
printf 'bat\n' >"$native_only_manifest"
check_darwin_inventory "$native_only_manifest" "$tmp_dir/completion-native-only-data"

# A synthetic manifest exercises native detection, adapters, and failure
# handling independently of the commands the baseline currently selects.
synthetic_completion_manifest="$tmp_dir/completions.synthetic.txt"
synthetic_completion_data="$tmp_dir/completion-synthetic-data"

# Each writer must preserve a local file at a generated target.
completion_conflict_manifest="$tmp_dir/completions.conflict.txt"
completion_conflict_data="$tmp_dir/completion-conflict"
expect_completion_refusal() {
  local target="$1"
  local error_file="$tmp_dir/completion-conflict.err"
  expect_failure "$error_file" run_completion_installer "$completion_conflict_data" install linux "$completion_conflict_manifest"
  assert_file_contains "$error_file" "Refusing to overwrite unowned shell completion: $target"
}
mkdir -p "$completion_conflict_data/zsh/site-functions"
for completion_conflict_command in uv bat; do
  if [[ "$completion_conflict_command" == uv && ! -e "$completion_stub_bin/uv" ]]; then
    ln -s completion-generator "$completion_stub_bin/uv"
  fi
  printf '%s\n' "$completion_conflict_command" >"$completion_conflict_manifest"
  completion_conflict_target="$completion_conflict_data/zsh/site-functions/_$completion_conflict_command"
  printf '# local completion\n' >"$completion_conflict_target"
  expect_completion_refusal "$completion_conflict_target"
  [[ "$(<"$completion_conflict_target")" == '# local completion' ]] \
    || fail_test "Install changed an unowned completion: $completion_conflict_target"
done

cat >"$synthetic_completion_manifest" <<'EOF'
# command
uv
ruff
chezmoi
EOF
# Stub the synthetic commands from that manifest's own rows so this fixture
# stays independent of what the production manifest currently selects.
while IFS= read -r completion_command; do
  if [[ ! -e "$completion_stub_bin/$completion_command" ]]; then
    ln -s completion-generator "$completion_stub_bin/$completion_command"
  fi
done <<<"$(manifest_entries "$synthetic_completion_manifest" | awk '{ print $1 }')"
run_completion_installer "$synthetic_completion_data" install darwin "$synthetic_completion_manifest"
printf 'uv\n' >"$completion_conflict_manifest"
completion_conflict_target="$completion_conflict_data/zsh/site-functions/_uv"
completion_marked_target="$synthetic_completion_data/zsh/site-functions/_uv"
cp "$completion_marked_target" "$tmp_dir/completion-marked.original"
expect_invalid_completion_check() {
  local error_file="$tmp_dir/completion-check.err"
  expect_failure "$error_file" run_completion_installer "$completion_conflict_data" check darwin "$completion_conflict_manifest"
  assert_file_contains "$error_file" "$completion_conflict_target"
  assert_file_contains "$error_file" 'Move it aside'
}
expect_invalid_completion_check
for completion_header in '# personal comment' '#compdefSuffix' '#COMPDEF uv'; do
  {
    printf '%s\n' "$completion_header"
    tail -n +2 "$completion_marked_target"
  } >"$completion_conflict_target"
  cp "$completion_conflict_target" "$tmp_dir/completion-personal"
  expect_invalid_completion_check
  expect_completion_refusal "$completion_conflict_target"
  personal_listing="$(HOMEBREW_PREFIX="$completion_brew_prefix" XDG_DATA_HOME="$completion_conflict_data" \
    "$BASH" -O nocasematch "$completion_installer" list darwin "$completion_conflict_manifest")"
  [[ -z "$personal_listing" ]] || fail_test "uninstall listed a personal completion with $completion_header"
  run_completion_installer "$completion_conflict_data" install darwin "$native_only_manifest" >/dev/null
  cmp "$tmp_dir/completion-personal" "$completion_conflict_target"
done
sed -n '2p' "$completion_marked_target" >"$completion_conflict_target"
expect_invalid_completion_check
head -n 2 "$completion_marked_target" >"$completion_conflict_target"
expect_invalid_completion_check
for completion_link_destination in "$completion_marked_target" "$tmp_dir/missing-completion"; do
  rm "$completion_conflict_target"
  ln -s "$completion_link_destination" "$completion_conflict_target"
  expect_invalid_completion_check
  expect_completion_refusal "$completion_conflict_target"
  [[ -L "$completion_conflict_target" && "$(readlink "$completion_conflict_target")" == "$completion_link_destination" ]] \
    || fail_test "Install changed a symlink at a generated target: $completion_conflict_target"
done
cmp -s "$tmp_dir/completion-marked.original" "$completion_marked_target" \
  || fail_test "Refusing a symlink changed its marked destination"
[[ ! -e "$tmp_dir/missing-completion" ]] || fail_test "Refusing a dangling symlink created its destination"

synthetic_darwin_listing="$(run_completion_installer "$synthetic_completion_data" list darwin "$synthetic_completion_manifest")"
expected_darwin_listing="$synthetic_completion_data/zsh/site-functions/_uv
$synthetic_completion_data/zsh/site-functions/_ruff
$synthetic_completion_data/zsh/site-functions/_chezmoi"
if [[ "$synthetic_darwin_listing" != "$expected_darwin_listing" ]]; then
  fail_test "synthetic darwin completion inventory was: $synthetic_darwin_listing"
fi
run_completion_installer "$synthetic_completion_data" install linux "$synthetic_completion_manifest"
synthetic_linux_listing="$(run_completion_installer "$synthetic_completion_data" list linux "$synthetic_completion_manifest")"
expected_linux_listing="$synthetic_completion_data/zsh/site-functions/_uv
$synthetic_completion_data/bash-completion/completions/uv.bash
$synthetic_completion_data/zsh/site-functions/_ruff
$synthetic_completion_data/bash-completion/completions/ruff.bash
$synthetic_completion_data/zsh/site-functions/_chezmoi
$synthetic_completion_data/bash-completion/completions/chezmoi.bash"
if [[ "$synthetic_linux_listing" != "$expected_linux_listing" ]]; then
  fail_test "synthetic linux completion inventory was: $synthetic_linux_listing"
fi

run_completion_installer "$synthetic_completion_data" install linux "$synthetic_completion_manifest" \
  >"$tmp_dir/completion-unchanged.log"
assert_file_not_contains "$tmp_dir/completion-unchanged.log" 'removed obsolete shell completion:'
synthetic_installed_files="$(find "$synthetic_completion_data" ! -type d -print | sort)"
if [[ "$synthetic_installed_files" != "$(sort <<<"$expected_linux_listing")" ]]; then
  fail_test "unchanged install must leave exactly the expected completion targets; got: $synthetic_installed_files"
fi

run_completion_installer "$synthetic_completion_data" check linux "$synthetic_completion_manifest"
while IFS= read -r completion_target; do
  [[ -s "$completion_target" ]] || fail_test "missing synthetic completion asset: $completion_target"
done <<<"$synthetic_linux_listing"
synthetic_completion_mode="$(file_mode "$synthetic_completion_data/zsh/site-functions/_uv")"
if [[ "$synthetic_completion_mode" != 644 ]]; then
  fail_test "generated completion assets must be installed with mode 0644 (got $synthetic_completion_mode)"
fi
bash -c 'source "$1"; complete -p ruff' \
  _ "$synthetic_completion_data/bash-completion/completions/ruff.bash" >/dev/null
zsh -fc 'fpath=("$1" ${fpath:#/usr/share/zsh/vendor-completions}); autoload -Uz compinit; compinit -D -i; [[ "${_comps[uv]}" == _uv ]]' \
  _ "$synthetic_completion_data/zsh/site-functions"

# A failing generator must not replace the previous valid asset or leave
# temporary files behind.
printf '# preserved\n' >>"$synthetic_completion_data/zsh/site-functions/_uv"
cp "$synthetic_completion_data/zsh/site-functions/_uv" "$tmp_dir/completion-preserved"
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$synthetic_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$completion_installer" install darwin "$synthetic_completion_manifest" go >/dev/null 2>&1; then
  fail_test "completion installation must fail when a generator fails"
fi
if ! cmp -s "$tmp_dir/completion-preserved" "$synthetic_completion_data/zsh/site-functions/_uv"; then
  fail_test "failed completion generation replaced the previous valid asset"
fi
assert_find_empty "failed completion generation left temporary files behind" "$synthetic_completion_data" -name '*.tmp.*'

# A failure inside the marker step happens after the generated temp exists and
# a second marked temp was created; the installer's EXIT trap must remove both
# and leave the previous asset alone. `tail` is stubbed to fail only for this
# run because the marker step uses it to copy the body after `#compdef`. The
# stub fails only for the expected `tail -n +2 <file>` call and prints a unique
# marker, so the assertions below prove the run actually reached that step; any
# other invocation is reported distinctly.
completion_failing_tail_bin="$tmp_dir/completion-failing-tail-bin"
completion_marker_failure_log="$tmp_dir/completion-marker-failure.log"
mkdir -p "$completion_failing_tail_bin"
cat >"$completion_failing_tail_bin/tail" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# -eq 3 && "$1" == "-n" && "$2" == "+2" ]]; then
  printf 'smoke-marker-copy-failure\n' >&2
  exit 1
fi
printf 'unexpected tail invocation in marker-failure fixture: %s\n' "$*" >&2
exit 2
EOF
chmod +x "$completion_failing_tail_bin/tail"
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_failing_tail_bin:$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$synthetic_completion_data" \
  bash "$completion_installer" install darwin "$synthetic_completion_manifest" go >"$completion_marker_failure_log" 2>&1; then
  fail_test "completion installation must fail when the marker step fails"
fi
assert_file_not_contains "$completion_marker_failure_log" "unexpected tail invocation in marker-failure fixture"
assert_file_contains "$completion_marker_failure_log" "smoke-marker-copy-failure"
if ! cmp -s "$tmp_dir/completion-preserved" "$synthetic_completion_data/zsh/site-functions/_uv"; then
  fail_test "failed completion marker step replaced the previous valid asset"
fi
assert_find_empty "failed completion marker step left temporary files behind" "$synthetic_completion_data" -name '*.tmp.*'
run_completion_installer "$synthetic_completion_data" install darwin "$synthetic_completion_manifest"
assert_file_not_contains "$synthetic_completion_data/zsh/site-functions/_uv" '# preserved'

# Argument and manifest validation.
completion_errors="$tmp_dir/completion.err"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" install darwin
assert_file_contains "$completion_errors" "$plain_error_label install-shell-completions.sh"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  install plan9 "$synthetic_completion_manifest"
assert_file_contains "$completion_errors" "$plain_error_label install-shell-completions.sh"
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  list darwin "$tmp_dir/missing-completions.txt"
assert_file_contains "$completion_errors" "completion manifest not found"
invalid_completion_manifest="$tmp_dir/completions.invalid.txt"
invalid_completion_data="$tmp_dir/completions-invalid-data"
invalid_completion_target="$invalid_completion_data/zsh/site-functions/_stale"
mkdir -p "$(dirname "$invalid_completion_target")"
printf '# oh-my-devenv: generated by install-shell-completions.sh\n# preserved\n' >"$invalid_completion_target"
# Tab-only separators are blank, but a trailing tab on a command is an owner column.
printf 'uv\n \t \r\n' >"$invalid_completion_manifest"
run_completion_installer "$invalid_completion_data" list darwin "$invalid_completion_manifest" >/dev/null
cp "$stack_shell_manifest" "$stack_shell_manifest.saved"
cp "$invalid_completion_manifest" "$stack_shell_manifest"
completion_render='{{ includeTemplate "selected-manifest-rows" (dict "path" "bootstrap/manifests/shell/completions.txt" "enabled" "") }}'
[[ "$("$stack_chezmoi" --source="$stack_source" execute-template "$completion_render")" == uv ]] \
  || fail_test 'Template did not skip a whitespace-only completion row'
printf 'ruff\t\r\n' >"$stack_shell_manifest"
expect_failure "$completion_errors" "$stack_chezmoi" --source="$stack_source" execute-template "$completion_render"
assert_file_contains "$completion_errors" 'unknown stack'
mv "$stack_shell_manifest.saved" "$stack_shell_manifest"

while IFS='|' read -r invalid_rows expected_error; do
  printf 'ruff\n%b\n' "$invalid_rows" >"$invalid_completion_manifest"
  for invalid_completion_action in install check list; do
    expect_failure "$completion_errors" run_completion_installer "$invalid_completion_data" \
      "$invalid_completion_action" linux "$invalid_completion_manifest"
    assert_file_contains "$completion_errors" "$expected_error"
    assert_file_contains "$invalid_completion_target" '# preserved'
    invalid_completion_files="$(find "$invalid_completion_data" -type f)" \
      || fail_test "could not search with: find $invalid_completion_data -type f"
    [[ "$invalid_completion_files" == "$invalid_completion_target" ]] \
      || fail_test "invalid manifest changed completion files during $invalid_completion_action"
  done
done <<'EOF'
uv linux|invalid completion command name
uv\tunknown|unknown completion stack
uv\tgo\textra|must be "<command>"
uv\t|unknown completion stack
uv\tgo\nuv|duplicate completion command
/bin/uv|invalid completion command name
EOF
# A manifest command without a generator adapter lists fine but cannot install.
printf '%s\n' 'no-adapter' >"$invalid_completion_manifest"
ln -s completion-generator "$completion_stub_bin/no-adapter"
run_completion_installer "$synthetic_completion_data" list linux "$invalid_completion_manifest" >/dev/null
expect_failure "$completion_errors" run_completion_installer "$synthetic_completion_data" \
  install linux "$invalid_completion_manifest"
assert_file_contains "$completion_errors" "unsupported completion generator: no-adapter"

# Reconciliation: files this installer wrote for commands that later left the
# manifest or gained native replacements are pruned after every current entry installs,
# while unmarked files and symlinks in the same directories are left alone.
reconcile_completion_manifest="$tmp_dir/completions.reconcile.txt"
reconcile_completion_data="$tmp_dir/completion-reconcile-data"
reconcile_zsh_dir="$reconcile_completion_data/zsh/site-functions"
reconcile_bash_dir="$reconcile_completion_data/bash-completion/completions"
cat >"$reconcile_completion_manifest" <<'EOF'
uv
ruff
chezmoi
EOF
run_completion_installer "$reconcile_completion_data" install linux "$reconcile_completion_manifest"
if [[ "$(head -n 1 "$reconcile_zsh_dir/_uv")" != "#compdef uv" ]]; then
  fail_test "ownership marker must not displace the #compdef line of generated Zsh completions"
fi
# Unrelated neighbors: an unmarked user file per directory, and a symlink to an
# owned-looking file the installer must neither follow nor delete.
printf '#compdef custom\n' >"$reconcile_zsh_dir/_custom"
printf 'complete -W stub custom\n' >"$reconcile_bash_dir/custom.bash"
cp "$reconcile_zsh_dir/_ruff" "$tmp_dir/completion-linked-owned"
ln -s "$tmp_dir/completion-linked-owned" "$reconcile_zsh_dir/_linked"

# Native ruff assets appear, and chezmoi leaves the manifest entirely.
printf '# native ruff\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_ruff"
printf '# native ruff\n' >"$completion_system_fixture/usr/share/bash-completion/completions/ruff"
cat >"$reconcile_completion_manifest" <<'EOF'
uv
ruff
EOF
reconcile_current_targets="$reconcile_zsh_dir/_uv
$reconcile_bash_dir/uv.bash"
reconcile_obsolete_targets="$reconcile_zsh_dir/_ruff
$reconcile_bash_dir/ruff.bash
$reconcile_zsh_dir/_chezmoi
$reconcile_bash_dir/chezmoi.bash"
expect_failure "$completion_errors" run_completion_installer "$reconcile_completion_data" \
  check linux "$reconcile_completion_manifest"
while IFS= read -r completion_target; do
  completion_name="${completion_target##*/}"
  completion_name="${completion_name#_}"
  assert_file_contains "$completion_errors" "$plain_missing_label ${completion_name%.bash} stale: $completion_target"
done <<<"$reconcile_obsolete_targets"
reconcile_listing="$(run_completion_installer "$reconcile_completion_data" \
  list linux "$reconcile_completion_manifest" | sort)"
expected_reconcile_listing="$(printf '%s\n%s\n' "$reconcile_current_targets" "$reconcile_obsolete_targets" | sort)"
if [[ "$reconcile_listing" != "$expected_reconcile_listing" ]]; then
  fail_test "completion list must include obsolete owned files before reinstall; got: $reconcile_listing"
fi
# A failing current entry must leave the obsolete files for the next attempt.
if HOMEBREW_PREFIX="$completion_brew_prefix" OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$reconcile_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$completion_installer" install linux "$reconcile_completion_manifest" go >/dev/null 2>&1; then
  fail_test "completion installation must fail when a generator fails"
fi
while IFS= read -r completion_target; do
  [[ -f "$completion_target" ]] \
    || fail_test "failed completion install must not prune obsolete files: $completion_target"
done <<<"$reconcile_obsolete_targets"

run_completion_installer "$reconcile_completion_data" install linux "$reconcile_completion_manifest" >/dev/null
while IFS= read -r completion_target; do
  [[ ! -e "$completion_target" ]] \
    || fail_test "completion install must prune obsolete owned files: $completion_target"
done <<<"$reconcile_obsolete_targets"
for completion_target in "$reconcile_zsh_dir/_custom" "$reconcile_bash_dir/custom.bash"; do
  [[ -f "$completion_target" ]] \
    || fail_test "completion install must preserve unmarked files: $completion_target"
done
if [[ ! -L "$reconcile_zsh_dir/_linked" || ! -f "$tmp_dir/completion-linked-owned" ]]; then
  fail_test "completion install must neither remove nor follow symlinks in completion directories"
fi
run_completion_installer "$reconcile_completion_data" check linux "$reconcile_completion_manifest" >/dev/null
reconcile_listing="$(run_completion_installer "$reconcile_completion_data" \
  list linux "$reconcile_completion_manifest" | sort)"
if [[ "$reconcile_listing" != "$(sort <<<"$reconcile_current_targets")" ]]; then
  fail_test "completion list must converge on current targets after reconcile; got: $reconcile_listing"
fi

rm "$completion_system_fixture/usr/share/zsh/site-functions/_ruff" \
  "$completion_system_fixture/usr/share/bash-completion/completions/ruff"

# Native detection is per command and per shell. Start with owned files, then
# introduce native replacements so check/list/install prove stale reconciliation.
native_completion_data="$tmp_dir/completion-native-data"
run_completion_installer "$native_completion_data" install linux "$synthetic_completion_manifest"
printf '# native uv\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_uv"
printf '# native ruff\n' >"$completion_system_fixture/usr/share/zsh/vendor-completions/_ruff"
printf '# native chezmoi\n' >"$completion_system_fixture/usr/share/bash-completion/completions/chezmoi"
native_obsolete_targets="$native_completion_data/zsh/site-functions/_uv
$native_completion_data/zsh/site-functions/_ruff
$native_completion_data/bash-completion/completions/chezmoi.bash"
expect_failure "$completion_errors" run_completion_installer "$native_completion_data" check linux "$synthetic_completion_manifest"
native_listing="$(run_completion_installer "$native_completion_data" list linux "$synthetic_completion_manifest")"
while IFS= read -r completion_target; do
  completion_name="${completion_target##*/}"
  completion_name="${completion_name#_}"
  assert_file_contains "$completion_errors" "$plain_missing_label ${completion_name%.bash} stale: $completion_target"
  grep -Fxq "$completion_target" <<<"$native_listing" || fail_test "list omitted stale native replacement: $completion_target"
done <<<"$native_obsolete_targets"
# Native assets are skipped; the other shell still needs generated assets.
run_completion_installer "$native_completion_data" install linux "$synthetic_completion_manifest" >/dev/null
while IFS= read -r completion_target; do
  [[ ! -e "$completion_target" ]] || fail_test "native replacement was generated or not pruned: $completion_target"
done <<<"$native_obsolete_targets"
for completion_target in "$native_completion_data/bash-completion/completions/uv.bash" \
  "$native_completion_data/bash-completion/completions/ruff.bash" "$native_completion_data/zsh/site-functions/_chezmoi"; do
  [[ -s "$completion_target" ]] || fail_test "missing generation for shell without native asset: $completion_target"
done
run_completion_installer "$native_completion_data" check linux "$synthetic_completion_manifest" >/dev/null
rm "$completion_system_fixture/usr/share/zsh/site-functions/_uv" \
  "$completion_system_fixture/usr/share/zsh/vendor-completions/_ruff" \
  "$completion_system_fixture/usr/share/bash-completion/completions/chezmoi"

# Arch bat uses its native assets without copying or wrapping them.
printf 'bat\n' >"$tmp_dir/completions.bat.txt"
run_completion_installer "$native_completion_data" install linux "$tmp_dir/completions.bat.txt" >/dev/null
printf '# native bat\n' >"$completion_system_fixture/usr/share/zsh/site-functions/_bat"
printf '# native bat\n' >"$completion_system_fixture/usr/share/bash-completion/completions/bat"
run_completion_installer "$native_completion_data" install linux "$tmp_dir/completions.bat.txt" >/dev/null
[[ ! -e "$native_completion_data/zsh/site-functions/_bat" && ! -e "$native_completion_data/bash-completion/completions/bat.bash" ]] \
  || fail_test "native bat completions must not be copied or wrapped"
rm "$completion_system_fixture/usr/share/zsh/site-functions/_bat" \
  "$completion_system_fixture/usr/share/bash-completion/completions/bat"

# macOS resolves a custom Homebrew prefix through brew_command when the prefix
# is absent from the environment. A native replacement prunes only marked files.
mkdir -p "$completion_system_fixture/brew/share/zsh/site-functions"
printf 'uv\n' >"$tmp_dir/completions.native-macos.txt"
run_completion_installer "$native_completion_data" install darwin "$tmp_dir/completions.native-macos.txt" >/dev/null
printf '# native uv\n' >"$completion_system_fixture/brew/share/zsh/site-functions/_uv"
HOMEBREW_PREFIX='' OH_MY_DEVENV_SMOKE_COMPLETION_ROOT="$completion_system_fixture" \
  PATH="$completion_stub_bin:/usr/bin:/bin" XDG_DATA_HOME="$native_completion_data" FAIL_COMPLETION_FOR=uv \
  bash "$stack_source/bootstrap/scripts/install-shell-completions.sh" install darwin \
  "$tmp_dir/completions.native-macos.txt" go >/dev/null
[[ ! -e "$native_completion_data/zsh/site-functions/_uv" ]] || fail_test "Homebrew native completion must replace the marked file"
if [[ -d "$native_completion_data/bash-completion/completions" ]]; then
  assert_find_empty "macOS must not generate Bash assets" \
    "$native_completion_data/bash-completion/completions" -type f -print
fi

# Fail one write of a path with an exported printf, so the test needs no race.
# Every write counts, so each write site on the path fails in turn.
run_completion_with_failed_write() (
  export FAIL_WRITE_PATH="$1"
  export FAIL_WRITE_AT="$2"
  export FAIL_WRITE_COUNTER="$completion_write_counter"
  shift 2
  # shellcheck disable=SC2317,SC2329
  printf() {
    local writes=""
    local argument=""
    for argument in "$@"; do
      [[ "$argument" == "$FAIL_WRITE_PATH" ]] || continue
      read -r writes <"$FAIL_WRITE_COUNTER"
      writes=$((writes + 1))
      echo "$writes" >"$FAIL_WRITE_COUNTER"
      [[ "$writes" -ne "$FAIL_WRITE_AT" ]] || return 1
    done
    # shellcheck disable=SC2059
    builtin printf "$@"
  }
  export -f printf
  run_completion_installer "$completion_write_data" "$@" >/dev/null 2>&1
)

# Call a check once for each write of the path. Its arguments are the path, the
# write number, and the exit status.
for_each_failed_write() {
  local action="$1"
  local path="$2"
  local check="$3"
  local fail_at=1
  local writes=0
  local status=0

  while :; do
    echo 0 >"$completion_write_counter"
    status=0
    run_completion_with_failed_write "$path" "$fail_at" "$action" linux "$completion_manifest" || status=$?
    read -r writes <"$completion_write_counter"
    if [[ "$writes" -lt "$fail_at" ]]; then
      [[ "$fail_at" -gt 1 ]] || fail_test "no $action write of $path was injected"
      return 0
    fi
    "$check" "$path" "$fail_at" "$status"
    fail_at=$((fail_at + 1))
  done
}

assert_reports_failed_write() {
  [[ "$3" -ne 0 ]] || fail_test "completion run hid failed write $2 of $1"
}

assert_install_keeps_target() {
  assert_reports_failed_write "$@"
  [[ -f "$1" ]] || fail_test "completion install removed $1 after failed write $2"
}

completion_write_data="$tmp_dir/completion-write-data"
completion_write_counter="$tmp_dir/completion-write-counter"
run_completion_installer "$completion_write_data" install linux "$completion_manifest"
completion_write_listing="$(run_completion_installer "$completion_write_data" list linux "$completion_manifest")"
completion_write_target="${completion_write_listing%%$'\n'*}"
completion_write_obsolete="$(dirname "$completion_write_target")/_obsolete-fixture"
completion_write_bash_target=""
while IFS= read -r completion_write_entry; do
  if [[ "$completion_write_entry" == *.bash ]]; then
    completion_write_bash_target="$completion_write_entry"
    break
  fi
done <<<"$completion_write_listing"
[[ -n "$completion_write_bash_target" ]] || fail_test "no Bash completion target to test failed writes"
# An obsolete file fails the check by itself, so test the check before adding one.
run_completion_installer "$completion_write_data" check linux "$completion_manifest" >/dev/null 2>&1 \
  || fail_test "completion check must pass before a write fails"
for_each_failed_write check "$completion_write_target" assert_reports_failed_write
for_each_failed_write check "$completion_write_bash_target" assert_reports_failed_write
cp "$completion_write_target" "$completion_write_obsolete"
for_each_failed_write list "$completion_write_target" assert_reports_failed_write
for_each_failed_write list "$completion_write_bash_target" assert_reports_failed_write
for_each_failed_write list "$completion_write_obsolete" assert_reports_failed_write
# A successful install removes the obsolete file, so test that path first.
for_each_failed_write install "$completion_write_obsolete" assert_reports_failed_write
for_each_failed_write install "$completion_write_target" assert_install_keeps_target
