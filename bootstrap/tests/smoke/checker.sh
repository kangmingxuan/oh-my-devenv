#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Standalone environment checks against isolated tool and platform fixtures.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Testing the standalone environment check with stubbed tools..."
# Registered desktop faces pass and missing faces fail. Font identities come
# from the manifest.
# The sourced helper calls the fixture function through capture_probe.
# shellcheck disable=SC2317,SC2329
(
  # shellcheck source=/dev/null
  source "$script_dir/check.sh"
  repair_commands=()
  font_repair='fixture font installer'
  fc-list() {
    local face
    [[ "$#" == 3 && "$1" == -f && "$2" == '%{postscriptname}\n' && "$3" == ":family=$MAPLE_MONO_FAMILY" ]] \
      || fail_test "Unexpected fc-list arguments: $*"
    for face in $MAPLE_MONO_POSTSCRIPT_NAMES; do printf '%s\n' "$face"; done
  }
  errors=0
  check_desktop_font_fontconfig >/dev/null
  [[ "$errors" == 0 ]] || fail_test "registered desktop fonts must pass validation"
  fc-list() { :; }
  check_desktop_font_fontconfig >/dev/null
  [[ "$errors" == 1 ]] || fail_test "missing desktop fonts must still fail validation"
  [[ "${repair_commands[0]:-}" == "$font_repair" ]] || fail_test 'Missing font did not record its installer'
)

# The shared check helpers count every missing command and path.
(
  # shellcheck source=/dev/null
  source "$script_dir/check.sh"
  repair_commands=()
  apply_repair='chezmoi apply'
  errors=0
  if check_cmd smoke-missing-command '' 'fixture command installer' 2>/dev/null; then
    fail_test 'check_cmd accepted a missing command'
  fi
  check_path "$tmp_dir/smoke-missing-path" "smoke missing path" 2>/dev/null
  [[ "$errors" == 2 ]] || fail_test "check helpers must count each missing command and path; counted $errors"
  [[ "${repair_commands[0]:-}" == 'fixture command installer' && "${repair_commands[1]:-}" == "$apply_repair" ]] \
    || fail_test 'Missing command and path did not record their repairs'
)

write_checker_config() {
  local desktop_baseline="$1"
  local default_stack="$2"
  {
    printf '[data]\ndesktopBaseline = %s\n' "$desktop_baseline"
    stack_fixture_data toml "$default_stack"
  } >"$check_config"
}

check_root="$tmp_dir/checker's fixture"
check_stub_bin="$check_root/bin"
check_go_bin_dir="$check_root/installed go tools"
check_config="$check_root/home/.config/chezmoi/chezmoi.toml"
mkdir -p "$check_stub_bin" "$check_root/bootstrap/scripts" "$check_root/.chezmoitemplates" \
  "$check_root/dot_local/share/oh-my-devenv" "$check_root/home/.config/mise" "$check_root/home/.config/chezmoi" \
  "$check_root/home/.config/ghostty" "$check_root/home/Library/Fonts" "$check_root/home/.local/bin"
cp "$repo_root/dot_local/bin/executable_omd" "$check_root/home/.local/bin/omd"
cp "$script_dir"/{check,check-report,common,local-overlays,desktop-font,git-version,go-tools,stack-selection,uv-tools,install-go-tools,install-uv-tools,install-oh-my-zsh-assets,install-agent-clis}.sh \
  "$check_root/bootstrap/scripts/"
cp -R "$repo_root/bootstrap/manifests" "$check_root/bootstrap/"
check_go_manifest="$check_root/bootstrap/manifests/ecosystem/go-tools.txt"
check_uv_manifest="$check_root/bootstrap/manifests/ecosystem/uv-tools.txt"
printf '%s\n' 'example.invalid/fixture-go/cmd/fixture-first@v1.2.3' \
  'example.invalid/fixture-go/v2/cmd/fixture-second@v2.3.4' >"$check_go_manifest"
core_uv_spec='fixture-unpinned'
optional_uv_spec='fixture-optional==1.2.3'
printf '%s\n%s\tpython-tools\n' "$core_uv_spec" "$optional_uv_spec" >"$check_uv_manifest"
check_agent_manifest="$check_root/bootstrap/manifests/ecosystem/agent-clis.txt"
printf '%s\n' $'fixture-core\thttps://installer.invalid/unix\thttps://installer.invalid/windows\talways' \
  $'fixture-ui\thttps://installer.invalid/unix\thttps://installer.invalid/windows\tdesktop' >"$check_agent_manifest"
cat >"$check_stub_bin/fixture-core" <<'EOF'
#!/bin/bash
[[ "$#" == 1 && "$1" == --version ]] || exit 91
printf '%s --version\n' "${0##*/}" >>"$CHECK_ROOT/calls"
[[ "${FAIL_CHECK:-}" != agent || "${0##*/}" != fixture-core ]] || exit 29
printf 'fixture agent version\n'
EOF
chmod +x "$check_stub_bin/fixture-core"
cp "$check_stub_bin/fixture-core" "$check_stub_bin/fixture-ui"
map_smoke_brew_prefixes "$xdg_resolver" "$check_root" >"$check_root/dot_local/share/oh-my-devenv/xdg.sh"
cp "$repo_root/.chezmoitemplates/system-package-manager" \
  "$repo_root/.chezmoitemplates/desktop-platform-supported" \
  "$repo_root"/.chezmoitemplates/{stack-enabled,enabled-stacks,known-stacks,stack-inventory} "$check_root/.chezmoitemplates/"
write_checker_config true true
# Only the synthetic files and the apply hook belong to this source.
printf '%s\n' '*' '!.fixture*' '!.chezmoiscripts' '!.chezmoiscripts/**' >"$check_root/.chezmoiignore"
printf 'fixture\n' >"$check_root/dot_fixture first"
printf '.fixture first\n' >"$check_root/symlink_dot_fixture-link"
ln -s '.fixture first' "$check_root/home/.fixture-link"
touch "$check_root/empty_dot_fixture-last"
printf '{{ if .desktopBaseline }}desktop{{ end }}' >"$check_root/dot_fixture-desktop.tmpl"
touch "$check_root/home/.fixture first" "$check_root/home/.fixture-last" "$check_root/home/.fixture-desktop"
printf '# fixture\n' >"$check_root/home/.config/mise/config.toml"
printf '# fixture\n' >"$check_root/home/.config/ghostty/config.ghostty"
printf '%s\n' "$MAPLE_MONO_POSTSCRIPT_NAMES" | tr ' ' '\n' >"$check_root/font-faces"
for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
  touch "$check_root/home/Library/Fonts/$font_face.ttf"
done
# Derive shell directories and ecosystem command names from the current manifests.
check_omz_dir="$(HOME="$check_root/home" XDG_CONFIG_HOME="$check_root/home/.config" XDG_DATA_HOME="$check_root/data" \
  bash -c 'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$script_dir/common.sh")"
mkdir -p "$check_omz_dir"
touch "$check_omz_dir/oh-my-zsh.sh"
while read -r _ plugin_path _; do
  mkdir -p "$check_omz_dir/custom/$plugin_path"
done < <(manifest_entries "$repo_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt")
cat >"$check_stub_bin/check-tool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name="${0##*/}"
if [[ "${CHECK_JSON_PROBE:-}" == yes ]]; then
  (printf 'fixture %s leaked to report descriptor\n' "$name" >&3) 2>/dev/null || :
fi
printf '%s %s\n' "$name" "$*" >>"$CHECK_ROOT/calls"
case "$name" in
  chezmoi | selected-chezmoi)
    if [[ "${1:-}" == --version ]]; then
      printf 'chezmoi version fixture,\n'
    elif [[ "${FAIL_CHECK:-}" == repair-path && "${1:-}" == init ]]; then
      [[ "$#" == 3 && "$2" == "--source=$CHECK_ROOT" && "$3" == "--config=$CHECK_ROOT/missing config.toml" ]]
    elif [[ " $* " == *' --persistent-state='* ]]; then
      for arg in "$@"; do
        case "$arg" in
          --persistent-state=*) state="${arg#*=}" ;;
          --override-data=*) override="${arg#*=}" ;;
        esac
      done
      if [[ " $* " == *' managed '* ]]; then
        [[ "$state" == */chezmoistate.boltdb && -d "${state%/*}" ]]
        printf '%s\n' "$@" >"$CHECK_ROOT/listing-args"
        printf '%s\n' "${state%/*}" >"$CHECK_ROOT/listing-state"
        printf '%s\n' "$override" >"$CHECK_ROOT/selection.json"
        case "${FAIL_CHECK:-}" in
          managed-empty) exit 0 ;;
          managed-failure) printf '%s\n' "$HOME/.fixture-last"; exit 17 ;;
        esac
      elif [[ " $* " == *' dump '* ]]; then
        [[ " $* " == *' --include=files '* ]] || exit 19
        if [[ "${FAIL_CHECK:-}" == managed-render ]]; then
          printf '{}\n'
          exit 18
        fi
      fi
      exec "$REAL_CHEZMOI" "$@"
    else
      exec "$REAL_CHEZMOI" --override-data "{\"chezmoi\":$CHECK_PLATFORM_DATA}" "$@"
    fi
    ;;
  mise)
    case "${1:-}" in
      ls)
        if [[ "${FAIL_CHECK:-}" == mise ]]; then
          printf '%s\n' 'fixture mise failure' 'second diagnostic line' >&2
          exit 1
        fi
        printf 'fixture mise success diagnostic\n' >&2
        if [[ "${FAIL_CHECK:-}" == overlay-go ]]; then
          printf 'go overlay-version\n'
        fi
        [[ "$PWD" == / ]] || printf 'project-runtime missing\n'
        ;;
      current)
        if [[ "$PWD" == / ]]; then
          printf 'smoke-runtime fixture\n'
        else
          printf 'project-runtime fixture\n'
        fi
        ;;
      which)
        [[ "$PWD" == / && "${FAIL_CHECK:-}" != "$2" ]] || exit 1
        case "$2" in
          go) printf '%s/selected-go\n' "$CHECK_ROOT" ;;
          python) printf '%s/python\n' "$CHECK_ROOT" ;;
          uv) printf '%s/selected-uv\n' "$CHECK_ROOT" ;;
          *) exit 1 ;;
        esac
        ;;
      --version) printf 'fixture\n' ;;
      install) [[ "$#" == 1 && "$PWD" == / ]] ;;
      *) exit 1 ;;
    esac
    ;;
  brew)
    if [[ "$#" == 1 && "$1" == --prefix ]]; then
      if [[ "${FAIL_CHECK:-}" == brew-prefix ]]; then
        printf 'fixture brew prefix failed\n' >&2
        exit 29
      fi
      printf '%s\n' "$CHECK_ROOT/brew-prefix"
      printf 'fixture brew prefix notice\n' >&2
      exit 0
    fi
    [[ "$#" == 5 && "$1 $2" == 'bundle check' && "$4" == --no-upgrade && "$5" == --verbose ]]
    case "$3" in
      --file="$CHECK_ROOT/bootstrap/manifests/system/Brewfile" | --file="$CHECK_ROOT/bootstrap/manifests/desktop/Brewfile")
        [[ -f "${3#--file=}" && "${FAIL_CHECK:-}" != packages ]]
        ;;
      *) exit 1 ;;
    esac
    ;;
  dpkg-query)
    [[ "$#" == 3 && "$1" == -W && "$2" == '-f=${Status}' && -n "$3" ]]
    grep -Fxq -- "$3" <(sed 's/#.*//' "$CHECK_ROOT/bootstrap/manifests/"{system,desktop}/apt-packages.txt)
    [[ "${FAIL_CHECK:-}" != packages || "$3" != fixture-package-* ]] || exit 1
    printf 'install ok installed\n'
    ;;
  pacman) [[ "$1" == -Q && ( "${FAIL_CHECK:-}" != packages || "$2" != fixture-package-* ) ]] ;;
  selected-go)
    if [[ "${1:-}" == install ]]; then
      [[ "$#" == 2 && -z "${GOROOT+x}" ]]
      grep -Fxq -- "$2" "$CHECK_ROOT/bootstrap/manifests/ecosystem/go-tools.txt"
      name="${2##*/}"
      cp "$CHECK_ROOT/bin/check-tool" "$CHECK_GO_BIN_DIR/${name%%@*}"
      exit 0
    fi
    if [[ "$*" == 'env GOBIN' ]]; then
      [[ "$PWD" == / && -z "${GOFLAGS+x}" && -z "${GOROOT+x}" && "$GOTOOLCHAIN" == local ]]
      printf '%s\n' "$CHECK_GO_BIN_DIR"
      exit 0
    fi
    if [[ "$#" == 2 && "$1" == env ]]; then
      [[ "$PWD" == / && -z "${GOFLAGS+x}" && -z "${GOROOT+x}" && "$GOTOOLCHAIN" == local ]]
      case "$2" in
        GOVERSION) printf 'go1-fixture\n'; exit 0 ;;
        GOOS) printf 'linux\n'; exit 0 ;;
        GOARCH) printf 'amd64\n'; exit 0 ;;
      esac
    fi
    [[ "$#" == 3 && "$1 $2" == 'version -m' && "$3" == "$CHECK_GO_BIN_DIR/"* && -x "$3" && -z "${GOROOT+x}" && "$GOTOOLCHAIN" == local ]]
    if [[ "${FAIL_CHECK:-}" == "go-build-info-${3##*/}" ]]; then
      printf 'fixture could not read build info\n' >&2
      exit 1
    fi
    if [[ "${GOFLAGS:-}" == -json ]]; then
      printf '{"GoVersion":"go1-fixture"}\n'
    else
      cat "$CHECK_ROOT/go-build-info/${3##*/}"
    fi
    ;;
  selected-uv)
    case "$1 $2" in
      'tool dir')
        if [[ "${3:-}" == --bin ]]; then
          printf '%s/uv-bin\n' "$CHECK_ROOT"
        else
          printf '%s/uv-tools\n' "$CHECK_ROOT"
        fi
        ;;
      'tool list')
        if [[ "${FAIL_CHECK:-}" == uv-tool-list ]]; then
          printf 'fixture uv tool list failed\n' >&2
          exit 75
        fi
        cat "$CHECK_ROOT/uv-tool-list"
        ;;
      'tool uninstall') ;;
      'tool install')
        [[ "$#" == 5 && "$3" == --python && "$4" == "$CHECK_ROOT/python" ]]
        printf '%s\n' "$5" >>"$CHECK_ROOT/uv-installs"
        cp "$CHECK_ROOT/bin/check-tool" "$CHECK_ROOT/uv-bin/${5%%==*}"
        ;;
      *) exit 1 ;;
    esac
    ;;
  fc-list)
    [[ "$#" == 3 && "$1" == -f && "$2" == '%{postscriptname}\n' && "$3" == ":family=$CHECK_FONT_FAMILY" ]]
    if [[ "${FAIL_CHECK:-}" == fc-list ]]; then
      printf 'fixture fontconfig probe failed\n' >&2
      exit 1
    fi
    printf 'fixture fontconfig cache notice\n' >&2
    if [[ "${FAIL_CHECK:-}" != assets ]]; then cat "$CHECK_ROOT/font-faces"; fi
    ;;
  ghostty)
    [[ "${FAIL_CHECK:-}" != ghostty ]] || exit 1
    [[ "$1" != --version ]] || printf 'ghostty fixture\n'
    ;;
  git)
    if [[ "$#" != 1 || "$1" != --version ]]; then exec "$REAL_GIT" "$@"; fi
    if [[ "${FAIL_CHECK:-}" == git-version ]]; then
      printf 'git version 0.0\n'
    else
      printf 'git version %s\n' "$(<"$CHECK_ROOT/bootstrap/manifests/git-min-version.txt")"
    fi
    ;;
  awk)
    if [[ "${FAIL_CHECK:-}" == uv-inventory-parser && "${1:-}" == -v && "${2:-}" == name=fixture-unpinned ]]; then
      printf 'fixture uv inventory parser failed\n' >&2
      exit 74
    fi
    exec "$REAL_AWK" "$@"
    ;;
