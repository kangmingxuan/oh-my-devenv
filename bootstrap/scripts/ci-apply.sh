#!/usr/bin/env bash
#
# Run the clean-machine round trip that CI requires on every platform: apply,
# reapply, uninstall, and restore. The script applies to and uninstalls from
# $HOME, so it runs only in disposable environments that set CI=true.
set -euo pipefail

minimal=false
if [[ $# -eq 1 && "$1" == --minimal ]]; then
  minimal=true
  desktop_baseline=false
  agents=false
elif [[ $# -eq 2 && ("$1" == true || "$1" == false) && ("$2" == true || "$2" == false) ]]; then
  desktop_baseline="$1"
  agents="$2"
else
  printf '[error] %s --minimal | <desktop-baseline: true|false> <agents: true|false>\n\n' "$0" >&2
  exit 2
fi

# Require CI=true from the caller before loading the local overlay.
if [[ "${CI:-}" != true ]]; then
  printf '[error] %s applies to and uninstalls from the home directory. Run it only in a disposable environment with CI=true.\n\n' "$0" >&2
  exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"

# shellcheck disable=SC1091
source "$script_dir/common.sh"
# shellcheck source=bootstrap/scripts/stack-selection.sh
source "$script_dir/stack-selection.sh"
# shellcheck source=bootstrap/scripts/check-report.sh
source "$script_dir/check-report.sh"
# shellcheck source=bootstrap/scripts/uv-tools.sh
source "$script_dir/uv-tools.sh"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/ci-apply.XXXXXXXXXX")"
default_config_root="$HOME/.config"
drill="${CI_RECOVERY_DRILL:-false}"

record_recovery_phase() {
  if [[ "$drill" == true ]]; then printf '%s=pass\n' "$1" >>"${GITHUB_OUTPUT:?}"; fi
}

step() {
  if [[ -n "${log_phase_started:-}" ]]; then log_phase_done; fi
  log_phase "$*"
}

apply_baseline() {
  chezmoi apply --source="$repo_root" 2>&1 | tee "$1"
}

assert_hooks_ran() {
  if ! grep -Fq "Installing shell completions..." "$1"; then
    log_error "the completion hook did not run in $1."
    exit 1
  fi
}

assert_healthy_check() {
  local required='config.selection system.packages managed.files managed.omd runtime.mise shell.assets shell.completions system.version'
  local versions='chezmoi: git: mise:'
  if ! bash "$script_dir/omd.sh" --config "$config_file" check --format json >"$work_dir/check.json"; then
    log_error 'The standalone environment check failed after apply.'
    return 1
  fi
  if ! check_report_rows "$config_file" <"$work_dir/check.json" >"$work_dir/check.tsv"; then
    log_error 'The standalone environment check did not return a valid report.'
    return 1
  fi
  if [[ "$desktop_baseline" == true ]]; then
    required+=' desktop.packages desktop.assets'
    versions+=' ghostty:'
  fi
  if [[ " $configured_stacks " == *' go '* ]]; then required+=' ecosystem.go'; fi
  if [[ -n "$selected_uv_tools" ]]; then required+=' ecosystem.uv'; fi
  if ! awk -F '\t' -v required="$required" -v versions="$versions" '
      BEGIN {
        count = split(required, ids, " ")
        for (i = 1; i <= count; i++) required_id[ids[i]] = 1
        version_count = split(versions, version_subjects, " ")
      }
      NR == FNR {
        if ($4 == "unix" || $4 == "both") metadata[$1] = $2 FS $3
        next
      }
      !($1 in metadata) || metadata[$1] != $2 FS $3 || $4 !~ /^(ok|warn|skip)$/ { exit 1 }
      $4 == "skip" && ($1 in required_id) { exit 1 }
      $1 ~ /^(system.version|runtime.mise)$/ && !$5 { exit 1 }
      $5 && seen[$1, $5]++ { exit 1 }
      $4 == "ok" { verified[$1] = 1; verified_subject[$1, $5] = 1 }
      END {
        for (i = 1; i <= count; i++) if (!verified[ids[i]]) exit 1
        for (i = 1; i <= version_count; i++) if (!verified_subject["system.version", version_subjects[i]]) exit 1
        if (!verified_subject["runtime.mise", "mise toolchain:"] || !verified_subject["runtime.mise", "mise current:"]) exit 1
      }
    ' "$work_dir/check-catalog.tsv" "$work_dir/check.tsv"; then
    log_error 'The standalone environment check omitted required evidence or returned an invalid finding.'
    return 1
  fi
}

assert_uninstalled_check() {
  local status=0
  bash "$script_dir/omd.sh" --config "$config_file" check --format json >"$work_dir/uninstalled.json" || status=$?
  if [[ "$status" != 1 ]] \
    || ! check_report_rows "$config_file" <"$work_dir/uninstalled.json" >"$work_dir/uninstalled.tsv" \
    || ! awk -F '\t' '
      NR == FNR {
        if ($4 == "unix" || $4 == "both") metadata[$1] = $2 FS $3
        next
      }
      !($1 in metadata) || metadata[$1] != $2 FS $3 || $4 !~ /^(ok|warn|error|skip)$/ { exit 1 }
      $4 == "error" && $1 == "managed.files" && $5 == "missing" { files = 1 }
      $4 == "error" && $1 == "managed.omd" { launcher = 1 }
      $4 == "error" && $1 == "runtime.mise" && $5 == "mise toolchain:" { toolchain = 1 }
      END { if (!files || !launcher || !toolchain) exit 1 }
    ' "$work_dir/check-catalog.tsv" "$work_dir/uninstalled.tsv"; then
    log_error "Expected exit 1 and errors for managed.files (missing), managed.omd and runtime.mise (mise toolchain) after uninstall. Exit $status."
    return 1
  fi
}

destination_inventory() {
  local path home_pattern
  local -a walk
  local -a hash=(sha256sum)
  if ! command -v sha256sum >/dev/null 2>&1; then hash=(shasum -a 256); fi

  # The baseline deploys only dot entries in HOME. Runner-owned trees such as
  # the work root and the runner installation change during any step, so record
  # every top-level entry but descend only into dot entries.
  home_pattern="$(printf '%s' "$HOME" | sed 's/[][\\*?]/\\&/g')"
  walk=(find "$HOME" -path "$home_pattern/[!.]*/*" -prune -o)

  # Keep empty directories and link targets. Never traverse links.
  "${walk[@]}" -type d -print0 | LC_ALL=C sort -z
  "${walk[@]}" ! -type d ! -type f -print0 | LC_ALL=C sort -z \
    | while IFS= read -r -d '' path; do
      printf '%s\0' "$path"
      if [[ -L "$path" ]]; then
        printf 'link\0'
        readlink "$path"
      elif [[ -S "$path" ]]; then
        printf 'socket\0'
      elif [[ -p "$path" ]]; then
        printf 'fifo\0'
      else
        log_error "Unsupported destination entry: $path"
        return 1
      fi
      printf '\0'
    done
  "${walk[@]}" -type f -print0 | LC_ALL=C sort -z | xargs -0 "${hash[@]}"
}

verify_restore() {
  local snapshot="$1" file target index
  local -a destinations=("$HOME/.zshrc" "$default_config_root/mise/config.toml")
  local -a seeds=("$work_dir/seed.zshrc" "$work_dir/seed.mise-config.toml")
  local -a restore=(bash "$script_dir/omd.sh" --config "$config_file" restore "${snapshot##*/}")
  destination_inventory >"$work_dir/before-preview"
  "${restore[@]}" >"$work_dir/preview.log"
  destination_inventory >"$work_dir/after-preview"
  if ! cmp -s "$work_dir/before-preview" "$work_dir/after-preview"; then
    log_error 'Restore preview changed the destination.'
    diff -u <(tr '\000' '\n' <"$work_dir/before-preview") \
      <(tr '\000' '\n' <"$work_dir/after-preview") | sed -n '1,50p' >&2 || true
    return 1
  fi
  for target in "${destinations[@]}"; do
    grep -Fxq "$(printf '  restore %q' "$target")" "$work_dir/preview.log"
  done
  find "$snapshot" -type f -print0 >"$work_dir/targets"
  while IFS= read -r -d '' file; do
    target="${file#"$snapshot"}"
    if [[ -e "$target" || -L "$target" ]]; then
      log_error "Expected an absent restore destination after preview: $target"
      return 1
    fi
  done <"$work_dir/targets"
  record_recovery_phase preview
  "${restore[@]}" --apply >"$work_dir/restore.log"
  for index in "${!destinations[@]}"; do
    target="${destinations[$index]}"
    grep -Fxq "$(printf '  restored %q' "$target")" "$work_dir/restore.log"
    if ! cmp -s "${seeds[$index]}" "$target" || ! cmp -s "${seeds[$index]}" "$snapshot$target"; then
      log_error "Restore bytes do not match the seed and snapshot: $target"
      return 1
    fi
  done
  record_recovery_phase restore
}

assert_desktop_hook_ran() {
  if [[ "$desktop_baseline" == true ]] \
    && ! grep -Eq '^==> Installing the (Linux desktop baseline|desktop baseline via Homebrew)\.\.\.$' "$1"; then
    log_error "the desktop baseline was requested, but the desktop installation branch did not run in $1."
    exit 1
  fi
}

read_apply_phase() {
  awk -v header="==> $2" '/^==> (Installing agent CLIs|Installing shell completions|Running environment checks)\.\.\.$/ {
      active = ($0 == header); if (active) found = 1
    }
    active { print } END { exit !found }' "$1"
}

step "Seed pre-existing user files"
mkdir -p "$HOME" "$default_config_root/mise"
printf '%s\n' '# pre-existing zshrc' >"$HOME/.zshrc"
printf '%s\n' 'unmanaged_sentinel = true' >"$default_config_root/mise/config.toml"
if [[ "$drill" == true ]]; then
  cp "$HOME/.zshrc" "$work_dir/seed.zshrc"
  cp "$default_config_root/mise/config.toml" "$work_dir/seed.mise-config.toml"
fi

config_file="$default_config_root/chezmoi/chezmoi.toml"
if [[ "$minimal" == true ]]; then
  step "Initialize without the desktop baseline or optional stacks"
  # Use the public prompt keys that render-init.sh checks in the READMEs.
  bool_answers='Install desktop baseline=false'
  stack_inventory="$(read_stack_inventory)"
  while IFS=$'\t' read -r name prompt; do
    [[ -n "$name" ]] || continue
    bool_answers="$bool_answers,$prompt=false"
  done <<<"$stack_inventory"
  chezmoi --source="$repo_root" init --no-tty \
    --promptString 'Git author name=CI Runner,Git author email address=ci@example.com' \
    --promptBool "$bool_answers" </dev/null
  # shellcheck disable=SC2016
  configured_desktop="$(chezmoi --source="$repo_root" --config="$config_file" execute-template '{{ includeTemplate "desktop-baseline" . }}')"
  configured_stacks="$(read_configured_stacks chezmoi "$repo_root" "$config_file")"
  if [[ "$configured_desktop" != false || -n "$configured_stacks" ]]; then
    log_error "minimal init must disable the desktop baseline and every stack."
    exit 1
  fi
else
  step "Render the chezmoi config at its default location"
  known_stacks="$(read_known_stacks)"
  configured_stacks=''
  mkdir -p "$(dirname "$config_file")"
  {
    printf 'name = "CI Runner"\nemail = "ci@example.com"\ndesktopBaseline = %s\n[stacks]\n' "$desktop_baseline"
    for stack in $known_stacks; do
      value=true
      if [[ "$stack" == agents ]]; then value="$agents"; fi
      if [[ "$value" == true ]]; then configured_stacks="${configured_stacks:+$configured_stacks }$stack"; fi
      printf '%s = %s\n' "$stack" "$value"
    done
  } >"$work_dir/data.toml"
  chezmoi execute-template --init \
    --source="$repo_root" \
    --override-data-file "$work_dir/data.toml" \
    --file "$repo_root/.chezmoi.toml.tmpl" >"$config_file"
fi
selected_uv_tools="$(read_uv_tool_requirements "$repo_root/bootstrap/manifests/ecosystem/uv-tools.txt" "$configured_stacks")"

read_check_catalog "$repo_root/bootstrap/manifests/checks.tsv" >"$work_dir/check-catalog.tsv"

step "First apply"
apply_baseline "$work_dir/apply-first.log"
assert_hooks_ran "$work_dir/apply-first.log"
assert_desktop_hook_ran "$work_dir/apply-first.log"
assert_healthy_check

if [[ "$agents" == true ]]; then
  step "Verify agent CLIs in a fresh managed Bash session"
  # shellcheck source=bootstrap/scripts/install-agent-clis.sh
  source "$script_dir/install-agent-clis.sh"
  # shellcheck source=bootstrap/scripts/go-path.sh
  source "$script_dir/go-path.sh"
  # Let the fresh shell load its own managed and vendor paths. Keep system,
  # Homebrew, and unrelated runner directories available to its startup files.
  managed_paths=(
    "$HOME/bin" "$HOME/.local/bin" "$(oh_my_devenv_go_path_entry)"
    "$(
      unset GOPATH GOBIN
      oh_my_devenv_go_path_entry
    )"
    "$HOME/.local/share/mise/shims" "$(oh_my_devenv_mise_shims_dir)"
    "${CODEX_INSTALL_DIR:-}" "${HC_INSTALL_DIR:-}"
  )
  probe_path=""
  IFS=: read -r -a runner_paths <<<"$PATH"
  for directory in ${runner_paths[@]+"${runner_paths[@]}"}; do
    [[ -n "$directory" ]] || continue
    for managed_directory in "${managed_paths[@]}"; do
      [[ -n "$managed_directory" ]] || continue
      if [[ "$directory" == "$managed_directory" || "$directory" -ef "$managed_directory" ]]; then
        continue 2
      fi
    done
    probe_path="${probe_path:+$probe_path:}$directory"
  done

  read_apply_phase "$work_dir/apply-first.log" 'Installing agent CLIs...' >"$work_dir/agent-install.log"
  runner_os="$(uname -s)"
  runner_arch="$(uname -m)"
  rows="$(read_agent_manifest "$repo_root/bootstrap/manifests/ecosystem/agent-clis.txt")"
  while IFS=$'\t' read -r name _ _ scope; do
    [[ -n "$name" ]] || continue
    decision="$(agent_row_decision "$name" "$scope" "$desktop_baseline")"
    checked="$(awk -F '\t' -v subject="Agent CLI $name:" '
      $1 == "agents.cli" && $5 == subject { print $4 }
    ' "$work_dir/check.tsv")"
    if [[ "$decision" != eligible ]]; then
      if [[ "$decision" == desktop-off ]]; then
        if [[ "$desktop_baseline" == true || "$scope" != desktop ]] \
          || grep -Fq "Agent CLI $name:" "$work_dir/agent-install.log"; then
          log_error "Unexpected desktop exclusion or activity for $name."
          exit 1
        fi
      else
        notice="$(log_skip "Agent CLI $name: skipped (unsupported architecture: $decision).")"
        if [[ "$runner_os" == Linux || ("$runner_os" == Darwin && "$runner_arch" == arm64) ]] \
          || ! grep -Fxq "$notice" "$work_dir/agent-install.log" || [[ "$checked" != skip ]]; then
          log_error "Unexpected or unconfirmed architecture exclusion for $name on $runner_os $runner_arch."
          exit 1
        fi
      fi
      if grep -F "Agent CLI $name:" "$work_dir/agent-install.log" | grep -Fv 'skipped (unsupported architecture:' >/dev/null \
        || [[ "$checked" != skip ]]; then
        log_error "The installer or standalone check processed the excluded agent $name."
        exit 1
      fi
      continue
    fi
    if [[ "$checked" != ok ]]; then
      log_error "The standalone check did not confirm $name."
      exit 1
    fi
    if grep -Fq "Agent CLI $name: skipped installer; launcher " "$work_dir/agent-install.log"; then
      log_info "Agent CLI $name: cold install remains open on this runner."
    elif ! grep -Fq "Agent CLI $name: installed; launcher " "$work_dir/agent-install.log"; then
      log_error "Hook 51 did not record an install or skip for $name."
      exit 1
    fi
    # An empty environment keeps credentials out of the version probe.
    # shellcheck disable=SC2016
    env -i HOME="$HOME" PATH="$probe_path" TERM=dumb NO_COLOR=1 bash -lic '
      set -e
      [[ "$(type -t -- "$1")" == file ]]
      launcher="$(type -P -- "$1")"
      version="$("$launcher" --version)" || {
        status=$?
        if [[ "$(uname -s)" == Linux ]]; then ldd "$launcher" >&2 || true; fi
        exit "$status"
      }
      runner="$(uname -m)"
      architecture="$(file -Lb -- "$launcher")"
      printf "Agent CLI %s: %s\nLauncher: %s\nRunner: %s\nBinary: %s\n" \
        "$1" "$version" "$launcher" "$runner" "$architecture"
    ' _ "$name" </dev/null
  done <<<"$rows"
fi

step "Check the first-run backup and unmanaged files"
backup_root="$(oh_my_devenv_first_run_backup_root)"
grep -Fxq '# pre-existing zshrc' "$backup_root"/*"$HOME/.zshrc"
# The managed mise config replaced the seeded file after the backup.
grep -Fxq 'unmanaged_sentinel = true' "$backup_root"/*"$default_config_root/mise/config.toml"
if [[ "$drill" == true ]]; then
  backups=("$backup_root"/*"$HOME/.zshrc")
  [[ ${#backups[@]} -eq 1 ]]
  cmp "$work_dir/seed.zshrc" "${backups[0]}"
  snapshot="${backups[0]%"$HOME/.zshrc"}"
  cmp "$work_dir/seed.mise-config.toml" "$snapshot$default_config_root/mise/config.toml"
fi

step "Reapply without changes"
apply_baseline "$work_dir/apply-again.log"
assert_hooks_ran "$work_dir/apply-again.log"
if grep -Eq "Syncing ecosystem tools\.\.\.|Installing agent CLIs\.\.\." "$work_dir/apply-again.log"; then
  log_error "an unchanged reapply reran hook 50 or 51."
  exit 1
fi
assert_healthy_check
record_recovery_phase healthy

step "Uninstall"
if [[ "$drill" == true ]]; then
  bash "$script_dir/omd.sh" --config "$config_file" uninstall --confirm --no-backup
else
  bash "$script_dir/uninstall.sh" --confirm --no-backup
fi
# Restore depends on both buckets being empty, not only on the final hook.
for bucket in scriptState entryState; do
  bucket_contents="$(chezmoi --source="$repo_root" state get-bucket --bucket="$bucket")"
  if [[ "$bucket_contents" != "{}" ]]; then
    log_error "uninstall left entries in the chezmoi $bucket bucket."
    exit 1
  fi
done
if [[ "$drill" == true ]]; then
  [[ ! -e "$HOME/.local/bin/omd" && ! -e "$HOME/.zshrc" && ! -e "$default_config_root/mise/config.toml" ]]
  record_recovery_phase uninstall
  assert_uninstalled_check
  record_recovery_phase diagnosis
  step "Preview and restore the first-run backup"
  verify_restore "$snapshot"
else
  assert_uninstalled_check
fi

step "Reapply the baseline"
apply_baseline "$work_dir/apply-restore.log"
assert_hooks_ran "$work_dir/apply-restore.log"
assert_desktop_hook_ran "$work_dir/apply-restore.log"
record_recovery_phase reapply
assert_healthy_check
record_recovery_phase final

log_phase_done
log_summary "Round trip passed."
