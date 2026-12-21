# shellcheck shell=bash
# Bash compatibility, CI path classification and final lint checks.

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
# installers.sh checks the XDG resolver's standard prefixes and PATH fallback.
prerequisites="$(sed -n 's/^for tool in \([^"]*\); do command -v .*/\1/p' "$bootstrap_dir/install.sh" | sort -u)"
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
  assert_file_contains "$setup_path" "sh -c \"\$(curl -fsLS get.chezmoi.io)\""
done

smoke_phase "Checking documented PowerShell and Ubuntu desktop minimums..."
ps_floor="$(sed -En "s/.*[$]PSVersionTable\\.PSVersion -lt \\[version\\]'([0-9.]+)'.*/\\1/p" \
  "$repo_root/.chezmoiscripts/run_before_00-banner.ps1.tmpl")"
ubuntu_floor="$(awk -F '"' '/semverCompare ">=[0-9]+\.[0-9]+\.0"/ {
  split(substr($2, 3), version, "[.]")
  printf "%d.%02d\n", version[1], version[2]
}' "$repo_root/.chezmoitemplates/desktop-platform-supported")"
[[ -n "$ps_floor" && -n "$ubuntu_floor" ]] || fail_test 'Cannot read the PowerShell or Ubuntu desktop minimum'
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

smoke_phase "Checking documented backup roots..."
first_root="$(sed -n 's@.*XDG_STATE_HOME:.*}/\([^/"]*\)"$@\1@p' "$xdg_resolver")"
uninstall_root="$(sed -n 's@.*backup_base=.*}/\([^/"]*\)"$@\1@p' "$bootstrap_dir/scripts/uninstall.sh")"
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

smoke_phase "Checking Unix overlay slot references..."
hook_slot="$(sed -n 's/.*"[$]1" == \([a-z0-9_]*\) && "[$]2" == standard.*/\1/p' "$bootstrap_dir/scripts/omd.sh")"
env_slot="$(sed -n 's/.*"[$]1" != \([a-z0-9_]*\) \]\]$/\1/p' "$bootstrap_dir/scripts/local-overlays.sh")"
[[ -n "$env_slot" && "$env_slot" == "$(sed -n 's/.*local_overlay_location \([^ ]*\) exact unix.*/\1/p' "$bootstrap_dir/scripts/common.sh")" ]] \
  || fail_test 'Unix bootstrap environment overlay references differ'
[[ "$env_slot" == "$(sed -n 's/.*"[$]id" != \([a-z0-9_]*\) || "[$]bootstrap_status" == 0.*/\1/p' "$bootstrap_dir/scripts/check.sh")" ]] \
  || fail_test 'check.sh must reference the same bootstrap environment overlay as local-overlays.sh'
