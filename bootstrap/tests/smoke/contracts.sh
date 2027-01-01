#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Bash compatibility, CI path classification and final lint checks.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Checking the frozen 1.x public API..."
check_public_api_v1() {
  local api_fixture="$bootstrap_dir/tests/fixtures/public-api-v1.tsv"
  local api_manifests="$bootstrap_dir/manifests"
  local init_template="$repo_root/.chezmoi.toml.tmpl"
  local current_rows="$tmp_dir/public-api-v1-current.tsv"
  local unix_commands="$tmp_dir/public-api-v1-unix"
  local windows_commands="$tmp_dir/public-api-v1-windows"
  local windows_report="$bootstrap_dir/windows/check-report.ps1"
  local desktop_key desktop_prompt stack_key_prefix
  local unix_statuses windows_write_statuses windows_read_statuses
  local row kind key detail widened_row

  desktop_key="$(sed -n 's/.*promptBoolOnce \. "\([^"]*\)" [$]desktopPrompt .*/\1/p' "$init_template")"
  desktop_prompt="$(sed -n 's/.*[$]desktopPrompt := "\([^"]*\)".*/\1/p' "$init_template")"
  stack_key_prefix="$(sed -n 's/.*promptBoolOnce [$] (printf "\([^"]*\)\.%s" [$]name).*/\1/p' "$init_template")"

  {
    sed -n $'s/.*promptStringOnce \\. "\\([^"]*\\)" "\\([^"]*\\)".*/prompt\t\\1\t\\2/p' "$init_template"
    printf 'prompt\t%s\t%s\n' "$desktop_key" "$desktop_prompt"
    awk -F '\t' -v prefix="$stack_key_prefix" 'BEGIN { OFS = FS } !/^[[:space:]]*(#|$)/ { print "prompt", prefix "." $1, $2 }' \
      "$api_manifests/stacks.txt"
    awk -F '\t' 'BEGIN { OFS = FS } !/^#/ && $1 != "preset" { print "preset", $1 }' "$api_manifests/presets.tsv"
    awk -F '\t' 'BEGIN { OFS = FS } !/^#/ { print "bootstrap_env", $1, $3 }' "$api_manifests/bootstrap-env.tsv"
    awk -F '\t' 'BEGIN { OFS = FS } !/^#/ { print "overlay", $1, $3, $4, $5, $6 }' "$api_manifests/local-overlays.tsv"
    awk -F '\t' 'BEGIN { OFS = FS } $1 ~ /\./ { split($1, id, /\./); print "check_id", $1, id[1], $2, $3 }' "$api_manifests/checks.tsv"
  } >"$current_rows"
  # The main dispatcher is the last top-level case on the first argument.
  awk '
    /^case "[$][{]1:-[}]" in$/ { in_dispatch = 1; commands = ""; next }
    /^esac$/ { in_dispatch = 0 }
    in_dispatch && /^  [a-z][a-z-]*\)/ {
      sub(/^  /, "")
      sub(/\).*/, "")
      commands = commands $0 "\n"
    }
    END { printf "%s", commands }
  ' "$bootstrap_dir/scripts/omd.sh" >"$unix_commands"
  sed -n "/^    switch -CaseSensitive (\\\$command) {$/,/^    }$/s/^        '\\([a-z][a-z-]*\\)' {.*/\\1/p" \
    "$bootstrap_dir/windows/omd.ps1" >"$windows_commands"
  unix_statuses="$(sed -n '/^  case "[$]status" in$/,/^  esac$/s/^    \([a-z][a-z |]*\)).*/\1/p' \
    "$bootstrap_dir/scripts/check-report.sh" | tr -s ' |' '\n')"
  windows_write_statuses="$(sed -n "s/.*[$]Status -cnotin \([^)]*\)).*/\1/p" "$windows_report" | tr -s "', " '\n')"
  windows_read_statuses="$(sed -n "s/.*[$]record\['status'\] -cnotin \(.*\) -or$/\1/p" "$windows_report" | tr -s "', " '\n')"

  while IFS= read -r row || [[ -n "$row" ]]; do
    [[ -n "$row" && "$row" != '#'* ]] || continue
    IFS=$'\t' read -r kind key detail <<<"$row"
    case "$kind" in
      prompt | preset | overlay)
        grep -Fxq -- "$row" "$current_rows" || fail_test "Missing or changed frozen 1.x public API row: $row"
        ;;
      bootstrap_env | check_id)
        widened_row="$row"
        case "$row" in
          *$'\t'unix | *$'\t'windows) widened_row="${row%$'\t'*}"$'\t'both ;;
        esac
        grep -Fxq -e "$row" -e "$widened_row" -- "$current_rows" \
          || fail_test "Missing or changed frozen 1.x public API row: $row"
        ;;
      check_status)
        grep -Fxq -- "$key" <<<"$unix_statuses" \
          || fail_test "bootstrap/scripts/check-report.sh lacks frozen 1.x JSON check status: $key"
        grep -Fxq -- "$key" <<<"$windows_write_statuses" \
          || fail_test "bootstrap/windows/check-report.ps1 cannot write frozen 1.x JSON check status: $key"
        grep -Fxq -- "$key" <<<"$windows_read_statuses" \
          || fail_test "bootstrap/windows/check-report.ps1 cannot read frozen 1.x JSON check status: $key"
        ;;
      omd_subcommand)
        grep -Fxq -- "$key" "$unix_commands" || fail_test "bootstrap/scripts/omd.sh lacks frozen 1.x subcommand: $key"
        grep -Fxq -- "$key" "$windows_commands" || fail_test "bootstrap/windows/omd.ps1 lacks frozen 1.x subcommand: $key"
        ;;
      checkout_default)
        grep -Fxq -- "$key=$detail" "$bootstrap_dir/install.sh" \
          || fail_test "bootstrap/install.sh lacks frozen 1.x checkout default: $key=$detail"
        grep -Fxq -- "\$$key = '$detail'" "$bootstrap_dir/install.ps1" \
          || fail_test "bootstrap/install.ps1 lacks frozen 1.x checkout default: $key=$detail"
        ;;
      entry_point)
        [[ -f "$bootstrap_dir/$key" ]] || fail_test "Missing frozen 1.x entry point: bootstrap/$key"
        ;;
      *) fail_test "Invalid frozen 1.x public API row: $row" ;;
    esac
  done <"$api_fixture"
}
check_public_api_v1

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
assert_ci_needs_checks none $'docs/design/README.md\nCHANGELOG.md\n'
assert_ci_needs_checks docs $'AGENTS.md\nCONTRIBUTING.md\ndocs/forking.md\n'
assert_ci_needs_checks docs $'docs/01-onboarding.md\ndocs/02-reference.md\ndocs/03-maintenance.md\nCHANGELOG.md\n'
assert_ci_needs_checks docs $'CHANGELOG.md\ndocs/01-onboarding.md'
assert_ci_needs_checks full $'docs/01-onboarding.md\nREADME.md\n'
assert_ci_needs_checks full $'README.md\ndocs/01-onboarding.md\n'
assert_ci_needs_checks full $'CHANGELOG.md\ndocs/new-file.md\n'
assert_ci_needs_checks full $'docs/01-onboarding.md\n\n'
assert_ci_needs_checks full $'README.md\n'
assert_ci_needs_checks full $'README.zh.md\n'
assert_ci_needs_checks full $'docs/local-overlay-examples/README.md\n'
assert_ci_needs_checks full $'.agents/skills/devenv-doctor/SKILL.md\n'
assert_ci_needs_checks full $'.agents/skills/refresh-devenv-baseline/SKILL.md\n'
assert_ci_needs_checks full $'.agents/skills/refresh-devenv-baseline/agents/openai.yaml\n'
assert_ci_needs_checks full $'docs/hook.sh\n'
assert_ci_needs_checks full $'docs/design/dot_bashrc.md\n'
for bootstrap_path in bootstrap/install.sh bootstrap/install.ps1 bootstrap/manifests/presets.tsv bootstrap/scripts/presets.sh \
  bootstrap/windows/presets.ps1 bootstrap/tests/fixtures/public-api-v1.tsv; do
  assert_ci_needs_checks full "$bootstrap_path"$'\n'
