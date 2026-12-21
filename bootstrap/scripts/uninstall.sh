#!/usr/bin/env bash
#
# Reverse chezmoi-managed baseline files plus a small whitelist of
# bootstrap-owned directories. Default is dry-run; nothing is deleted
# unless you pass --confirm.
#
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
# shellcheck disable=SC1091
source "$script_dir/common.sh"
# shellcheck disable=SC1091
source "$script_dir/desktop-font.sh"
# shellcheck disable=SC1091
source "$script_dir/stack-selection.sh"

oh_my_zsh_dir="$(oh_my_devenv_oh_my_zsh_dir)"
oh_my_zsh_dir_quoted="$(printf '%q' "$oh_my_zsh_dir")"

usage() {
  log_phase "Usage: uninstall.sh [--confirm] [--no-backup]"
  log_info "Default: preview the candidate paths and state buckets."
  log_info "--confirm: back up and remove the candidates, then clear scriptState and entryState."
  log_info "--no-backup: skip the pre-delete tarball with --confirm."
  log_info "The source checkout and installed packages, mise shims, and Go and uv tools stay in place."
  log_info "Oh My Zsh stays in $oh_my_zsh_dir_quoted."
  log_info "First-run backups stay in place, including with --no-backup."
  log_phase_done
}

CONFIRM=0
NO_BACKUP=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --confirm)
      CONFIRM=1
      ;;
    --no-backup)
      NO_BACKUP=1
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      log_error "unknown argument: $1" "Usage: uninstall.sh [--confirm] [--no-backup]"
      exit 1
      ;;
  esac
  shift
done

install_error_trap "$0"
if ((CONFIRM)); then
  log_phase "Uninstalling the baseline..."
else
  log_phase "Uninstall preview"
fi

if ! command -v chezmoi >/dev/null 2>&1; then
  log_error "chezmoi is not on PATH; cannot enumerate managed files."
  exit 1
fi

report_uninstall_skip() {
  if ((CONFIRM)); then
    log_skip "$1"
  else
    log_would skip "$1"
  fi
}

require_safe_uninstall_parent() {
  local parent=""
  if parent="$(local_overlay_first_unsafe_parent "$1")"; then
    log_error "Unsafe parent '$parent' for '$1'. Restore a real directory before retrying."
    return 1
  fi
}

is_whitelist_dir() {
  local marker
  marker="$(maple_mono_font_marker)"
  [[ "$1" == "$(maple_mono_font_dir)" && ! -L "$1" && -d "$1" && ! -L "$marker" && -f "$marker" ]]
}

can_remove_whitelist_dir() {
  local font_path backup_path
  if ! is_whitelist_dir "$1"; then
    report_uninstall_skip "directory is not an owned whitelist directory: $1"
    return 1
  fi
  if [[ ! -d "$first_run_backups" ]]; then return 0; fi
  if ! font_path="$(cd -P -- "$1" && pwd -P)" \
    || ! backup_path="$(cd -P -- "$first_run_backups" && pwd -P)"; then
    report_uninstall_skip "cannot resolve the font directory and first-run backup root: $1"
    return 1
  fi
  if [[ "$backup_path" == "$font_path" || "$backup_path" == "$font_path/"*
    || "$first_run_backups" == "$1/"* ]]; then
    report_uninstall_skip "font directory contains the first-run backup root $first_run_backups: $1"
    return 1
  fi
}

# Print one path per line, longest first, so nested files disappear before
# their parent directories.
longest_first() {
  awk 'NF { print length, $0 }' | sort -nr | cut -d' ' -f2-
}

# --- Build candidate list -------------------------------------------------

# chezmoi prints one absolute path per line with `--format=`. Always point it
# at the repo that contains this script; a bare command can resolve to an
# empty default source on CI or a source checkout. A failing producer aborts
# the run instead of yielding an empty candidate list.
case "$(uname -s)" in
  Darwin) completion_platform=darwin ;;
  *) completion_platform=linux ;;
esac

list_owned_completions() {
  "$BASH" "$script_dir/install-shell-completions.sh" list "$completion_platform" \
    "$repo_root/bootstrap/manifests/shell/completions.txt"
}