esac
EOF
chmod +x "$check_stub_bin/check-tool"
for fixture_command in chezmoi mise brew dpkg-query pacman fc-list ghostty git awk; do
  ln -s "$check_stub_bin/check-tool" "$check_stub_bin/$fixture_command"
done
ln -s "$(command -v bash)" "$check_stub_bin/bash"
ln -s "$check_stub_bin/check-tool" "$check_root/selected-go"
ln -s "$check_stub_bin/check-tool" "$check_root/selected-uv"
mkdir -p "$check_root/home/.local/bin" "$check_root/data/mise/shims"
cat >"$check_root/home/.local/bin/uv" <<'EOF'
#!/bin/sh
printf 'PATH uv %s\n' "$*" >>"$CHECK_ROOT/calls"
exit 99
EOF
chmod +x "$check_root/home/.local/bin/uv"
ln -s "$check_root/selected-uv" "$check_root/data/mise/shims/uv"
printf '#!/bin/sh\necho 3.13.16\n' >"$check_root/python"
chmod +x "$check_root/python"
checker_tool_specs() {
  case "$1" in
    go) read_go_tool_manifest "$check_go_manifest" ;;
    uv) read_uv_tool_requirements "$check_uv_manifest" "$full_stacks" ;;
  esac
}

write_go_build_info() {
  printf '%s: go1-fixture\n\tpath\t%s\n\tmod\texample.invalid/fixture-module\t%s\tfixture-checksum\n' "$@"
}
mkdir -p "$check_root/go-build-info"
: >"$check_root/uv-tool-list"
for tool_manifest_kind in go uv; do
  case "$tool_manifest_kind" in
    go) check_owned_bin="$check_go_bin_dir" ;;
    uv) check_owned_bin="$check_root/uv-bin" ;;
  esac
  mkdir -p "$check_owned_bin"
  while IFS= read -r tool_spec; do
    command_name="$("${tool_manifest_kind}_tool_binary_name" "$tool_spec")"
    cp "$check_stub_bin/check-tool" "$check_owned_bin/$command_name"
    case "$tool_manifest_kind" in
      go)
        write_go_build_info "$check_owned_bin/$command_name" "${tool_spec%%@*}" "${tool_spec#*@}" \
          >"$check_root/go-build-info/$command_name"
        ;;
      uv)
        tool_version=2.0.0
        if [[ "$tool_spec" == *==* ]]; then tool_version="${tool_spec#*==}"; fi
        printf '%s v%s\n- %s\n' "$command_name" "$tool_version" "$command_name" >>"$check_root/uv-tool-list"
        ;;
    esac
  done < <(checker_tool_specs "$tool_manifest_kind")
done
# Completion behavior has its own tests above. Here verify the check delegates
# with the runtime platform and the same manifest, without host package assets.
cat >"$check_root/bootstrap/scripts/install-shell-completions.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 4 && "$3" == "$CHECK_ROOT/bootstrap/manifests/shell/completions.txt" ]] || exit 92
if [[ "$1" == install ]]; then
  printf '%s\n' "$2" "$3" "$4" >"$CHECK_ROOT/completion-repair-args"
else
  [[ "$1" == check ]] || exit 92
  printf 'completions %s\n' "$2" >>"$CHECK_ROOT/calls"
  printf 'completion stacks=%s\n' "$4" >>"$CHECK_ROOT/calls"
  printf 'fixture completion progress\n'
  (printf 'fixture completion leaked to report descriptor\n' >&3) 2>/dev/null || :
  [[ "${FAIL_CHECK:-}" != assets ]]
fi
EOF
check_system_path=/usr/bin:/bin
run_check_fixture() {
  local platform_data="$1"
  shift
  local fixture_home="${CHECK_FIXTURE_HOME:-$check_root/home}"
  env -i PATH="$check_stub_bin:$check_root/uv-bin:$check_system_path" HOME="$fixture_home" OSTYPE=linux \
    XDG_CONFIG_HOME="$fixture_home/.config" XDG_DATA_HOME="$check_root/data" \
    XDG_STATE_HOME="$check_root/state" CHECK_ROOT="$check_root" CHECK_GO_BIN_DIR="$check_go_bin_dir" CHECK_FONT_FAMILY="$MAPLE_MONO_FAMILY" \
    REAL_CHEZMOI="$(command -v chezmoi)" REAL_AWK="$(command -v awk)" REAL_GIT="$(command -v git)" \
    DOTFILES_OH_MY_ZSH_GIT_URL="$check_root/omz-origin" GIT_ALLOW_PROTOCOL=file \
    CHEZMOI_EXECUTABLE="${CHECK_CHEZMOI_EXECUTABLE-$check_stub_bin/chezmoi}" \
    CHECK_PLATFORM_DATA="$platform_data" FAIL_CHECK="${FAIL_CHECK:-}" \
    CHECK_JSON_PROBE="${CHECK_JSON_PROBE:-}" \
    GOFLAGS="${CHECK_GOFLAGS:-}" GOROOT=/fixture/stale/go "$@"
}

# shellcheck disable=SC2016
printf -v check_repair_path 'PATH=%q' "$(run_check_fixture "$darwin_chezmoi_data" bash -c '
  source "$CHECK_ROOT/bootstrap/scripts/common.sh"
  export_tool_path "$CHECK_GO_BIN_DIR"
  printf "%s" "$PATH"
')"

expect_completed_check_failure() {
  local log="$1" failed_checks="$2" status=0
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$log" 2>&1 || status=$?
  [[ "$status" == 1 ]] || fail_test "Expected checker exit 1, got $status: $(cat "$log")"
  assert_file_contains "$check_root/calls" 'completions darwin'
  assert_file_contains "$log" 'Core tools in this environment:'
  assert_file_contains "$log" "$plain_failed_label Checks failed. ($failed_checks)"
}

assert_checker_repair() {
  local log="$1" number="$2" command="$3"
  [[ "$(grep -Fxc -- "  $plain_next_label $number. $command" "$log")" == 1 ]] \
    || fail_test "Expected repair $number exactly once: $command"$'\n'"$(cat "$log")"
}

read_checker_repair() {
  local log="$1" number="$2"
  awk -v prefix="  $plain_next_label $number. " 'index($0, prefix) == 1 { print substr($0, length(prefix) + 1) }' "$log"
}
# Project-local mise configuration must not affect baseline checks or summaries.
# The stub reports a missing tool and a different summary outside /, and refuses
# Python resolution there.
mkdir -p "$check_root/project"
(
  cd "$check_root/project"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/global-toolchain.log" 2>&1
) || fail_test "standalone check must inspect the global toolchain from /: $(cat "$check_root/global-toolchain.log")"
assert_file_contains "$check_root/global-toolchain.log" 'All checks passed.'
assert_file_not_contains "$check_root/global-toolchain.log" 'Repair commands for failed checks'
[[ "$(grep -Fxc 'mise which uv' "$check_root/calls")" == 1 ]] \
  || fail_test 'Environment check must resolve the global uv once'
assert_file_contains "$check_root/calls" 'selected-uv tool dir --bin'
grep -Fxq 'selected-uv tool dir' "$check_root/calls" || fail_test 'Environment check must probe the selected uv tool directory'
assert_file_not_contains "$check_root/calls" 'PATH uv'
assert_file_contains "$check_root/global-toolchain.log" 'smoke-runtime'
assert_file_not_contains "$check_root/global-toolchain.log" 'project-runtime'
assert_file_not_contains "$check_root/global-toolchain.log" 'fixture mise success diagnostic'
cp "$check_root/calls" "$check_root/global-toolchain.calls"
FAIL_CHECK=git-version expect_completed_check_failure "$check_root/old-git.log" '1 failed check'
assert_file_contains "$check_root/old-git.log" "Found 'git version 0.0'. Git $git_minimum or newer"
assert_file_contains "$check_root/old-git.log" 'smoke-runtime'

smoke_phase "Checking Unix JSON report encoding and streams..."
# Report state is initialized and consumed within this serializer fixture.
# shellcheck disable=SC2030,SC2031
(
  # shellcheck source=check-report.sh
  source "$script_dir/check-report.sh"
  check_format=json
  check_has_error=false
  check_records=()
  catalog="$check_root/bootstrap/manifests/checks.tsv"
  check_catalog="$(read_check_catalog "$catalog")"
  synthetic_detail=$'quote " slash \\ tab\t CR\r LF\n SOH\001 ESC\033 日本語'
  synthetic_repair=$'printf \'%s\\n\' \'日本語\''
  report_check runtime.mise ok "$synthetic_detail"
  report_check overlay.audit warn 'Fixture warning'
  report_check managed.omd error 'Fixture error' "$synthetic_repair"
  report_check desktop.assets skip 'Fixture skip'
  write_check_report >"$check_root/synthetic.json"
  decoded="$(chezmoi --config="$check_config" execute-template --with-stdin \
    '{{ (index (mustFromJson .chezmoi.stdin).checks 0).detail }}' <"$check_root/synthetic.json")"
  [[ "$decoded" == "$synthetic_detail" ]] || fail_test 'Unix JSON string did not round trip'
  decoded="$(chezmoi --config="$check_config" execute-template --with-stdin \
    '{{ (index (mustFromJson .chezmoi.stdin).checks 2).repair }}' <"$check_root/synthetic.json")"
  [[ "$decoded" == "$synthetic_repair" && "$check_has_error" == true ]] || fail_test 'Unix repair command or error status changed'
  assert_file_contains "$check_root/synthetic.json" '"repair":null'
  check_report_rows "$check_config" <"$check_root/synthetic.json" >"$check_root/synthetic.tsv"
  [[ "$(cut -f4 "$check_root/synthetic.tsv")" == $'ok\nwarn\nerror\nskip' ]] \
    || fail_test 'Synthetic JSON report did not retain each status'
  check_records=()
  report_check overlay.audit warn $'caf\xe9 and \xe2\x82 truncated, valid 日本語'
  report_check managed.omd error 'Fixture error.' $'chmod 600 /fixture/caf\xe9'
  write_check_report >"$check_root/invalid-bytes.json"
  assert_file_contains "$check_root/invalid-bytes.json" 'caf\ufffd and \ufffd truncated, valid 日本語'
  assert_file_contains "$check_root/invalid-bytes.json" 'perform the repair manually.'
  [[ "$(chezmoi --config="$check_config" execute-template --with-stdin \
    '{{ (index (mustFromJson .chezmoi.stdin).checks 1).repair | mustToJson }}' <"$check_root/invalid-bytes.json")" == null ]] \
    || fail_test 'An invalid UTF-8 repair was not replaced with null'
  if (report_check unknown.id ok 'Unexpected') 2>"$check_root/unknown.err"; then fail_test 'Unknown check ID was accepted'; fi
) || fail_test 'Unix JSON report serializer fixture failed'

(
  # shellcheck source=check-report.sh
  source "$script_dir/check-report.sh"
  catalog="$check_root/fixture-catalog.tsv"
  catalog_cases_path="$bootstrap_dir/tests/fixtures/check-catalog-cases.tsv"
  expected_cases="$(awk -F '\t' '$1 != "" && $1 !~ /^#/ { count++ } END { print count + 0 }' "$catalog_cases_path")"
  cases_run=0
  while IFS=$'\t' read -r catalog_case escaped_row outcome <&3; do
    [[ -n "$catalog_case" && "$catalog_case" != '#'* ]] || continue
    cases_run=$((cases_run + 1))
    case "$outcome" in
      ok)
        printf '%b\n' "$escaped_row" >"$catalog"
        [[ "$(read_check_catalog "$catalog")" == $'fixture.probe\tfixture\tteam\tboth' ]] \
          || fail_test 'Check catalog did not derive the layer from the ID'
        ;;
      reject)
        {
          cat "$catalog"
          printf '%b\n' "$escaped_row"
        } >"$check_root/invalid-catalog.tsv"
        if read_check_catalog "$check_root/invalid-catalog.tsv" >/dev/null; then fail_test "Invalid catalog case was accepted: $catalog_case"; fi
        ;;
      *) fail_test "Unknown catalog fixture outcome: $outcome" ;;
    esac
  done 3<"$catalog_cases_path"
  [[ "$cases_run" -gt 0 && "$cases_run" -eq "$expected_cases" ]] \
    || fail_test "Executed $cases_run of $expected_cases check catalog cases"
)