done
assert_ci_needs_checks full $'LICENSE\n'
assert_ci_needs_checks full $'dot_local/bin/executable_omd\n'
assert_ci_needs_checks full $'bootstrap/scripts/omd.sh\n'
assert_ci_needs_checks full $'bootstrap/manifests/local-overlay-counterparts.tsv\n'
assert_ci_needs_checks full ''

smoke_phase "Checking which tests read paths that skip full CI..."
# Use the same one-path-per-line format as the workflow's git diff --name-only.
git -c safe.directory="$repo_root" -C "$repo_root" ls-files >"$tmp_dir/ci-tracked"
while IFS= read -r ci_path; do
  ci_scope="$(bash "$ci_needs_checks" <<<"$ci_path")"
  case "$ci_scope" in
    full) continue ;;
    none | docs) ;;
    *) fail_test "Unknown CI scope for $ci_path: $ci_scope" ;;
  esac
  if grep -Fxq -- "$repo_root/$ci_path" <<<"$bash_sources"; then
    fail_test "Bash source $ci_path requires full CI, got $ci_scope"
  fi
  printf '%s\t%s\n' "$ci_scope" "$ci_path"
done <"$tmp_dir/ci-tracked" >"$tmp_dir/ci-paths"
for ci_scope in none docs; do
  grep -q "^$ci_scope"$'\t' "$tmp_dir/ci-paths" || fail_test "No tracked paths with CI scope $ci_scope"
