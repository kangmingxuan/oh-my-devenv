#!/usr/bin/env bash
# Exercise bootstrap/install.sh from a bare Ubuntu container in CI.
set -euo pipefail

ci_install_error() {
  local status="$1"
  shift
  printf '[error] %s\n\n' "$*" >&2
  exit "$status"
}

assert_bare_bootstrap_tools() {
  local tool ca_status
  for tool in "$@"; do
    if command -v "$tool" >/dev/null; then
      ci_install_error 1 "Expected $tool to be absent before live installation."
    fi
  done
  # shellcheck disable=SC2016
  ca_status="$(dpkg-query -W -f='${db:Status-Status}' ca-certificates 2>/dev/null || true)"
  [[ "$ca_status" != installed ]] || ci_install_error 1 'Expected ca-certificates to be absent before live installation.'
}

assert_healthy_check() {
  local config_file="$1" report_dir="$2"
  omd check --format json >"$report_dir/check.json" \
    || ci_install_error 1 'omd check failed.' "$(<"$report_dir/check.json")"
  check_report_rows "$config_file" <"$report_dir/check.json" >"$report_dir/check.tsv" \
    || ci_install_error 1 'omd check returned an invalid report.'
  validate_healthy_check_rows "$report_dir/check-catalog.tsv" "$report_dir/check.tsv" \
    || ci_install_error 1 'omd check omitted required evidence or returned an invalid finding.' "$(<"$report_dir/check.json")"
}

run_installer() {
  local expected_head="$1" branch="$2" mirror=/tmp/ci-repo.git
  local prereq_lines prerequisites prereq_re='^bootstrap_tools=\(([a-z0-9][a-z0-9._-]*( [a-z0-9][a-z0-9._-]*)*)\)$'
  local dry_run tool source_dir origin actual_branch actual_head git_status chezmoi_status config_file report_dir
  local refusal refusal_status=0 uninstall_status=0
  local -a bootstrap_tools=()
  local -a installer=(bash /mnt/ci-install.sh --repo "$mirror" --branch "$branch")
  export OH_MY_DEVENV_TEST_ALLOW_LOCAL_REPO=1

  prereq_lines="$(grep -E '^[[:blank:]]*bootstrap_tools=' /mnt/ci-install.sh || true)"
  [[ -n "$prereq_lines" && "$prereq_lines" != *$'\n'* && "$prereq_lines" =~ $prereq_re ]] \
    || ci_install_error 1 'Could not read a single bootstrap prerequisite list from bootstrap/install.sh.'
  prerequisites="${BASH_REMATCH[1]}"
  read -r -a bootstrap_tools <<<"$prerequisites"

  assert_bare_bootstrap_tools "${bootstrap_tools[@]}"
  # Copy the bind mount so Git sees a repository owned by container root.
  cp -R /mnt/ci-repo.git "$mirror"
  # A disposable container does not need dpkg to fsync every file.
  echo force-unsafe-io >/etc/dpkg/dpkg.cfg.d/force-unsafe-io

  printf '%s\n' 'Dry run without bootstrap prerequisites'
  dry_run="$("${installer[@]}" --dry-run --preset minimal </dev/null)"
  printf '%s\n' "$dry_run"
  grep -Fxq "Missing bootstrap tools: $prerequisites" <<<"$dry_run" \
    || ci_install_error 1 "The dry run did not report missing bootstrap tools: $prerequisites."
  grep -Fxq 'Source directory: resolved by chezmoi after installation' <<<"$dry_run" \
    || ci_install_error 1 'The dry run did not defer source directory resolution until after installation.'
  assert_bare_bootstrap_tools "${bootstrap_tools[@]}"

  printf '%s\n' 'Install the minimal preset without a terminal'
  "${installer[@]}" --preset minimal --name 'CI Runner' --email 'ci@example.com' </dev/null

  printf '%s\n' 'Verify the source checkout and installed environment'
  export PATH="$HOME/.local/bin:$PATH"
  for tool in "${bootstrap_tools[@]}" omd; do
    command -v "$tool" || ci_install_error 1 "Expected $tool on PATH after installation."
  done
  source_dir="$(chezmoi source-path)"
  origin="$(git -C "$source_dir" remote get-url origin)"
  actual_branch="$(git -C "$source_dir" symbolic-ref --quiet --short HEAD)"
  actual_head="$(git -C "$source_dir" rev-parse HEAD)"
  git_status="$(git -C "$source_dir" status --porcelain --untracked-files=all)"
  [[ "$origin" == "$mirror" && "$actual_branch" == "$branch" && "$actual_head" == "$expected_head" && -z "$git_status" ]] \
    || ci_install_error 1 'Expected a clean checkout of the CI commit on the mirrored branch.'
  # Every-apply hooks are always scheduled. Check for managed destination drift.
  chezmoi_status="$(chezmoi status --exclude=scripts)"
  [[ -z "$chezmoi_status" ]] || ci_install_error 1 'The destination differs from the source after installation.' "$chezmoi_status"
  config_file="$(chezmoi execute-template '{{ .chezmoi.configFile }}')"
  # shellcheck source=bootstrap/scripts/check-report.sh
  source "$source_dir/bootstrap/scripts/check-report.sh"
  report_dir="$(mktemp -d /tmp/ci-install-report.XXXXXXXXXX)"
  read_check_catalog "$source_dir/bootstrap/manifests/checks.tsv" >"$report_dir/check-catalog.tsv" \
    || ci_install_error 1 'Could not read the check catalog.'
  assert_healthy_check "$config_file" "$report_dir"

  printf '%s\n' 'Refuse an existing preset and reapply the saved configuration'
  refusal="$("${installer[@]}" --preset minimal </dev/null 2>&1)" || refusal_status=$?
  printf '%s\n' "$refusal"
  [[ "$refusal_status" == 1 ]] \
    || ci_install_error 1 "Expected the installer to exit 1 when --preset is used after initialization, got $refusal_status."
  grep -Fq 'Existing chezmoi configuration found' <<<"$refusal" \
    || ci_install_error 1 'The installer did not report the existing chezmoi configuration when it refused --preset.'
  "${installer[@]}" </dev/null
  assert_healthy_check "$config_file" "$report_dir"

  printf '%s\n' 'Uninstall the baseline and verify the resulting diagnosis'
  omd uninstall --confirm --no-backup
  hash -r
  if command -v omd >/dev/null; then
    ci_install_error 1 'The managed omd launcher is still on PATH after uninstall.'
  fi
  bash "$source_dir/bootstrap/scripts/omd.sh" check --format json >"$report_dir/uninstalled.json" || uninstall_status=$?
  cat "$report_dir/uninstalled.json"
  [[ "$uninstall_status" == 1 ]] || ci_install_error 1 "Expected omd check to exit 1 after uninstall, got $uninstall_status."
  check_report_rows "$config_file" <"$report_dir/uninstalled.json" >"$report_dir/uninstalled.tsv" \
    || ci_install_error 1 'omd check returned an invalid report after uninstall.'
  validate_uninstalled_check_rows "$report_dir/check-catalog.tsv" "$report_dir/uninstalled.tsv" \
    || ci_install_error 1 'Expected errors for missing managed files, the omd launcher, and the mise toolchain after uninstall.'
}

