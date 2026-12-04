# shellcheck shell=bash
# Stubbed Homebrew installer and local desktop font archives.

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
    [[ "${FAIL_BREW:-0}" != 1 ]]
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
if command -v sha256sum >/dev/null 2>&1 && \
  sha256sum "$font_fixture/fonts.zip" | sha256sum --check --status >/dev/null 2>&1; then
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
    FAIL_FONT_CACHE="${FAIL_FONT_CACHE:-0}" \
    bash "$script_dir/install-maple-mono-font.sh" "$1"
}
bad_font_sha="$(printf 'invalid archive checksum\n' | "$font_fixture/bin/sha256sum" | awk '{print $1}')"
sed "s/^MAPLE_MONO_SHA256=.*/MAPLE_MONO_SHA256=$bad_font_sha/" \
  "$desktop_font_manifest" >"$font_fixture/mismatch.env"
for font_source in default mirror; do
  font_case="$font_fixture/$font_source"
  font_data="$font_case/data"
  font_install_dir="$(XDG_DATA_HOME="$font_data" maple_mono_font_dir)"
  font_marker="$(XDG_DATA_HOME="$font_data" maple_mono_font_marker)"
  font_override=""
  if [[ "$font_source" == mirror ]]; then
    font_override=https://mirror.example/pinned.zip
  fi
  expected_font_url="${font_override:-$MAPLE_MONO_URL}"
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
    FAIL_FONT_CACHE=1 expect_failure "$font_case/cache-failure.err" run_font_installer "$font_fixture/manifest.env"
    diff -r "$font_case/previous" "$font_install_dir" \
      || fail_test "failed Fontconfig refresh did not restore the previous installation"
  fi
done
