#!/bin/bash
set -euo pipefail

helper="$1"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
export HOME="$root/home" TMPDIR="$root/tmp" FIXTURE="$root"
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
row() { printf '%s\thttps://installer.invalid/%s\thttps://installer.invalid/windows\n' "$1" "$2"; }
run_installer() { bash "$helper" "$manifest"; }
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

for bad_row in $'extra\thttps://installer.invalid/unix\thttps://installer.invalid/windows\textra' \
  "$(row FIXTURE-AGENT install)" $'insecure\thttp://installer.invalid/unix\thttps://installer.invalid/windows' \
  "$(row --invalid install)"; do
  { row fixture-agent install; printf '%s\n' "$bad_row"; } >"$manifest"
  expect_failure 'agent manifest' run_installer
  [[ ! -e "$root/installer-ran" ]]
done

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
{ row fixture-agent install; row fixture-other broken; } >"$manifest"
expect_failure 'exit 29' run_installer
[[ -x "$HOME/.local/bin/fixture-agent" ]]

# The agy wrapper may edit shell startup and XDG configuration.
export ZDOTDIR="$root/zsh" XDG_CONFIG_HOME="$root/config"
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
