# shellcheck shell=bash
# Managed targets, overlays, apply, backups and uninstall.

smoke_phase "Verifying the main source deploys only dotfiles..."
# Repository documentation and metadata are not targets:
# every path the main source manages is a dot-path directly under HOME.
managed_listing="$(chezmoi managed --source="$repo_root" --override-data-file "$tmp_data_file" --path-style=absolute)"
while IFS= read -r managed_path; do
  [[ "$managed_path" == "$HOME/."* ]] \
    || fail_test "main chezmoi source deploys a non-dotfile target: $managed_path"
done <<<"$managed_listing"
skill_home="$tmp_dir/skill-home"
mkdir -p "$skill_home"
HOME="$skill_home" XDG_CONFIG_HOME="$skill_home/.config" chezmoi --source="$repo_root" \
  --destination="$skill_home" --persistent-state="$tmp_dir/skill-state" \
  --override-data-file "$tmp_data_file" apply --exclude=scripts
assert_find_empty 'chezmoi deployed the source-only doctor skill' "$skill_home" -name devenv-doctor -print

smoke_phase "Checking the local overlay inventory..."
overlay_manifest="$repo_root/bootstrap/manifests/local-overlays.tsv"
overlay_examples_dir="$repo_root/docs/local-overlay-examples"

if ! local_overlay_load "$overlay_manifest"; then
  fail_test "local overlay inventory validation failed"
fi

if local_overlay_inventory "$tmp_dir/missing-local-overlays.tsv" >/dev/null 2>&1; then
  fail_test "missing local overlay inventory must fail validation"
fi
invalid_overlay_manifest="$tmp_dir/invalid-local-overlays.tsv"
for invalid_overlay_row in \
  $'broken\tbroken.example\t$HOME/.broken\texact\tboth' \
  $'broken\tbroken.example\t$HOME/.broken\texact\tboth\tSecret' \
  $'broken\tbroken.example\t$HOME/.broken\tinvalid\tboth\tstandard' \
  $'broken\tbroken.example\t$HOME/.broken\texact\tWindows\tstandard'; do
  printf '%s\n' "$invalid_overlay_row" >"$invalid_overlay_manifest"
  if local_overlay_inventory "$invalid_overlay_manifest" >/dev/null 2>&1; then
    fail_test "invalid local overlay inventory must fail validation"
  fi
done

duplicate_overlay_manifest="$tmp_dir/duplicate-local-overlays.tsv"
duplicate_overlay_errors="$tmp_dir/duplicate-local-overlays.err"
printf '%s\n' \
  $'first\tfirst.example\t$HOME/.first\texact\tunix\tstandard' \
  $'second\tfirst.example\t$HOME/.second\texact\twindows\tstandard' \
  $'third\tthird.example\t$HOME/.second\texact\tboth\tstandard' \
  >"$duplicate_overlay_manifest"
if local_overlay_inventory "$duplicate_overlay_manifest" >/dev/null 2>"$duplicate_overlay_errors"; then
  fail_test "duplicate local overlay inventory must fail validation"
fi
assert_file_contains "$duplicate_overlay_errors" "duplicate local overlay example"
assert_file_contains "$duplicate_overlay_errors" "duplicate local overlay location"

(
  overlay_fixture="$tmp_dir/overlay-path-fixture"
  mkdir -p "$overlay_fixture"/{scripts,manifests}
  cp "$script_dir/local-overlays.sh" "$overlay_fixture/scripts/"
  printf '%s\n' \
    $'fixture_exact\tfixture-exact.example\t$XDG_CONFIG_HOME/fixture.env\texact\tunix\tstandard' \
    $'fixture_glob\tfixture-glob.example\t$HOME/fixture/*.conf\tglob\twindows\tstandard' \
    >"$overlay_fixture/manifests/local-overlays.tsv"
  # The resolver locates the synthetic manifest relative to the copied script.
  # shellcheck source=/dev/null
  source "$overlay_fixture/scripts/local-overlays.sh"
  [[ "$(local_overlay_example fixture_exact)" == fixture-exact.example ]] \
    || fail_test 'overlay example lookup did not return the inventory name'

  trailing_xdg="$tmp_dir/xdg[smoke]/"
  exact_overlay="${trailing_xdg%/}/fixture.env"
  resolved_overlay="$(XDG_CONFIG_HOME="$trailing_xdg" local_overlay_expand "$(local_overlay_location fixture_exact)" exact)"
  [[ "$resolved_overlay" == "$exact_overlay" ]] \
    || fail_test 'overlay resolution did not normalize a trailing XDG_CONFIG_HOME slash'
  XDG_CONFIG_HOME="$trailing_xdg" local_overlay_matches_path "$exact_overlay" \
    || fail_test 'overlay matching failed with a trailing XDG_CONFIG_HOME slash'

  special_home="$tmp_dir/home[smoke]/"
  glob_overlay="${special_home%/}/fixture/smoke.conf"
  mkdir -p "$(dirname "$glob_overlay")"
  touch "$glob_overlay"
  HOME="$special_home" local_overlay_matches_path "$glob_overlay" \
    || fail_test 'overlay matching treated HOME metacharacters as a glob'
  existing_overlays="$(HOME="$special_home" local_overlay_existing_paths)"
  grep -Fxq "$glob_overlay" <<<"$existing_overlays" \
    || fail_test 'overlay discovery treated HOME metacharacters as a glob'
)

# Every inventory row names an existing example, and every example is
# protected by exactly one inventory row.
while IFS=$'\t' read -r -a overlay_fields; do
  if [[ ! -f "$overlay_examples_dir/${overlay_fields[1]}" ]]; then
    fail_test "overlay inventory example is missing: ${overlay_fields[1]}"
  fi
done < <(local_overlay_inventory "$overlay_manifest")

for overlay_example_path in "$overlay_examples_dir"/*.example; do
  overlay_example="$(basename "$overlay_example_path")"
  overlay_example_count="$(awk -F '\t' -v example="$overlay_example" '$0 !~ /^#/ && $2 == example { count++ } END { print count + 0 }' "$overlay_manifest")"
  if [[ "$overlay_example_count" != "1" ]]; then
    fail_test "overlay example must appear exactly once in inventory: $overlay_example"
  fi
done

git_config_example="$overlay_examples_dir/git-config.example"
git config --file "$git_config_example" --list >/dev/null

smoke_phase "Exercising the documented Git overlay setup..."
git_recipe_root="$tmp_dir/git-overlay-recipe"
mkdir -p "$git_recipe_root/bin" "$git_recipe_root/foreign"
awk '
  /^## Git Configuration and Hooks$/ { section = 1 }
  section && $0 == "```bash" { code = 1; next }
  code && $0 == "```" { exit }
  code { print }
' "$overlay_examples_dir/README.md" >"$git_recipe_root/setup.sh"
[[ -s "$git_recipe_root/setup.sh" ]] || fail_test 'Git overlay setup block is missing'
cat >"$git_recipe_root/bin/chezmoi" <<'STUB'
#!/bin/sh
[ "$#" -eq 1 ] && [ "$1" = source-path ] || exit 99
printf '%s\n' "$GIT_RECIPE_SOURCE"
STUB
chmod +x "$git_recipe_root/bin/chezmoi"
run_git_overlay_recipe() (
  cd "$git_recipe_root/foreign"
  HOME="$1" GIT_RECIPE_SOURCE="$2" PATH="$git_recipe_root/bin:$PATH" bash "$git_recipe_root/setup.sh"
)
git_recipe_config_location="$(local_overlay_location gitconfig exact)"
git_recipe_hook_glob="$(local_overlay_location git_hooks glob)"
git_recipe_hook_location="${git_recipe_hook_glob/\*/pre-push}"
git_recipe_files="$(local_overlay_inventory "$overlay_manifest" \
  | awk -F '\t' '$1 == "gitconfig" || $1 == "git_hooks" { print $1 "=" $2 }')"