for slot in "$hook_slot" "$env_slot"; do
  awk -F '\t' -v id="$slot" '$1 == id && ($5 == "unix" || $5 == "both") { found = 1 } END { exit !found }' \
    "$bootstrap_dir/manifests/local-overlays.tsv" || fail_test "Missing Unix overlay slot '$slot' in local-overlays.tsv"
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
demo_dir="$repo_root/docs/assets/demo"
[[ "$(sed -n 's@^      "\(https://[^"]*\)"$@\1@p' "$demo_dir/Dockerfile")" == "$bootstrap_default_repo"
  && "$(sed -n 's@^Type "chezmoi init --apply \(https://[^"]*\)"$@\1@p' "$demo_dir/demo.tape.tmpl")" == "$bootstrap_default_repo" ]] \
  || fail_test 'README demo repository differs from the Unix installer'

smoke_phase "Checking GitHub checkout owners..."
check_checkout_owner() {
  local root="$1" repo owner references status=0
  repo="$(sed -n 's/^repo=//p' "$root/bootstrap/install.sh")" || return 1
  [[ "$repo" =~ ^https://github\.com/([a-zA-Z0-9_.-]+)/oh-my-devenv\.git$ ]] || return 1
  owner="${BASH_REMATCH[1]}"
  # Match each occurrence separately, including SSH examples and badge URLs.
  references="$(git -c safe.directory="$root" -C "$root" grep -I -i -n -o -E \
    'github[.]com[/:][a-zA-Z0-9_.-]+/oh-my-devenv([.]git)?[.]?([^a-zA-Z0-9_.-]|$)' \
    -- . ':!docs/design/*.md' ':!CHANGELOG.md')" || status=$?
  [[ "$status" == 0 ]] || return 1
  awk -v owner="$owner" '{
    match(tolower($0), /github[.]com[:\/]/)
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
  printf 'git@github.com:%s.git https://github.com/%s/actions\n' "$fixture_slug" "$fixture_slug" >"$owner_fixture/README.md"
  git -C "$owner_fixture" add .
  check_checkout_owner "$owner_fixture" || fail_test 'Owner check rejected consistent fork references'
done
GIT_TEST_ASSUME_DIFFERENT_OWNER=1 check_checkout_owner "$owner_fixture" \
  || fail_test 'Owner check failed for a checkout with a different filesystem owner'
stale_slug=original-owner/oh-my-devenv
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

smoke_phase "Checking Bash 3.2 compatibility..."
# All Bash code must run on macOS /bin/bash 3.2. Bash sources are discovered:
# files with a Bash shebang or ShellCheck directive, Bash dotfiles, and Bash
# overlay examples. `bash -n` rejects newer syntax; the pattern rejects Bash 4+
# features that parse under Bash 3.2 and fail only when executed, which
# ShellCheck does not flag: mapfile/readarray/coproc, wait -n, declare/typeset/
# local attributes -A -g -l -n -u, case-modifying and @ transformations,
# negative subscripts, and [[ -v ]]. Bracketed letters keep the pattern from
# matching its own definition.
bash4_pattern='(^|[^[:alnum:]_])(ma[p]file|rea[d]array|co[p]roc)([^[:alnum:]_]|$)|wa[i]t +-n|(de[c]lare|ty[p]eset|lo[c]al) +-[a-zA-Z]*[Aglnu]|\$\{#?[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?([\^,]|@[QEPAaKk])|\[[ ]*-[0-9]+[ ]*\]\}|\[\[ +-[v] '
bash_sources="$(
  {
    grep -rlE --exclude-dir=.git --exclude='*.md' '^#!.*bash|^# shellcheck shell=bash' "$repo_root"
    find "$repo_root" -path "$repo_root/.git" -prune -o -type f \
      \( -name 'dot_bash*' -o -path '*/dot_bash/*' -o -name dot_profile \
      -o -name '*.bash' -o -name '*.bash.example' \) -print
  } | sort -u
)"
[[ -n "$bash_sources" ]] || fail_test "no Bash sources discovered"
while IFS= read -r bash_source; do
  if [[ "$bash_source" != *.tmpl ]]; then
    syntax_check bash "$bash_source"
  fi
  if grep -nE -- "$bash4_pattern" "$bash_source" | grep -vE '^[0-9]+:[[:space:]]*#'; then
    fail_test "Bash 4+ construct in $bash_source; Bash code must run on Bash 3.2"
  fi
done <<<"$bash_sources"
smoke_phase "Classifying pull request paths for CI..."
ci_needs_checks="$script_dir/ci-needs-checks.sh"
assert_ci_needs_checks() {
  local expected="$1"
  local paths="$2"
  local actual=""

  actual="$(printf '%s' "$paths" | bash "$ci_needs_checks")"
  [[ "$actual" == "$expected" ]] \
    || fail_test "ci-needs-checks.sh printed $actual, expected $expected, for: $paths"
}
assert_ci_needs_checks false $'docs/design/README.md\n'
assert_ci_needs_checks false $'CHANGELOG.md\n'
assert_ci_needs_checks true $'AGENTS.md\n'
assert_ci_needs_checks true $'CONTRIBUTING.md\n'
assert_ci_needs_checks true $'docs/forking.md\n'
assert_ci_needs_checks true $'README.md\n'
assert_ci_needs_checks true $'README.zh.md\n'
assert_ci_needs_checks true $'docs/01-onboarding.md\n'
assert_ci_needs_checks true $'docs/02-reference.md\n'
assert_ci_needs_checks true $'docs/local-overlay-examples/README.md\n'
assert_ci_needs_checks true $'docs/hook.sh\n'
assert_ci_needs_checks true $'docs/dot_bashrc.md\n'
for bootstrap_path in bootstrap/install.sh bootstrap/install.ps1 bootstrap/manifests/presets.tsv bootstrap/scripts/presets.sh bootstrap/windows/presets.ps1; do
  assert_ci_needs_checks true "$bootstrap_path"$'\n'
done
assert_ci_needs_checks true $'LICENSE\n'
assert_ci_needs_checks true $'dot_local/bin/executable_omd\n'
assert_ci_needs_checks true $'bootstrap/scripts/omd.sh\n'
assert_ci_needs_checks true $'bootstrap/manifests/local-overlay-counterparts.tsv\n'
assert_ci_needs_checks true ''
[[ "$(printf '%s\n' README.md bootstrap/manifests/ecosystem/go-tools.txt | bash "$script_dir/ci-needs-agents.sh")" == false ]] \
  || fail_test 'Unrelated pull request paths enabled real agent installs'
for agent_ci_path in bootstrap/manifests/ecosystem/agent-clis.txt bootstrap/windows/install-agent-clis.ps1 \
  bootstrap/scripts/install-agent-clis.sh .chezmoiscripts/run_onchange_after_51-install-agent-clis.sh.tmpl \
  .chezmoiscripts/run_onchange_after_51-install-agent-clis.ps1.tmpl \
  .chezmoiscripts/run_after_55-install-shell-completions.sh.tmpl .chezmoiscripts/run_after_55-install-shell-completions.ps1.tmpl \
  bootstrap/manifests/shell/completions.txt bootstrap/scripts/install-shell-completions.sh \
  bootstrap/windows/completions.ps1 bootstrap/windows/install-shell-completions.ps1 \
  .chezmoiscripts/run_onchange_after_22-install-desktop-assets.sh.tmpl bootstrap/manifests/desktop/Brewfile \
  .chezmoiscripts/run_onchange_after_22-install-desktop-assets.ps1.tmpl .chezmoitemplates/desktop-baseline \
  bootstrap/scripts/go-tools.sh bootstrap/windows/desktop.ps1 bootstrap/windows/system-packages.ps1 \
  bootstrap/scripts/install-maple-mono-font.sh bootstrap/scripts/desktop-font.sh \
  bootstrap/scripts/local-overlays.sh bootstrap/windows/local-overlays.ps1 bootstrap/manifests/local-overlays.tsv \
  bootstrap/scripts/install-apt-packages.sh bootstrap/scripts/install-pacman-packages.sh bootstrap/scripts/install-brew-packages.sh \
  .chezmoiscripts/run_after_60-check.sh.tmpl bootstrap/scripts/check.sh \
  dot_local/bin/executable_omd dot_local/bin/omd.ps1 dot_local/bin/omd.cmd \
  bootstrap/scripts/omd.sh bootstrap/windows/omd.ps1 bootstrap/windows/profile-probe.ps1 \
  bootstrap/manifests/stacks.txt dot_bash/env.bash.tmpl bootstrap/windows/tests/ci-configuration.ps1 .github/workflows/ci.yml; do
  [[ "$(printf '%s\n' "$agent_ci_path" | bash "$script_dir/ci-needs-agents.sh")" == true ]] \
    || fail_test "Pull request path did not enable real agent installs: $agent_ci_path"
done

smoke_phase "Checking bootstrap Bash output uses renderer helpers..."
# Hooks under .chezmoiscripts/ and Bash scripts under bootstrap/scripts/
# (other than common.sh and this suite) must emit user-facing status lines
# through common.sh helpers rather than bare printf/echo status markers.
# Deliberate pre-source guards are explicitly allowlisted below and must remain
# matched so stale entries fail the suite.
output_lint_allow_files=()
output_lint_allow_substrings=()
output_lint_allow_hits=()
allow_raw_output() {
  output_lint_allow_files+=("$1")
  output_lint_allow_substrings+=("$2")
  output_lint_allow_hits+=(0)
}
# Pre-source XDG_CONFIG_HOME guard before common.sh is loaded.
allow_raw_output ".chezmoiscripts/run_before_00-banner.sh.tmpl" "unsupported XDG_CONFIG_HOME="
# Unsupported-OS branch exits without sourcing common.sh.
allow_raw_output ".chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" "supported systems are macOS, Debian/Ubuntu, and Arch Linux families."
# Unsupported package-manager branch exits without sourcing common.sh.
allow_raw_output ".chezmoiscripts/run_onchange_after_20-install-system-packages.sh.tmpl" "unsupported system package manager"
# Pre-source argument-count guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/check.sh" "[error] %s [--format json]"
# Pre-source XDG_CONFIG_HOME guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/check.sh" "unsupported XDG_CONFIG_HOME="
# Pre-source argument guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/ci-apply.sh" "[error] %s --minimal | <desktop-baseline: true|false> <agents: true|false>"
# Pre-source CI=true guard before common.sh is loaded.
allow_raw_output "bootstrap/scripts/ci-apply.sh" "applies to and uninstalls from the home directory."
# Overlay initialization skips common.sh so it can run with invalid bootstrap.env data.
allow_raw_output "bootstrap/scripts/omd.sh" "Review the hook and register it"
allow_raw_output "bootstrap/scripts/omd.sh" "Edit the placeholders in this overlay"

# Derive the renderer's plain bracketed status labels from the golden fixture
# so the lint stays in sync with common.sh and does not flag TOML/INI section
# headers such as [tools].
output_lint_plain_labels="$(
  LC_ALL=C awk -F '\t' '
    $1 == "plain" {
      s = $4
      sub(/^[[:space:]]+/, "", s)
      if (s ~ /^\[[a-z][a-z-]*\]/) {
        sub(/\].*$/, "", s)
        sub(/^\[/, "", s)
        if (!seen[s]++) {
          out = (out == "" ? s : out "|" s)
        }
      }
    }
    END { print out }
  ' "$output_fixtures/cli-output.tsv"
)"
[[ -n "$output_lint_plain_labels" ]] \
  || fail_test "no plain status labels derived from $output_fixtures/cli-output.tsv"

# Match printf/echo logical lines (joining backslash continuations and reporting
# the first physical line number) whose printed text starts with a plain
# renderer label, phase/warning marker (==>, ! ), renderer glyph (✓, ✗, ❯, ›,
# ▸), or emoji (UTF-8 F0 9F.. or E2 98..9E). Using LC_ALL=C with octal byte
# ranges keeps matching identical across macOS BSD awk and Linux gawk
# regardless of locale.
find_raw_status_output() {
  LC_ALL=C awk -v labels="$output_lint_plain_labels" '
    function ends_with_continuation(line,    n, i) {
      n = 0
      for (i = length(line); i >= 1 && substr(line, i, 1) == "\\"; i--) {
        n++
      }
      return (n % 2) == 1
    }
    function flush_line() {
      if (buf != "" && buf ~ pat) {
        printf "%d:%s\n", start_nr, buf
      }
      buf = ""
    }
    BEGIN {
      emoji = "(\360\237|\342[\230-\236]|\342\200\272|\342\226\270)"
      marker = "(\\[(" labels ")\\]|==>|[!] |" emoji ")"
      fmt = "([\"'\''][[:space:]]*%[sb][^\"'\'']*[\"'\''][[:space:]]+)?"
      esc = "(\\\\n|\\\\r|\\\\033\\[[0-9;]*m|\\\\e\\[[0-9;]*m|\\\\x1b\\[[0-9;]*m)"
      pat = "(^|[[:space:];|&`(])(printf|echo)([[:space:]]+-[neE]+|[[:space:]]+--)*[[:space:]]+" fmt "\\$?[\"'\'']?[[:space:]]*" esc "*[[:space:]]*" marker
      buf = ""
      start_nr = 0
    }
    {
      if (buf == "") {
        if ($0 ~ /^[[:space:]]*#/) next
        start_nr = NR
        buf = $0
      } else {
        buf = substr(buf, 1, length(buf) - 1) $0
      }
      if (ends_with_continuation(buf)) next
      flush_line()
    }
    END { flush_line() }
  ' "$1"
}

# Self-check the matcher on synthetic cases: TOML/INI section headers are data
# writes (must pass), while backslash-continued status lines must fail on their
# first physical line number.
cat >"$tmp_dir/output-lint-toml.sh" <<'EOF'
#!/usr/bin/env bash
printf '[tools]\n' >"$config"
EOF
if [[ -n "$(find_raw_status_output "$tmp_dir/output-lint-toml.sh")" ]]; then
  fail_test "output lint must not flag TOML section data writes"
fi
cat >"$tmp_dir/output-lint-continued.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' \
  '[ok] installed'
EOF
output_lint_continued_match="$(find_raw_status_output "$tmp_dir/output-lint-continued.sh")"
if [[ "$output_lint_continued_match" != 2:* ]]; then
  fail_test "output lint must catch backslash-continued status lines on their first line (got: $output_lint_continued_match)"
fi

output_lint_violations=()
for output_lint_file in "$repo_root"/.chezmoiscripts/*.sh.tmpl "$repo_root"/bootstrap/scripts/*.sh "$repo_root"/dot_local/bin/executable_omd; do
  output_lint_rel="${output_lint_file#"$repo_root"/}"
  case "$output_lint_rel" in
    bootstrap/scripts/common.sh | bootstrap/scripts/run-smoke-tests.sh) continue ;;
  esac
  output_lint_matches="$(find_raw_status_output "$output_lint_file")"
  [[ -n "$output_lint_matches" ]] || continue
  while IFS= read -r output_lint_match; do
    [[ -n "$output_lint_match" ]] || continue
    output_lint_line_no="${output_lint_match%%:*}"
    output_lint_line_text="${output_lint_match#*:}"
    output_lint_allowed=0
    output_lint_idx=0
    while [[ "$output_lint_idx" -lt "${#output_lint_allow_files[@]}" ]]; do
      if [[ "${output_lint_allow_files[$output_lint_idx]}" == "$output_lint_rel"
        && "$output_lint_line_text" == *"${output_lint_allow_substrings[$output_lint_idx]}"* ]]; then
        output_lint_allow_hits[output_lint_idx]=$((output_lint_allow_hits[output_lint_idx] + 1))
        output_lint_allowed=1
      fi
      output_lint_idx=$((output_lint_idx + 1))
    done
    if [[ "$output_lint_allowed" -eq 0 ]]; then
      output_lint_violations+=("$output_lint_rel:$output_lint_line_no: $output_lint_line_text")
    fi
  done <<<"$output_lint_matches"
done
if [[ "${#output_lint_violations[@]}" -gt 0 ]]; then
  for output_lint_violation in "${output_lint_violations[@]}"; do
    log_detail "$output_lint_violation"
  done
  fail_test "hand-written status output found in bootstrap Bash code; use common.sh renderer helpers"
fi
output_lint_stale=()
output_lint_idx=0
while [[ "$output_lint_idx" -lt "${#output_lint_allow_files[@]}" ]]; do
  if [[ "${output_lint_allow_hits[$output_lint_idx]}" -eq 0 ]]; then
    output_lint_stale+=("${output_lint_allow_files[$output_lint_idx]} (${output_lint_allow_substrings[$output_lint_idx]})")
  fi
  output_lint_idx=$((output_lint_idx + 1))
done
if [[ "${#output_lint_stale[@]}" -gt 0 ]]; then
  for output_lint_entry in "${output_lint_stale[@]}"; do
    log_detail "$output_lint_entry"
  done
  fail_test "stale output-lint allowlist entries matched no violating line"
fi

smoke_phase "Running shellcheck on bootstrap scripts..."
standalone_sources=("$repo_root/dot_local/bin/executable_omd")
while IFS= read -r standalone_source; do
  standalone_sources+=("$standalone_source")
done < <(find "$bootstrap_dir/scripts" "$bootstrap_dir/tests" \
  -path "$bootstrap_dir/tests/smoke" -prune -o \
  -type f -name '*.sh' ! -path "$bootstrap_dir/scripts/run-smoke-tests.sh" -print)
shellcheck -P "$repo_root" -x "${standalone_sources[@]}" \
  "$bootstrap_dir/install.sh" \
  "$repo_root/docs/local-overlay-examples/git-pre-push.example"
# Follow the entry point's sources so ShellCheck sees the shared fixture state.
shellcheck -x -a "$bootstrap_dir/scripts/run-smoke-tests.sh"

log_phase_done
log_summary "Smoke tests passed."