check_json="$check_root/check.json"
check_stderr="$check_root/check.stderr"
# shellcheck source=check-report.sh
source "$script_dir/check-report.sh"
run_json_check() {
  local platform_data="$1"
  shift
  CHECK_JSON_PROBE=yes run_check_fixture "$platform_data" bash "$check_root/bootstrap/scripts/check.sh" \
    --format json "$@" >"$check_json" 2>"$check_stderr"
}
validate_check_fixture_rows() {
  [[ "$(wc -l <"$check_json" | tr -d '[:space:]')" == 1 ]] || return 1
  check_report_rows "$check_config" <"$check_json" >"$check_root/check.tsv" || return 1
  read_check_catalog "$check_root/bootstrap/manifests/checks.tsv" >"$check_root/check-catalog.tsv" || return 1
  awk -F '\t' '
    NR == FNR { if ($4 == "both" || $4 == "unix") allowed[$1] = $2 FS $3; next }
    $4 !~ /^(ok|warn|error|skip)$/ {
      printf "Invalid check status for %s: %s\n", $1, $4 > "/dev/stderr"
      exit 1
    }
    !($1 in allowed) || allowed[$1] != $2 FS $3 { exit 1 }
  ' "$check_root/check-catalog.tsv" "$check_root/check.tsv"
}

for platform_data in "$darwin_chezmoi_data" "$supported_linux_chezmoi_data"; do
  run_json_check "$platform_data" "$check_config" || fail_test 'Healthy JSON check failed'
  [[ ! -s "$check_stderr" ]] || fail_test 'Healthy JSON check wrote to stderr'
  validate_check_fixture_rows || fail_test 'Healthy checker report did not match the catalog'
  if grep -Eq $'\t(warn|error)\t' "$check_root/check.tsv"; then fail_test 'Healthy JSON report has a diagnostic'; fi
done
cut -f1,4,5 "$check_root/check.tsv" >"$check_root/check-subjects.tsv"
assert_file_contains "$check_root/check-subjects.tsv" $'overlay.audit\tskip\t'
assert_file_contains "$check_root/check-subjects.tsv" $'agents.cli\tok\tAgent CLI fixture-core:'

assert_managed_selection() {
  local expected="{\"desktopBaseline\":$1,\"stacks\":$2}"
  # Compare objects independently of key order.
  # shellcheck disable=SC2016
  chezmoi --config="$check_config" --override-data="{\"expected\":$expected}" execute-template --with-stdin \
    '{{ if not (deepEqual .expected (mustFromJson .chezmoi.stdin)) }}{{ fail "Wrong managed file selection" }}{{ end }}' \
    <"$check_root/selection.json"
}
assert_managed_selection true "$full_stacks_json"
for listing_arg in "--source=$check_root" "--destination=$check_root/home" "--config=$check_config" \
  --include=files --path-style=absolute --format=; do
  grep -Fxq -- "$listing_arg" "$check_root/listing-args" || fail_test "Missing managed argument: $listing_arg"
done
for managed_name in '.fixture first' .fixture-last .fixture-desktop; do
  assert_file_contains "$check_json" "Managed file $managed_name: verified."
done
assert_file_not_contains "$check_json" '.fixture-link'
[[ ! -e "$(<"$check_root/listing-state")" ]] || fail_test 'Managed listing left private state after success'
run_json_check "$darwin_chezmoi_data" "$check_config" '' false || fail_test 'Explicit opt-out failed'
assert_managed_selection false "$(stack_fixture_data json false)"
assert_file_not_contains "$check_json" '.fixture-desktop'

# When explicit overrides differ from saved configuration, every apply-based
# check must emit the same effective override command (never a conflicting plain apply).
write_checker_config false false
mv "$check_root/home/.fixture-desktop" "$check_root/home/.fixture-desktop.saved"
mv "$check_root/home/.config/ghostty/config.ghostty" "$check_root/home/.config/ghostty/config.ghostty.saved"
mv "$check_root/home/.config/mise/config.toml" "$check_root/home/.config/mise/config.toml.saved"
json_exit=0
run_json_check "$darwin_chezmoi_data" "$check_config" "$full_stacks" true || json_exit=$?
[[ "$json_exit" == 1 ]] || fail_test 'Missing override-selected files passed JSON check'
validate_check_fixture_rows || fail_test 'Invalid report for missing override-selected files'
assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\tmissing'
printf -v expected_override_repair '%q apply %q %q %q' \
  "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config" \
  "--override-data=$(<"$check_root/selection.json")"
# shellcheck disable=SC2016
override_repairs="$(chezmoi --config="$check_config" execute-template --with-stdin \
  '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if and (eq .status "error") (or (eq .id "managed.files") (eq .id "runtime.mise")) }}{{ printf "%s\t%s\n" .id .repair }}{{ end }}{{ end }}' <"$check_json")"
expected_override_repairs="$(printf '%s\t%s\n%s\t%s' managed.files "$expected_override_repair" runtime.mise "$expected_override_repair")"
[[ "$override_repairs" == "$expected_override_repairs" ]] \
  || fail_test "Explicit-override JSON repairs mismatched: $override_repairs"
assert_file_contains "$check_json" "Missing managed file '.fixture-desktop'. Apply the selected baseline configuration with the reported command."
text_exit=0
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" "$full_stacks" true >"$check_root/override-repair.log" 2>&1 || text_exit=$?
[[ "$text_exit" == 1 ]] || fail_test 'Missing override-selected files passed text check'
assert_checker_repair "$check_root/override-repair.log" 1 "$expected_override_repair"
assert_file_not_contains "$check_root/override-repair.log" "$plain_next_label 2."
mv "$check_root/home/.fixture-desktop.saved" "$check_root/home/.fixture-desktop"
mv "$check_root/home/.config/ghostty/config.ghostty.saved" "$check_root/home/.config/ghostty/config.ghostty"
mv "$check_root/home/.config/mise/config.toml.saved" "$check_root/home/.config/mise/config.toml"
write_checker_config true true
# Keep dangling links out of the source tree that chezmoi scans.
conflict_home="$tmp_dir/conflict-home"
cp -R "$check_root/home" "$conflict_home"
cp "$check_root/.chezmoiignore" "$check_root/ignore.saved"
mkdir -p "$check_root/dot_config/mise" "$check_root/dot_config/ghostty"
printf '%s\n' '!.config' '!.config/**' >>"$check_root/.chezmoiignore"
for conflict in mise/config.toml ghostty/config.ghostty; do
  printf '# fixture\n' >"$check_root/dot_config/$conflict"
  rm "$conflict_home/.config/$conflict"
  ln -s "$check_root/missing-config" "$conflict_home/.config/$conflict"
done
json_exit=0
CHECK_FIXTURE_HOME="$conflict_home" run_json_check "$darwin_chezmoi_data" "$check_config" || json_exit=$?
[[ "$json_exit" == 1 ]] || fail_test 'Dangling managed configurations passed JSON check'
validate_check_fixture_rows || fail_test "Invalid conflict report: $(cat "$check_stderr")"
assert_file_not_contains "$check_json" 'ghostty: executable is unavailable.'
assert_file_contains "$check_json" 'ghostty: version probe passed.'
conflict_repairs="$(chezmoi --config="$check_config" execute-template --with-stdin \
  '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if eq .status "error" }}{{ printf "%s %s\n" .id (.repair | mustToJson) }}{{ end }}{{ end }}' <"$check_json")"
[[ "$(printf '%s\n' "$conflict_repairs" | LC_ALL=C sort)" == $'desktop.assets null\nmanaged.files null\nmanaged.files null\nruntime.mise null' ]] \
  || fail_test "Unexpected conflict repairs: $conflict_repairs"
text_exit=0
CHECK_FIXTURE_HOME="$conflict_home" run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/conflict.log" 2>&1 || text_exit=$?
[[ "$text_exit" == 1 ]] || fail_test 'Dangling managed configurations passed text check'
assert_file_not_contains "$check_root/conflict.log" 'Repair commands for failed checks'
rm "$check_root/dot_config/mise/config.toml" "$check_root/dot_config/ghostty/config.ghostty"
mv "$check_root/ignore.saved" "$check_root/.chezmoiignore"
for listing_problem in managed-empty managed-failure managed-render; do
  json_exit=0
  FAIL_CHECK="$listing_problem" run_json_check "$darwin_chezmoi_data" "$check_config" || json_exit=$?
  [[ "$json_exit" == 1 && ! -e "$(<"$check_root/listing-state")" ]] || fail_test "$listing_problem passed or left private state"
  validate_check_fixture_rows || fail_test "Invalid report after $listing_problem"
  assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\t'
  # shellcheck disable=SC2016
  listing_repair="$(chezmoi --config="$check_config" execute-template --with-stdin \
    '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if eq .id "managed.files" }}{{ .repair | mustToJson }}{{ end }}{{ end }}' <"$check_json")"
  FAIL_CHECK="$listing_problem" expect_completed_check_failure "$check_root/listing.log" '1 failed check'
  if [[ "$listing_problem" == managed-empty ]]; then
    assert_file_contains "$check_json" 'No managed files found.'
    printf -v expected_repair '%q apply %q %q' "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config"
    [[ "$listing_repair" == "$(json_string "$expected_repair")" ]] || fail_test 'Empty listing omitted the apply repair'
    assert_checker_repair "$check_root/listing.log" 1 "$expected_repair"
  else
    assert_file_contains "$check_json" 'Could not list managed files.'
    [[ "$listing_repair" == null ]] || fail_test "Unexpected repair after $listing_problem"
    assert_file_not_contains "$check_root/listing.log" 'Repair commands for failed checks'
  fi
  assert_file_not_contains "$check_json" 'Managed file .fixture-last: verified.'
done

mkdir -p "$check_root/brew-prefix/share/zsh/site-functions"
printf '# native fixture completion\n' >"$check_root/brew-prefix/share/zsh/site-functions/_uv"
printf 'uv\n' >"$check_root/native-completions.txt"
run_check_fixture "$darwin_chezmoi_data" bash "$script_dir/install-shell-completions.sh" \
  check darwin "$check_root/native-completions.txt" "$full_stacks" >/dev/null 2>"$check_stderr"
[[ ! -s "$check_stderr" ]] || fail_test 'Successful Homebrew prefix probe wrote to stderr'
prefix_exit=0
FAIL_CHECK=brew-prefix run_check_fixture "$darwin_chezmoi_data" bash "$script_dir/install-shell-completions.sh" \
  check darwin "$check_root/native-completions.txt" "$full_stacks" >/dev/null 2>"$check_stderr" || prefix_exit=$?
[[ "$prefix_exit" == 29 ]] || fail_test "Failed Homebrew prefix probe returned $prefix_exit"
assert_file_contains "$check_stderr" 'Could not resolve the Homebrew prefix.'
assert_file_contains "$check_stderr" 'fixture brew prefix failed'

json_exit=0
FAIL_CHECK=fc-list run_json_check "$supported_linux_chezmoi_data" "$check_config" || json_exit=$?
[[ "$json_exit" == 1 && ! -s "$check_json" ]] || fail_test 'Failed fontconfig probe violated the fatal JSON stream contract'
assert_file_contains "$check_stderr" 'Could not list registered font faces.'
assert_file_contains "$check_stderr" 'fixture fontconfig probe failed'

assert_json_diagnostics_only() {
  local chatter
  for chatter in '==>' '[ok]' '[info]' '[skip]' '[next]' '[done]' 'All checks passed.'; do
    assert_file_not_contains "$check_stderr" "$chatter"
  done
}

overlay_catalog="$check_root/bootstrap/manifests/local-overlays.tsv"
cp "$overlay_catalog" "$check_root/local-overlays.original"
printf '%s\n' \
  $'report_fixture\treport-fixture.example\t$HOME/.fixture-report/*.env\tglob\tunix\tstandard' \
  $'report_exact\treport-exact.example\t$HOME/.fixture-report/exact\texact\tunix\tstandard' >>"$overlay_catalog"
json_overlay="$check_root/home/.fixture-report"
mkdir "$json_overlay"
printf '# fixture\nFIXTURE=<secret-sentinel>\n' >"$check_root/report-warning-target"
for member in 'first hook.env' 'first%20hook.env' $'caf\303\251.env'; do
  ln -s "$check_root/report-warning-target" "$json_overlay/$member"
done
printf '# fixture\n' >"$check_root/report-target"
ln -s "$check_root/report-target" "$json_overlay/exact"
run_json_check "$darwin_chezmoi_data" "$check_config" || fail_test 'Warning-only JSON check failed'
validate_check_fixture_rows || fail_test 'Warning report did not match the catalog'
assert_file_contains "$check_stderr" '[warn] overlay report_fixture:'
assert_file_not_contains "$check_stderr" '<secret-sentinel>'
assert_json_diagnostics_only
# shellcheck disable=SC2016
chezmoi --config="$check_config" execute-template --with-stdin \
  '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if eq .id "overlay.audit" }}{{ printf "%s\t%s\n" .status .detail }}{{ end }}{{ end }}' \
  <"$check_json" >"$check_root/check-status.tsv"
assert_file_contains "$check_root/check-status.tsv" $'ok\tOverlay report_exact: verified.'
assert_file_contains "$check_root/check-status.tsv" $'warn\tOverlay report_fixture/first%20hook.env:'
assert_file_contains "$check_json" 'Overlay report_fixture/first%20hook.env: unresolved placeholder on line 2.'
assert_file_contains "$check_json" 'Overlay report_fixture/first%2520hook.env: unresolved placeholder on line 2.'
# Each non-ASCII byte becomes one two-digit escape on every Bash version.
assert_file_contains "$check_json" 'Overlay report_fixture/caf%C3%A9.env: unresolved placeholder on line 2.'
assert_file_not_contains "$check_json" '<secret-sentinel>'
rm "$json_overlay/"*.env "$json_overlay/exact"
rmdir "$json_overlay"
mv "$check_root/local-overlays.original" "$overlay_catalog"