git_recipe_config_example="$(sed -n 's/^gitconfig=//p' <<<"$git_recipe_files")"
git_recipe_hook_example="$(sed -n 's/^git_hooks=//p' <<<"$git_recipe_files")"
for git_recipe_case in fresh existing-config existing-hook dangling-config dangling-hook missing-config missing-hook; do
  git_recipe_home="$git_recipe_root/home $git_recipe_case"
  git_recipe_source="$repo_root"
  mkdir -p "$git_recipe_home"
  git_recipe_config="$(XDG_CONFIG_HOME="$git_recipe_home/.config" local_overlay_expand "$git_recipe_config_location" exact)"
  git_recipe_hook="$(XDG_CONFIG_HOME="$git_recipe_home/.config" local_overlay_expand "$git_recipe_hook_location" exact)"
  case "$git_recipe_case" in
    fresh)
      run_git_overlay_recipe "$git_recipe_home" "$git_recipe_source"
      cp "$overlay_examples_dir/$git_recipe_config_example" "$git_recipe_root/expected-config"
      git config --file "$git_recipe_root/expected-config" hook.oh-my-devenv-identity-guard.command "$git_recipe_hook"
      git config --file "$git_recipe_root/expected-config" hook.oh-my-devenv-identity-guard.event pre-push
      [[ -x "$git_recipe_hook" ]] || fail_test 'Git overlay setup did not make the hook executable'
      expect_failure "$git_recipe_root/setup.err" run_git_overlay_recipe "$git_recipe_home" "$git_recipe_source"
      assert_file_contains "$git_recipe_root/setup.err" 'Merge the examples manually.'
      cmp -s "$git_recipe_root/expected-config" "$git_recipe_config" \
        || fail_test 'Git overlay setup did not produce or preserve the inventory Git config'
      cmp -s "$overlay_examples_dir/$git_recipe_hook_example" "$git_recipe_hook" \
        || fail_test 'Git overlay setup did not produce or preserve the inventory hook'
      ;;
    existing-* | dangling-*)
      git_recipe_existing="$git_recipe_config"
      git_recipe_other="$git_recipe_hook"
      if [[ "$git_recipe_case" == *-hook ]]; then
        git_recipe_existing="$git_recipe_hook"
        git_recipe_other="$git_recipe_config"
      fi
      mkdir -p "$(dirname "$git_recipe_existing")"
      git_recipe_link="$git_recipe_home/missing"
      if [[ "$git_recipe_case" == dangling-* ]]; then
        ln -s "$git_recipe_link" "$git_recipe_existing"
      else
        printf 'keep existing overlay\n' >"$git_recipe_existing"
        cp "$git_recipe_existing" "$git_recipe_root/original"
      fi
      expect_failure "$git_recipe_root/setup.err" run_git_overlay_recipe "$git_recipe_home" "$git_recipe_source"
      assert_file_contains "$git_recipe_root/setup.err" "Target already exists: $git_recipe_existing."
      assert_file_contains "$git_recipe_root/setup.err" 'Merge the examples manually.'
      [[ ! -e "$git_recipe_other" && ! -L "$git_recipe_other" ]] \
        || fail_test 'Git overlay setup created the other target after rejection'
      if [[ "$git_recipe_case" == dangling-* ]]; then
        [[ "$(readlink "$git_recipe_existing")" == "$git_recipe_link" && ! -e "$git_recipe_link" ]] \
          || fail_test 'Git overlay setup changed a dangling symlink or wrote through it'
      else
        cmp -s "$git_recipe_root/original" "$git_recipe_existing" \
          || fail_test 'Git overlay setup changed an existing file'
      fi
      ;;
    missing-*)
      git_recipe_source="$git_recipe_root/source $git_recipe_case"
      git_recipe_present="$git_recipe_hook_example"
      git_recipe_missing="$git_recipe_config_example"
      if [[ "$git_recipe_case" == missing-hook ]]; then
        git_recipe_present="$git_recipe_config_example"
        git_recipe_missing="$git_recipe_hook_example"
      fi
      mkdir -p "$git_recipe_source/docs/local-overlay-examples"
      cp "$overlay_examples_dir/$git_recipe_present" "$git_recipe_source/docs/local-overlay-examples/"
      expect_failure "$git_recipe_root/setup.err" run_git_overlay_recipe "$git_recipe_home" "$git_recipe_source"
      assert_file_contains "$git_recipe_root/setup.err" "Cannot read Git overlay example: $git_recipe_source/docs/local-overlay-examples/$git_recipe_missing"
      [[ ! -e "$git_recipe_config" && ! -L "$git_recipe_config"
        && ! -e "$git_recipe_hook" && ! -L "$git_recipe_hook" ]] \
        || fail_test 'Git overlay setup left a target after a source was missing'
      ;;
  esac
done

smoke_phase "Applying main-source configuration under temporary homes..."
config_test_home="$tmp_dir/main-config-home"
desktop_config="$tmp_dir/desktop-chezmoi.toml"
{
  cat <<'EOF'
[data]
name = "Config Smoke"
email = "config@example.com"
desktopBaseline = true
EOF
  stack_fixture_data toml true
} >"$desktop_config"
desktop_chezmoi() {
  local destination="$1"
  local override_data="$2"
  shift 2

  chezmoi --config="$desktop_config" --persistent-state="$destination.boltdb" \
    --source="$repo_root" --destination="$destination" \
    --override-data="$override_data" "$@"
}
mkdir -p "$config_test_home"
config_enabled="$(desktop_override_data "$supported_linux_chezmoi_data")"
config_managed_listing="$(desktop_chezmoi "$config_test_home" "$config_enabled" \
  managed --include=files,symlinks --path-style=absolute --format= "$config_test_home/.config")"
[[ -n "$config_managed_listing" ]] || fail_test "main source manages no config files"
while IFS= read -r config_target; do
  [[ "$config_target" == "$config_test_home/.config/"* ]] \
    || fail_test "config target escaped the main destination: $config_target"
done <<<"$config_managed_listing"
# Seed every overlay slot in the config root and prove that main apply preserves it.
config_overlay_listing="$(while IFS=$'\t' read -r -a overlay_fields; do
  # shellcheck disable=SC2016
  [[ "${overlay_fields[2]}" == '$XDG_CONFIG_HOME/'* ]] || continue
  overlay_target="$(HOME="$config_test_home" XDG_CONFIG_HOME="$config_test_home/.config" \
    local_overlay_expand "${overlay_fields[2]}" exact)"
  [[ "${overlay_fields[3]}" != glob ]] || overlay_target="${overlay_target/\*/smoke}"
  if grep -Fxq "$overlay_target" <<<"$config_managed_listing"; then
    fail_test "main source manages local overlay ${overlay_fields[0]}"
  fi
  mkdir -p "$(dirname "$overlay_target")"
  printf '# keep local overlay\n' >"$overlay_target"
  printf '%s\n' "$overlay_target"
done < <(local_overlay_inventory "$overlay_manifest"))"
desktop_chezmoi "$config_test_home" "$config_enabled" apply --exclude=scripts "$config_test_home/.config"

[[ "$(file_mode "$config_test_home/.config")" == 755 ]] || fail_test "main config root must be 0755"
while IFS= read -r config_target; do
  [[ "$(file_mode "$config_target")" == 644 ]] || fail_test "config file permissions changed: $config_target"
done <<<"$config_managed_listing"
while IFS= read -r overlay_target; do
  [[ "$(cat "$overlay_target")" == '# keep local overlay' ]] || fail_test "main apply changed $overlay_target"
done <<<"$config_overlay_listing"
config_status="$(desktop_chezmoi "$config_test_home" "$config_enabled" status --exclude=scripts "$config_test_home/.config")"
[[ -z "$config_status" ]] || fail_test "main config source is dirty after apply: $config_status"

