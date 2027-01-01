#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Documentation contracts and checkout owner checks.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" docs

smoke_phase "Checking documented Git minimum versions..."
for git_minimum_doc in README.md README.zh.md docs/01-onboarding.md \
  docs/local-overlay-examples/README.md docs/local-overlay-examples/git-config.example; do
  documented_git_versions="$(awk '/zdiff3/ {
    while (match($0, /Git [0-9]+\.[0-9]+(\.[0-9]+)?/)) {
      print substr($0, RSTART + 4, RLENGTH - 4)
      $0 = substr($0, RSTART + RLENGTH)
    }
  }' "$repo_root/$git_minimum_doc")"
  [[ -n "$documented_git_versions" ]] \
    || fail_test "$git_minimum_doc must document Git $git_minimum as the minimum for zdiff3"
  while IFS= read -r documented_git_minimum; do
    [[ "$documented_git_minimum" == "$git_minimum" ]] \
      || fail_test "$git_minimum_doc documents Git $documented_git_minimum as the minimum for zdiff3, expected $git_minimum"
  done <<<"$documented_git_versions"
done

smoke_phase "Checking manual bootstrap prerequisites..."
# installers.sh also verifies the lookup behavior against the owner.
owner_brew_order="$(smoke_brew_lookup_order "$xdg_resolver")"
prerequisites="$(sed -n 's/^bootstrap_tools=(\([^)]*\))$/\1/p' "$bootstrap_dir/install.sh")"
[[ -n "$owner_brew_order" && -n "$prerequisites" && "$prerequisites" != *$'\n'* ]] \
  || fail_test 'Cannot identify the Homebrew order or a single bootstrap prerequisite list'
for setup_doc in README.md README.zh.md; do
  setup_path="$repo_root/$setup_doc"
  brew_tests="$(sed -En 's@^(if|elif) \[\[ -x ([^ ]+) \]\]; then$@\2@p' "$setup_path")"
  brew_calls="$(sed -n 's@^  eval "[$](\([^ ]*\) shellenv)"$@\1@p' "$setup_path")"
  [[ "$brew_tests" == "$owner_brew_order" && "$brew_calls" == "$owner_brew_order" ]] \
    || fail_test "$setup_doc Homebrew probes or shellenv calls differ from $xdg_resolver"
  # The apt instructions install chezmoi separately from the distribution packages.
  [[ "$(sed -n 's/^brew install //p' "$setup_path")" == "$prerequisites"
    && "$(sed -n 's/^sudo pacman -Syu --needed //p' "$setup_path")" == "$prerequisites"
    && "$(sed -n 's/^sudo apt-get install -y //p' "$setup_path") chezmoi" == "$prerequisites"
    && "$(sed -n 's/^command -v //p' "$setup_path")" == "$(printf '%s\n' "$prerequisites" "$prerequisites" "$prerequisites")" ]] \
    || fail_test "$setup_doc manual installation or command probes differ from bootstrap/install.sh"
  assert_file_contains "$setup_path" "sh -c \"\$(curl -fsLS https://get.chezmoi.io)\""
done

smoke_phase "Checking documented PowerShell and Ubuntu desktop minimums..."
ps_floor_pattern="s/^[[:blank:]]*if \\([$]PSVersionTable\\.PSVersion -lt \\[version\\]'([0-9]+(\\.[0-9]+)+)'\\) \\{[[:blank:]]*$/\\1/p"
ps_floor="$(sed -En "$ps_floor_pattern" "$repo_root/.chezmoiscripts/run_before_00-banner.ps1.tmpl")"
installer_ps_floor="$(sed -En "$ps_floor_pattern" "$bootstrap_dir/install.ps1")"
ubuntu_floor="$(awk -F '"' '/semverCompare ">=[0-9]+\.[0-9]+\.0"/ {
  split(substr($2, 3), version, "[.]")
  printf "%d.%02d\n", version[1], version[2]
}' "$repo_root/.chezmoitemplates/desktop-platform-supported")"
[[ -n "$ps_floor" && -n "$ubuntu_floor" ]] || fail_test 'Cannot read the PowerShell or Ubuntu desktop minimum'
[[ "$installer_ps_floor" == "$ps_floor" ]] || fail_test "Windows installer guard must require PowerShell $ps_floor"
assert_file_contains "$bootstrap_dir/install.ps1" "\$minimumPowerShell = [version]'$ps_floor'"
for floor_doc in README.md README.zh.md docs/01-onboarding.md docs/02-reference.md; do
  documented_floor="$(awk '/PowerShell [0-9]|PowerShell.*pwsh/ && match($0, /[0-9]+\.[0-9]+(\.[0-9]+)*/) {
    print substr($0, RSTART, RLENGTH)
  }' "$repo_root/$floor_doc" | sort -u)"
  [[ "$documented_floor" == "$ps_floor" ]] || fail_test "$floor_doc must require PowerShell $ps_floor"