json_exit=0
FAIL_CHECK=agent run_json_check "$darwin_chezmoi_data" "$check_config" || json_exit=$?
[[ "$json_exit" == 1 ]] || fail_test "A failed JSON agent probe returned $json_exit"
validate_check_fixture_rows || fail_test 'Failed report did not match the catalog'
cut -f1,4,5 "$check_root/check.tsv" >"$check_root/check-subjects.tsv"
assert_file_contains "$check_root/check-subjects.tsv" $'agents.cli\terror\tAgent CLI fixture-core:'
assert_file_contains "$check_stderr" 'failed with exit 29'
assert_file_contains "$check_stderr" '[failed] Checks failed.'
assert_json_diagnostics_only
for json_case in usage unknown-stack unavailable; do
  json_exit=0
  if [[ "$json_case" == usage ]]; then
    run_json_check "$darwin_chezmoi_data" "$check_config" "$full_stacks" wrong || json_exit=$?
    expected_exit=2
  elif [[ "$json_case" == unknown-stack ]]; then
    run_json_check "$darwin_chezmoi_data" "$check_config" 'invalid!stack' || json_exit=$?
    expected_exit=2
    assert_file_contains "$check_stderr" "unknown enabled stack: 'invalid!stack'"
  else
    run_json_check "$darwin_chezmoi_data" "$check_root/missing-config.toml" || json_exit=$?
    expected_exit=1
  fi
  [[ "$json_exit" == "$expected_exit" && ! -s "$check_json" && -s "$check_stderr" ]] \
    || fail_test "Wrong checker streams or exit for $json_case"
done

unknown_stack_exit=0
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" 'invalid!stack' >"$check_root/unknown-stack.log" 2>&1 || unknown_stack_exit=$?
[[ "$unknown_stack_exit" == 2 ]] || fail_test "Expected text checker exit 2, got $unknown_stack_exit"
assert_file_contains "$check_root/unknown-stack.log" "unknown enabled stack: 'invalid!stack'"

check_stack_manifest="$check_root/bootstrap/manifests/stacks.txt"
mv "$check_stack_manifest" "$check_stack_manifest.valid"
printf '%s\n' $'fixture\tFixture' 'invalid row' >"$check_stack_manifest"
json_exit=0
run_json_check "$darwin_chezmoi_data" "$check_config" fixture || json_exit=$?
[[ "$json_exit" == 1 && ! -s "$check_json" ]] || fail_test 'Invalid stack inventory must fail without a JSON report'
assert_file_contains "$check_stderr" 'stacks.txt:2: expected a name and a prompt'
inventory_exit=0
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" fixture >"$check_root/invalid-stack-inventory.log" 2>&1 || inventory_exit=$?
[[ "$inventory_exit" == 1 ]] || fail_test "Expected text checker exit 1 for invalid stack inventory, got $inventory_exit"
assert_file_contains "$check_root/invalid-stack-inventory.log" 'stacks.txt:2: expected a name and a prompt'
mv "$check_stack_manifest.valid" "$check_stack_manifest"

cp "$check_go_manifest" "$check_go_manifest.valid"
go_cases_path="$bootstrap_dir/tests/fixtures/go-tools-manifest-cases.tsv"
expected_go_rejects="$(awk -F '\t' '$1 != "" && $1 !~ /^#/ && $3 == "reject" { count++ } END { print count + 0 }' "$go_cases_path")"
go_rejects_run=0
while IFS=$'\t' read -r go_case go_input go_outcome <&3; do
  [[ -n "$go_case" && "$go_case" != '#'* && "$go_outcome" == reject ]] || continue
  go_rejects_run=$((go_rejects_run + 1))
  invalid_go_row="$(printf '%b' "$go_input")"
  printf '%s\n' 'example.invalid/first@v1.2.3' "$invalid_go_row" >"$check_go_manifest"
  : >"$check_root/calls"
  for go_consumer in install-go-tools.sh check.sh; do
    go_argument="$check_go_manifest"
    if [[ "$go_consumer" == check.sh ]]; then go_argument="$check_config"; fi
    expect_failure "$check_root/go-row.err" run_check_fixture "$darwin_chezmoi_data" \
      bash "$check_root/bootstrap/scripts/$go_consumer" "$go_argument"
    assert_file_contains "$check_root/go-row.err" "$check_go_manifest"
    assert_file_contains "$check_root/go-row.err" "must pin an exact module version"
    assert_file_contains "$check_root/go-row.err" "$invalid_go_row"
    assert_file_not_contains "$check_root/calls" 'selected-go install '
  done
done 3<"$go_cases_path"
[[ "$go_rejects_run" -gt 0 && "$go_rejects_run" -eq "$expected_go_rejects" ]] \
  || fail_test "Executed $go_rejects_run of $expected_go_rejects Go rejection cases through checker and installer"
mv "$check_go_manifest.valid" "$check_go_manifest"

# Keep each binary in its installer-owned directory while corrupting its metadata.
pin_failures=0
go_spec="$(checker_tool_specs go | sed -n '2p')"
go_name="$(go_tool_binary_name "$go_spec")"
go_path="${go_spec%%@*}"
go_version="${go_spec#*@}"
go_owned_binary="$check_go_bin_dir/$go_name"
go_build_info="$check_root/go-build-info/$go_name"
cp "$go_build_info" "$go_build_info.valid"
printf -v go_repair '%s bash %q %q' "$check_repair_path" "$check_root/bootstrap/scripts/install-go-tools.sh" "$check_go_manifest"
for go_problem in version path unreadable malformed; do
  cp "$go_build_info.valid" "$go_build_info"
  failed_probe=""
  case "$go_problem" in
    version)
      write_go_build_info "$go_owned_binary" "$go_path" "${go_version}-wrong" >"$go_build_info"
      diagnostic="module version '${go_version}-wrong', expected '$go_version'"
      ;;
    path)
      write_go_build_info "$go_owned_binary" "$go_path/wrong" "$go_version" >"$go_build_info"
      diagnostic="command path '$go_path/wrong', expected '$go_path'"
      ;;
    unreadable)
      failed_probe="go-build-info-$go_name"
      diagnostic='fixture could not read build info'
      ;;
    malformed)
      sed -n '/^[[:space:]]*path[[:space:]]/p' "$go_build_info.valid" >>"$go_build_info"
      diagnostic='expected one command path and one module version'
      ;;
  esac
  if FAIL_CHECK="$failed_probe" run_check_fixture "$darwin_chezmoi_data" \
    bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/go-$go_problem.log" 2>&1; then
    log_warn "Environment check accepted Go build info with $go_problem failure"
    pin_failures=$((pin_failures + 1))
  else
    assert_file_contains "$check_root/go-$go_problem.log" "$diagnostic"
    assert_checker_repair "$check_root/go-$go_problem.log" 1 "$go_repair"
  fi
done
mv "$go_build_info.valid" "$go_build_info"

optional_uv_tool="$(uv_tool_binary_name "$optional_uv_spec")"
optional_uv_version="${optional_uv_spec#*==}"
printf -v uv_repair '%s DOTFILES_FORCE_REINSTALL=1 bash %q --config %q %q %q' \
  "$check_repair_path" "$check_root/bootstrap/scripts/install-uv-tools.sh" "$check_config" "$check_uv_manifest" "$full_stacks"
cp "$check_root/uv-tool-list" "$check_root/uv-tool-list.valid"
awk -v name="$optional_uv_tool" -v version="${optional_uv_version}.1" \
  '$1 == name { $2 = "v" version } { print }' "$check_root/uv-tool-list.valid" >"$check_root/uv-tool-list"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-pin.log" 2>&1; then
  log_warn 'Environment check accepted a wrong uv version for a selected pin'
  pin_failures=$((pin_failures + 1))
else
  assert_file_contains "$check_root/uv-pin.log" "uv tool $optional_uv_tool: installed version '${optional_uv_version}.1', expected '$optional_uv_version'"
  assert_file_contains "$check_root/uv-pin.log" "$uv_repair"
fi
stacks_without_python="$(read_known_stacks | awk '$0 != "python-tools"' | paste -sd ' ' -)"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" "$stacks_without_python" >"$check_root/uv-optional-off.log" 2>&1
assert_file_contains "$check_root/uv-optional-off.log" 'All checks passed.'

write_go_build_info "$go_owned_binary" "$go_path" "${go_version}-wrong" >"$go_build_info"
expect_completed_check_failure "$check_root/go-and-uv-pins.log" '2 failed checks'
assert_file_contains "$check_root/go-and-uv-pins.log" "Go tool $go_name: module version '${go_version}-wrong', expected '$go_version'"
assert_file_contains "$check_root/go-and-uv-pins.log" "uv tool $optional_uv_tool: installed version '${optional_uv_version}.1', expected '$optional_uv_version'"
write_go_build_info "$go_owned_binary" "$go_path" "$go_version" >"$go_build_info"

awk '$1 != "fixture-unpinned"' "$check_root/uv-tool-list.valid" >"$check_root/uv-tool-list"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-not-listed.log" 2>&1; then
  log_warn 'Environment check accepted an unpinned uv executable absent from the inventory'
  pin_failures=$((pin_failures + 1))
else
  assert_file_contains "$check_root/uv-not-listed.log" 'uv tool fixture-unpinned: not listed by uv tool list'
fi
mv "$check_root/uv-tool-list.valid" "$check_root/uv-tool-list"
[[ "$pin_failures" == 0 ]] || fail_test "$pin_failures ecosystem metadata checks unexpectedly passed"
[[ "$(grep -Fxc 'mise which go' "$check_root/global-toolchain.calls")" == 1 ]] \
  || fail_test 'Environment check must resolve the global Go once'
[[ "$(grep -Fxc 'selected-go env GOBIN' "$check_root/global-toolchain.calls")" == 1 ]] \
  || fail_test 'Environment check must query the Go install directory once'
while IFS= read -r tool_spec; do
  command_name="$(go_tool_binary_name "$tool_spec")"
  [[ "$(grep -Fxc "selected-go version -m $check_go_bin_dir/$command_name" "$check_root/global-toolchain.calls")" == 1 ]] \
    || fail_test "Environment check must read build info for $command_name once"
done < <(checker_tool_specs go)
[[ "$(grep -Fxc 'selected-uv tool list' "$check_root/global-toolchain.calls")" == 1 ]] \
  || fail_test 'Environment check must read the selected uv inventory once'

CHECK_GOFLAGS=-json run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/go-flags.log" 2>&1 \
  || fail_test "Environment check must read Go build info as text: $(cat "$check_root/go-flags.log")"
assert_file_contains "$check_root/go-flags.log" 'All checks passed.'

FAIL_CHECK=uv-tool-list expect_completed_check_failure "$check_root/uv-tool-list.log" '1 failed check'
assert_file_contains "$check_root/uv-tool-list.log" 'could not list installed uv tools (exit 75).'
assert_file_contains "$check_root/uv-tool-list.log" 'fixture uv tool list failed'
FAIL_CHECK=uv-inventory-parser expect_completed_check_failure "$check_root/uv-parser.log" '1 failed check'
assert_file_contains "$check_root/uv-parser.log" 'uv tool fixture-unpinned: could not parse uv tool list.'
assert_file_contains "$check_root/uv-parser.log" 'fixture uv inventory parser failed'

for check_platform in "${hook_platforms[@]}"; do
  check_platform_name="${check_platform%%|*}"
  [[ "$check_platform_name" != unsupported ]] || continue
  : >"$check_root/calls"
  check_log="$check_root/$check_platform_name.log"
  run_check_fixture "${check_platform#*|}" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_log" 2>&1
  assert_file_contains "$check_log" 'All checks passed.'
  assert_file_contains "$check_log" 'Core tools in this environment:'
  assert_file_contains "$check_log" 'smoke-runtime'
  assert_file_not_contains "$check_log" "$plain_next_label Reload your shell"
  assert_file_contains "$check_root/calls" "--config=$check_config"
  assert_file_contains "$check_root/calls" "completion stacks=$full_stacks"
  case "$check_platform_name" in
    macos)
      assert_file_contains "$check_root/calls" 'brew bundle check'
      completion_platform=darwin
      ;;
    arch)
      assert_file_contains "$check_root/calls" 'pacman -Q'
      completion_platform=linux
      ;;
    *)
      assert_file_contains "$check_root/calls" 'dpkg-query -W'
      completion_platform=linux
      ;;
  esac
  assert_file_contains "$check_root/calls" "completions $completion_platform"
  case "$check_platform_name" in
    macos | ubuntu | arch)
      assert_file_contains "$check_root/calls" 'ghostty +validate-config'
      assert_file_contains "$check_root/calls" 'fixture-ui --version'
      ;;
    *)
      assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
      assert_file_not_contains "$check_root/calls" 'fixture-ui --version'
      ;;
  esac
done

# Two missing entries for each Linux layer must yield one command per manifest.
# Exercise both Brewfiles independently through the same summary.
for package_manager in apt pacman; do
  for package_layer in system desktop; do
    printf '\n%s\n' fixture-package-first fixture-package-second >>"$check_root/bootstrap/manifests/$package_layer/$package_manager-packages.txt"
  done
done
for check_platform in "${hook_platforms[@]}"; do
  case "${check_platform%%|*}" in
    macos)
      package_manager=brew
      package_file=Brewfile
      ;;
    ubuntu)
      package_manager=apt
      package_file=apt-packages.txt
      ;;
    arch)
      package_manager=pacman
      package_file=pacman-packages.txt
      ;;
    *) continue ;;
  esac
  check_log="$check_root/$package_manager-repairs.log"
  if FAIL_CHECK=packages run_check_fixture "${check_platform#*|}" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_log" 2>&1; then
    fail_test "Checker accepted missing $package_manager packages"
  fi
  repair_number=0
  for package_layer in system desktop; do
    repair_number=$((repair_number + 1))
    printf -v repair 'bash %q %q' "$check_root/bootstrap/scripts/install-$package_manager-packages.sh" \
      "$check_root/bootstrap/manifests/$package_layer/$package_file"
    assert_checker_repair "$check_log" "$repair_number" "$repair"
  done
  if [[ "$package_manager" != brew ]]; then
    assert_file_contains "$check_log" "$plain_missing_label fixture-package-first"
    assert_file_contains "$check_log" "$plain_missing_label fixture-package-second"
  fi
  assert_file_not_contains "$check_log" "$plain_next_label 3."
  assert_file_contains "$check_log" "$plain_next_label Re-run the environment check after repairing."
done

# Exercise quoting and order with missing shell assets, managed files and fonts.
mv "$check_omz_dir" "$check_omz_dir.saved"
for missing_config in mise/config.toml ghostty/config.ghostty; do
  mv "$check_root/home/.config/$missing_config" "$check_root/home/.config/$missing_config.saved"
done
rm -f "$check_root/completion-repair-args"
check_log="$check_root/asset-repairs.log"
if FAIL_CHECK=assets run_check_fixture "$supported_linux_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" "$full_stacks" true >"$check_log" 2>&1; then
  fail_test 'Checker accepted missing shell and desktop assets'