# Derive desktop targets by comparing enabled and disabled renders. Check
# removal both on opt-out and when a formerly supported machine is unsupported.
desktop_platform_cases=(
  "macos|true|$darwin_chezmoi_data"
  "ubuntu|true|$supported_linux_chezmoi_data"
  'arch|true|{"os":"linux","osRelease":{"id":"arch","idLike":"","versionID":""},"kernel":{"osrelease":"linux"}}'
  "wsl|false|$wsl_chezmoi_data"
  "unsupported|false|$unsupported_chezmoi_data"
)
for desktop_case in "${desktop_platform_cases[@]}"; do
  IFS='|' read -r desktop_name desktop_supported desktop_platform_data <<<"$desktop_case"
  desktop_home="$tmp_dir/desktop-$desktop_name-home"
  mkdir -p "$desktop_home"
  desktop_enabled="$(desktop_override_data "$desktop_platform_data")"
  desktop_disabled="${desktop_enabled/\"desktopBaseline\":true/\"desktopBaseline\":false}"
  desktop_targets=()
  while IFS= read -r desktop_target; do
    [[ -n "$(desktop_chezmoi "$desktop_home" "$desktop_enabled" cat "$desktop_target")" ]] || continue
    [[ -z "$(desktop_chezmoi "$desktop_home" "$desktop_disabled" cat "$desktop_target")" ]] || continue
    desktop_targets+=("$desktop_target")
  done < <(desktop_chezmoi "$desktop_home" "$desktop_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  if [[ "$desktop_supported" == true && ${#desktop_targets[@]} -eq 0 ]]; then
    fail_test "desktop baseline renders no targets on supported platform $desktop_name"
  fi
  if [[ "$desktop_supported" != true && ${#desktop_targets[@]} -ne 0 ]]; then
    fail_test "desktop baseline renders targets on unsupported platform $desktop_name: ${desktop_targets[*]}"
  fi
  # First populate every desktop target using the supported Ubuntu render.
  desktop_chezmoi "$desktop_home" "$config_enabled" apply --exclude=scripts "$desktop_home/.config"
  desktop_chezmoi "$desktop_home" "$desktop_enabled" apply --exclude=scripts "$desktop_home/.config"
  # The apply can change the render context. Check the pre-apply target list.
  for desktop_target in ${desktop_targets[@]+"${desktop_targets[@]}"}; do
    [[ -f "$desktop_target" && -s "$desktop_target" ]] \
      || fail_test "enabling the desktop baseline did not write $desktop_target"
  done
  while IFS= read -r desktop_target; do
    if [[ -n "$(desktop_chezmoi "$desktop_home" "$desktop_enabled" cat "$desktop_target")" ]]; then
      [[ -s "$desktop_target" ]] || fail_test "main apply did not write $desktop_target"
    else
      [[ ! -e "$desktop_target" ]] || fail_test "inactive desktop config was not removed: $desktop_target"
    fi
  done < <(desktop_chezmoi "$desktop_home" "$desktop_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  desktop_chezmoi "$desktop_home" "$desktop_disabled" apply --exclude=scripts "$desktop_home/.config"
  # Ubuntu's desktop targets must now all be absent on every platform.
  while IFS= read -r desktop_target; do
    [[ -n "$(desktop_chezmoi "$desktop_home" "$config_enabled" cat "$desktop_target")" ]] || continue
    [[ -z "$(desktop_chezmoi "$desktop_home" "${config_enabled/\"desktopBaseline\":true/\"desktopBaseline\":false}" cat "$desktop_target")" ]] || continue
    [[ ! -e "$desktop_target" ]] || fail_test "opt-out or unsupported platform left $desktop_target in place"
  done < <(desktop_chezmoi "$desktop_home" "$config_enabled" managed --include=files --path-style=absolute --format= "$desktop_home/.config")
  printf '%s\n' ${desktop_targets[@]+"${desktop_targets[@]}"} >"$tmp_dir/desktop-$desktop_name-targets"
done
if [[ "$(wc -l <"$tmp_dir/desktop-ubuntu-targets")" -le "$(wc -l <"$tmp_dir/desktop-macos-targets")" ]]; then
  fail_test "Ubuntu desktop targets must include the Fontconfig workaround beyond the macOS set"
fi

# Hook 10 must back up main-source config files before they are overwritten.
backup_home="$tmp_dir/first-backup-home"
backup_config="$tmp_dir/first-backup.toml"
backup_source="$tmp_dir/backup-source"
backup_brew="$tmp_dir/backup-prefixes/opt/homebrew/bin/brew"
mkdir -p "$backup_home" "$backup_source" "$tmp_dir/backup-bin" "${backup_brew%/*}"
cp -R "$repo_root"/{.chezmoiignore,.chezmoitemplates,bootstrap,dot_*,private_dot_*} "$backup_source/"
map_smoke_brew_prefixes "$xdg_resolver" "$tmp_dir/backup-prefixes" \
  >"$backup_source/dot_local/share/oh-my-devenv/xdg.sh"
printf '#!/bin/sh\nexit 0\n' >"$backup_brew"
chmod +x "$backup_brew"
{
  cat <<'EOF'
[data]
name = "Backup Smoke"
email = "backup@example.com"
desktopBaseline = true
EOF
  stack_fixture_data toml true
} >"$backup_config"
for backup_command in git curl; do
  printf '#!/bin/sh\nexit 0\n' >"$tmp_dir/backup-bin/$backup_command"
  chmod +x "$tmp_dir/backup-bin/$backup_command"
done
backup_listing="$(HOME="$backup_home" XDG_CONFIG_HOME="$backup_home/.config" \
  chezmoi --config="$backup_config" --source="$backup_source" managed \
  --include=files --path-style=absolute --format= "$backup_home/.config")"
while IFS= read -r backup_target; do
  backup_expected="$tmp_dir/backup-expected/${backup_target#"$backup_home/"}"
  mkdir -p "$(dirname "$backup_target")" "$(dirname "$backup_expected")"
  printf '# pre-existing config: %s\n' "${backup_target#"$backup_home/"}" >"$backup_expected"
  cp "$backup_expected" "$backup_target"
done <<<"$backup_listing"
HOME="$backup_home" XDG_CONFIG_HOME="$backup_home/.config" \
  chezmoi --config="$backup_config" --source="$backup_source" execute-template \
  --file "$repo_root/.chezmoiscripts/run_once_before_10-bootstrap.sh.tmpl" >"$tmp_dir/backup-hook.sh"
(
  cd "$backup_home"
  for invalid_state in relative-state "$backup_home/created/../escaped-state" "$backup_home/created/.."; do
    status=0
    env -i HOME="$backup_home" PATH="$tmp_dir/backup-bin:/usr/bin:/bin" \
      XDG_STATE_HOME="$invalid_state" bash -x "$tmp_dir/backup-hook.sh" >"$tmp_dir/backup-invalid.out" 2>"$tmp_dir/backup-invalid.err" || status=$?
    [[ "$status" == 1 ]] || fail_test "Hook 10 accepted XDG_STATE_HOME='$invalid_state'"
    assert_file_contains "$tmp_dir/backup-invalid.err" "Unsupported XDG_STATE_HOME='$invalid_state'. Use an absolute path without '..' segments."
    assert_file_not_contains "$tmp_dir/backup-invalid.err" '+ cp -Lp '
    [[ ! -e relative-state && ! -e created && ! -e escaped-state && ! -e chezmoi-first-run-backup ]] \
      || fail_test 'Hook 10 created an invalid backup directory'
  done
)
(
  umask 022
  env -i HOME="$backup_home" PATH="$tmp_dir/backup-bin:/usr/bin:/bin" \
    XDG_CONFIG_HOME="$backup_home/.config" XDG_STATE_HOME="$backup_home/.local/state" \
    bash -x "$tmp_dir/backup-hook.sh" >"$tmp_dir/backup-hook.log" 2>"$tmp_dir/backup-hook.trace"
)
backup_root_fixture="$(HOME="$backup_home" XDG_STATE_HOME="" oh_my_devenv_first_run_backup_root)"
for parent in "$backup_home/.local" "$backup_home/.local/state" "$backup_root_fixture"; do
  [[ "$(oh_my_devenv_regular_file_mode "$parent")" == 755 ]] || fail_test "Hook 10 changed the caller's umask for $parent"
done
for snapshot in "$backup_root_fixture"/*; do
  [[ "$(oh_my_devenv_regular_file_mode "$snapshot")" == 700 ]] || fail_test "Expected private snapshot directory: $snapshot"
done
if [[ "$(uname -s)" == Darwin ]]; then
  assert_file_contains "$tmp_dir/backup-hook.trace" "printf '%s\n' $backup_brew"
fi
while IFS= read -r backup_target; do
  backup_copy="$(find "$backup_home/.local/state" -type f -path "*$backup_target")"
  [[ -n "$backup_copy" ]] || fail_test "hook 10 did not back up $backup_target"
  backup_expected="$tmp_dir/backup-expected/${backup_target#"$backup_home/"}"
  cmp -s "$backup_expected" "$backup_copy" || fail_test "hook 10 changed the backup of $backup_target"
  cmp -s "$backup_expected" "$backup_target" || fail_test "hook 10 changed the original $backup_target"
done <<<"$backup_listing"

# Force the next backup to collide with an occupied timestamp.
backup_stamp=20260101T010203Z
cat >"$tmp_dir/backup-bin/date" <<'STUB'
#!/bin/sh
if [ "$*" = '-u +%Y%m%dT%H%M%SZ' ]; then
  printf '%s\n' "$BACKUP_STAMP"
else
  exec /usr/bin/env PATH=/usr/bin:/bin date "$@"
fi
STUB
chmod +x "$tmp_dir/backup-bin/date"
# Fail only after one file was copied. Restore must have no snapshot to select.
cat >"$tmp_dir/backup-bin/cp" <<'STUB'
#!/bin/sh
if [ -e "$HOME/copied" ]; then exit 29; fi
/bin/cp "$@" && touch "$HOME/copied"
STUB
chmod +x "$tmp_dir/backup-bin/cp"
expect_failure "$tmp_dir/backup-copy.err" env -i HOME="$backup_home" PATH="$tmp_dir/backup-bin:/usr/bin:/bin" \
  BACKUP_STAMP="$backup_stamp" XDG_STATE_HOME="$tmp_dir/failed-state" bash "$tmp_dir/backup-hook.sh"
assert_file_contains "$tmp_dir/backup-copy.err" 'failed to back up'
failed_root="$(XDG_STATE_HOME="$tmp_dir/failed-state" oh_my_devenv_first_run_backup_root)"
[[ -f "$backup_home/copied" && -d "$failed_root" && -z "$(ls -A "$failed_root")" ]] \
  || fail_test 'Hook 10 left a partial snapshot or staging directory'
while IFS= read -r backup_target; do
  cmp "$tmp_dir/backup-expected/${backup_target#"$backup_home/"}" "$backup_target"
done <<<"$backup_listing"
rm "$tmp_dir/backup-bin/cp"

backup_sentinel="$backup_root_fixture/$backup_stamp$backup_target"
mkdir -p "${backup_sentinel%/*}"
printf 'preserve previous bytes\n' >"$backup_sentinel"
expect_backup_refusal() {
  expect_failure "$tmp_dir/backup-refusal.err" env -i HOME="$backup_home" PATH="$tmp_dir/backup-bin:/usr/bin:/bin" \
    BACKUP_STAMP="$backup_stamp" bash "$tmp_dir/backup-hook.sh"
  assert_file_contains "$tmp_dir/backup-refusal.err" "$1"
}
expect_backup_refusal "$backup_root_fixture/$backup_stamp"
[[ "$(<"$backup_sentinel")" == 'preserve previous bytes' ]] || fail_test 'Hook 10 overwrote an existing snapshot'
for backup_link in "$backup_root_fixture" "${backup_root_fixture%/*}"; do
  mv "$backup_link" "$tmp_dir/real-backup"
  mkdir "$tmp_dir/linked-backup"
  ln -s "$tmp_dir/linked-backup" "$backup_link"
  expect_backup_refusal "$backup_link"
  assert_file_contains "$tmp_dir/backup-refusal.err" 'Move it aside'
  rmdir "$tmp_dir/linked-backup" || fail_test 'Hook 10 wrote through a linked directory'
  rm "$backup_link"
  mv "$tmp_dir/real-backup" "$backup_link"
done

smoke_phase "Testing uninstall previews, backups, deletion, and state reset..."
uninstall_home="$tmp_dir/uninstall home"
uninstall_config_home="$uninstall_home/.config"
uninstall_data_home="$tmp_dir/uninstall-data"
uninstall_state_home="$tmp_dir/uninstall-state"
mkdir -p "$uninstall_home" "$uninstall_config_home/chezmoi" "$uninstall_state_home"
uninstall_config="$uninstall_config_home/chezmoi/chezmoi.toml"
{
  cat <<EOF
persistentState = "$uninstall_state_home/main.boltdb"
[data]
name = "Uninstall Smoke"
email = "uninstall@example.com"
desktopBaseline = false
EOF
  stack_fixture_data toml false
} >"$uninstall_config"
cp "$uninstall_config" "$tmp_dir/uninstall-valid.toml"

# Every command, including every --confirm invocation, uses explicit fixture
# roots. Resolve symlinks before checking HOME so an alias cannot pass the guard.
with_uninstall_fixture() (
  export HOME="$uninstall_home"
  export XDG_CONFIG_HOME="$uninstall_config_home"
  export XDG_DATA_HOME="$uninstall_data_home"
  export XDG_STATE_HOME="$uninstall_state_home"
  export XDG_CACHE_HOME="$tmp_dir/uninstall-cache"
  fixture_home="$(cd "$HOME" && pwd -P)"
  fixture_root="$(cd "$tmp_dir" && pwd -P)"
  if [[ "$fixture_home" == "$real_home" || "$fixture_home" != "$fixture_root/"* ]]; then
    fail_test "refusing uninstall test outside a temporary HOME: $fixture_home"
  fi
  "$@"
)

case "$(uname -s)" in
  Darwin) uninstall_completion_platform=darwin ;;
  *) uninstall_completion_platform=linux ;;
esac
with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  install "$uninstall_completion_platform" "$completion_manifest" >/dev/null
uninstall_unowned_completion="$(with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  list "$uninstall_completion_platform" "$completion_manifest" | sed -n '1p')"
[[ -n "$uninstall_unowned_completion" ]] || fail_test "uninstall fixture generated no completions"
printf '# user completion at a current manifest target\n' >"$uninstall_unowned_completion"
# Reuse generated bytes so the installer remains the authority for ownership.
uninstall_obsolete_completion="$uninstall_data_home/zsh/site-functions/_smoke-obsolete"
cp "$reconcile_zsh_dir/_uv" "$uninstall_obsolete_completion"
uninstall_linked_completion="$uninstall_data_home/zsh/site-functions/_smoke-linked"
ln -s "$uninstall_obsolete_completion" "$uninstall_linked_completion"
uninstall_owned_completions="$(with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  list "$uninstall_completion_platform" "$completion_manifest")"
uninstall_replaced_completion="$uninstall_data_home/zsh/site-functions/_smoke-replaced"
cp "$reconcile_zsh_dir/_uv" "$uninstall_replaced_completion"

# Create ordinary and dangling-link fixtures from the real managed inventory.
uninstall_main_listing="$(with_uninstall_fixture chezmoi --source="$repo_root" managed \
  --include=files,symlinks --path-style=absolute --format=)"
while IFS= read -r uninstall_target; do
  [[ "$uninstall_target" == "$uninstall_home/"* ]] \
    || fail_test "uninstall fixture manages a path outside temporary HOME: $uninstall_target"
done <<<"$uninstall_main_listing"
uninstall_main_file="$(sed '/\/.config\//d' <<<"$uninstall_main_listing" | sed -n '1p')"
uninstall_dangling_link="$(sed '/\/.config\//d' <<<"$uninstall_main_listing" | sed -n '2p')"
[[ -n "$uninstall_main_file" && -n "$uninstall_dangling_link" ]] \
  || fail_test "uninstall test needs two managed fixture paths"
mkdir -p "$(dirname "$uninstall_main_file")" "$(dirname "$uninstall_dangling_link")"
printf 'managed fixture\n' >"$uninstall_main_file"
cp "$uninstall_main_file" "$tmp_dir/uninstall-file.expected"
ln -s "$uninstall_home/missing-link-target" "$uninstall_dangling_link"
with_uninstall_fixture chezmoi --source="$repo_root" apply --exclude=scripts "$uninstall_config_home" >/dev/null
# Inactive templates still own removal of their previous targets. Seed those
# files as well so uninstall covers every moved template on every host.
while IFS= read -r uninstall_target; do
  if [[ ! -f "$uninstall_target" && ! -L "$uninstall_target" ]]; then
    mkdir -p "$(dirname "$uninstall_target")"
    printf '# previously deployed config\n' >"$uninstall_target"
  fi
done <<<"$uninstall_main_listing"
# shellcheck disable=SC2016
uninstall_omz_dir="$(with_uninstall_fixture bash -c \
  'source "$1"; oh_my_devenv_oh_my_zsh_dir' _ "$script_dir/common.sh")"
uninstall_custom_plugin="$uninstall_omz_dir/custom/plugins/smoke/smoke.plugin.zsh"
mkdir -p "$(dirname "$uninstall_custom_plugin")"
printf '# keep existing custom plugin\n' >"$uninstall_custom_plugin"
# shellcheck disable=SC2016
uninstall_first_run_backups="$(with_uninstall_fixture bash -c \
  'source "$1"; oh_my_devenv_first_run_backup_root' _ "$script_dir/common.sh")"
mkdir -p "$uninstall_first_run_backups/fixture"
cp "$tmp_dir/uninstall-file.expected" "$uninstall_first_run_backups/fixture/original"
# shellcheck disable=SC2016
uninstall_owned_directory="$(with_uninstall_fixture bash -c \
  'source "$1"; source "$2"; maple_mono_font_dir' _ "$script_dir/common.sh" "$script_dir/desktop-font.sh")"
# shellcheck disable=SC2016
uninstall_font_marker="$(with_uninstall_fixture bash -c \
  'source "$1"; source "$2"; maple_mono_font_marker' _ "$script_dir/common.sh" "$script_dir/desktop-font.sh")"
mkdir -p "$uninstall_owned_directory"
touch "$uninstall_font_marker"
printf 'owned tree fixture\n' >"$uninstall_owned_directory/smoke-owned"
cp "$uninstall_owned_directory/smoke-owned" "$tmp_dir/uninstall-tree.expected"
uninstall_sentinel="$uninstall_home/unrelated/sentinel"
mkdir -p "$(dirname "$uninstall_sentinel")"
printf 'keep unrelated file\n' >"$uninstall_sentinel"
create_uninstall_overlays() {
  local fixture=""
  local -a fields=()

  while IFS=$'\t' read -r -a fields; do
    fixture="$(local_overlay_expand "${fields[2]}" exact)"
    if [[ "${fields[3]}" == glob ]]; then
      fixture="${fixture/\*/smoke}"
    fi
    mkdir -p "$(dirname "$fixture")"
    printf '# keep overlay\n' >"$fixture"
    printf '%s\n' "$fixture"
  done < <(local_overlay_inventory "$overlay_manifest")
}
overlay_fixture_listing="$(with_uninstall_fixture create_uninstall_overlays)"

# The managed SSH config must not alias a protected Git overlay.
uninstall_git_overlay="$(with_uninstall_fixture local_overlay_expand "$gitconfig_overlay_literal" exact)"
uninstall_ssh="$uninstall_home/.ssh"
mv "$uninstall_ssh" "$tmp_dir/uninstall-real-ssh"
ln -s "${uninstall_git_overlay%/*}" "$uninstall_ssh"
[[ "$uninstall_ssh/config" -ef "$uninstall_git_overlay" ]] || fail_test 'Expected a cross-overlay alias'
expect_failure "$tmp_dir/uninstall-alias.err" with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm
assert_file_contains "$tmp_dir/uninstall-alias.err" "$uninstall_ssh"
assert_file_contains "$tmp_dir/uninstall-alias.err" 'Restore a real directory'
assert_file_contains "$uninstall_git_overlay" '# keep overlay'
cmp "$uninstall_main_file" "$tmp_dir/uninstall-file.expected"
assert_find_empty 'Uninstall archived an unsafe inventory' "$uninstall_state_home" -name '*.tgz'
rm "$uninstall_ssh"
mv "$tmp_dir/uninstall-real-ssh" "$uninstall_ssh"

assert_uninstall_selection_rejected() {
  local expected="$1"
  shift
  if with_uninstall_fixture chezmoi --source="$repo_root" "$@" >"$tmp_dir/uninstall-strict.log" 2>&1; then
    fail_test "chezmoi $1 accepted an invalid selection"
  fi
  assert_file_contains "$tmp_dir/uninstall-strict.log" "error calling fail: chezmoi configuration requires a boolean $expected."
}

assert_first_run_backup_preserved() {
  cmp -s "$tmp_dir/uninstall-file.expected" "$1/fixture/original" \
    || fail_test "uninstall changed the first-run backup under $1"
}

for uninstall_bucket in scriptState entryState smokePreserved; do
  with_uninstall_fixture chezmoi --source="$repo_root" state set \
    --bucket="$uninstall_bucket" --key=smoke --value='{"seeded":true}'
done
uninstall_seeded_state="$(with_uninstall_fixture chezmoi --source="$repo_root" state data)"

# A failed inventory must not reach backup, deletion, or state reset.
uninstall_inventory_stub_bin="$tmp_dir/uninstall-inventory-stub-bin"
mkdir -p "$uninstall_inventory_stub_bin"
cat >"$uninstall_inventory_stub_bin/chezmoi" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$UNINSTALL_TEST_CALLS"
case "$*" in
  *--override-data=*)
    printf '%s\n' "$UNINSTALL_TEST_TARGET"
    printf 'chezmoi: fixture inventory retry failed\n' >&2
    ;;
  *)
    if [[ "$UNINSTALL_TEST_PARTIAL" == true ]]; then printf '%s\n' "$UNINSTALL_TEST_TARGET"; fi
    printf '%s\n' "$UNINSTALL_TEST_DIAGNOSTIC" >&2
    ;;
esac
exit 1
STUB
chmod +x "$uninstall_inventory_stub_bin/chezmoi"
uninstall_inventory_calls="$tmp_dir/uninstall-inventory-calls"
uninstall_failure_log="$tmp_dir/uninstall-inventory-failure"
uninstall_inventory_warning="Uninstall is enumerating managed targets from the current repository inventory."
uninstall_recovery_hint="Save a private config copy, run 'chezmoi init', restore your local settings, then run 'chezmoi apply'. See docs/03-maintenance.md#release--rollout."
sed '/^desktopBaseline = /d' "$tmp_dir/uninstall-valid.toml" >"$uninstall_config"
assert_uninstall_selection_rejected desktopBaseline managed
uninstall_selection_error="$(cat "$tmp_dir/uninstall-strict.log")"
cp "$tmp_dir/uninstall-valid.toml" "$uninstall_config"
uninstall_unknown=unknown-fixture
while [[ " $full_stacks " == *" $uninstall_unknown "* ]]; do uninstall_unknown+=x; done
for uninstall_failure in unrelated unknown suffix mixed prefixed partial retry; do
  : >"$uninstall_inventory_calls"
  uninstall_partial=false
  case "$uninstall_failure" in
    unrelated) uninstall_diagnostic='chezmoi: fixture inventory failed' ;;
    unknown) uninstall_diagnostic="${uninstall_selection_error//desktopBaseline/stacks.$uninstall_unknown}" ;;
    suffix) uninstall_diagnostic="${uninstall_selection_error//desktopBaseline/desktopBaseline.extra}" ;;
    mixed) uninstall_diagnostic="$uninstall_selection_error"$'\nchezmoi: fixture inventory failed' ;;
    prefixed) uninstall_diagnostic=$'chezmoi: fixture inventory failed\n'"$uninstall_selection_error" ;;
    partial)
      uninstall_diagnostic="$uninstall_selection_error"
      uninstall_partial=true
      ;;
    retry) uninstall_diagnostic="$uninstall_selection_error" ;;
  esac
  uninstall_status=0
  with_uninstall_fixture env PATH="$uninstall_inventory_stub_bin:$PATH" \
    UNINSTALL_TEST_CALLS="$uninstall_inventory_calls" UNINSTALL_TEST_TARGET="$uninstall_main_file" \
    UNINSTALL_TEST_DIAGNOSTIC="$uninstall_diagnostic" UNINSTALL_TEST_PARTIAL="$uninstall_partial" \
    bash "$script_dir/uninstall.sh" --confirm >"$uninstall_failure_log" 2>&1 || uninstall_status=$?
  [[ "$uninstall_status" == 1 ]] || fail_test "$uninstall_failure enumeration should exit 1, got $uninstall_status"
  if [[ "$uninstall_failure" == retry ]]; then
    [[ "$(wc -l <"$uninstall_inventory_calls")" -eq 2 ]] || fail_test 'expected precisely one inventory retry'
    assert_file_contains <(sed -n '2p' "$uninstall_inventory_calls") '--override-data='
    assert_file_contains "$uninstall_failure_log" 'fixture inventory retry failed'
    assert_file_contains "$uninstall_failure_log" "$uninstall_inventory_warning"
  else
    [[ "$(wc -l <"$uninstall_inventory_calls")" -eq 1 ]] || fail_test 'unrelated inventory failure triggered a retry'
    assert_file_not_contains "$uninstall_failure_log" "$uninstall_inventory_warning"
  fi
  if [[ "$uninstall_failure" == partial ]]; then
    assert_file_contains "$uninstall_failure_log" 'chezmoi managed failed.'
    assert_file_contains "$uninstall_failure_log" 'chezmoi configuration requires a boolean desktopBaseline.'
    assert_file_not_contains "$uninstall_failure_log" 'Uninstall finished'
  fi
  assert_file_contains <(sed -n '1p' "$uninstall_inventory_calls") 'managed --include=files,symlinks'
  assert_file_not_contains <(sed -n '1p' "$uninstall_inventory_calls") '--override-data='
  cmp -s "$uninstall_main_file" "$tmp_dir/uninstall-file.expected" || fail_test 'failed enumeration changed a managed file'
  assert_find_empty 'failed enumeration created an archive' "$uninstall_state_home" -name '*.tgz'
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state data)" == "$uninstall_seeded_state" ]] \
    || fail_test 'Failed enumeration changed the state buckets'