# Only the final fail message of a single .chezmoiignore diagnostic can authorize a retry.
is_selection_failure() {
  local diagnostic="$1" known="$2" key
  local prefix='error calling fail: chezmoi configuration requires a boolean '
  local suffix=". Set it with 'chezmoi edit-config', then run 'chezmoi apply'. Save a private config copy before using 'chezmoi init' as described in docs/03-maintenance.md#release--rollout."

  [[ "$diagnostic" == 'chezmoi: template: .chezmoiignore:'*">: $prefix"*"$suffix"
    && "${diagnostic%%"$prefix"*}" != *'error calling fail:'*
    && "$diagnostic" != *$'\n'* && "$diagnostic" != *$'\r'* ]] || return 1
  key="${diagnostic#*"$prefix"}"
  key="${key%"$suffix"}"
  [[ "$key" == desktopBaseline
    || ("$key" == stacks.?* && $'\n'"$known"$'\n' == *$'\n'"${key#stacks.}"$'\n'*) ]]
}

list_managed_files() {
  local diagnostic diagnostic_file stack known_stacks stack_json
  local -a managed=(managed '--include=files,symlinks' --path-style=absolute --format=)
  local -a selections=()

  diagnostic_file="$(mktemp)" || return 1
  if candidates="$(chezmoi --source="$repo_root" "${managed[@]}" 2>"$diagnostic_file")"; then
    cat "$diagnostic_file" >&2
    rm -f "$diagnostic_file"
    return 0
  fi
  diagnostic="$(cat "$diagnostic_file")"
  rm -f "$diagnostic_file"
  known_stacks="$(read_known_stacks)" || return 1
  if [[ -n "$candidates" ]] || ! is_selection_failure "$diagnostic" "$known_stacks"; then
    log_error "chezmoi managed failed." "$diagnostic"
    return 1
  fi
  while IFS= read -r stack; do
    [[ -n "$stack" ]] || continue
    selections+=("\"$stack\":true")
  done <<<"$known_stacks"
  stack_json="$(
    IFS=,
    printf '%s' "${selections[*]-}"
  )"
  log_warn "The saved chezmoi configuration has missing or invalid selection keys. Uninstall is enumerating managed targets from the current repository inventory."
  candidates="$(chezmoi --source="$repo_root" --override-data="{\"desktopBaseline\":true,\"stacks\":{$stack_json}}" "${managed[@]}")" || {
    log_error "chezmoi managed failed with the current repository inventory."
    return 1
  }
  selection_recovered=1
}

selection_recovered=0
list_managed_files || exit 1
completion_candidates="$(list_owned_completions)" || {
  log_error "shell completion inventory failed."
  exit 1
}
candidates+=$'\n'"$completion_candidates"

font_directory="$(maple_mono_font_dir)"
first_run_backups="$(oh_my_devenv_first_run_backup_root)"
if is_whitelist_dir "$font_directory"; then
  candidates+=$'\n'"$font_directory"
fi

rem_files=()
rem_dirs=()
overlay_logged=$'\n'

while IFS= read -r p; do
  if local_overlay_matches_path "$p"; then
    overlay_logged+="$p"$'\n'
    report_uninstall_skip "overlay-protected: $p"
    continue
  fi

  require_safe_uninstall_parent "$p"
  if [[ -d "$p" ]]; then
    if can_remove_whitelist_dir "$p"; then
      if ((CONFIRM == 0)); then log_would remove "directory (whitelist): $p"; fi
      rem_dirs+=("$p")
    fi
    continue
  fi

  if [[ -f "$p" || -L "$p" ]]; then
    if ((CONFIRM == 0)); then log_would remove "file: $p"; fi
    rem_files+=("$p")
    continue
  fi

  report_uninstall_skip "path does not exist: $p"
done < <(printf '%s\n' "$candidates" | sort -u | longest_first)

# User-created overlays may not appear in `chezmoi managed`; still log them
# when present so the dry run documents their protection.
while IFS= read -r p; do
  [[ "$overlay_logged" == *$'\n'"$p"$'\n'* ]] && continue
  report_uninstall_skip "overlay-protected: $p"
done < <(local_overlay_existing_paths)

if [[ -e "$oh_my_zsh_dir" || -L "$oh_my_zsh_dir" ]]; then
  log_info "Oh My Zsh stays in $oh_my_zsh_dir_quoted. Back up custom files before running rm -r -- $oh_my_zsh_dir_quoted"
fi
if [[ -e "$first_run_backups" || -L "$first_run_backups" ]]; then
  log_info "First-run backups stay in $(printf '%q' "$first_run_backups")."
fi

if ((CONFIRM == 0)); then
  for bucket in scriptState entryState; do
    log_would reset "main chezmoi state bucket: $bucket"
  done
  log_phase_done
  log_summary "Dry-run complete (--confirm not passed). No files were deleted."
  exit 0
fi

# --- Backup ---------------------------------------------------------------