fi
printf -v repair '%q apply %q %q' "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config"
assert_checker_repair "$check_log" 1 "$repair"
json_exit=0
FAIL_CHECK=assets run_json_check "$darwin_chezmoi_data" "$check_config" "$full_stacks" true || json_exit=$?
[[ "$json_exit" == 1 ]] || fail_test 'Missing managed assets did not fail the JSON checker'
mise_asset_repair="$(chezmoi --config="$check_config" execute-template --with-stdin \
  '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if hasPrefix "mise toolchain:" .detail }}{{ .repair }}{{ end }}{{ end }}' <"$check_json")"
[[ "$mise_asset_repair" == "$repair" ]] || fail_test 'Missing managed mise config did not report a targeted apply'
printf -v repair 'bash %q %q' "$check_root/bootstrap/scripts/install-oh-my-zsh-assets.sh" \
  "$check_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt"
assert_checker_repair "$check_log" 2 "$repair"
completion_manifest="$check_root/bootstrap/manifests/shell/completions.txt"
printf -v repair '%s bash %q install linux %q %q' "$check_repair_path" "$check_root/bootstrap/scripts/install-shell-completions.sh" \
  "$completion_manifest" "$full_stacks"
assert_checker_repair "$check_log" 3 "$repair"
[[ ! -e "$check_root/completion-repair-args" ]] || fail_test 'Checker ran the completion installer'
repair_command="$(read_checker_repair "$check_log" 3)"
run_check_fixture "$supported_linux_chezmoi_data" bash -c "$repair_command"
[[ "$(cat "$check_root/completion-repair-args")" == "$(printf '%s\n' linux "$completion_manifest" "$full_stacks")" ]] \
  || fail_test 'Completion repair lost the checker arguments'
printf -v repair 'bash %q %q' "$check_root/bootstrap/scripts/install-maple-mono-font.sh" \
  "$check_root/bootstrap/manifests/desktop/maple-mono-nf-cn.env"
assert_checker_repair "$check_log" 4 "$repair"
assert_file_not_contains "$check_log" "$plain_next_label 5."
mv "$check_omz_dir.saved" "$check_omz_dir"
for missing_config in mise/config.toml ghostty/config.ghostty; do
  mv "$check_root/home/.config/$missing_config.saved" "$check_root/home/.config/$missing_config"
done

# Execute both oh-my-zsh repairs against a local origin and no plugin remotes.
check_zsh_manifest="$check_root/bootstrap/manifests/shell/oh-my-zsh-plugins.txt"
mv "$check_zsh_manifest" "$check_zsh_manifest.saved"
: >"$check_zsh_manifest"
mkdir "$check_root/omz-origin"
git -C "$check_root/omz-origin" init --quiet
printf '# fixture entry point\n' >"$check_root/omz-origin/oh-my-zsh.sh"
printf '# tracked fixture file\n' >"$check_root/omz-origin/tracked"
git -C "$check_root/omz-origin" add -- oh-my-zsh.sh tracked
git -C "$check_root/omz-origin" -c user.name=Fixture -c user.email=fixture@example.invalid \
  -c commit.gpgsign=false commit --quiet -m 'Add fixture entry point'
mv "$check_omz_dir" "$check_omz_dir.saved"
check_log="$check_root/no-omz.log"
expect_completed_check_failure "$check_log" '1 failed check'
printf -v repair 'bash %q %q' "$check_root/bootstrap/scripts/install-oh-my-zsh-assets.sh" "$check_zsh_manifest"
assert_checker_repair "$check_log" 1 "$repair"
repair_command="$(read_checker_repair "$check_log" 1)"
run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
[[ -d "$check_omz_dir/.git" && -f "$check_omz_dir/oh-my-zsh.sh" ]] || fail_test 'The shell asset repair did not clone oh-my-zsh'

printf '# local tracked edit\n' >"$check_omz_dir/tracked"
printf '# untracked fixture file\n' >"$check_omz_dir/local"
rm "$check_omz_dir/oh-my-zsh.sh"
check_log="$check_root/damaged-omz.log"
expect_completed_check_failure "$check_log" '1 failed check'
[[ ! -e "$check_omz_dir/oh-my-zsh.sh" ]] || fail_test 'Checker restored oh-my-zsh before the operator ran the repair'
repair_command="$(read_checker_repair "$check_log" 1)"
run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
cmp "$check_root/omz-origin/oh-my-zsh.sh" "$check_omz_dir/oh-my-zsh.sh"
[[ "$(cat "$check_omz_dir/tracked")" == '# local tracked edit' ]] || fail_test 'The shell asset repair overwrote a tracked edit'
[[ "$(cat "$check_omz_dir/local")" == '# untracked fixture file' ]] || fail_test 'The shell asset repair overwrote an untracked file'
mv "$check_omz_dir" "$check_root/omz-repaired"
mkdir "$check_omz_dir"
printf '# incomplete local directory\n' >"$check_omz_dir/local"
check_log="$check_root/incomplete-omz.log"
expect_completed_check_failure "$check_log" '1 failed check'
assert_file_contains "$check_log" "Move '$check_omz_dir' aside, then run"
json_exit=0
run_json_check "$darwin_chezmoi_data" "$check_config" || json_exit=$?
[[ "$json_exit" == 1 ]] || fail_test 'Conflicting Oh My Zsh directory did not fail the JSON checker'
# shellcheck disable=SC2016
zsh_conflict="$(chezmoi --config="$check_config" execute-template --with-stdin \
  '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if eq .id "shell.assets" }}{{ .detail }}{{ "\n" }}{{ .repair | mustToJson }}{{ end }}{{ end }}' <"$check_json")"
printf -v zsh_installer 'bash %q %q' "$check_root/bootstrap/scripts/install-oh-my-zsh-assets.sh" "$check_zsh_manifest"
expected_conflict="Move '$check_omz_dir' aside, then run \`$zsh_installer\`."
assert_file_contains "$check_log" "$expected_conflict"
[[ "$zsh_conflict" == "$expected_conflict"$'\n'null ]] \
  || fail_test 'Oh My Zsh conflict did not report the text repair guidance and a null JSON repair'
[[ -f "$check_omz_dir/local" ]] || fail_test 'Checker changed an incomplete oh-my-zsh directory'
mv "$check_omz_dir" "$check_root/omz-incomplete"
mv "$check_omz_dir.saved" "$check_omz_dir"
mv "$check_zsh_manifest.saved" "$check_zsh_manifest"

# The constructed PATH must select installer-owned binaries. Symlinks to the
# same file pass, but distinct same-name executables must fail for both layers.
mkdir -p "$check_root/home/.local/bin"
for tool_manifest_kind in go uv; do
  tool_spec="$(checker_tool_specs "$tool_manifest_kind" | sed -n '1p')"
  command_name="$("${tool_manifest_kind}_tool_binary_name" "$tool_spec")"
  case "$tool_manifest_kind" in
    go) check_owned_bin="$check_go_bin_dir" ;;
    uv) check_owned_bin="$check_root/uv-bin" ;;
  esac
  shadow_path="$check_root/home/.local/bin/$command_name"
  cp "$check_owned_bin/$command_name" "$shadow_path"
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/shadow.log" 2>&1; then
    fail_test "environment check must reject a shadowed $tool_manifest_kind tool"
  fi
  assert_file_contains "$check_root/shadow.log" "$command_name is shadowed: PATH selects $shadow_path; expected $check_owned_bin/$command_name"
  assert_file_contains "$check_root/shadow.log" "$plain_failed_label Checks failed. (1 failed check)"
  rm "$shadow_path"
  ln -s "$check_owned_bin/$command_name" "$shadow_path"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/alias.log" 2>&1
  assert_file_contains "$check_root/alias.log" 'All checks passed.'
  rm "$shadow_path"
  mv "$check_owned_bin/$command_name" "$check_owned_bin/$command_name.saved"
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/missing-tool.log" 2>&1; then
    fail_test "environment check must reject a missing $tool_manifest_kind tool"
  fi
  assert_file_contains "$check_root/missing-tool.log" "$plain_missing_label $command_name"
  assert_file_contains "$check_root/missing-tool.log" "$plain_failed_label Checks failed. (1 failed check)"
  assert_file_not_contains "$check_root/missing-tool.log" 'is shadowed:'
  case "$tool_manifest_kind" in
    go) repair="$go_repair" ;;
    uv) repair="$uv_repair" ;;
  esac
  assert_checker_repair "$check_root/missing-tool.log" 1 "$repair"
  mv "$check_owned_bin/$command_name.saved" "$check_owned_bin/$command_name"
done
checker_omd="$check_root/home/.local/bin/omd"
printf -v checker_omd_repair '%q apply %q %q' "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config"
mv "$checker_omd" "$checker_omd.saved"
for invalid_omd in missing non-executable symlink directory; do
  case "$invalid_omd" in
    symlink) ln -s "$checker_omd.saved" "$checker_omd" ;;
    directory) mkdir "$checker_omd" ;;
    non-executable)
      cp "$checker_omd.saved" "$checker_omd"
      chmod 0644 "$checker_omd"
      ;;
  esac
  expect_completed_check_failure "$check_root/omd-$invalid_omd.log" '1 failed check'
  json_exit=0
  run_json_check "$darwin_chezmoi_data" "$check_config" || json_exit=$?
  [[ "$json_exit" == 1 ]] || fail_test "JSON checker accepted $invalid_omd omd launcher"
  validate_check_fixture_rows || fail_test "Invalid JSON report for $invalid_omd omd launcher"
  # shellcheck disable=SC2016
  omd_json_repair="$(chezmoi --config="$check_config" execute-template --with-stdin \
    '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if eq .id "managed.omd" }}{{ .repair | mustToJson }}{{ end }}{{ end }}' <"$check_json")"
  if [[ "$invalid_omd" == symlink || "$invalid_omd" == directory ]]; then
    assert_file_contains "$check_root/omd-$invalid_omd.log" "Expected an executable regular file for omd launcher at '$checker_omd'. Move any conflicting entry aside before applying."
    assert_file_not_contains "$check_root/omd-$invalid_omd.log" 'Repair commands for failed checks'
    [[ "$omd_json_repair" == null ]] || fail_test "Conflicting $invalid_omd omd launcher emitted repair: $omd_json_repair"
    assert_file_contains "$check_json" 'Managed omd launcher: move the conflicting entry aside before applying.'
  else
    assert_file_contains "$check_root/omd-$invalid_omd.log" "Expected an executable omd launcher at '$checker_omd'."
    assert_checker_repair "$check_root/omd-$invalid_omd.log" 1 "$checker_omd_repair"
    [[ "$omd_json_repair" == "$(json_string "$checker_omd_repair")" ]] \
      || fail_test "Missing/non-executable $invalid_omd omd launcher emitted wrong repair: $omd_json_repair"
  fi
  case "$invalid_omd" in
    directory) rmdir "$checker_omd" ;;
    *) rm -f "$checker_omd" ;;
  esac
done
mv "$checker_omd.saved" "$checker_omd"

mv "$check_go_bin_dir" "$check_go_bin_dir.saved"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/no-gobin.log" 2>&1; then
  fail_test 'Checker accepted missing Go tools'
fi
[[ ! -e "$check_go_bin_dir" ]] || fail_test 'Checker created the Go install directory'
assert_checker_repair "$check_root/no-gobin.log" 1 "$go_repair"
assert_file_not_contains "$check_root/no-gobin.log" "$plain_next_label 2."
mv "$check_go_bin_dir.saved" "$check_go_bin_dir"

# The caller cannot resolve chezmoi or mise, but the checker can. Execute the
# printed commands in that same caller environment, including a pinned uv tool
# with a healthy environment and no launcher.
check_local_bin="$check_root/home/.local/bin"
mv "$check_stub_bin/chezmoi" "$check_stub_bin/mise" "$check_local_bin/"
check_system_path="$check_root/system-bin"
mkdir "$check_system_path"
for utility in cat cp cut dirname grep mkdir mktemp rm sed tr; do
  ln -s "$(command -v "$utility")" "$check_system_path/$utility"
done
CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash -c '
  if command -v chezmoi || command -v mise; then exit 1; fi
'
uv_healthy_dir="$check_root/uv-tools/$optional_uv_tool"
mkdir -p "$uv_healthy_dir/bin"
ln -s "$check_root/python" "$uv_healthy_dir/bin/python"
printf 'version_info = %s.final.0\n' "$("$check_root/python")" >"$uv_healthy_dir/pyvenv.cfg"
grep -Fxq "$optional_uv_tool v$optional_uv_version" "$check_root/uv-tool-list"
rm "$go_owned_binary" "$check_root/uv-bin/$optional_uv_tool"
check_log="$check_root/stripped-path.log"
CHECK_CHEZMOI_EXECUTABLE='' expect_completed_check_failure "$check_log" '2 failed checks'
[[ ! -e "$go_owned_binary" && ! -e "$check_root/uv-bin/$optional_uv_tool" ]] || fail_test 'Checker ran a repair automatically'
for repair_number in 1 2; do
  repair_command="$(read_checker_repair "$check_log" "$repair_number")"
  CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
done
[[ -x "$go_owned_binary" ]] || fail_test 'Printed Go repair did not restore its launcher on a stripped PATH'
[[ -x "$check_root/uv-bin/$optional_uv_tool" ]] || fail_test 'Printed uv repair skipped a healthy pin with a missing launcher'
CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/stripped-path-recheck.log" 2>&1
assert_file_contains "$check_root/stripped-path-recheck.log" 'All checks passed.'

check_log="$check_root/stripped-path-mise.log"
FAIL_CHECK=overlay-go CHECK_CHEZMOI_EXECUTABLE='' expect_completed_check_failure "$check_log" '1 failed check'
printf -v repair '(cd / && %q install)' "$check_local_bin/mise"
assert_checker_repair "$check_log" 1 "$repair"
repair_command="$(read_checker_repair "$check_log" 1)"
CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
check_log="$check_root/stripped-path-chezmoi.log"
if CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_root/missing config.toml" >"$check_log" 2>&1; then
  fail_test 'Checker accepted a missing chezmoi configuration on a stripped PATH'
