#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# shellcheck source-path=SCRIPTDIR/../../scripts
# Stubbed Homebrew installer and local desktop font archives.
set -euo pipefail

# shellcheck source=bootstrap/tests/smoke/common.sh
source "${BASH_SOURCE[0]%/*}/common.sh" phase

smoke_phase "Testing the Homebrew installer with a stubbed brew..."
brew_fixture="$tmp_dir/brew-installer"
brew_fixture_scripts="$brew_fixture/bootstrap/scripts"
brew_fixture_xdg="$brew_fixture/dot_local/share/oh-my-devenv/xdg.sh"
mkdir -p "$brew_fixture/bin" "$brew_fixture_scripts" "$brew_fixture/bootstrap/manifests" "${brew_fixture_xdg%/*}"
cp "$script_dir"/{common,local-overlays,install-brew-packages}.sh "$brew_fixture_scripts/"
cp "$repo_root/bootstrap/manifests/local-overlays.tsv" "$brew_fixture/bootstrap/manifests/"
map_smoke_brew_prefixes "$xdg_resolver" "$brew_fixture" >"$brew_fixture_xdg"
cat >"$brew_fixture/bin/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$BREW_CALLS"
case "$1" in
  shellenv) printf 'export BREW_FIXTURE_ENV=loaded\n' ;;
  bundle)
    [[ "$BREW_FIXTURE_ENV" == loaded && "$2" == install && -f "${3#--file=}" ]] || exit 1
    if [[ "${FAIL_BREW:-0}" == 1 ]]; then
      printf '%s\n' 'Fixture brew bundle install failed.' >&2
      exit 1
    fi
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$brew_fixture/bin/brew"
for brewfile in "$repo_root/bootstrap/manifests/system/Brewfile" "$repo_root/bootstrap/manifests/desktop/Brewfile"; do
  env -i PATH="$brew_fixture/bin:/usr/bin:/bin" HOME="$brew_fixture" \
    XDG_CONFIG_HOME="$brew_fixture/.config" BREW_CALLS="$brew_fixture/calls" \
    bash "$brew_fixture_scripts/install-brew-packages.sh" "$brewfile" >"$brew_fixture/install.log"
  assert_file_contains "$brew_fixture/calls" "bundle install --file=$brewfile"
done
expect_failure "$brew_fixture/failure.err" env -i \
  PATH="$brew_fixture/bin:/usr/bin:/bin" HOME="$brew_fixture" XDG_CONFIG_HOME="$brew_fixture/.config" \
  BREW_CALLS="$brew_fixture/calls" FAIL_BREW=1 \
  bash "$brew_fixture_scripts/install-brew-packages.sh" "$repo_root/bootstrap/manifests/system/Brewfile"
assert_file_contains "$brew_fixture/failure.err" 'Fixture brew bundle install failed.'

smoke_phase "Testing GitHub mirror selection for Oh My Zsh assets..."
omz_mirror_fixture="$tmp_dir/omz-mirror"
mkdir -p "$omz_mirror_fixture/bin"
cat >"$omz_mirror_fixture/bin/git" <<'EOF'
#!/bin/sh
[ "$1" = clone ] && [ "$2" = --depth ] && [ "$3" = 1 ] || exit 1
printf '%s\n' "$4" >>"$OMZ_URL_LOG"
EOF
chmod +x "$omz_mirror_fixture/bin/git"
printf '%s\n' 'fixture-owner/fixture-plugin plugins/fixture-plugin' >"$omz_mirror_fixture/plugins"
for omz_mirror_case in default mirror exact; do
  omz_mirror_base=https://github.com
  omz_mirror_override=''
  omz_core_override=''
  if [[ "$omz_mirror_case" != default ]]; then
    omz_mirror_base=https://mirror.example.invalid/github
    omz_mirror_override="$omz_mirror_base/"
  fi
  if [[ "$omz_mirror_case" == exact ]]; then omz_core_override=https://core.example.invalid/oh-my-zsh.git; fi
  omz_mirror_home="$omz_mirror_fixture/$omz_mirror_case"
  mkdir -p "$omz_mirror_home"
  env -i HOME="$omz_mirror_home" PATH="$omz_mirror_fixture/bin:$PATH" OMZ_URL_LOG="$omz_mirror_home/urls" \
    DOTFILES_GITHUB_BASE_URL="$omz_mirror_override" \
    DOTFILES_OH_MY_ZSH_GIT_URL="$omz_core_override" \
    bash "$script_dir/install-oh-my-zsh-assets.sh" "$omz_mirror_fixture/plugins" >"$omz_mirror_home/install.log"
  printf '%s\n' "${omz_core_override:-$omz_mirror_base/ohmyzsh/ohmyzsh.git}" \
    "$omz_mirror_base/fixture-owner/fixture-plugin.git" >"$omz_mirror_home/expected"
  assert_output_exact "$omz_mirror_home/expected" "$omz_mirror_home/urls"
