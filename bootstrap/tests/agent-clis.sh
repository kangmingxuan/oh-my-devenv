#!/bin/bash
set -euo pipefail

helper="$1"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" TMPDIR="$root/tmp" FIXTURE="$root"
export XDG_CONFIG_HOME="$HOME/.config"
export PATH="$root/stubs:$HOME/.local/bin:/usr/bin:/bin"
export NO_COLOR=1
unset CODEX_NON_INTERACTIVE
mkdir -p "$HOME/.local/bin" "$TMPDIR" "$root/stubs"
cat >"$root/stubs/curl" <<'STUB'
#!/bin/bash
set -euo pipefail
while [[ "$1" != -o ]]; do shift; done
if [[ "${3##*/}" == unavailable ]]; then exit 22; fi
cp "$FIXTURE/${3##*/}" "$2"
STUB
cat >"$root/install" <<'STUB'
#!/bin/bash
set -euo pipefail
[[ "$CODEX_NON_INTERACTIVE" == 1 ]]
if read -r unwanted; then exit 42; fi
: >"$FIXTURE/installer-ran"
printf '#!/bin/bash\nexit 0\n' >"$HOME/.local/bin/fixture-agent"
chmod +x "$HOME/.local/bin/fixture-agent"
STUB
chmod +x "$root/stubs/curl"
manifest="$root/agents.txt"
row() { printf '%s\thttps://installer.invalid/%s\thttps://installer.invalid/windows\t%s\n' "$1" "$2" "${3-always}"; }
run_installer() { bash "$helper" "$manifest" "${1:-false}"; }
tmp_is_empty() { [[ -z "$(ls -A "$TMPDIR")" ]]; }
expect_failure() {
  local expected="$1"
  shift
  if "$@" </dev/null >"$root/log" 2>&1; then
    printf 'Expected failure for %s\n' "$expected" >&2
    exit 1
  fi
  cat "$root/log"
  grep -Fq "$expected" "$root/log"
  tmp_is_empty
}

for bad_row in "$(row extra setup desktop)"$'\textra' "$(row blank setup '')" "$(row unknown setup unknown)" \
  "$(row case setup Desktop)" $'partial\thttps://installer.invalid/unix\thttps://installer.invalid/windows' \
  "$(row FIXTURE-AGENT install desktop)" $'insecure\thttp://installer.invalid/unix\thttps://installer.invalid/windows\tdesktop' \
  $'insecure\thttps://installer.invalid/unix\thttp://installer.invalid/windows\tdesktop' \
  "$(row --invalid install)"; do
  {
    row fixture-agent install
    printf '%s\n' "$bad_row"
  } >"$manifest"
  expect_failure 'agent manifest' run_installer
  [[ ! -e "$root/installer-ran" ]]
done

for bad_args in omitted yes extra; do
  case "$bad_args" in
    omitted) set -- "$manifest" ;;
    yes) set -- "$manifest" yes ;;
    extra) set -- "$manifest" false extra ;;
  esac
  status=0
  bash "$helper" "$@" >"$root/log" 2>&1 || status=$?
  [[ "$status" == 2 ]]
done

# Include CRLF, inline comments and whitespace. Compare the output to the ordered inventory.
# shellcheck source=bootstrap/scripts/common.sh
source "${helper%/*}/common.sh"
# shellcheck source=bootstrap/scripts/install-agent-clis.sh
source "$helper"
{
  printf '# fixture\r\n\r\n'
  printf ' %s  # first\r\n' "$(row fixture-core core)"
  printf '%s\r\n' "$(row fixture-ui ui desktop)"
} >"$manifest"
[[ "$(read_agent_manifest "$manifest")" == "$(
  row fixture-core core
  row fixture-ui ui desktop
)" ]]
for entry in core ui; do
  cat >"$root/$entry" <<EOF
printf '%s\n' '$entry' >>"\$FIXTURE/order"
printf '#!/bin/sh\nexit 0\n' >"\$HOME/.local/bin/fixture-$entry"
chmod +x "\$HOME/.local/bin/fixture-$entry"
EOF
done
run_installer false
[[ "$(<"$root/order")" == core && ! -e "$HOME/.local/bin/fixture-ui" ]]
run_installer true
[[ "$(<"$root/order")" == $'core\nui' ]]
run_installer false
[[ -x "$HOME/.local/bin/fixture-ui" && "$(<"$root/order")" == $'core\nui' ]]

cat >"$root/stubs/uname" <<'STUB'
#!/bin/bash
case "$1" in -s) echo "$TEST_OS" ;; -m) echo "$TEST_ARCH" ;; esac
STUB
cat >"$root/stubs/sysctl" <<'STUB'
#!/bin/bash
case "$2" in hw.optional.arm64) echo "$TEST_HW" ;; sysctl.proc_translated) echo "$TEST_TRANSLATED" ;; esac
[[ "$TEST_HW" != unavailable ]]
STUB
chmod +x "$root/stubs/"{uname,sysctl}
export TEST_OS=Darwin TEST_ARCH=x86_64 TEST_HW=0 TEST_TRANSLATED=0
{
  row herdr-core unavailable
  row herdr-app unavailable desktop
  row fixture-core core
} >"$manifest"
for entry in hc herdr-core herdr-app; do cp "$HOME/.local/bin/fixture-core" "$HOME/.local/bin/$entry"; done
for TEST_HW in 0 unavailable; do
  run_installer false >"$root/intel-desktop-off.log" 2>&1
  ! grep -Fq 'herdr-app' "$root/intel-desktop-off.log" || exit 1
  run_installer true >"$root/intel.log"
  grep -Fxq '  [skip] Agent CLI herdr-app: skipped (unsupported architecture: macOS Intel x86_64).' "$root/intel.log"
  grep -Fq 'Agent CLI fixture-core: skipped installer' "$root/intel.log"
  ! grep -Fq 'Agent CLI herdr-app: skipped installer' "$root/intel.log" || exit 1
