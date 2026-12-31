#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# CLI output, terminal behavior and the banner.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

output_pty() {
  local scenario="$1"
  shift
  local -a runner
  if [[ "$(uname -s)" == Darwin ]]; then
    runner=(script -q /dev/null bash "$output_fixtures/cli-output.sh")
  else
    # shellcheck disable=SC2016
    runner=(script -q -e -c 'bash "$OUTPUT_HARNESS"' /dev/null)
  fi
  # Remove PTY line discipline CR and the macOS script EOF echo.
  env -u CI -u NO_COLOR -u NO_LOGO -u COLORTERM -u WT_SESSION -u OUTPUT_BANNER_VERSION TERM=xterm \
    OUTPUT_COMMON="$script_dir/common.sh" OUTPUT_HARNESS="$output_fixtures/cli-output.sh" \
    OUTPUT_CASE="$scenario" OUTPUT_REDIRECTED="$tmp_dir/output.redirected" \
    "$@" "${runner[@]}" </dev/null | tr -d '\r' | sed "1s/^\\^D$(printf '\b\b')//"
}

log_phase "Testing CLI output bytes and terminal behavior..."
for output_mode in plain rich; do
  for output_stream in stdout stderr; do
    output_expected "$output_mode" "$output_stream" >"$tmp_dir/$output_mode.$output_stream"
  done
  cat "$tmp_dir/$output_mode.stdout" "$tmp_dir/$output_mode.stderr" >"$tmp_dir/$output_mode.merged"
done

OUTPUT_CASE=plain OUTPUT_COMMON="$script_dir/common.sh" NO_COLOR='' CI='' TERM=xterm bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr"
assert_output_exact "$tmp_dir/plain.stdout" "$tmp_dir/output.stdout"
assert_output_exact "$tmp_dir/plain.stderr" "$tmp_dir/output.stderr"
output_pty rich >"$tmp_dir/output.terminal"
assert_output_exact "$tmp_dir/rich.merged" "$tmp_dir/output.terminal"

for output_override in NO_COLOR=anything CI=anything TERM=dumb; do
  output_pty rich "$output_override" >"$tmp_dir/output.terminal"
  assert_output_exact "$tmp_dir/plain.merged" "$tmp_dir/output.terminal"
done
for output_stream in stdout stderr; do
  if [[ "$output_stream" == stdout ]]; then terminal_stream=stderr; else terminal_stream=stdout; fi
  output_pty "${output_stream}_redirected" >"$tmp_dir/output.terminal"
  assert_output_exact "$tmp_dir/plain.$output_stream" "$tmp_dir/output.redirected"
  assert_output_exact "$tmp_dir/rich.$terminal_stream" "$tmp_dir/output.terminal"
done