done

smoke_phase "Testing the desktop font installer with a local archive..."
require_command zip
require_command unzip
font_fixture="$tmp_dir/font-installer"
mkdir -p "$font_fixture/bin" "$font_fixture/archive"
# Synthetic TTF payloads carry their manifest-derived face names. Fontconfig is
# stubbed; archive extraction, SHA-256 verification, and directory swaps are real.
for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
  printf '%s\n' "$font_face" >"$font_fixture/archive/$font_face.ttf"
done
(cd "$font_fixture/archive" && zip -q "$font_fixture/fonts.zip" ./*.ttf)
# macOS can provide shasum instead of the GNU SHA-256 command.
if command -v sha256sum >/dev/null 2>&1 \
  && sha256sum "$font_fixture/fonts.zip" | sha256sum --check --status >/dev/null 2>&1; then
  ln -s "$(command -v sha256sum)" "$font_fixture/bin/sha256sum"
else
  require_command shasum
  printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' >"$font_fixture/bin/sha256sum"
  chmod +x "$font_fixture/bin/sha256sum"
fi
font_archive_sha="$("$font_fixture/bin/sha256sum" "$font_fixture/fonts.zip" | awk '{print $1}')"
sed "s/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=$font_archive_sha/" \
  "$desktop_font_manifest" >"$font_fixture/manifest.env"
cat >"$font_fixture/bin/font-tool" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${0##*/}" in
  curl)
    printf '%s\n' "${@: -1}" >>"$FONT_URL_LOG"
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == --output ]]; then
        cp "$FONT_ARCHIVE" "$2"
        exit 0
      fi
      shift
    done
    exit 1
    ;;
  fc-scan) cat "${@: -1}" ;;
  fc-cache) [[ "${FAIL_FONT_CACHE:-0}" != 1 ]] ;;
  fc-list)
    for font_file in "$FONT_INSTALL_DIR"/*.ttf; do
      [[ -f "$font_file" ]] || continue
      cat "$font_file"
    done
    ;;
esac
EOF
chmod +x "$font_fixture/bin/font-tool"
for fixture_command in curl fc-scan fc-cache fc-list; do
  ln -s font-tool "$font_fixture/bin/$fixture_command"
done
run_font_installer() {
  env -i PATH="$font_fixture/bin:$PATH" HOME="$font_case/home" \
    XDG_CONFIG_HOME="$font_case/home/.config" XDG_DATA_HOME="$font_data" XDG_CACHE_HOME="$font_case/cache" \
    FONT_ARCHIVE="$font_fixture/fonts.zip" FONT_INSTALL_DIR="$font_install_dir" \
    FONT_URL_LOG="$font_case/curl.urls" DOTFILES_MAPLE_MONO_URL="$font_override" \
    DOTFILES_GITHUB_BASE_URL="$font_base" \
    FAIL_FONT_CACHE="${FAIL_FONT_CACHE:-0}" \
    bash "$script_dir/install-maple-mono-font.sh" "$1"
}
bad_font_sha="$(printf 'invalid archive checksum\n' | "$font_fixture/bin/sha256sum" | awk '{print $1}')"
sed "s/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=$bad_font_sha/" \
  "$desktop_font_manifest" >"$font_fixture/mismatch.env"
for font_source in default mirror exact; do
  font_case="$font_fixture/$font_source"
  font_data="$font_case/data"
  font_install_dir="$(XDG_DATA_HOME="$font_data" maple_mono_font_dir)"
  font_marker="$(XDG_DATA_HOME="$font_data" maple_mono_font_marker)"
  font_override=""
  font_base=""
  if [[ "$font_source" != default ]]; then font_base=https://mirror.example/github; fi
  if [[ "$font_source" == exact ]]; then font_override=https://archive.example/pinned.zip; fi
  expected_font_url="${font_override:-$MAPLE_MONO_URL}"
  if [[ "$font_source" == mirror ]]; then
    expected_font_url="${MAPLE_MONO_URL/#https:\/\/github.com/$font_base}"
  fi
  mkdir -p "$font_case"
  run_font_installer "$font_fixture/manifest.env" >"$font_case/install.log" 2>&1 \
    || fail_test "$font_source font install failed: $(<"$font_case/install.log")"
  [[ "$(<"$font_case/curl.urls")" == "$expected_font_url" ]] \
    || fail_test "$font_source font install did not request $expected_font_url"
  assert_file_contains "$font_case/install.log" "$plain_ok_label $MAPLE_MONO_FAMILY $MAPLE_MONO_VERSION installed."
  assert_file_contains "$font_marker" "version=$MAPLE_MONO_VERSION sha256=$font_archive_sha"
  for font_face in $MAPLE_MONO_POSTSCRIPT_NAMES; do
    cmp -s "$font_fixture/archive/$font_face.ttf" "$font_install_dir/$font_face.ttf" \
      || fail_test "$font_source font install did not install declared face $font_face"
  done

  # A stale managed marker forces an update. Preserve the existing install
  # if the downloaded archive fails verification.
  printf 'previous installation\n' >"$font_marker"
  cp -R "$font_install_dir" "$font_case/previous"
  : >"$font_case/curl.urls"
  expect_failure "$font_case/mismatch.err" run_font_installer "$font_fixture/mismatch.env"
  [[ "$(<"$font_case/curl.urls")" == "$expected_font_url" ]] \
    || fail_test "$font_source digest check did not request $expected_font_url"
  assert_file_contains "$font_case/mismatch.err" 'checksum verification failed'
  diff -r "$font_case/previous" "$font_install_dir" \
    || fail_test "$font_source checksum mismatch changed the existing font installation"
  [[ ! -e "$font_case/cache/oh-my-devenv/downloads/$MAPLE_MONO_ARCHIVE" ]] \
    || fail_test "$font_source checksum mismatch left a corrupt cached archive"

  if [[ "$font_source" == default ]]; then
    printf 'personal font\n' >"$font_install_dir/personal"
    mv "$font_marker" "$font_case/marker"
    ln -s "$font_case/marker" "$font_marker"
    : >"$font_case/curl.urls"
    expect_failure "$font_case/link.err" run_font_installer "$font_fixture/manifest.env"
    assert_file_contains "$font_case/link.err" "$font_marker"
    [[ ! -s "$font_case/curl.urls" && -L "$font_marker" && "$(<"$font_install_dir/personal")" == 'personal font' ]] \
      || fail_test 'A linked font marker allowed a download or replacement'
    rm "$font_marker" "$font_install_dir/personal"
    mv "$font_case/marker" "$font_marker"
    mv "$font_install_dir" "$font_case/linked-fonts"
    ln -s "$font_case/linked-fonts" "$font_install_dir"
    expect_failure "$font_case/link.err" run_font_installer "$font_fixture/manifest.env"
    assert_file_contains "$font_case/link.err" "$font_install_dir"
    [[ ! -s "$font_case/curl.urls" && -L "$font_install_dir" ]] || fail_test 'Installer accepted a linked font directory'
    rm "$font_install_dir"
    mv "$font_case/linked-fonts" "$font_install_dir"
    FAIL_FONT_CACHE=1 expect_failure "$font_case/cache-failure.err" run_font_installer "$font_fixture/manifest.env"
    diff -r "$font_case/previous" "$font_install_dir" \
      || fail_test "failed Fontconfig refresh did not restore the previous installation"
  fi
done

log_phase_done