done

# Match literal paths, including Windows separators. Check each occurrence so
# a diagnostic link or a Git exclusion cannot hide a file read on the same line.
(
  cd "$repo_root" || exit 1
  LC_ALL=C find bootstrap/tests bootstrap/windows/tests -type f \
    -exec awk -F '\t' '
      FNR == NR { scope[$2] = $1; next }
      FILENAME == "bootstrap/tests/smoke/contracts.sh" && $0 ~ /^[[:space:]]*assert_ci_needs_checks[[:space:]]/ { next }
      {
        docs = (FILENAME == "bootstrap/tests/smoke/docs.sh")
        gsub(/\\/, "/")
        for (path in scope) {
          if (docs && scope[path] == "docs") continue
          rest = $0
          while ((pos = index(rest, path))) {
            prefix = substr(rest, 1, pos - 1)
            rest = substr(rest, pos + length(path))
            if (docs && prefix ~ /:!$/) continue
            if (prefix ~ /[[:alnum:]_]$/ || rest ~ /^[#[:alnum:]]/) continue
            printf "%s:%d references %s (CI scope %s)\n", FILENAME, FNR, path, scope[path]
            invalid = 1
          }
        }
      }
      END { if (invalid) exit 1 }
    ' "$tmp_dir/ci-paths" {} +
) || fail_test "A test references a path that skips it. Update ci-needs-checks.sh."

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
# The cold-start driver rejects misuse and reports failures before any checkout exists in the container.
allow_raw_output "bootstrap/scripts/ci-install-linux.sh" "printf '[error] %s\\n\\n'"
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

smoke_phase "Verifying smoke runner CLI and scheduler contracts..."
runner_fixture="$tmp_dir/runner-fixture"
mkdir -p "$runner_fixture/bootstrap/scripts" "$runner_fixture/bootstrap/tests/smoke"
cp "$bootstrap_dir/scripts/run-smoke-tests.sh" "$runner_fixture/bootstrap/scripts/"
cp "$bootstrap_dir/scripts/common.sh" "$runner_fixture/bootstrap/scripts/"
cp "$bootstrap_dir/tests/check-smoke-phase-registration.sh" "$runner_fixture/bootstrap/tests/"
cp "$bootstrap_dir/tests/smoke/common.sh" "$runner_fixture/bootstrap/tests/smoke/"
# Populate the minimal paths copied into the runner's read-only snapshot.
mkdir -p "$runner_fixture/.chezmoiscripts" "$runner_fixture/.chezmoitemplates" \
  "$runner_fixture/AppData" "$runner_fixture/dot_local/share/oh-my-devenv" "$runner_fixture/private_dot_ssh"
: >"$runner_fixture/.chezmoi.toml.tmpl"
: >"$runner_fixture/.chezmoiignore"
: >"$runner_fixture/dot_local/share/oh-my-devenv/xdg.sh"
runner_phases="$(bash "$runner_fixture/bootstrap/scripts/run-smoke-tests.sh" --list-phases)"
runner_sample_phases=()
while IFS= read -r runner_phase; do
  [[ -n "$runner_phase" ]] || continue
  if [[ "$runner_phase" != docs && "${#runner_sample_phases[@]}" -lt 3 ]]; then
    runner_sample_phases+=("$runner_phase")
  fi
  cat >"$runner_fixture/bootstrap/tests/smoke/$runner_phase.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'fixture-phase:%s\n' '$runner_phase'
EOF
done <<<"$runner_phases"
[[ "${#runner_sample_phases[@]}" -eq 3 ]] \
  || fail_test 'Expected at least three non-docs smoke phases from --list-phases'
runner_p1="${runner_sample_phases[0]}"
runner_p2="${runner_sample_phases[1]}"
runner_p3="${runner_sample_phases[2]}"
runner_overlap_marker="$tmp_dir/runner-overlap.marker"
# Make the first sampled phase wait for a marker created by the third so the
# test proves parallel overlap as well as deterministic registration-order logs.
cat >"$runner_fixture/bootstrap/tests/smoke/$runner_p1.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
waited=0
while [[ ! -f '$runner_overlap_marker' && "\$waited" -lt 60 ]]; do
  sleep 0.05
  waited=\$((waited + 1))
done
[[ -f '$runner_overlap_marker' ]] || {
  printf 'parallel overlap marker missing\n' >&2
  exit 1
}
printf 'fixture-phase:%s\n' '$runner_p1'
EOF
cat >"$runner_fixture/bootstrap/tests/smoke/$runner_p2.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'fixture-phase:%s\n' '$runner_p2'
exit 1
EOF
cat >"$runner_fixture/bootstrap/tests/smoke/$runner_p3.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
: >'$runner_overlap_marker'
printf 'fixture-phase:%s\n' '$runner_p3'
EOF
runner_bin="$runner_fixture/bootstrap/scripts/run-smoke-tests.sh"
for bad_runner_args in '--phase unknown' '--phase' '--jobs 0' '--jobs abc' '--docs --phase docs' '--unknown-flag'; do
  runner_bad_status=0
  # shellcheck disable=SC2086
  bash "$runner_bin" $bad_runner_args >/dev/null 2>"$tmp_dir/runner-bad.err" || runner_bad_status=$?
  [[ "$runner_bad_status" -eq 2 ]] || fail_test "Expected exit 2 for runner args '$bad_runner_args', got $runner_bad_status"
done
rm -f "$runner_overlap_marker"
runner_ok_out="$tmp_dir/runner-ok.out"
bash "$runner_bin" --phase "$runner_p3" --phase "$runner_p1" --jobs 2 </dev/null >"$runner_ok_out" 2>&1 \
  || fail_test "Synthetic parallel runner run failed: $(<"$runner_ok_out")"
assert_file_contains "$runner_ok_out" 'Smoke tests passed.'
[[ "$(grep -E '^fixture-phase:' "$runner_ok_out")" == "$(printf 'fixture-phase:%s\nfixture-phase:%s' "$runner_p1" "$runner_p3")" ]] \
  || fail_test "Parallel runner printed logs out of registration order: $(<"$runner_ok_out")"
rm -f "$runner_overlap_marker"
runner_fail_out="$tmp_dir/runner-fail.out"
runner_fail_status=0
bash "$runner_bin" --phase "$runner_p3" --phase "$runner_p2" --phase "$runner_p1" --jobs 3 </dev/null >"$runner_fail_out" 2>&1 || runner_fail_status=$?
[[ "$runner_fail_status" -eq 1 ]] || fail_test "Expected exit 1 for failing synthetic phase, got $runner_fail_status"
assert_file_contains "$runner_fail_out" "Smoke tests failed: $runner_p2"
[[ "$(grep -E '^fixture-phase:' "$runner_fail_out")" == "$(printf 'fixture-phase:%s\nfixture-phase:%s\nfixture-phase:%s' "$runner_p1" "$runner_p2" "$runner_p3")" ]] \
  || fail_test "Failing parallel runner omitted or reordered logs: $(<"$runner_fail_out")"

smoke_phase "Running shellcheck on bootstrap scripts..."
standalone_sources=("$repo_root/dot_local/bin/executable_omd")
while IFS= read -r standalone_source; do
  standalone_sources+=("$standalone_source")
done < <(find "$bootstrap_dir/scripts" "$bootstrap_dir/tests" \
  -path "$bootstrap_dir/tests/smoke" -prune -o \
  -type f -name '*.sh' ! -path "$bootstrap_dir/scripts/run-smoke-tests.sh" -print)
smoke_shellcheck -P "$repo_root" -x "${standalone_sources[@]}" \
  "$bootstrap_dir/install.sh" "$bootstrap_dir/scripts/run-smoke-tests.sh" \
  "$bootstrap_dir"/tests/smoke/*.sh "$repo_root/docs/local-overlay-examples/git-pre-push.example"

log_phase_done