done

uninstall_missing_stack="${full_stacks%% *}"
sed "/^$uninstall_missing_stack = /d" "$tmp_dir/uninstall-valid.toml" >"$uninstall_config"
assert_uninstall_selection_rejected "stacks.$uninstall_missing_stack" managed
assert_uninstall_selection_rejected "stacks.$uninstall_missing_stack" apply --exclude=scripts "$uninstall_main_file"
cmp -s "$uninstall_main_file" "$tmp_dir/uninstall-file.expected" || fail_test 'strict apply changed the managed fixture'
uninstall_preview="$(with_uninstall_fixture bash "$script_dir/uninstall.sh" 2>&1)"
assert_file_contains <(printf '%s\n' "$uninstall_preview") "$uninstall_inventory_warning"
assert_file_contains <(printf '%s\n' "$uninstall_preview") "First-run backups stay in $(printf '%q' "$uninstall_first_run_backups")."
assert_file_not_contains <(printf '%s\n' "$uninstall_preview") "remove directory (whitelist): $uninstall_first_run_backups"
assert_file_contains <(printf '%s\n' "$uninstall_preview") "remove directory (whitelist): $uninstall_owned_directory"
assert_first_run_backup_preserved "$uninstall_first_run_backups"
uninstall_omz_quoted="$(printf '%q' "$uninstall_omz_dir")"
uninstall_help="$(with_uninstall_fixture bash "$script_dir/uninstall.sh" --help)"
assert_file_contains <(printf '%s\n' "$uninstall_help") "Oh My Zsh stays in $uninstall_omz_quoted."
assert_file_contains <(printf '%s\n' "$uninstall_help") "First-run backups stay in place, including with --no-backup."
uninstall_exit=0
with_uninstall_fixture bash "$script_dir/uninstall.sh" --unknown >"$tmp_dir/uninstall-usage.log" 2>&1 || uninstall_exit=$?
[[ "$uninstall_exit" == 2 ]] || fail_test "Expected uninstall usage exit 2, got $uninstall_exit"
assert_file_contains "$tmp_dir/uninstall-usage.log" 'unknown argument: --unknown'
for invalid_state in relative-state "$uninstall_home/state/.."; do
  uninstall_exit=0
  uninstall_state_home="$invalid_state" with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup \
    >"$tmp_dir/uninstall-invalid-root.log" 2>&1 || uninstall_exit=$?
  [[ "$uninstall_exit" == 1 ]] || fail_test "Uninstall accepted XDG_STATE_HOME='$invalid_state'"
  assert_file_contains "$tmp_dir/uninstall-invalid-root.log" "Unsupported XDG_STATE_HOME='$invalid_state'"
  cmp "$tmp_dir/uninstall-file.expected" "$uninstall_main_file"
