#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Linux mise install against a stubbed download.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Running the rendered Linux mise hook against a stubbed installer..."
# The stub curl records its arguments and emits a fake installer that drops a
# stub mise into the fake HOME, so the `curl ... | sh` pipeline runs end to end
# without touching the network, the real HOME, or a real installer.
mise_hook=run_onchange_after_30-install-mise.sh
synthetic_linux_mise_hook="$tmp_dir/hook-debian-$mise_hook"
render_smoke_hook "${mise_hook%.sh}" "$synthetic_linux_mise_hook" "$debian_chezmoi_data"
synthetic_mise_install_url="https://mise-install.smoke.example/install.sh"
mise_stub_bin="$tmp_dir/mise-stub-bin"
mise_fake_home="$tmp_dir/mise-fake-home"
mise_curl_log="$tmp_dir/mise-curl.log"
mise_hook_output="$tmp_dir/mise-hook.out"
mkdir -p "$mise_stub_bin" "$mise_fake_home"
cat >"$mise_stub_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# -ne 2 || "$1" != "-fsSL" ]]; then
  printf 'unexpected curl invocation: %s\n' "$*" >&2
  exit 1
fi
printf '%s\n' "$2" >>"$SMOKE_MISE_CURL_LOG"
cat <<'INSTALLER'
#!/bin/sh
set -eu
mkdir -p "$HOME/.local/bin"
printf '%s\n' '#!/bin/sh' 'echo "mise smoke-stub"' >"$HOME/.local/bin/mise"
chmod +x "$HOME/.local/bin/mise"
INSTALLER
EOF
chmod +x "$mise_stub_bin/curl"
# Expose only fixture prerequisites, even on hosts with mise in /usr/bin.
for fixture_command in awk bash sh dirname cat mkdir chmod mktemp rm; do
  ln -s "$(command -v "$fixture_command")" "$mise_stub_bin/$fixture_command"
done
if env -i PATH="$mise_stub_bin" HOME="$mise_fake_home" \
  bash -c 'command -v mise' >/dev/null 2>&1; then
  fail_test "mise fixture PATH must not already provide mise"
fi
env -i PATH="$mise_stub_bin" HOME="$mise_fake_home" \
  SMOKE_MISE_CURL_LOG="$mise_curl_log" \
  DOTFILES_MISE_INSTALL_URL="$synthetic_mise_install_url" \
  bash "$synthetic_linux_mise_hook" >"$mise_hook_output" 2>&1 \
  || fail_test "rendered Linux mise hook failed: $(<"$mise_hook_output")"
if [[ ! -f "$mise_curl_log" || "$(<"$mise_curl_log")" != "$synthetic_mise_install_url" ]]; then
  fail_test "Linux mise hook must download exactly DOTFILES_MISE_INSTALL_URL once (log: $(cat "$mise_curl_log" 2>/dev/null))"
fi
if [[ ! -x "$mise_fake_home/.local/bin/mise" ]]; then
  fail_test "Linux mise hook did not pipe the downloaded installer into sh"
fi
assert_file_contains "$mise_hook_output" "$plain_ok_label mise mise smoke-stub"

log_phase_done