done
for floor_doc in docs/01-onboarding.md docs/02-reference.md docs/03-maintenance.md bootstrap/manifests/desktop/apt-packages.txt; do
  # Onboarding also names Ubuntu releases that satisfy the Git prerequisite.
  documented_floor="$(awk '!/satisfied by/ && match($0, /Ubuntu [0-9]+\.[0-9]+(\.[0-9]+)*/) {
    print substr($0, RSTART + 7, RLENGTH - 7)
  }' "$repo_root/$floor_doc" | sort -u)"
  [[ "$documented_floor" == "$ubuntu_floor" ]] || fail_test "$floor_doc must require Ubuntu $ubuntu_floor for desktop"
done
[[ "$(awk '/- platform: ubuntu-desktop$/ { desktop = 1; next }
  /- platform:/ { desktop = 0 }
  desktop && $1 == "container:" { print $2 }' "$repo_root/.github/workflows/ci.yml")" == "ubuntu:$ubuntu_floor"
  && "$(grep -oE 'ubuntu:[[:alnum:]_.-]+' "$repo_root/docs/03-maintenance.md")" == "ubuntu:$ubuntu_floor" ]] \
  || fail_test "CI and the maintenance guide must use ubuntu:$ubuntu_floor for the desktop job"

smoke_phase "Checking Docker trial images and presets..."
installer_image="$(awk '
  /^docker run[[:blank:]]/ { invocation = 1 }
  invocation && $2 == "bash" && $3 == "-euo" { print $1 }
  !/\\$/ { invocation = 0 }
' "$script_dir/ci-install-linux.sh")"
[[ "$installer_image" == "ubuntu:$ubuntu_floor" ]] \
  || fail_test "bootstrap/scripts/ci-install-linux.sh must use ubuntu:$ubuntu_floor for the installer container"