done
assert_file_contains <(printf '%s\n' "$uninstall_preview") "rm -r -- $uninstall_omz_quoted"
assert_file_not_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label remove directory (whitelist): $uninstall_omz_dir"
for uninstall_bucket in scriptState entryState; do
  assert_file_contains <(printf '%s\n' "$uninstall_preview") \
    "$plain_would_label reset main chezmoi state bucket: $uninstall_bucket"
  uninstall_bucket_data="$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")"
  [[ "$uninstall_bucket_data" == *seeded* ]] || fail_test "uninstall preview changed $uninstall_bucket"
done
uninstall_removed_files="$uninstall_main_listing
$uninstall_owned_completions"
while IFS= read -r uninstall_target; do
  [[ -n "$uninstall_target" ]] || continue
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label remove file: $uninstall_target"
  [[ -e "$uninstall_target" || -L "$uninstall_target" ]] \
    || fail_test "uninstall preview removed a fixture: $uninstall_target"
done <<<"$uninstall_removed_files"
while IFS= read -r overlay_fixture; do
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label skip overlay-protected: $overlay_fixture"
done <<<"$overlay_fixture_listing"
for uninstall_target in "$uninstall_unowned_completion" "$uninstall_linked_completion"; do
  if grep -Fxq -- "  $plain_would_label remove file: $uninstall_target" <<<"$uninstall_preview"; then
    fail_test "uninstall preview includes an unowned completion: $uninstall_target"
  fi
