#!/usr/bin/env bash
set -euo pipefail

# shellcheck source-path=SCRIPTDIR/../../scripts
# shellcheck source=common.sh
source "$OUTPUT_COMMON"
# shellcheck source-path=SCRIPTDIR/../../scripts
# shellcheck source=startup-banner.sh
source "${OUTPUT_COMMON%/*}/startup-banner.sh"

sample_output() {
  log_phase 'Environment check'
  log_ok git 2.47.1
  log_ok chezmoi ''
  log_skip 'Already installed'
  log_info 'Reading configuration'
  # Preserve a literal example path in the golden output.
  # shellcheck disable=SC2088
  log_would remove '~/.zshrc'
  log_next 'Open a new terminal'
  log_phase_done 3
  log_phase_done 0
  log_summary 'All checks passed.' '2 tools'
  log_missing gh 'not on PATH'
  log_warn 'Restart applications'
  log_error 'Installation failed (exit 7).' $'child output\n\nsecond line'
  log_detail 'script: install, line 29'
  log_summary_failed 'Checks failed.' '1 missing'
}

case "$OUTPUT_CASE" in
  plain | rich) sample_output ;;
  stdout_redirected) sample_output >"$OUTPUT_REDIRECTED" ;;
  stderr_redirected) sample_output 2>"$OUTPUT_REDIRECTED" ;;
  banner)
    if [[ "${OUTPUT_BANNER_VERSION+x}" == x ]]; then
      print_startup_banner 'Fixture OS, arm64' "$OUTPUT_BANNER_VERSION"
    else
      print_startup_banner 'Fixture OS, arm64'
    fi
    ;;
  failure)
    install_error_trap fixture
    bash -c 'exit 7'
    ;;
esac