for trial_doc in README.md README.zh.md; do
  docker_trial="$(awk '/^docker run[[:blank:]]/ { trial = 1 }
    /^```/ { trial = 0 }
    trial { print }' "$repo_root/$trial_doc")"
  trial_image="$(awk '/^docker run[[:blank:]]/ {
    for (i = 3; i <= NF; i++) if ($i ~ /^ubuntu:/) print $i
  }' <<<"$docker_trial")"
  [[ "$trial_image" == "ubuntu:$ubuntu_floor" ]] \
    || fail_test "$trial_doc Docker trial must use ubuntu:$ubuntu_floor"

  trial_presets="$(awk '{
    for (i = 1; i <= NF; i++) {
      if ($i == "--preset") {
        name = (i < NF ? $(i + 1) : "<missing>")
        gsub(/["\047]/, "", name)
        print name
      }
    }
  }' <<<"$docker_trial")"
  [[ -n "$trial_presets" ]] || fail_test "$trial_doc Docker trial must name a preset"
  while IFS= read -r trial_preset; do
    awk -F '\t' -v name="$trial_preset" '
      !/^#/ && $1 != "preset" && $1 == name && $2 == "false" { found = 1 }
      END { exit !found }' "$bootstrap_dir/manifests/presets.tsv" \
      || fail_test "$trial_doc Docker trial preset '$trial_preset' must be headless in presets.tsv"
  done <<<"$trial_presets"
done

smoke_phase "Checking documented backup roots..."
read_backup_root_name() (
  # shellcheck source=backup-root.sh
  source "$script_dir/backup-root.sh"
  backup_path="$(resolve_backup_root "$@")" || exit 1
  printf '%s\n' "${backup_path##*/}"
)
first_root="$(read_backup_root_name)"
uninstall_root="$(read_backup_root_name uninstall)"
[[ -n "$first_root" && -n "$uninstall_root"
  && "$(sed -n "s/.*Get-LocalBackupRoot -Name '\\([^']*\\)'$/\\1/p" "$bootstrap_dir/windows/common.ps1")" == "$first_root"
  && "$(sed -n "s/.*Get-LocalBackupRoot -Name '\\([^']*\\)'$/\\1/p" "$bootstrap_dir/windows/uninstall.ps1")" == "$uninstall_root" ]] \
  || fail_test 'Unix and Windows first-run or uninstall backup roots differ'
for backup_doc in README.md README.zh.md docs/01-onboarding.md docs/02-reference.md docs/03-maintenance.md; do
  expected_roots="$first_root"
  case "$backup_doc" in
    docs/01-* | docs/02-*) expected_roots+=$'\n'"$first_root" ;; # Windows first-run path
  esac
  case "$backup_doc" in
    docs/01-* | docs/03-*) expected_roots+=$'\n'"$uninstall_root" ;;
  esac
  [[ "$(grep -oE 'chezmoi-[[:alnum:]_-]*backup[[:alnum:]_-]*' "$repo_root/$backup_doc")" == "$expected_roots" ]] \
    || fail_test "$backup_doc backup roots differ from the bootstrap helpers"
done

smoke_phase "Checking bootstrap checkout defaults..."
# The Unix installer owns these defaults. The standalone Windows installer
# and the copyable init commands need their values before a checkout exists.
bootstrap_default_branch="$(sed -n 's/^branch=//p' "$bootstrap_dir/install.sh")"
bootstrap_default_repo="$(sed -n 's/^repo=//p' "$bootstrap_dir/install.sh")"
[[ -n "$bootstrap_default_branch" && -n "$bootstrap_default_repo" ]] \
  || fail_test 'Cannot read the Unix installer checkout defaults'
[[ "$(sed -n "s/^[$]branch = '\\([^']*\\)'$/\\1/p" "$bootstrap_dir/install.ps1")" == "$bootstrap_default_branch"
  && "$(sed -n "s/^[$]repo = '\\([^']*\\)'$/\\1/p" "$bootstrap_dir/install.ps1")" == "$bootstrap_default_repo" ]] \
  || fail_test 'Windows installer checkout defaults differ from the Unix installer'
for bootstrap_doc in README.md README.zh.md docs/02-reference.md; do
  documented_branches="$(sed -En 's/^chezmoi init --(apply|no-tty) --branch ([^ ]+).*/\2/p' "$repo_root/$bootstrap_doc" | sort -u)"
  documented_repos="$(sed -En 's@^(chezmoi init --apply --branch [^ ]+ |  )(https://[^ ]+)( </dev/null)?$@\2@p' "$repo_root/$bootstrap_doc" | sort -u)"
  [[ "$documented_branches" == "$bootstrap_default_branch" && "$documented_repos" == "$bootstrap_default_repo" ]] \
    || fail_test "$bootstrap_doc HTTPS init examples differ from the Unix installer checkout defaults"
done
bootstrap_slug="${bootstrap_default_repo#https://github.com/}"
bootstrap_raw_base="https://raw.githubusercontent.com/${bootstrap_slug%.git}/$bootstrap_default_branch/bootstrap/install"
for bootstrap_doc in README.md README.zh.md; do
  raw_installers="$(grep -oE 'https?://raw[.]githubusercontent[.]com/[[:alnum:]_.-]+/[[:alnum:]_.-]+/[^[:space:]]+/bootstrap/install[.](ps1|sh)[[:alnum:]_./~?#%&=+:-]*' \
    "$repo_root/$bootstrap_doc" | sort -u || true)"
  [[ "$raw_installers" == "$(printf '%s\n' "$bootstrap_raw_base.ps1" "$bootstrap_raw_base.sh")" ]] \
    || fail_test "$bootstrap_doc raw installer URLs differ from the Unix installer checkout defaults"
done
demo_dir="$repo_root/docs/assets/demo"
demo_docker_branch="$(sed -n 's@^RUN git -C /opt/oh-my-devenv\.git init -q -b \([^ ]*\) \\$@\1@p' "$demo_dir/Dockerfile")"
demo_docker_repo="$(sed -n 's@^      "\(https://[^"]*\)"$@\1@p' "$demo_dir/Dockerfile")"
# shellcheck disable=SC2016 # Match literal Markdown fence backticks in README.md.
readme_unix_installer="$(awk '
  /^### macOS and Linux$/ { in_section = 1; next }
  in_section && /^```bash$/ { in_block = 1; next }
  in_block && /^```$/ { exit }
  in_block { print }
' "$repo_root/README.md")"
# shellcheck disable=SC2016 # Match literal VHS backtick delimiters in demo.tape.tmpl.
demo_command="$(sed -n 's/^Type `\(.*\)`$/\1/p' "$demo_dir/demo.tape.tmpl")"
demo_raw_installer="$(printf '%s\n' "$demo_command" | grep -oE 'https?://raw[.]githubusercontent[.]com/[[:alnum:]_.-]+/[[:alnum:]_.-]+/[^[:space:]]+/bootstrap/install[.]sh[[:alnum:]_./~?#%&=+:-]*' | sort -u || true)"
if [[ "$demo_docker_branch" != "$bootstrap_default_branch"
  || "$demo_docker_repo" != "$bootstrap_default_repo"
  || -z "$readme_unix_installer"
  || "$demo_command" != "$readme_unix_installer"
  || "$demo_raw_installer" != "$bootstrap_raw_base.sh" ]]; then
  fail_test 'README demo repository, branch, or installer command differs from the Unix installer'
fi

smoke_phase "Checking GitHub checkout owners..."
# Keep the Git command cache out of later Bash 3.2 PATH fixtures.
(
  check_checkout_owner() {
    local root="$1" repo owner references status=0
    repo="$(sed -n 's/^repo=//p' "$root/bootstrap/install.sh")" || return 1
    [[ "$repo" =~ ^https://github\.com/([a-zA-Z0-9_.-]+)/oh-my-devenv\.git$ ]] || return 1
    owner="${BASH_REMATCH[1]}"
    # Match each occurrence separately, including SSH, badge, and raw URLs.
    references="$(git -c safe.directory="$root" -C "$root" grep -I -i -n -o -E \
      '(github[.]com[/:]|raw[.]githubusercontent[.]com/)[a-zA-Z0-9_.-]+/oh-my-devenv([.]git)?[.]?([^a-zA-Z0-9_.-]|$)' \
      -- . ':!docs/design/*.md' ':!CHANGELOG.md')" || status=$?
    [[ "$status" == 0 ]] || return 1
    awk -v owner="$owner" '{
      match(tolower($0), /(github[.]com[:\/]|raw[.]githubusercontent[.]com\/)/)
      ref = substr($0, RSTART + RLENGTH)
      sub(/\/.*/, "", ref)
      if (tolower(ref) != tolower(owner)) { print "Expected GitHub owner " owner " in " $0; invalid = 1 }
    } END { exit invalid }' <<<"$references"
  }
  check_checkout_owner "$repo_root" || fail_test 'Check the Unix installer repository and GitHub references. See docs/forking.md.'
  owner_fixture="$tmp_dir/fork"
  git init -q "$owner_fixture"
  mkdir -p "$owner_fixture/bootstrap"
  for fixture_owner in original-owner new-fork; do
    fixture_slug="$fixture_owner/oh-my-devenv"
    printf 'repo=https://github.com/%s.git\n' "$fixture_slug" >"$owner_fixture/bootstrap/install.sh"
    printf 'git@github.com:%s.git https://github.com/%s/actions https://raw.githubusercontent.com/%s/test-branch/bootstrap/install.sh\n' \
      "$fixture_slug" "$fixture_slug" "$fixture_slug" >"$owner_fixture/README.md"
    git -C "$owner_fixture" add .
    check_checkout_owner "$owner_fixture" || fail_test 'Owner check rejected consistent fork references'
  done
  GIT_TEST_ASSUME_DIFFERENT_OWNER=1 check_checkout_owner "$owner_fixture" \
    || fail_test 'Owner check failed for a checkout with a different filesystem owner'
  stale_slug="original-owner/oh-my-devenv"
  printf 'https://github.com/%s-extra https://github.com/%s.docs https://github.com/%s.\n' \
    "$stale_slug" "$stale_slug" "NEW-FORK/oh-my-devenv" >"$owner_fixture/README.md"
  check_checkout_owner "$owner_fixture" || fail_test 'Owner check rejected another repository or mixed-case owner'
  for ending in . .git. ',' ')' ';' ':'; do
    printf 'See https://github.com/%s%s\n' "$stale_slug" "$ending" >"$owner_fixture/README.md"
    if check_checkout_owner "$owner_fixture" >"$tmp_dir/stale-owner"; then fail_test "Owner check missed stale link ending in $ending"; fi
    assert_file_contains "$tmp_dir/stale-owner" 'README.md'
  done
  git -C "$owner_fixture" restore README.md
  printf 'https://github.com/%s https://github.com/%s.git\n' "$fixture_slug" "$stale_slug" >>"$owner_fixture/README.md"
  if check_checkout_owner "$owner_fixture" >"$tmp_dir/stale-owner"; then fail_test 'Owner check accepted a stale second URL'; fi
  assert_file_contains "$tmp_dir/stale-owner" 'README.md'
  git -C "$owner_fixture" restore README.md
  printf 'git@github.com:%s.git\n' "$stale_slug" >"$owner_fixture/.hidden"
  git -C "$owner_fixture" add .hidden
  if check_checkout_owner "$owner_fixture" >"$tmp_dir/stale-owner"; then fail_test 'Owner check accepted stale SSH'; fi
  assert_file_contains "$tmp_dir/stale-owner" '.hidden'
  printf 'https://raw.githubusercontent.com/%s/test-branch/bootstrap/install.ps1\n' "$stale_slug" >"$owner_fixture/.hidden"
  if check_checkout_owner "$owner_fixture" >"$tmp_dir/stale-owner"; then fail_test 'Owner check accepted a stale raw URL'; fi
  assert_file_contains "$tmp_dir/stale-owner" '.hidden'
)

log_phase_done