banner_span="$(awk 'length > width {width = length} END {print width}' "$bootstrap_dir/assets/banner-wide.txt")"
banner_long="$(printf '%0*d' "$((banner_span + 1))" 0)"
output_esc=$'\033'
for output_art in wide narrow; do
  if [[ "$output_art" == wide ]]; then columns=$((banner_span + 2)); else columns=$((banner_span + 1)); fi
  art_path="$bootstrap_dir/assets/banner-$output_art.txt"
  art_width="$(awk 'length > width {width = length} END {print width}' "$art_path")"
  {
    cat "$art_path"
    for subtitle in 'bootstrap your dev env at lightning speed' 'v1.2.3 | Fixture OS, arm64'; do
      printf '%*s%s\n' "$((art_width - ${#subtitle}))" '' "$subtitle"
    done
    printf '\n'
  } >"$tmp_dir/banner.expected"
  output_pty banner "COLUMNS=$columns" OUTPUT_BANNER_VERSION=v1.2.3 NO_COLOR=1 >"$tmp_dir/banner.plain"
  assert_output_exact "$tmp_dir/banner.expected" "$tmp_dir/banner.plain"

  for output_color in COLORTERM=truecolor COLORTERM=24bit WT_SESSION=fixture WT_SESSION= COLORTERM=; do
    output_pty banner "COLUMNS=$columns" OUTPUT_BANNER_VERSION=v1.2.3 "$output_color" >"$tmp_dir/banner.rich"
    if [[ "$output_color" == COLORTERM= ]]; then
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[35m"
      assert_file_not_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;"
    else
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;255;95;175m"
      assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[38;2;175;135;255m"
    fi
    assert_file_contains "$tmp_dir/banner.rich" "${output_esc}[2mbootstrap your dev env at lightning speed"
    if grep -Eq "${output_esc}\\[(35|38;2;[0-9;]+)m " "$tmp_dir/banner.rich"; then
      fail_test "banner applied color to an art space"
    fi
    sed -E "s/${output_esc}\\[[0-9;]+m//g" "$tmp_dir/banner.rich" >"$tmp_dir/banner.visible"
    assert_output_exact "$tmp_dir/banner.expected" "$tmp_dir/banner.visible"
  done

  {
    cat "$art_path"
    for subtitle in 'bootstrap your dev env at lightning speed' 'Fixture OS, arm64'; do
      printf '%*s%s\n' "$((art_width - ${#subtitle}))" '' "$subtitle"
    done
    printf '\n'
  } >"$tmp_dir/banner.platform-only"
  for output_version in '' "$banner_long"; do
    output_pty banner "COLUMNS=$columns" "OUTPUT_BANNER_VERSION=$output_version" NO_COLOR=1 >"$tmp_dir/banner.plain"
    assert_output_exact "$tmp_dir/banner.platform-only" "$tmp_dir/banner.plain"
  done
done
narrow_art="$bootstrap_dir/assets/banner-narrow.txt"
narrow_width="$(awk 'length > width {width = length} END {print width}' "$narrow_art")"
{
  cat "$narrow_art"
  printf '%*s%s\n' "$((narrow_width - 41))" '' 'bootstrap your dev env at lightning speed'
  printf '%*s%s\n' "$((44 - 26))" '' 'v1.2.3 | Fixture OS, arm64'
  printf '\n'
} >"$tmp_dir/banner.tight"
output_pty banner COLUMNS=44 OUTPUT_BANNER_VERSION=v1.2.3 NO_COLOR=1 >"$tmp_dir/banner.plain"
assert_output_exact "$tmp_dir/banner.tight" "$tmp_dir/banner.plain"

mkdir -p "$tmp_dir/banner-git-bin" "$tmp_dir/banner-probe/.git" "$tmp_dir/banner-probe/bootstrap/scripts"
cp "$script_dir"/*.sh "$tmp_dir/banner-probe/bootstrap/scripts/"
ln -s "$bootstrap_dir/assets" "$tmp_dir/banner-probe/bootstrap/assets"
ln -s "$bootstrap_dir/manifests" "$tmp_dir/banner-probe/bootstrap/manifests"
ln -s "$repo_root/dot_local" "$tmp_dir/banner-probe/dot_local"
cat >"$tmp_dir/banner-git-bin/git" <<'STUB'
#!/bin/sh
: >"$BANNER_GIT_MARKER"
printf 'v9.9.9\n'
exit 1
STUB
chmod +x "$tmp_dir/banner-git-bin/git"
probe_common="$tmp_dir/banner-probe/bootstrap/scripts/common.sh"
rm -f "$tmp_dir/banner.git-called"
output_pty banner "OUTPUT_COMMON=$probe_common" NO_COLOR=1 "PATH=$tmp_dir/banner-git-bin:$PATH" "BANNER_GIT_MARKER=$tmp_dir/banner.git-called" >"$tmp_dir/banner.probed"
[[ -f "$tmp_dir/banner.git-called" ]] || fail_test "visible banner did not reach the git stub"
! grep -Fq 'v9.9.9' "$tmp_dir/banner.probed" || fail_test "banner kept stdout from a failed git call"
for output_override in NO_LOGO=1 CI=anything; do
  rm -f "$tmp_dir/banner.git-called"
  output_pty banner "OUTPUT_COMMON=$probe_common" "$output_override" "PATH=$tmp_dir/banner-git-bin:$PATH" "BANNER_GIT_MARKER=$tmp_dir/banner.git-called" >"$tmp_dir/banner.hidden"
  [[ ! -s "$tmp_dir/banner.hidden" && ! -e "$tmp_dir/banner.git-called" ]] || fail_test "$output_override must hide the banner without calling git"
done
rm -f "$tmp_dir/banner.git-called"
OUTPUT_CASE=banner OUTPUT_COMMON="$probe_common" PATH="$tmp_dir/banner-git-bin:$PATH" BANNER_GIT_MARKER="$tmp_dir/banner.git-called" \
  bash "$output_fixtures/cli-output.sh" >"$tmp_dir/banner.redirected"
[[ ! -s "$tmp_dir/banner.redirected" && ! -e "$tmp_dir/banner.git-called" ]] || fail_test "redirected stdout must hide the banner without calling git"

(
  # shellcheck source-path=SCRIPTDIR/../../scripts
  # shellcheck source=startup-banner.sh
  source "$script_dir/startup-banner.sh"
  export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
  unset GIT_CONFIG GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
  vrepo="$tmp_dir/banner-version-repo"
  git init -q "$vrepo"
  git -C "$vrepo" config user.name Fixture
  git -C "$vrepo" config user.email fixture@example.invalid
  printf 'a\n' >"$vrepo/file"
  git -C "$vrepo" add file
  git -C "$vrepo" commit -qm init
  git -C "$vrepo" tag -a v1.2.3 -m release
  [[ "$(_banner_version "$vrepo")" == v1.2.3 ]] || fail_test "_banner_version missed annotated tag"
  git -C "$vrepo" commit --allow-empty -qm ahead
  git -C "$vrepo" tag -a other-tag -m non-release
  printf 'b\n' >"$vrepo/file"
  sha="$(git -C "$vrepo" rev-parse --short HEAD)"
  [[ "$(_banner_version "$vrepo")" == "v1.2.3-1-g$sha-dirty" ]] || fail_test "_banner_version missed ahead dirty revision"
  git clone -q --no-local --depth 1 --no-tags "$vrepo" "$tmp_dir/banner-version-shallow"
  [[ "$(_banner_version "$tmp_dir/banner-version-shallow")" == "$sha" ]] || fail_test "_banner_version missed shallow sha"
  mkdir -p "$vrepo/subdir"
  [[ -z "$(_banner_version "$vrepo/subdir")" ]] || fail_test "_banner_version walked outside repo root"
)

output_status=0
OUTPUT_CASE=failure OUTPUT_COMMON="$script_dir/common.sh" bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr" || output_status=$?
[[ "$output_status" == 7 && ! -s "$tmp_dir/output.stdout" ]] || fail_test "error trap did not preserve child exit 7"
assert_file_contains "$tmp_dir/output.stderr" "$plain_error_label Bootstrap step failed (exit 7)."
assert_file_contains "$tmp_dir/output.stderr" '    script: fixture, line '

log_phase_done