done
for signals in '0 1' '1 0'; do
  read -r TEST_HW TEST_TRANSLATED <<<"$signals"
  [[ "$(agent_row_decision herdr-app desktop true)" == eligible ]]
done
TEST_ARCH=arm64 TEST_HW=0 TEST_TRANSLATED=0
[[ "$(agent_row_decision herdr-app desktop true)" == eligible ]]
TEST_OS=Linux
for TEST_ARCH in x86_64 aarch64; do [[ "$(agent_row_decision herdr-app desktop true)" == eligible ]]; done
rm "$HOME/.local/bin/herdr-core"
expect_failure 'Could not download the herdr-core installer' run_installer true
! grep -Fq 'Agent CLI herdr-app:' "$root/log" || exit 1

# An exported shell function may have the same name as the missing executable.
function fixture-agent { return 99; }
export -f fixture-agent
row fixture-agent install >"$manifest"
printf 'must not reach installer\n' | run_installer
[[ -x "$HOME/.local/bin/fixture-agent" && -e "$root/installer-ran" && ! ${CODEX_NON_INTERACTIVE+x} ]]
tmp_is_empty
rm "$root/installer-ran"
run_installer
[[ ! -e "$root/installer-ran" ]]

printf 'exit 29\n' >"$root/broken"
# The sourced helper must also report and clean up failures when Bash
# errexit is active, including when invoked within another subshell.
for invocation in direct nested; do
  for name in fixture-agent agy; do
    status=0
    bash -euo pipefail -c '
      source "${1%/*}/common.sh"
      source "$1"
      if [[ "$2" == nested ]]; then
        (run_agent_installer "$3" https://installer.invalid/broken)
      else
        run_agent_installer "$3" https://installer.invalid/broken
      fi
    ' _ "$helper" "$invocation" "$name" >"$root/direct.log" 2>&1 || status=$?
    cat "$root/direct.log"
    [[ "$status" == 29 ]]
    grep -Fq "The $name installer failed with exit 29." "$root/direct.log"
    tmp_is_empty
  done
done
printf 'exit 0\n' >"$root/noop"
row fixture-other unavailable >"$manifest"
expect_failure 'download' run_installer
row fixture-other noop >"$manifest"
expect_failure 'did not put fixture-other on PATH' run_installer
rm "$HOME/.local/bin/fixture-agent"
{
  row fixture-agent install
  row fixture-ui broken desktop
} >"$manifest"
rm "$HOME/.local/bin/fixture-ui"
expect_failure 'exit 29' run_installer true
[[ -x "$HOME/.local/bin/fixture-agent" ]]
{
  row fixture-agent install
  row fixture-ui ui desktop
} >"$manifest"
run_installer true >"$root/retry.log"
grep -Fq 'Agent CLI fixture-agent: skipped installer' "$root/retry.log"
grep -Fq 'Agent CLI fixture-ui: installed; launcher' "$root/retry.log"

# The agy wrapper may edit shell startup and XDG configuration.
export ZDOTDIR="$root/zsh"
mkdir -p "$ZDOTDIR" "$XDG_CONFIG_HOME"
printf 'alias agy=fixture\n' >"$ZDOTDIR/.zshrc"
printf 'user config\n' >"$XDG_CONFIG_HOME/agy"
cat >"$root/agy-setup" <<'STUB'
#!/bin/bash
set -euo pipefail
[[ "$HOME" != "$FIXTURE/home" && -z "${ZDOTDIR+x}${XDG_CONFIG_HOME+x}" ]]
[[ "$1" == --dir && "$2" -ef "$FIXTURE/home/.local/bin" ]]
printf 'changed\n' >"$HOME/.zshrc"
printf '#!/bin/bash\nexit 0\n' >"$2/agy"
chmod +x "$2/agy"
STUB
row agy agy-setup >"$manifest"
run_installer
[[ "$(<"$ZDOTDIR/.zshrc")" == 'alias agy=fixture' && "$(<"$XDG_CONFIG_HOME/agy")" == 'user config' ]]
tmp_is_empty