[[ "${CI:-}" == true ]] || ci_install_error 2 "$0 runs a live bootstrap in a disposable Ubuntu container. Run it only with CI=true."
(($# == 0)) || ci_install_error 2 "Usage: $0 (no arguments)"

for tool in git docker; do
  command -v "$tool" >/dev/null || ci_install_error 1 "Missing required host command: $tool."
done

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/ci-install.XXXXXXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT

branch=ci-tested
git_head="$(git -c safe.directory="$repo_root" -C "$repo_root" rev-parse HEAD)"
if ! git -c safe.directory="$repo_root" -C "$repo_root" show "$git_head:bootstrap/install.sh" | cmp -s - "$repo_root/bootstrap/install.sh"; then
  ci_install_error 1 'The installer must match the checked-out commit.'
fi
git init --quiet --bare "$work_dir/repo.git"
git -C "$work_dir/repo.git" config receive.shallowUpdate true
git -c safe.directory="$repo_root" -C "$repo_root" push --quiet "$work_dir/repo.git" "HEAD:refs/heads/$branch"

# Pass the container functions as Bash source so the normal shell lints check them.
docker run --rm -e CI=true \
  -v "$work_dir/repo.git:/mnt/ci-repo.git:ro" \
  -v "$repo_root/bootstrap/install.sh:/mnt/ci-install.sh:ro" \
  ubuntu:26.04 bash -euo pipefail -c "$(declare -f ci_install_error assert_bare_bootstrap_tools assert_healthy_check run_installer)
run_installer \"\$@\"" ci-install-linux "$git_head" "$branch"