done

# Replace one owned file during backup to exercise the final ownership check.
uninstall_backup_stub_bin="$tmp_dir/uninstall-backup-stub-bin"
uninstall_real_tar="$(command -v tar)"
mkdir -p "$uninstall_backup_stub_bin"
cat >"$uninstall_backup_stub_bin/tar" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
case "$1" in
  -P) archive="$3" ;;
  -czf) archive="$2" ;;
  *) exit 96 ;;
esac
printf '%s\n' "${archive##*/}" >>"$UNINSTALL_TEST_CALLS"
if [[ "${archive##*/}" == "$UNINSTALL_TEST_FAIL_ARCHIVE" ]]; then
  printf 'partial archive\n' >"$archive"
  printf 'fixture tar failed for %s\n' "${archive##*/}" >&2
  exit 42
fi
exec "$UNINSTALL_TEST_TAR" "$@"
STUB
chmod +x "$uninstall_backup_stub_bin/tar"
uninstall_tree_name="tree-${uninstall_owned_directory##*/}.tgz"
for uninstall_failed_archive in managed-files.tgz "$uninstall_tree_name"; do
  : >"$uninstall_inventory_calls"
  uninstall_status=0
  uninstall_fault_state="$tmp_dir/uninstall-fault-$uninstall_failed_archive"
  uninstall_state_home="$uninstall_fault_state" \
    with_uninstall_fixture env PATH="$uninstall_backup_stub_bin:$PATH" \
    UNINSTALL_TEST_TAR="$uninstall_real_tar" UNINSTALL_TEST_FAIL_ARCHIVE="$uninstall_failed_archive" \
    UNINSTALL_TEST_CALLS="$uninstall_inventory_calls" bash "$script_dir/uninstall.sh" --confirm \
    >"$uninstall_failure_log" 2>&1 || uninstall_status=$?
  [[ "$uninstall_status" == 42 ]] || fail_test "Failed archive $uninstall_failed_archive should exit 42, got $uninstall_status"
  assert_file_contains "$uninstall_failure_log" "fixture tar failed for $uninstall_failed_archive"
  assert_file_not_contains "$uninstall_failure_log" 'Uninstall finished'
  uninstall_partial_archive="$(find "$uninstall_fault_state" -name "$uninstall_failed_archive" -type f)"
  [[ "$(<"$uninstall_partial_archive")" == 'partial archive' ]] || fail_test 'tar fixture did not write a partial archive'
  uninstall_expected_calls=managed-files.tgz
  if [[ "$uninstall_failed_archive" != managed-files.tgz ]]; then
    uninstall_expected_calls+=$'\n'"$uninstall_tree_name"
    "$uninstall_real_tar" -tzf "${uninstall_partial_archive%/*}/managed-files.tgz" >/dev/null
  fi
  [[ "$(<"$uninstall_inventory_calls")" == "$uninstall_expected_calls" ]] \
    || fail_test "Unexpected tar calls for $uninstall_failed_archive"
  cmp "$uninstall_main_file" "$tmp_dir/uninstall-file.expected"
  cmp "$uninstall_owned_directory/smoke-owned" "$tmp_dir/uninstall-tree.expected"
  while IFS= read -r uninstall_target; do
    [[ -e "$uninstall_target" || -L "$uninstall_target" ]] || fail_test "Failed archive removed $uninstall_target"
  done <<<"$uninstall_removed_files"
  [[ "$(<"$uninstall_sentinel")" == 'keep unrelated file' ]] || fail_test 'Failed archive changed user bytes'
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state data)" == "$uninstall_seeded_state" ]] \
    || fail_test 'Failed archive changed the state buckets'
done
(
  uninstall_state_home="$uninstall_home/test-state"
  backup_base="$uninstall_state_home/$(sed -n "s/.*Get-LocalBackupRoot -Name '\\([^']*\\)'$/\\1/p" "$bootstrap_dir/windows/uninstall.ps1")"
  mkdir -p "$uninstall_state_home" "$tmp_dir/backup-outside"
  cp "$tmp_dir/backup-bin/date" "$uninstall_backup_stub_bin/date"
  expect_uninstall_refusal() {
    expect_failure "$tmp_dir/uninstall-refusal.err" with_uninstall_fixture env PATH="$uninstall_backup_stub_bin:$PATH" \
      BACKUP_STAMP="$backup_stamp" bash "$script_dir/uninstall.sh" --confirm
    assert_file_contains "$tmp_dir/uninstall-refusal.err" "$1"
    cmp "$uninstall_main_file" "$tmp_dir/uninstall-file.expected"
    cmp "$uninstall_owned_directory/smoke-owned" "$tmp_dir/uninstall-tree.expected"
  }
  ln -s "$tmp_dir/backup-outside" "$backup_base"
  expect_uninstall_refusal "$backup_base"
  rm "$backup_base"
  rmdir "$uninstall_state_home"
  ln -s "$tmp_dir/backup-outside" "$uninstall_state_home"
  expect_uninstall_refusal "$uninstall_state_home"
  rm "$uninstall_state_home"
  rmdir "$tmp_dir/backup-outside"
  mkdir -p "$backup_base/$backup_stamp"
  sentinel="$backup_base/$backup_stamp/managed-files.tgz"
  printf 'original archive\n' >"$sentinel"
  expect_uninstall_refusal "$backup_base/$backup_stamp"
  [[ "$(<"$sentinel")" == 'original archive' ]] || fail_test 'Uninstall overwrote a previous archive'
  rm "$uninstall_backup_stub_bin/date"
)
cat >"$uninstall_backup_stub_bin/tar" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == -P ]]; then
  printf '# replaced after inventory\n' >"$UNINSTALL_TEST_COMPLETION"