fi
printf -v repair '%q init %q %q' "$check_local_bin/chezmoi" "--source=$check_root" "--config=$check_root/missing config.toml"
assert_checker_repair "$check_log" 1 "$repair"
repair_command="$(read_checker_repair "$check_log" 1)"
FAIL_CHECK=repair-path CHECK_CHEZMOI_EXECUTABLE='' run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
mv "$check_local_bin/chezmoi" "$check_local_bin/mise" "$check_stub_bin/"
check_system_path=/usr/bin:/bin
mv "$uv_healthy_dir" "$check_root/uv-repaired-env"

# A consistent uv environment must still match the Python selected by mise.
uv_check_name="$(uv_tool_binary_name "$(checker_tool_specs uv | sed -n '1p')")"
mkdir -p "$check_root/uv-tools/$uv_check_name/bin"
printf '#!/bin/sh\necho 3.12.9\n' >"$check_root/uv-tools/$uv_check_name/bin/python"
chmod +x "$check_root/uv-tools/$uv_check_name/bin/python"
printf 'version_info = 3.12.9.final.0\n' >"$check_root/uv-tools/$uv_check_name/pyvenv.cfg"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-python.log" 2>&1; then
  fail_test "environment check must reject a uv tool on another Python"
fi
assert_file_contains "$check_root/uv-python.log" 'runs Python 3.12.9 but mise selects Python 3.13.16'
ln -sf "$check_root/python" "$check_root/uv-tools/$uv_check_name/bin/python"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$uv_check_name/pyvenv.cfg"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/uv-python-matched.log" 2>&1
assert_file_contains "$check_root/uv-python-matched.log" 'All checks passed.'
# Re-run the repair hints using a config from outside the checkout and a saved
# choice opposite to the effective choice. The configured source is unusable.
repair_config="$check_root/home/repair inputs.toml"
repair_manifest="$check_uv_manifest"
repair_core_tool="$(uv_tool_binary_name "$core_uv_spec")"
repair_python_tool="$optional_uv_tool"
for repair_tool in "$repair_python_tool" "$repair_core_tool"; do
  mkdir -p "$check_root/uv-tools/$repair_tool/bin"
  ln -sf "$check_root/python" "$check_root/uv-tools/$repair_tool/bin/python"
  printf 'version_info = 3.12.9.final.0\n' >"$check_root/uv-tools/$repair_tool/pyvenv.cfg"
done
for repair_effective in python-tools ""; do
  if [[ -n "$repair_effective" ]]; then repair_saved=false; else repair_saved=true; fi
  {
    printf 'sourceDir = "%s/wrong-source"\n[data]\ndesktopBaseline = true\n' "$check_root"
    stack_fixture_data toml true "python-tools=$repair_saved" agents=false
  } >"$repair_config"
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$repair_config" \
    "$repair_effective" >"$check_root/uv-repair.out" 2>"$check_root/uv-repair.err"; then
    fail_test 'Checker accepted a uv tool that needs repair'
  fi
  repair_command="$(read_checker_repair "$check_root/uv-repair.out" 1)"
  [[ -n "$repair_command" ]] || fail_test 'Checker did not print a uv repair command'
  assert_file_not_contains "$check_root/uv-repair.out" "$plain_next_label 2."
  assert_file_not_contains "$check_root/uv-repair.err" "$plain_next_label"
  printf -v repair_config_quoted '%q' "$repair_config"
  assert_file_contains "$check_root/uv-repair.out" "--config $repair_config_quoted"
  : >"$check_root/uv-installs"
  run_check_fixture "$darwin_chezmoi_data" bash -c "$repair_command"
  [[ "$(<"$check_root/uv-installs")" == "$(read_uv_tool_requirements "$repair_manifest" "$repair_effective")" ]] \
    || fail_test 'Repair command changed the effective uv selection'
  : >"$check_root/uv-installs"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/install-uv-tools.sh" \
    --config "$repair_config" "$repair_manifest"
  repair_saved_stacks=""
  if [[ "$repair_saved" == true ]]; then repair_saved_stacks=python-tools; fi
  [[ "$(<"$check_root/uv-installs")" == "$(read_uv_tool_requirements "$repair_manifest" "$repair_saved_stacks")" ]] \
    || fail_test 'Standalone uv installer did not use its checkout and selected config'
done
# The disabled optional environments may stay stale while the direct check is clean.
{
  printf '[data]\ndesktopBaseline = true\n'
  stack_fixture_data toml true python-tools=false agents=false
} >"$repair_config"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$repair_core_tool/pyvenv.cfg"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$repair_config" \
  >"$check_root/python-off-direct.log" 2>&1
assert_file_contains "$check_root/python-off-direct.log" 'All checks passed.'
assert_file_not_contains "$check_root/python-off-direct.log" "uv tool $repair_python_tool:"
printf 'version_info = 3.13.16.final.0\n' >"$check_root/uv-tools/$repair_python_tool/pyvenv.cfg"

# The uv checks share one manifest read. A failed open must be reported
# as a check failure, with neither the executable nor environment check run.
if [[ "$(id -u)" != 0 ]]; then
  : >"$check_root/calls"
  chmod 000 "$repair_manifest"
  unreadable_check_status=0
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/unreadable-uv.log" 2>&1 || unreadable_check_status=$?
  chmod 600 "$repair_manifest"
  [[ "$unreadable_check_status" != 0 ]] || fail_test 'Checker accepted an unreadable uv manifest'
  assert_file_contains "$check_root/unreadable-uv.log" "could not read uv tool manifest: $repair_manifest"
  assert_file_contains "$check_root/unreadable-uv.log" "$plain_failed_label Checks failed. (1 failed check)"
  assert_file_not_contains "$check_root/unreadable-uv.log" "[ok] $uv_check_name"
  if grep -Eq '^(selected-uv|PATH uv) tool dir( --bin)?$' "$check_root/calls"; then
    fail_test 'An unreadable manifest reached a uv directory probe'
  fi
fi

# Check the recovery instructions for missing files and invalid saved choices
# with default config discovery and with an explicit config path.
mv "$check_config" "$check_config.saved"
assert_direct_check_config_failure() {
  local case_name="$1" diagnostic="$2" mode="" error_file="" output_file="" command="" apply_command="" action=edit-config
  [[ "$case_name" != missing ]] || action=init
  local config_args=()
  for mode in default explicit; do
    config_args=()
    printf -v command '%q %s %q' "$check_stub_bin/chezmoi" "$action" "--source=$check_root"
    printf -v apply_command '%q apply %q' "$check_stub_bin/chezmoi" "--source=$check_root"
    if [[ "$mode" == explicit ]]; then
      config_args=("$check_config")
      printf -v command '%s %q' "$command" "--config=$check_config"
      printf -v apply_command '%s %q' "$apply_command" "--config=$check_config"
    fi
    error_file="$check_root/$case_name-$mode.err"
    output_file="$check_root/$case_name-$mode.out"
    if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
      ${config_args[@]+"${config_args[@]}"} >"$output_file" 2>"$error_file"; then
      fail_test "Checker accepted $case_name in $mode mode"
    fi
    assert_file_contains "$output_file" "$plain_next_label Re-run the environment check after repairing."
    assert_file_not_contains "$error_file" "$plain_next_label"
    if [[ "$case_name" == missing ]]; then
      assert_file_contains "$error_file" "Run 'chezmoi init' first."
      assert_checker_repair "$output_file" 1 "$command"
    else
      assert_file_contains "$output_file" "$plain_next_label $command"
      assert_file_contains "$output_file" "$plain_next_label $apply_command"
      assert_file_contains "$output_file" "Save a private config copy before using 'chezmoi init'"
      assert_file_not_contains "$error_file" "Run 'chezmoi init' first."
    fi
    [[ -z "$diagnostic" ]] || assert_file_contains "$error_file" "$diagnostic"
    assert_file_not_contains "$error_file" 'Bootstrap step failed (exit'
    assert_file_not_contains "$error_file" 'map has no entry'
    assert_file_not_contains "$error_file" "$plain_failed_label Checks failed."
  done
}

assert_direct_check_config_failure missing ""
printf '[data]\n' >"$check_config"
assert_direct_check_config_failure uninitialized ""
sed '/^desktopBaseline =/d' "$check_config.saved" >"$check_config"
assert_direct_check_config_failure missing-desktop desktopBaseline
sed 's/^desktopBaseline = .*/desktopBaseline = "false"/' "$check_config.saved" >"$check_config"
assert_direct_check_config_failure invalid-desktop 'boolean desktopBaseline'
for stack_key in $full_stacks; do
  sed "/^$stack_key =/d" "$check_config.saved" >"$check_config"
  assert_direct_check_config_failure "missing-$stack_key" "stacks.$stack_key"
  sed "s/^$stack_key =.*/$stack_key = \"false\"/" "$check_config.saved" >"$check_config"
  assert_direct_check_config_failure "invalid-$stack_key" "stacks.$stack_key"
done
mv "$check_config.saved" "$check_config"

# A shell without user-local binaries on PATH must still find chezmoi after
# shared PATH setup. An explicitly selected binary must also supply its version.
mkdir -p "$check_root/home/.local/bin"
rm "$check_stub_bin/chezmoi"
ln -s "$check_stub_bin/check-tool" "$check_root/home/.local/bin/chezmoi"
CHECK_CHEZMOI_EXECUTABLE="" run_check_fixture "$darwin_chezmoi_data" \
  bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/path.log" 2>&1
assert_file_contains "$check_root/path.log" 'All checks passed.'
rm "$check_root/home/.local/bin/chezmoi"
ln -s "$check_stub_bin/check-tool" "$check_root/selected-chezmoi"
: >"$check_root/calls"
CHECK_CHEZMOI_EXECUTABLE="$check_root/selected-chezmoi" run_check_fixture "$darwin_chezmoi_data" \
  bash "$check_root/bootstrap/scripts/check.sh" "$check_config" >"$check_root/selected.log" 2>&1
assert_file_contains "$check_root/selected.log" 'All checks passed.'
assert_file_contains "$check_root/calls" 'selected-chezmoi --version'
ln -s check-tool "$check_stub_bin/chezmoi"

# A persisted opt-out suppresses desktop checks even on a supported platform.
write_checker_config false true
: >"$check_root/calls"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/opt-out.log" 2>&1
assert_file_contains "$check_root/opt-out.log" 'All checks passed.'
assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
write_checker_config true true
for failed_check in mise ghostty python uv go; do
  : >"$check_root/calls"
  if FAIL_CHECK="$failed_check" run_check_fixture "$darwin_chezmoi_data" \
    bash "$check_root/bootstrap/scripts/check.sh" "$check_config" \
    >"$check_root/failure.out" 2>"$check_root/failure.err"; then
    fail_test "environment check must fail when $failed_check fails"
  fi
  assert_file_contains "$check_root/failure.err" "$plain_failed_label Checks failed."
  assert_file_contains "$check_root/failure.err" 'What to try next:'
  assert_file_not_contains "$check_root/failure.err" "$plain_next_label"
  assert_file_contains "$check_root/failure.out" "$plain_next_label Re-run the environment check after repairing."
  assert_file_not_contains "$check_root/failure.out" 'All checks passed.'
  if [[ "$failed_check" == mise ]]; then
    warning_label="$(output_label stderr warn)"
    awk -v header="  $warning_label mise could not inspect the configured toolchain" '
      $0 == "    second diagnostic line" && last == "    fixture mise failure" && previous == header { found = 1 }
      { previous = last; last = $0 }
      END { exit !found }
    ' "$check_root/failure.err" || fail_test "mise probe details must follow their stderr header"
  elif [[ "$failed_check" == uv ]]; then
    assert_file_contains "$check_root/failure.err" 'could not resolve the mise-selected uv'
    assert_file_contains "$check_root/calls" 'completions darwin'
    assert_file_not_contains "$check_root/calls" 'PATH uv'
    assert_file_not_contains "$check_root/calls" 'selected-uv tool'
  fi
done
expect_failure "$check_root/usage.err" bash "$script_dir/check.sh" extra extra extra extra
assert_file_contains "$check_root/usage.err" "$plain_error_label"
for invalid_desktop_choice in bogus ''; do
  desktop_arg_status=0
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" '' "$invalid_desktop_choice" >/dev/null 2>"$check_root/desktop-arg.err" || desktop_arg_status=$?
  [[ "$desktop_arg_status" -eq 2 ]] || fail_test "Invalid desktop choice '$invalid_desktop_choice' must exit 2"
  assert_file_contains "$check_root/desktop-arg.err" 'Invalid desktop baseline choice:'
done
# Render the hook with explicit selections, independently of the saved config.
render_check_fixture_hook() {
  chezmoi --source="$repo_root" \
    --override-data "{\"desktopBaseline\":${2:-true},\"stacks\":$1,\"chezmoi\":{\"os\":\"darwin\",\"sourceDir\":\"$check_root\",\"configFile\":\"$check_config\"}}" \
    execute-template --file "$repo_root/.chezmoiscripts/run_after_60-check.sh.tmpl" \
    >"$check_root/hook.sh"
}
for saved_desktop in true false; do
  effective_desktop=true
  if [[ "$saved_desktop" == true ]]; then effective_desktop=false; fi
  sed "s/^desktopBaseline = .*/desktopBaseline = $saved_desktop/" "$check_config" >"$check_config.tmp"
  mv "$check_config.tmp" "$check_config"
  render_check_fixture_hook "$full_stacks_json" "$effective_desktop"
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/desktop-hook.log" 2>&1
  assert_file_contains "$check_root/desktop-hook.log" 'All checks passed.'
  assert_managed_selection "$effective_desktop" "$full_stacks_json"
  if [[ "$effective_desktop" == true ]]; then
    assert_file_contains "$check_root/calls" 'fixture-ui --version'
    assert_file_contains "$check_root/calls" 'ghostty +validate-config'
  else
    assert_file_not_contains "$check_root/calls" 'fixture-ui --version'
    assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
  fi
  : >"$check_root/calls"
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" >"$check_root/desktop-standalone.log" 2>&1
  assert_file_contains "$check_root/desktop-standalone.log" 'All checks passed.'
  if [[ "$saved_desktop" == true ]]; then
    assert_file_contains "$check_root/calls" 'fixture-ui --version'
    assert_file_contains "$check_root/calls" 'ghostty +validate-config'
  else
    assert_file_not_contains "$check_root/calls" 'fixture-ui --version'
    assert_file_not_contains "$check_root/calls" 'ghostty +validate-config'
  fi