if ((NO_BACKUP == 0)); then
  umask 077
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  state_home="${XDG_STATE_HOME:-$HOME/.local/state}"
  if [[ "$state_home" != /* || "/$state_home/" == */../* ]]; then
    log_error "Unsupported XDG_STATE_HOME='$state_home'. Use an absolute path without '..' segments."
    exit 1
  fi
  backup_base="${state_home}/chezmoi-uninstall-backup"
  backup_root="$backup_base/$ts"
  if unsafe_parent="$(local_overlay_first_unsafe_parent "$backup_root")" || [[ -L "$backup_base" ]]; then
    log_error "Unsafe uninstall backup directory '${unsafe_parent:-$backup_base}'. Restore a real directory before retrying."
    exit 1
  fi
  if ! mkdir -p "$backup_base" || ! mkdir -m 0700 "$backup_root" || ! chmod 0700 "$backup_root"; then
    log_error "Cannot reserve uninstall backup '$backup_root'. Check permissions or retry at a new timestamp."
    exit 1
  fi
  listfile="$(mktemp)"
  trap 'rm -f "$listfile"' EXIT

  for p in ${rem_files[@]+"${rem_files[@]}"}; do
    if [[ -e "$p" || -L "$p" ]]; then
      printf '%s\n' "$p" >>"$listfile"
    fi
  done

  if [[ -s "$listfile" ]]; then
    backup_archive="$backup_root/managed-files.tgz"
    : >"$backup_archive"
    chmod 0600 "$backup_archive"
    tar -P -czf "$backup_archive" -T "$listfile"
    log_ok backed-up "$backup_archive"
  fi

  for d in ${rem_dirs[@]+"${rem_dirs[@]}"}; do
    can_remove_whitelist_dir "$d" || continue
    arc="$backup_root/tree-$(basename "$d").tgz"
    : >"$arc"
    chmod 0600 "$arc"
    tar -czf "$arc" -C "$(dirname "$d")" "$(basename "$d")"
    log_ok backed-up "$arc"
  done
else
  log_skip "backup (--no-backup)"
fi

# --- Remove ---------------------------------------------------------------

for p in ${rem_files[@]+"${rem_files[@]}"}; do
  if [[ $'\n'"$completion_candidates"$'\n' == *$'\n'"$p"$'\n'* ]]; then
    # Reuse the installer's ownership check immediately before deletion. A
    # user may have replaced a generated file since the initial inventory.
    current_completions="$(list_owned_completions)"
    if [[ $'\n'"$current_completions"$'\n' != *$'\n'"$p"$'\n'* ]]; then
      log_skip "completion is no longer owned: $p"
      continue
    fi
  fi
  if [[ -f "$p" || -L "$p" ]]; then
    require_safe_uninstall_parent "$p"
    rm -f "$p"
    log_ok removed "$p"
  fi
done

for d in ${rem_dirs[@]+"${rem_dirs[@]}"}; do
  if can_remove_whitelist_dir "$d"; then
    require_safe_uninstall_parent "$d"
    rm -rf "$d"
    log_ok removed "$d"
  fi
done

# Use the same source and default config resolution as the managed inventory.
# Reset run_once scriptState and run_onchange entryState for the install hooks.
# The every-apply hook 60 does not depend on either bucket.
for bucket in scriptState entryState; do
  if state_result="$(chezmoi --source="$repo_root" state delete-bucket --bucket="$bucket" 2>&1)"; then
    log_ok reset "main chezmoi state bucket: $bucket"
  elif [[ "$state_result" == "chezmoi: bucket not found" ]]; then
    log_skip "main chezmoi state bucket already absent: $bucket"
  else
    log_error "Could not reset main chezmoi state bucket: $bucket" "$state_result"
    exit 1
  fi
done

log_phase_done
log_summary "Uninstall finished (--confirm). Source checkout kept."
if ((selection_recovered)); then
  log_next "Save a private config copy, run 'chezmoi init', restore your local settings, then run 'chezmoi apply'. See docs/03-maintenance.md#release--rollout."
else
  log_next "Re-run chezmoi apply to restore the baseline."
fi
if [[ -d "$first_run_backups" && ! -L "$first_run_backups" ]]; then
  for snapshot in "$first_run_backups"/*; do
    [[ -d "$snapshot" && ! -L "$snapshot" ]] || continue
    log_next "To recover pre-baseline files, preview: bash $(printf '%q' "$script_dir/omd.sh") restore"
    log_next "Add --apply after reviewing the preview."
    break
  done
fi