fi
exec "$UNINSTALL_TEST_TAR" "$@"
STUB
chmod +x "$uninstall_backup_stub_bin/tar"
uninstall_log="$tmp_dir/uninstall-confirm.log"
(
  umask 022
  with_uninstall_fixture env PATH="$uninstall_backup_stub_bin:$PATH" \
    UNINSTALL_TEST_TAR="$uninstall_real_tar" UNINSTALL_TEST_COMPLETION="$uninstall_replaced_completion" \
    bash "$script_dir/uninstall.sh" --confirm >"$uninstall_log" 2>&1
)
assert_file_contains "$uninstall_log" "$uninstall_inventory_warning"
assert_file_contains "$uninstall_log" "$uninstall_recovery_hint"
assert_file_contains "$uninstall_log" "First-run backups stay in $(printf '%q' "$uninstall_first_run_backups")."
assert_first_run_backup_preserved "$uninstall_first_run_backups"
assert_file_contains "$uninstall_custom_plugin" '# keep existing custom plugin'
assert_file_contains "$uninstall_log" "rm -r -- $uninstall_omz_quoted"
assert_file_contains "$uninstall_log" "$plain_skip_label completion is no longer owned: $uninstall_replaced_completion"
uninstall_archive="$(awk -v prefix="  $plain_ok_label backed-up " 'index($0,prefix)==1 {print substr($0,length(prefix)+1)}' "$uninstall_log" | sed -n '/\/managed-files\.tgz$/p')"
[[ -f "$uninstall_archive" ]] || fail_test "confirmed uninstall did not create a file backup"
tar -tzf "$uninstall_archive" 2>/dev/null | sed 's|^/||' >"$tmp_dir/uninstall-archive-list"
while IFS= read -r uninstall_target; do
  [[ -n "$uninstall_target" ]] || continue
  [[ ! -e "$uninstall_target" && ! -L "$uninstall_target" ]] \
    || fail_test "confirmed uninstall left a managed fixture: $uninstall_target"
  grep -Fxq "${uninstall_target#/}" "$tmp_dir/uninstall-archive-list" \
    || fail_test "uninstall archive omitted a removed file: $uninstall_target"
done <<<"$uninstall_removed_files"
if ! tar -P -xOzf "$uninstall_archive" "$uninstall_main_file" >"$tmp_dir/uninstall-file.restored" \
  || ! cmp -s "$tmp_dir/uninstall-file.expected" "$tmp_dir/uninstall-file.restored"; then
  fail_test "uninstall archive did not preserve bytes for $uninstall_main_file"
fi
[[ ! -e "$uninstall_owned_directory" ]] || fail_test "confirmed uninstall left an owned directory"
uninstall_tree_archive="$(awk -v prefix="  $plain_ok_label backed-up " 'index($0,prefix)==1 {print substr($0,length(prefix)+1)}' "$uninstall_log" | sed -n '/\/tree-.*\.tgz$/p')"
[[ -f "$uninstall_tree_archive" ]] || fail_test "confirmed uninstall did not back up the owned directory"
for archive in "$uninstall_archive" "$uninstall_tree_archive"; do
  [[ "$(oh_my_devenv_regular_file_mode "$archive")" == 600 ]] || fail_test "Expected mode 0600 for $archive"
done
tar -tzf "$uninstall_tree_archive" | grep -F '/smoke-owned' >/dev/null \
  || fail_test "uninstall tree archive omitted the owned directory contents"
if ! tar -xOzf "$uninstall_tree_archive" "${uninstall_owned_directory##*/}/smoke-owned" >"$tmp_dir/uninstall-tree.restored" \
  || ! cmp -s "$tmp_dir/uninstall-tree.expected" "$tmp_dir/uninstall-tree.restored"; then
  fail_test 'uninstall tree archive did not preserve the owned sentinel bytes'
fi
for uninstall_bucket in scriptState entryState; do
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")" == '{}' ]] \
    || fail_test "confirmed uninstall did not clear $uninstall_bucket"
done
[[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=smokePreserved)" == *seeded* ]] \
  || fail_test "uninstall reset an unrelated state bucket"
uninstall_preserved_files="$overlay_fixture_listing
$uninstall_sentinel
$uninstall_unowned_completion
$uninstall_replaced_completion
$uninstall_linked_completion"
while IFS= read -r uninstall_target; do
  [[ -e "$uninstall_target" || -L "$uninstall_target" ]] \
    || fail_test "confirmed uninstall removed a protected fixture: $uninstall_target"
done <<<"$uninstall_preserved_files"
[[ -d "$repo_root" && -f "$script_dir/uninstall.sh" ]] \
  || fail_test "uninstall removed the source checkout"

# Exercise more invalid saved selections with an inherited state root.
for uninstall_selection in invalid-desktop missing-desktop invalid-stack; do
  uninstall_overlay_state_home="$tmp_dir/uninstall-overlay-state-$uninstall_selection"
  uninstall_state_home="$uninstall_overlay_state_home"
  # shellcheck disable=SC2016
  uninstall_overlay_backups="$(with_uninstall_fixture bash -c \
    'source "$1"; oh_my_devenv_first_run_backup_root' _ "$script_dir/common.sh")"
  [[ "$uninstall_overlay_backups" == "$uninstall_overlay_state_home/"* ]] \
    || fail_test "XDG_STATE_HOME did not move the first-run backup root"
  mkdir -p "$uninstall_overlay_backups/fixture"
  cp "$tmp_dir/uninstall-file.expected" "$uninstall_overlay_backups/fixture/original"
  uninstall_selection_key=desktopBaseline
  case "$uninstall_selection" in
    invalid-desktop) uninstall_config_edit='s/^desktopBaseline = false$/desktopBaseline = "invalid"/' ;;
    missing-desktop) uninstall_config_edit='/^desktopBaseline = /d' ;;
    invalid-stack)
      uninstall_selection_key="stacks.$uninstall_missing_stack"
      uninstall_config_edit="s/^$uninstall_missing_stack = false$/$uninstall_missing_stack = \"invalid\"/"
      ;;
  esac
  sed "$uninstall_config_edit" "$tmp_dir/uninstall-valid.toml" >"$uninstall_config"
  while IFS= read -r uninstall_target; do
    cp "$tmp_dir/uninstall-file.expected" "$uninstall_target"
  done <<<"$uninstall_main_listing"
  assert_uninstall_selection_rejected "$uninstall_selection_key" managed
  assert_uninstall_selection_rejected "$uninstall_selection_key" apply --exclude=scripts "$uninstall_main_file"
  cmp -s "$uninstall_main_file" "$tmp_dir/uninstall-file.expected" || fail_test 'strict apply changed a fixture'
  for uninstall_bucket in scriptState entryState; do
    with_uninstall_fixture chezmoi --source="$repo_root" state set \
      --bucket="$uninstall_bucket" --key=smoke --value='{"seeded":true}'
  done
  cp "$uninstall_config" "$tmp_dir/uninstall-invalid.toml"
  uninstall_preview="$(with_uninstall_fixture bash "$script_dir/uninstall.sh" 2>&1)"
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "$uninstall_inventory_warning"
  assert_file_contains <(printf '%s\n' "$uninstall_preview") "First-run backups stay in $(printf '%q' "$uninstall_overlay_backups")."
  assert_file_not_contains <(printf '%s\n' "$uninstall_preview") "remove directory (whitelist): $uninstall_overlay_backups"
  assert_first_run_backup_preserved "$uninstall_overlay_backups"
  while IFS= read -r uninstall_target; do
    assert_file_contains <(printf '%s\n' "$uninstall_preview") "$plain_would_label remove file: $uninstall_target"
    cmp -s "$uninstall_target" "$tmp_dir/uninstall-file.expected" || fail_test 'preview changed a managed fixture'
  done <<<"$uninstall_main_listing"
  assert_find_empty 'preview created an archive' "$uninstall_overlay_state_home" -name '*.tgz'
  with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm >"$uninstall_log" 2>&1
  assert_file_contains "$uninstall_log" "$uninstall_inventory_warning"
  assert_file_contains "$uninstall_log" "$uninstall_recovery_hint"
  assert_file_contains "$uninstall_log" "First-run backups stay in $(printf '%q' "$uninstall_overlay_backups")."
  assert_first_run_backup_preserved "$uninstall_overlay_backups"
  cmp -s "$uninstall_config" "$tmp_dir/uninstall-invalid.toml" || fail_test 'uninstall changed saved selection data'
  uninstall_archive="$(find "$uninstall_overlay_state_home" -name managed-files.tgz)"
  tar -tzf "$uninstall_archive" 2>/dev/null | sed 's|^/||' >"$tmp_dir/uninstall-archive-list"
  while IFS= read -r uninstall_target; do
    [[ ! -e "$uninstall_target" ]] || fail_test "uninstall left a managed file with $uninstall_selection: $uninstall_target"
    grep -Fxq "${uninstall_target#/}" "$tmp_dir/uninstall-archive-list" \
      || fail_test "uninstall archive omitted a managed file with $uninstall_selection: $uninstall_target"
  done <<<"$uninstall_main_listing"
  for uninstall_bucket in scriptState entryState; do
    [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")" == '{}' ]] \
      || fail_test "uninstall with $uninstall_selection did not clear $uninstall_bucket"
  done
done
while IFS= read -r overlay_fixture; do
  assert_file_contains "$overlay_fixture" '# keep overlay'