done
sed 's/^desktopBaseline = .*/desktopBaseline = true/' "$check_config" >"$check_config.tmp"
mv "$check_config.tmp" "$check_config"
render_check_fixture_hook "$full_stacks_json"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/hook.log" 2>&1
assert_file_contains "$check_root/hook.log" 'All checks passed.'
assert_file_contains "$check_root/hook.log" "$plain_next_label Reload your shell"

assert_file_contains "$check_root/hook.log" 'fixture agent version'
assert_file_contains "$check_root/hook.log" 'Agent launchers verified (sign-in untested). Optional secrets overlay: absent.'

smoke_phase "Auditing local overlays through the checker..."
checker_overlay_path() {
  local location=""
  location="$(local_overlay_location "$1")"
  HOME="$check_root/home" XDG_CONFIG_HOME="$check_root/home/.config" local_overlay_expand "$location" exact
}
run_overlay_check() {
  run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
    "$check_config" "$full_stacks" true
}
expect_overlay_check_failure() {
  local status=0
  run_overlay_check >"$check_root/overlay.log" 2>&1 || status=$?
  [[ "$status" == 1 ]] || fail_test "Expected overlay check exit 1, got $status"
}

checker_bootstrap_path="$(checker_overlay_path bootstrap_env)"
mkdir -p "${checker_bootstrap_path%/*}"
printf '%s\n' 'DOTFILES_FORCE_REINSTALL=1' >"$check_root/bootstrap-target"
cat >"$check_stub_bin/apt-get" <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >>"$CHECK_ROOT/package.calls"
if [ "$1" = install ]; then touch "$HOME/.package-target"; fi
EOF
cat >"$check_stub_bin/sudo" <<'EOF'
#!/bin/sh
if [ "$*" = -v ]; then exit 0; fi
[ "$1" = env ] && [ "$3" = apt-get ] || exit 99
exec "$@"
EOF
chmod +x "$check_stub_bin/apt-get" "$check_stub_bin/sudo"
printf 'fixture-package\n' >"$check_root/bootstrap-packages.txt"

chezmoi --source="$smoke_source" execute-template \
  --file "$smoke_source/.chezmoiscripts/run_before_00-banner.sh.tmpl" >"$tmp_dir/xdg-banner.sh"
stage_banner_fixture "$tmp_dir/xdg-banner.sh"
render_smoke_hook run_onchange_after_20-install-system-packages \
  "$tmp_dir/hook-debian-run_onchange_after_20-install-system-packages.sh" "$debian_chezmoi_data"

run_bootstrap_entrypoint() {
  case "$1" in
    common)
      # Test the explicit source status independently of errexit.
      # shellcheck disable=SC2016
      run_check_fixture "$darwin_chezmoi_data" bash -c 'source "$1" || exit "$?"; printf "%s\n" "${DOTFILES_FORCE_REINSTALL:-unset}"' _ "$script_dir/common.sh"
      ;;
    hook-00)
      run_check_fixture "$darwin_chezmoi_data" "$(command -v chezmoi)" --config="$banner_config" \
        --source="$banner_source" --destination="$check_root/home" \
        --persistent-state="$check_root/banner-state.boltdb" apply --force
      ;;
    hook-20)
      run_check_fixture "$supported_linux_chezmoi_data" bash \
        "$tmp_dir/hook-debian-run_onchange_after_20-install-system-packages.sh"
      ;;
    checker) run_overlay_check ;;
    uninstall)
      run_check_fixture "$darwin_chezmoi_data" env HOMEBREW_PREFIX="$check_root" bash "$script_dir/uninstall.sh"
      ;;
    installer)
      run_check_fixture "$supported_linux_chezmoi_data" bash \
        "$script_dir/install-apt-packages.sh" "$check_root/bootstrap-packages.txt"
      ;;
  esac
}

checker_bootstrap_parent="${checker_bootstrap_path%/*}"
checker_bootstrap_outside="$check_root/linked-bootstrap-parent"
checker_bootstrap_outside_file="$checker_bootstrap_outside/${checker_bootstrap_path##*/}"
rmdir "$checker_bootstrap_parent"
mkdir "$checker_bootstrap_outside"
ln -s "$checker_bootstrap_outside" "$checker_bootstrap_parent"
for bootstrap_kind in regular malformed; do
  cp "$check_root/bootstrap-target" "$checker_bootstrap_outside_file"
  if [[ "$bootstrap_kind" == malformed ]]; then
    printf '%s\n' 'invalid assignment' >>"$checker_bootstrap_outside_file"
  fi
  bootstrap_log="$check_root/bootstrap-linked-parent-$bootstrap_kind.log"
  bootstrap_status=0
  # Observe the variable after a failed source in the same shell.
  # shellcheck disable=SC2016
  run_check_fixture "$darwin_chezmoi_data" bash -c '
    status=0
    source "$1" || status=$?
    printf "DOTFILES_FORCE_REINSTALL=%s\n" "${DOTFILES_FORCE_REINSTALL-unset}"
    exit "$status"
  ' _ "$check_root/bootstrap/scripts/common.sh" >"$bootstrap_log" 2>&1 || bootstrap_status=$?
  [[ "$bootstrap_status" == 1 ]] || fail_test "Expected linked bootstrap parent to stop common.sh, got $bootstrap_status"
  assert_file_contains "$bootstrap_log" "overlay bootstrap_env: expected a directory at '$checker_bootstrap_parent'."
  assert_file_contains "$bootstrap_log" 'DOTFILES_FORCE_REINSTALL=unset'
  assert_file_not_contains "$bootstrap_log" 'Invalid bootstrap.env'

  expect_overlay_check_failure
  assert_file_contains "$check_root/overlay.log" "overlay bootstrap_env: expected a directory at '$checker_bootstrap_parent'."
  assert_file_not_contains "$check_root/overlay.log" 'Invalid bootstrap.env'

  bootstrap_status=0
  run_json_check "$darwin_chezmoi_data" "$check_config" "$full_stacks" true || bootstrap_status=$?
  [[ "$bootstrap_status" == 1 ]] || fail_test "Expected linked bootstrap parent to stop JSON checker, got $bootstrap_status"
  validate_check_fixture_rows || fail_test 'Linked bootstrap parent report did not match the catalog'
  assert_file_contains "$check_json" '"status":"error","detail":"Overlay bootstrap_env: expected a regular directory."'
  assert_file_contains "$check_stderr" "overlay bootstrap_env: expected a directory at '$checker_bootstrap_parent'."
  assert_file_not_contains "$check_stderr" 'Invalid bootstrap.env'
done
rm "$checker_bootstrap_parent"
mkdir "$checker_bootstrap_parent"

for bootstrap_kind in symlink invalid; do
  if [[ "$bootstrap_kind" == symlink ]]; then
    ln -s "$check_root/bootstrap-target" "$checker_bootstrap_path"
  else
    printf 'invalid private-sentinel\n' >"$checker_bootstrap_path"
  fi
  expect_overlay_check_failure
  assert_file_contains "$check_root/overlay.log" '1 failed overlay check'
  bootstrap_status=0
  run_json_check "$darwin_chezmoi_data" "$check_config" || bootstrap_status=$?
  [[ "$bootstrap_status" == 1 ]] || fail_test "Expected exit 1 for $bootstrap_kind bootstrap.env"
  validate_check_fixture_rows || fail_test "Invalid report for $bootstrap_kind bootstrap.env"
  assert_file_contains "$check_root/check.tsv" $'overlay.audit\toverlay\tuser\terror\t'
  assert_file_contains "$check_json" 'Overlay bootstrap_env:'
  assert_file_not_contains "$check_json" 'private-sentinel'
  assert_file_not_contains "$check_stderr" 'private-sentinel'
  rm "$checker_bootstrap_path"
done

for bootstrap_kind in symlink dangling directory fifo missing regular; do
  case "$bootstrap_kind" in
    symlink) ln -s "$check_root/bootstrap-target" "$checker_bootstrap_path" ;;
    dangling) ln -s "$check_root/missing-bootstrap-target" "$checker_bootstrap_path" ;;
    directory) mkdir "$checker_bootstrap_path" ;;
    fifo) mkfifo "$checker_bootstrap_path" ;;
    regular) cp "$check_root/bootstrap-target" "$checker_bootstrap_path" ;;
  esac
  for bootstrap_entrypoint in common hook-00 hook-20 checker uninstall installer; do
    bootstrap_result="$bootstrap_entrypoint with $bootstrap_kind bootstrap.env"
    bootstrap_log="$check_root/bootstrap-$bootstrap_kind-$bootstrap_entrypoint.log"
    rm -f "$check_root/package.calls" "$check_root/home/"{.package-target,.new,later-hook}
    printf 'original\n' >"$check_root/home/.existing"
    bootstrap_status=0
    run_bootstrap_entrypoint "$bootstrap_entrypoint" >"$bootstrap_log" 2>&1 || bootstrap_status=$?
    case "$bootstrap_kind" in
      missing | regular)
        if [[ "$bootstrap_status" != 0 ]]; then
          cat "$bootstrap_log" >&2
          fail_test "$bootstrap_result exited $bootstrap_status, expected 0"
        fi
        if [[ "$bootstrap_entrypoint" == common ]]; then
          if [[ "$bootstrap_kind" == regular ]]; then
            [[ "$(cat "$bootstrap_log")" == 1 ]] || fail_test "$bootstrap_result did not export 1"
          else
            [[ "$(cat "$bootstrap_log")" == unset ]] || fail_test "$bootstrap_result did not leave the variable unset"
          fi
        fi
        ;;
      *)
        if [[ "$bootstrap_status" != 1 ]]; then
          cat "$bootstrap_log" >&2
          fail_test "$bootstrap_result exited $bootstrap_status, expected 1"
        fi
        assert_file_contains "$bootstrap_log" "overlay bootstrap_env: expected a regular file at '$checker_bootstrap_path'"
        assert_file_contains "$bootstrap_log" 'Move it aside before retrying.'
        [[ ! -e "$check_root/package.calls" && ! -e "$check_root/home/.package-target" ]] \
          || fail_test "$bootstrap_result called the package manager"
        [[ "$(cat "$check_root/home/.existing")" == original && ! -e "$check_root/home/.new" && ! -e "$check_root/home/later-hook" ]] \
          || fail_test "$bootstrap_result changed a managed fixture or ran a later hook"
        ;;
    esac
  done
  if [[ "$bootstrap_kind" == directory ]]; then
    rmdir "$checker_bootstrap_path"
  else
    rm -f "$checker_bootstrap_path"
  fi
done
rm -f "$check_root/home/"{.existing,.new,.package-target,later-hook} "$check_root/package.calls"
rm "$check_stub_bin/apt-get" "$check_stub_bin/sudo"

printf '%s\n' \
  $'netrc\tprivate.example\t$HOME/.private\texact\tunix\tsecret' \
  $'fixture_exact\tfixture-exact.example\t$HOME/.fixture-exact/nested/value\texact\tunix\tstandard' \
  $'foreign_test\tforeign.example\t$HOME/.foreign\texact\twindows\tsecret' \
  >>"$check_root/bootstrap/manifests/local-overlays.tsv"
checker_secrets_path="$check_root/home/.private"
checker_glob="$(checker_overlay_path ssh_config)"
checker_glob_directory="${checker_glob%/*}"
checker_glob_directory_match="${checker_glob/\*/directory}"
mkdir -p "${checker_secrets_path%/*}" "$checker_glob_directory_match"
ln -s "$check_root/missing-secret" "$checker_secrets_path"
expect_overlay_check_failure
assert_file_contains "$check_root/overlay.log" "overlay netrc: expected a regular file at '$checker_secrets_path'"
assert_file_contains "$check_root/overlay.log" "overlay ssh_config: expected a regular file at '$checker_glob_directory_match'"
assert_file_contains "$check_root/overlay.log" "$plain_failed_label Checks failed. (2 failed overlay checks)"
rm "$checker_secrets_path"
rmdir "$checker_glob_directory_match"

checker_exact="$check_root/home/.fixture-exact/nested/value"
checker_link_target="$check_root/linked-overlay-data"
mkdir -p "${checker_exact%/*}" "$checker_link_target"
printf '%s\n' 'private fixture' >"$checker_link_target/secret"
chmod 600 "$checker_link_target/secret"
ln -s "$checker_link_target/secret" "$checker_secrets_path"
ln -s "$checker_link_target/missing" "$checker_exact"
ln -s "$checker_link_target" "$checker_glob_directory_match"
expect_overlay_check_failure
for rejected in "netrc:$checker_secrets_path" "fixture_exact:$checker_exact" "ssh_config:$checker_glob_directory_match"; do
  assert_file_contains "$check_root/overlay.log" "[error] overlay ${rejected%%:*}: expected a regular file at '${rejected#*:}'"
done
rm "$checker_secrets_path" "$checker_exact" "$checker_glob_directory_match"

mv "$check_root/home/.fixture-exact" "$checker_link_target/parent"
ln -s "$checker_link_target/parent" "$check_root/home/.fixture-exact"
expect_overlay_check_failure
assert_file_contains "$check_root/overlay.log" "[error] overlay fixture_exact: expected a directory at '$check_root/home/.fixture-exact'"
rm "$check_root/home/.fixture-exact"
mv "$checker_link_target/parent" "$check_root/home/.fixture-exact"

chmod 000 "$check_root/home/.fixture-exact"
if [[ ! -x "$check_root/home/.fixture-exact" ]]; then
  expect_overlay_check_failure
  assert_file_contains "$check_root/overlay.log" "[error] overlay fixture_exact: could not access '$check_root/home/.fixture-exact'"
fi
chmod 700 "$check_root/home/.fixture-exact"

printf '%s\n' '  # <comment-canary>' ' ; <ini-canary>' 'export FIXTURE="canary-secret <your-token>"' >"$checker_secrets_path"
for unsafe_mode in 644 1600; do
  chmod "$unsafe_mode" "$checker_secrets_path"
  expect_overlay_check_failure
  assert_file_contains "$check_root/overlay.log" "'$checker_secrets_path' has mode $unsafe_mode. Expected 600."
  assert_file_contains "$check_root/overlay.log" "$plain_failed_label Checks failed. (1 failed overlay check)"
  assert_checker_repair "$check_root/overlay.log" 1 "chmod 600 $(printf '%q' "$checker_secrets_path")"
  [[ "$(oh_my_devenv_regular_file_mode "$checker_secrets_path")" == "$unsafe_mode" ]] \
    || fail_test 'Checker changed the secrets file mode'
