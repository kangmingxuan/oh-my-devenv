# shellcheck shell=bash
# CLI output, terminal behavior and the banner.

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
  env -u CI -u NO_COLOR -u NO_LOGO -u COLORTERM -u WT_SESSION TERM=xterm     OUTPUT_COMMON="$script_dir/common.sh" OUTPUT_HARNESS="$output_fixtures/cli-output.sh"     OUTPUT_CASE="$scenario" OUTPUT_REDIRECTED="$tmp_dir/output.redirected"     "$@" "${runner[@]}" </dev/null | tr -d '\r' | sed "1s/^\\^D$(printf '\b\b')//"
}

assert_output_exact() {
  if ! diff -u "$1" "$2"; then
    fail_test "renderer output differed from its golden fixture"
  fi
}

log_phase "Testing CLI output bytes and terminal behavior..."
for output_mode in plain rich; do
  for output_stream in stdout stderr; do
    output_expected "$output_mode" "$output_stream" >"$tmp_dir/$output_mode.$output_stream"
  done
  cat "$tmp_dir/$output_mode.stdout" "$tmp_dir/$output_mode.stderr" >"$tmp_dir/$output_mode.merged"
done

OUTPUT_CASE=plain OUTPUT_COMMON="$script_dir/common.sh" NO_COLOR='' CI='' TERM=xterm   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr"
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
output_esc=$'\033'
for output_art in wide narrow; do
  if [[ "$output_art" == wide ]]; then columns=$((banner_span + 2)); else columns=$((banner_span + 1)); fi
  art_path="$bootstrap_dir/assets/banner-$output_art.txt"
  art_width="$(awk 'length > width {width = length} END {print width}' "$art_path")"
  {
    cat "$art_path"
    for subtitle in 'bootstrap your dev env at lightning speed' 'Fixture OS, arm64'; do
      printf '%*s%s\n' "$((art_width - ${#subtitle}))" '' "$subtitle"
    done
    printf '\n'
  } >"$tmp_dir/banner.expected"
  output_pty banner "COLUMNS=$columns" NO_COLOR=1 >"$tmp_dir/banner.plain"
  assert_output_exact "$tmp_dir/banner.expected" "$tmp_dir/banner.plain"

  for output_color in COLORTERM=truecolor COLORTERM=24bit WT_SESSION=fixture WT_SESSION= COLORTERM=; do
    output_pty banner "COLUMNS=$columns" "$output_color" >"$tmp_dir/banner.rich"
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
done
for output_override in NO_LOGO=1 CI=anything; do
  output_pty banner "$output_override" >"$tmp_dir/banner.hidden"
  [[ ! -s "$tmp_dir/banner.hidden" ]] || fail_test "$output_override must hide the banner"
done
OUTPUT_CASE=banner OUTPUT_COMMON="$script_dir/common.sh"   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/banner.redirected"
[[ ! -s "$tmp_dir/banner.redirected" ]] || fail_test "redirected stdout must hide the banner"

output_status=0
OUTPUT_CASE=failure OUTPUT_COMMON="$script_dir/common.sh"   bash "$output_fixtures/cli-output.sh" >"$tmp_dir/output.stdout" 2>"$tmp_dir/output.stderr" || output_status=$?
[[ "$output_status" == 7 && ! -s "$tmp_dir/output.stdout" ]] || fail_test "error trap did not preserve child exit 7"
assert_file_contains "$tmp_dir/output.stderr" "$plain_error_label Bootstrap step failed (exit 7)."
assert_file_contains "$tmp_dir/output.stderr" '    script: fixture, line '
log_phase_done