done <<<"$overlay_fixture_listing"

# The no-backup run must preserve both first-run backup roots.
find "$uninstall_overlay_state_home" -name '*.tgz' | sort >"$tmp_dir/uninstall-backups-before"
sed '/^\[data.stacks\]/,$s/ = false$/ = true/' "$tmp_dir/uninstall-valid.toml" >"$uninstall_config"
uninstall_data_home="$tmp_dir/uninstall-go-on-data"
with_uninstall_fixture run_completion_installer "$uninstall_data_home" \
  install "$uninstall_completion_platform" "$completion_manifest" >/dev/null
printf 'managed fixture without backup\n' >"$uninstall_main_file"
with_uninstall_fixture chezmoi --source="$repo_root" state set \
  --bucket=scriptState --key=smoke --value='{"seeded":true}'
[[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=entryState)" == '{}' ]] \
  || fail_test "Expected the entryState bucket to be absent before the no-backup run"
with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log" 2>&1
assert_file_contains "$uninstall_log" "First-run backups stay in $(printf '%q' "$uninstall_overlay_backups")."
assert_first_run_backup_preserved "$uninstall_overlay_backups"
assert_first_run_backup_preserved "$uninstall_first_run_backups"
assert_file_not_contains "$uninstall_log" "$uninstall_inventory_warning"
assert_file_contains "$uninstall_log" "Re-run chezmoi apply to restore the baseline."
assert_file_not_contains "$uninstall_log" "$uninstall_recovery_hint"
assert_file_contains "$uninstall_custom_plugin" '# keep existing custom plugin'
assert_file_contains "$uninstall_log" "$plain_skip_label backup (--no-backup)"
assert_file_not_contains "$uninstall_log" "$plain_ok_label backed-up"
assert_file_contains "$uninstall_log" "$plain_ok_label reset main chezmoi state bucket: scriptState"
[[ ! -e "$uninstall_main_file" ]] || fail_test "--no-backup did not remove the managed fixture"
assert_find_empty "confirmed Go-on uninstall left owned completions" "$uninstall_data_home" -type f
find "$uninstall_overlay_state_home" -name '*.tgz' | sort >"$tmp_dir/uninstall-backups-after"
cmp -s "$tmp_dir/uninstall-backups-before" "$tmp_dir/uninstall-backups-after" \
  || fail_test "--no-backup changed the backup inventory"
for uninstall_bucket in scriptState entryState; do
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$uninstall_bucket")" == '{}' ]] \
    || fail_test "--no-backup did not clear $uninstall_bucket"
done
[[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=smokePreserved)" == *seeded* ]] \
  || fail_test "--no-backup reset an unrelated state bucket"

# Abort after removing the files and resetting only the first bucket.
(
  uninstall_state_home="$tmp_dir/uninstall-bucket-fault"
  uninstall_bucket_bin="$tmp_dir/uninstall-bucket-bin"
  mkdir -p "$uninstall_state_home" "$uninstall_bucket_bin"
  cp "$tmp_dir/uninstall-file.expected" "$uninstall_main_file"
  for bucket in scriptState entryState; do
    with_uninstall_fixture chezmoi --source="$repo_root" state set --bucket="$bucket" --key=smoke --value='{"seeded":true}'
  done
  cat >"$uninstall_bucket_bin/chezmoi" <<'STUB'
#!/bin/bash
set -euo pipefail
if [[ "$2 $3" == 'state delete-bucket' ]]; then
  printf '%s\n' "$4" >>"$UNINSTALL_TEST_CALLS"
  [[ ! -e "$UNINSTALL_TEST_TARGET" ]] || exit 97
  if [[ "$4" == --bucket=entryState ]]; then
    printf 'chezmoi: fixture second state reset failed\n' >&2
    exit 43
  fi
fi
exec "$UNINSTALL_TEST_CHEZMOI" "$@"
STUB
  chmod +x "$uninstall_bucket_bin/chezmoi"
  : >"$uninstall_inventory_calls"
  uninstall_status=0
  with_uninstall_fixture env PATH="$uninstall_bucket_bin:$PATH" \
    UNINSTALL_TEST_CHEZMOI="$(command -v chezmoi)" UNINSTALL_TEST_CALLS="$uninstall_inventory_calls" \
    UNINSTALL_TEST_TARGET="$uninstall_main_file" bash "$script_dir/uninstall.sh" --confirm \
    >"$uninstall_log" 2>&1 || uninstall_status=$?
  [[ "$uninstall_status" == 1 ]] || fail_test "Failed entryState reset should exit 1, got $uninstall_status"
  assert_file_contains "$uninstall_log" 'Could not reset main chezmoi state bucket: entryState'
  assert_file_contains "$uninstall_log" 'fixture second state reset failed'
  assert_file_not_contains "$uninstall_log" 'Uninstall finished'
  [[ "$(<"$uninstall_inventory_calls")" == $'--bucket=scriptState\n--bucket=entryState' ]] \
    || fail_test 'Expected scriptState to reset before entryState'
  [[ ! -e "$uninstall_main_file" ]] || fail_test 'Failed state reset ran before managed file removal'
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=scriptState)" == '{}' ]] \
    || fail_test 'Failed entryState reset left scriptState intact'
  [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket=entryState)" == *seeded* ]] \
    || fail_test 'Failed entryState reset removed its state'
  uninstall_archive="$(find "$uninstall_state_home" -name managed-files.tgz -type f)"
  tar -P -xOzf "$uninstall_archive" "$uninstall_main_file" | cmp -s - "$tmp_dir/uninstall-file.expected" \
    || fail_test 'Failed state reset did not retain the original managed bytes in the backup'
  cp "$uninstall_archive" "$tmp_dir/uninstall-bucket-archive.expected"

  with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log" 2>&1
  assert_file_contains "$uninstall_log" 'Uninstall finished'
  for bucket in scriptState entryState; do
    [[ "$(with_uninstall_fixture chezmoi --source="$repo_root" state get-bucket --bucket="$bucket")" == '{}' ]] \
      || fail_test "Uninstall retry left state in $bucket"
  done
  [[ ! -e "$uninstall_main_file" && "$(<"$uninstall_sentinel")" == 'keep unrelated file' ]] \
    || fail_test 'Uninstall retry changed the expected file state'
  cmp "$uninstall_archive" "$tmp_dir/uninstall-bucket-archive.expected"
)

# The state root can reach the font directory through a different pathname.
uninstall_data_home="$tmp_dir/uninstall-data"
mkdir -p "$uninstall_owned_directory"
touch "$uninstall_font_marker"
uninstall_font_alias="$tmp_dir/uninstall-font-alias"
ln -s "$uninstall_owned_directory" "$uninstall_font_alias"
uninstall_state_home="$uninstall_font_alias"
# shellcheck disable=SC2016
uninstall_nested_backups="$(with_uninstall_fixture bash -c \
  'source "$1"; oh_my_devenv_first_run_backup_root' _ "$script_dir/common.sh")"
mkdir -p "$uninstall_nested_backups/fixture"
cp "$tmp_dir/uninstall-file.expected" "$uninstall_nested_backups/fixture/original"
uninstall_nested_skip="font directory contains the first-run backup root $uninstall_nested_backups: $uninstall_owned_directory"
with_uninstall_fixture bash "$script_dir/uninstall.sh" >"$uninstall_log" 2>&1
assert_file_contains "$uninstall_log" "$plain_would_label skip $uninstall_nested_skip"
assert_file_not_contains "$uninstall_log" "remove directory (whitelist): $uninstall_owned_directory"
assert_first_run_backup_preserved "$uninstall_nested_backups"
with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log" 2>&1
assert_file_contains "$uninstall_log" "$plain_skip_label $uninstall_nested_skip"
assert_first_run_backup_preserved "$uninstall_nested_backups"

# A marked symlink directory and a real directory with a symlink marker are unowned.
uninstall_state_home="$uninstall_overlay_state_home"
uninstall_link_target="$tmp_dir/uninstall-font-link-target"
mv "$uninstall_owned_directory" "$uninstall_link_target"
ln -s "$uninstall_link_target" "$uninstall_owned_directory"
with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log" 2>&1
[[ -L "$uninstall_owned_directory" ]] || fail_test 'uninstall removed a symlink font directory'
rm "$uninstall_owned_directory"
mv "$uninstall_link_target" "$uninstall_owned_directory"
rm "$uninstall_font_marker"
ln -s "$tmp_dir/uninstall-file.expected" "$uninstall_font_marker"
with_uninstall_fixture bash "$script_dir/uninstall.sh" --confirm --no-backup >"$uninstall_log" 2>&1
[[ -L "$uninstall_font_marker" ]] || fail_test 'uninstall removed a directory with a symlink font marker'
assert_first_run_backup_preserved "$uninstall_nested_backups"