done

chmod 600 "$checker_secrets_path"
checker_foreign_path="$check_root/home/.foreign"
mkdir -p "$checker_foreign_path"
checker_glob_match="$checker_glob_directory/${checker_glob##*/}"
checker_glob_match="${checker_glob_match/\*/.hidden}"
printf '%s\n' 'FIXTURE="canary-exact <your-value>"' >"$checker_link_target/exact"
printf '%s\n' 'Host <your-host>' >"$checker_link_target/ssh"
ln -s "$checker_link_target/exact" "$checker_exact"
ln -s "$checker_link_target/ssh" "$checker_glob_match"
chmod 000 "$checker_link_target/exact"
if [[ ! -r "$checker_exact" ]]; then
  expect_overlay_check_failure
  assert_file_contains "$check_root/overlay.log" "[error] overlay fixture_exact: could not read '$checker_exact'"
fi
chmod 600 "$checker_link_target/exact"
run_overlay_check >"$check_root/overlay.stdout" 2>"$check_root/overlay.stderr"
assert_file_contains "$check_root/overlay.stdout" 'All checks passed.'
assert_file_contains "$check_root/overlay.stdout" 'Agent launchers verified (sign-in untested). Optional secrets overlay: present.'
assert_file_contains "$check_root/overlay.stderr" "overlay netrc: unresolved placeholder in '$checker_secrets_path' on line 3."
assert_file_contains "$check_root/overlay.stderr" "[warn] overlay fixture_exact: unresolved placeholder in '$checker_exact' on line 1."
assert_file_contains "$check_root/overlay.stderr" "[warn] overlay ssh_config: unresolved placeholder in '$checker_glob_match' on line 1."
for checker_stream in "$check_root/overlay.stdout" "$check_root/overlay.stderr"; do
  for checker_hidden_text in canary-secret canary-exact '<your-token>' '<your-value>' '<your-host>' '<comment-canary>' '<ini-canary>' 'on line 2.' foreign_test; do
    assert_file_not_contains "$checker_stream" "$checker_hidden_text"
  done
done
[[ "$(grep -Fc 'overlay netrc:' "$check_root/overlay.stderr")" == 1 ]] \
  || fail_test 'Checker warned about a secrets comment'
rm "$checker_secrets_path" "$checker_exact" "$checker_glob_match"
rmdir "$checker_foreign_path"

# Use the vendor command in an adapter-specific fixture. Even an executable
# GUI must not be probed on Intel; unrelated rows still reach --version.
printf 'herdr-app\thttps://fixture.invalid/unix\thttps://fixture.invalid/windows\tdesktop\n' >>"$check_agent_manifest"
cp "$check_stub_bin/fixture-core" "$check_stub_bin/herdr-app"
cat >"$check_stub_bin/uname" <<'EOF'
#!/bin/bash
case "$1" in -s) echo Darwin ;; -m) echo x86_64 ;; *) /usr/bin/uname "$@" ;; esac
EOF
printf '#!/bin/sh\nexit 1\n' >"$check_stub_bin/sysctl"
chmod +x "$check_stub_bin/"{uname,sysctl}
: >"$check_root/calls"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/intel.log" 2>&1
assert_file_contains "$check_root/intel.log" "$(output_label stdout skip) Agent CLI herdr-app: skipped (unsupported architecture: macOS Intel x86_64)."
assert_file_contains "$check_root/calls" 'fixture-core --version'
assert_file_not_contains "$check_root/calls" 'herdr-app --version'
assert_file_not_contains "$check_root/intel.log" 'to install missing agent CLIs.'
sed '$d' "$check_agent_manifest" >"$check_agent_manifest.tmp"
mv "$check_agent_manifest.tmp" "$check_agent_manifest"
rm "$check_stub_bin/"{uname,sysctl,herdr-app}
mv "$check_stub_bin/fixture-core" "$check_root/fixture-core"
mv "$check_stub_bin/fixture-ui" "$check_root/fixture-ui"
for effective_desktop in true false; do
  if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$check_config" "$full_stacks" "$effective_desktop" \
    >"$check_root/agent-missing.err" 2>&1; then
    fail_test 'direct check accepted a missing agent'
  fi
  printf -v repair 'bash %q %q %q' "$check_root/bootstrap/scripts/install-agent-clis.sh" "$check_agent_manifest" "$effective_desktop"
  assert_checker_repair "$check_root/agent-missing.err" 1 "$repair"
  assert_file_not_contains "$check_root/agent-missing.err" "$plain_next_label 2."
done
mv "$check_root/fixture-core" "$check_stub_bin/fixture-core"
mv "$check_root/fixture-ui" "$check_stub_bin/fixture-ui"
mkdir -p "$check_root/.chezmoiscripts"
cp "$check_root/hook.sh" "$check_root/.chezmoiscripts/run_after_check.sh"
if FAIL_CHECK=agent run_check_fixture "$darwin_chezmoi_data" "$(command -v chezmoi)" \
  --source="$check_root" --config="$check_config" --destination="$check_root/home" \
  --persistent-state="$check_root/agent-check.boltdb" apply --include=scripts >"$check_root/agent-broken.log" 2>&1; then
  fail_test 'apply accepted an agent with a failing --version'
fi
rm "$check_root/.chezmoiscripts/run_after_check.sh"
assert_file_contains "$check_root/agent-broken.log" "$check_stub_bin/fixture-core --version' failed with exit 29"
assert_file_not_contains "$check_root/agent-broken.log" 'to install missing agent CLIs.'
assert_file_not_contains "$check_root/agent-broken.log" 'Agent launchers verified'
assert_file_not_contains "$check_root/agent-broken.log" 'Repair commands for failed checks'
mv "$check_agent_manifest" "$check_agent_manifest.saved"

# Leave the Go choice on in the saved config and remove its commands from PATH.
# The explicitly empty selection must win. A direct check also supports opt-out.
mv "$check_go_bin_dir" "$check_go_bin_dir.disabled"
render_check_fixture_hook "$(stack_fixture_data json false)"
: >"$check_root/calls"
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" >"$check_root/all-off-hook.log" 2>&1
assert_file_contains "$check_root/all-off-hook.log" 'All checks passed.'
assert_managed_selection true "$(stack_fixture_data json false)"
grep -Fxq 'completion stacks=' "$check_root/calls" || fail_test 'Hook lost the explicit empty selection'
assert_file_not_contains "$check_root/calls" 'mise which go'
assert_file_not_contains "$check_root/calls" 'selected-go version'
assert_file_not_contains "$check_root/calls" 'selected-go env'

write_checker_config true false
run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/all-off-direct.log" 2>&1
assert_file_contains "$check_root/all-off-direct.log" 'All checks passed.'
[[ ! -e "$check_go_bin_dir" ]] || fail_test "Go-off environment checks created GOBIN"
if FAIL_CHECK=overlay-go run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  >"$check_root/overlay-go.log" 2>&1; then
  fail_test 'environment check accepted a missing overlay-selected Go'
fi
assert_file_contains "$check_root/overlay-go.log" "$plain_missing_label go overlay-version"
printf -v repair '(cd / && %q install)' "$check_stub_bin/mise"
assert_checker_repair "$check_root/overlay-go.log" 1 "$repair"
mv "$check_agent_manifest.saved" "$check_agent_manifest"
mv "$check_go_bin_dir.disabled" "$check_go_bin_dir"
write_checker_config true true

mv "$check_stub_bin/mise" "$check_stub_bin/mise.saved"
if run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" \
  "$check_config" >"$check_root/no-mise.log" 2>&1; then
  fail_test 'Checker accepted missing mise'
fi
mv "$check_stub_bin/mise.saved" "$check_stub_bin/mise"
printf -v repair '(set -o pipefail; %q %q %q execute-template --file %q | bash)' \
  "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config" \
  "$check_root/.chezmoiscripts/run_onchange_after_30-install-mise.sh.tmpl"
assert_checker_repair "$check_root/no-mise.log" 1 "$repair"
assert_file_not_contains "$check_root/no-mise.log" "$plain_next_label 2."

if FAIL_CHECK=mise run_check_fixture "$darwin_chezmoi_data" bash "$check_root/hook.sh" \
  >"$check_root/hook-failure.log" 2>&1; then
  fail_test "hook must propagate a failed environment check"
fi
assert_file_not_contains "$check_root/hook-failure.log" "$plain_next_label Reload your shell"

smoke_phase "Comparing direct and omd checker behavior..."
# Reuse the healthy checker fixture for both ways into the real checker.
(
  # The dispatcher uses pwd -P. Match its spelling in the literal path stubs.
  check_root="$(cd "$check_root" && pwd -P)"
  cp "$script_dir"/{omd,backup-root}.sh "$check_root/bootstrap/scripts/"
  mkdir -p "$check_root/home/.local/share/oh-my-devenv"
  cp "$check_root/dot_local/share/oh-my-devenv/xdg.sh" "$check_root/home/.local/share/oh-my-devenv/"
  ln -s "$check_root/data/mise" "$check_root/home/.local/share/mise"
  printf 'sourceDir = "%s"\n' "$check_root" >"$check_root/omd.toml"
  cat "$check_config" >>"$check_root/omd.toml"
  check_config="$check_root/omd.toml"
  for entry in direct launcher; do
    if [[ "$entry" == direct ]]; then
      check_args=(bash "$check_root/bootstrap/scripts/check.sh" --format json "$check_config")
    else
      check_args=("$checker_omd" --config "$check_config" check --format json)
    fi
    for data_case in unset absolute relative; do
      case "$data_case" in
        unset) data_args=(-u XDG_DATA_HOME) ;;
        absolute) data_args=("XDG_DATA_HOME=$check_root/data") ;;
        relative) data_args=(XDG_DATA_HOME=relative/data) ;;
      esac
      result=0
      run_check_fixture "$darwin_chezmoi_data" env "${data_args[@]}" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
      if [[ "$result" != 0 ]] || ! validate_check_fixture_rows; then
        cat "$check_stderr" >&2
        fail_test "$entry $data_case XDG_DATA_HOME returned $result or invalid JSON"
      fi
      diagnostics="$(awk -F '\t' '$4=="warn" || $4=="error" {print $1, $4}' "$check_root/check.tsv")"
      if [[ "$data_case" == relative ]]; then
        [[ "$diagnostics" == 'config.xdg warn' ]] || fail_test "$entry unexpected findings: $diagnostics"
        printf 'WARNING: ignoring relative XDG_DATA_HOME=relative/data; using %s/.local/share\n' "$check_root/home" \
          | cmp - "$check_stderr"
      else
        [[ -z "$diagnostics" && ! -s "$check_stderr" ]] || fail_test "$entry $data_case produced diagnostics"
      fi
      if [[ "$entry" == direct ]]; then
        cp "$check_json" "$check_root/$data_case.json"
      else
        cmp "$check_json" "$check_root/$data_case.json"
      fi
    done
    managed_target="$check_root/home/.fixture-last"
    mv "$managed_target" "$managed_target.saved"
    for kind in missing symlink dangling directory; do
      case "$kind" in
        symlink) ln -s "$managed_target.saved" "$managed_target" ;;
        dangling) ln -s "$managed_target.absent" "$managed_target" ;;
        directory) mkdir "$managed_target" ;;
      esac
      result=0
      run_check_fixture "$darwin_chezmoi_data" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
      if [[ "$result" != 1 ]] || ! validate_check_fixture_rows; then
        fail_test "$entry missed $kind managed file or returned invalid JSON"
      fi
      assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\t'
      # shellcheck disable=SC2016
      managed_repair="$(chezmoi --config="$check_config" execute-template --with-stdin \
        '{{ range (mustFromJson .chezmoi.stdin).checks }}{{ if and (eq .id "managed.files") (eq .status "error") }}{{ .repair | mustToJson }}{{ end }}{{ end }}' <"$check_json")"
      if [[ "$kind" == missing ]]; then
        managed_diagnostic="Missing managed file '.fixture-last'. Run chezmoi apply."
        assert_file_contains "$check_root/check.tsv" $'managed.files\tmanaged\tbaseline\terror\tmissing'
        printf -v expected_managed_repair '%q apply %q %q' "$check_stub_bin/chezmoi" "--source=$check_root" "--config=$check_config"
        [[ "$managed_repair" == "$(json_string "$expected_managed_repair")" ]] \
          || fail_test "$entry missing managed file emitted wrong repair: $managed_repair"
      else
        managed_diagnostic="Managed file '.fixture-last' is not a regular file. Move any conflicting entry aside before applying."
        [[ "$managed_repair" == null ]] \
          || fail_test "$entry $kind managed file emitted unexpected repair: $managed_repair"
        if [[ "$entry" == direct ]]; then
          text_exit=0
          run_check_fixture "$darwin_chezmoi_data" bash "$check_root/bootstrap/scripts/check.sh" "$check_config" \
            >"$check_root/managed-$kind.log" 2>&1 || text_exit=$?
          [[ "$text_exit" == 1 ]] || fail_test "direct text check accepted $kind managed file"
          assert_file_not_contains "$check_root/managed-$kind.log" 'Repair commands for failed checks'
        fi
      fi
      assert_file_contains "$check_json" "$managed_diagnostic"
      assert_file_contains "$check_stderr" "$managed_diagnostic"
      case "$kind" in
        symlink | dangling) rm "$managed_target" ;;
        directory) rmdir "$managed_target" ;;
      esac
    done
    mv "$managed_target.saved" "$managed_target"
  done
  for kind in invalid linked; do
    if [[ "$kind" == invalid ]]; then
      printf 'bad assignment\n' >"$checker_bootstrap_path"
    else ln -s "$check_root/bootstrap-target" "$checker_bootstrap_path"; fi
    result=0
    run_check_fixture "$darwin_chezmoi_data" "${check_args[@]}" >"$check_json" 2>"$check_stderr" || result=$?
    [[ "$result" == 1 && -s "$check_stderr" ]] || fail_test "Launcher missed $kind bootstrap.env"
    validate_check_fixture_rows || fail_test "Invalid report for $kind bootstrap.env"
    assert_file_contains "$check_root/check.tsv" $'overlay.audit\toverlay\tuser\terror\t'
    assert_file_contains "$check_json" 'Overlay bootstrap_env:'
    rm "$checker_bootstrap_path"
  done
)

log_phase_done
