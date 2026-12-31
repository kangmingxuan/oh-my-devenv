# shellcheck shell=bash

smoke_phase "Testing data-only bootstrap settings..."
(
  env_path="$tmp_dir/bootstrap-env.fixture"
  manifest="$tmp_dir/bootstrap-env-allowlist.tsv"
  printf '%s\n' $'FIXTURE_URL\turl\tboth' $'FIXTURE_PROXY\tgoproxy\tboth' \
    $'FIXTURE_UNIX\tflag\tunix' $'FIXTURE_WINDOWS\tflag\twindows' >"$manifest"

  export FIXTURE_URL=https://process.example.invalid/ FIXTURE_UNIX=0 FIXTURE_WINDOWS=process
  IFS= read -r example_comment <"$repo_root/docs/local-overlay-examples/bootstrap.env.example"
  printf '\357\273\277%s\r\n\r\n \t# comment\r\nFIXTURE_URL=https://file.example.invalid:8443/a/b\r\nFIXTURE_UNIX=1' "$example_comment" >"$env_path"
  load_bootstrap_env "$env_path" "$manifest"
  # shellcheck disable=SC2016
  [[ "$(bash -c 'printf "%s %s %s" "$FIXTURE_URL" "$FIXTURE_UNIX" "$FIXTURE_WINDOWS"')" == 'https://file.example.invalid:8443/a/b 1 process' ]] || fail_test 'Bootstrap settings did not override or preserve the expected process values'

  printf '# café 中文 😀\nFIXTURE_UNIX=1\n' >"$env_path"
  export FIXTURE_UNIX=0
  load_bootstrap_env "$env_path" "$manifest"
  [[ "$FIXTURE_UNIX" == 1 ]] || fail_test 'A valid UTF-8 comment prevented the flag from being exported'

  export FIXTURE_URL=https://process.example.invalid/ FIXTURE_UNIX=0
  # Invalid lead byte, overlong sequence, surrogate, out-of-range code point, and truncation.
  for invalid_utf8 in $'\377' $'\340\237\277' $'\355\240\200' $'\364\220\200\200' $'\342\202'; do
    printf '# value-do-not-print%s\nFIXTURE_UNIX=1\n' "$invalid_utf8" >"$env_path"
    status=0
    load_bootstrap_env "$env_path" "$manifest" 2>"$env_path.err" || status=$?
    [[ "$status" == 1 && "$FIXTURE_UNIX" == 0 ]] \
      || fail_test "Expected invalid UTF-8 to return 1 and preserve the process flag (status $status, flag $FIXTURE_UNIX)"
    assert_file_contains "$env_path.err" "Invalid UTF-8 in bootstrap.env '$env_path'. Save it as UTF-8 or move it aside before retrying."
    assert_file_not_contains "$env_path.err" 'value-do-not-print'
  done

  : >"$env_path"
  load_bootstrap_env "$env_path" "$manifest"
  [[ "$FIXTURE_URL" == https://process.example.invalid/ ]] || fail_test 'An empty file changed the process environment'

  for valid_port in 1 00080 9999 10000 60000 65000 65500 65530 65535; do
    printf 'FIXTURE_URL=https://file.example.invalid:%s\n' "$valid_port" >"$env_path"
    load_bootstrap_env "$env_path" "$manifest"
    [[ "$FIXTURE_URL" == "https://file.example.invalid:$valid_port" ]] || fail_test 'A valid port was not exported'
  done
  for valid_proxy in direct off 'https://one.example.invalid:8443/,direct|off,https://two.example.invalid/a'; do
    printf 'FIXTURE_PROXY=%s\n' "$valid_proxy" >"$env_path"
    load_bootstrap_env "$env_path" "$manifest"
    [[ "$FIXTURE_PROXY" == "$valid_proxy" ]] || fail_test 'A valid Go proxy list was not exported'
  done
  export FIXTURE_URL=https://process.example.invalid/

  assert_invalid_bootstrap_env() {
    local key="$1" reason="$2" forbidden="${3:-value-do-not-print}"
    expect_failure "$env_path.err" load_bootstrap_env "$env_path" "$manifest"
    assert_file_contains "$env_path.err" "'$env_path' on line 2 ($key): $reason"
    assert_file_contains "$env_path.err" 'Edit the line or move the file aside before retrying.'
    assert_file_not_contains "$env_path.err" "$forbidden"
    [[ "$FIXTURE_URL" == https://process.example.invalid/ && "$FIXTURE_UNIX" == 0 ]] \
      || fail_test 'Invalid bootstrap.env partially changed the environment'
  }

  # shellcheck disable=SC2016
  while IFS='|' read -r assignment key reason; do
    printf '%s\n' 'FIXTURE_URL=https://valid.example.invalid/' "$assignment" >"$env_path"
    assert_invalid_bootstrap_env "$key" "$reason"
  done <<'EOF'
UNKNOWN=value-do-not-print|UNKNOWN|unknown key
FIXTURE_WINDOWS=value-do-not-print|FIXTURE_WINDOWS|key is unavailable on Unix
FIXTURE_URL=https://value-do-not-print.invalid/|FIXTURE_URL|duplicate key
export FIXTURE_UNIX=value-do-not-print|FIXTURE_UNIX|expected literal KEY=VALUE
FIXTURE_UNIX =value-do-not-print|<assignment>|expected literal KEY=VALUE
value-do-not-print|<assignment>|expected literal KEY=VALUE
FIXTURE_UNIX="value-do-not-print"|FIXTURE_UNIX|expected flag value 1
FIXTURE_UNIX='value-do-not-print'|FIXTURE_UNIX|expected flag value 1
FIXTURE_UNIX=$value-do-not-print|FIXTURE_UNIX|expected flag value 1
FIXTURE_UNIX=$(value-do-not-print)|FIXTURE_UNIX|expected flag value 1
FIXTURE_UNIX=`value-do-not-print`|FIXTURE_UNIX|expected flag value 1
FIXTURE_UNIX=0|FIXTURE_UNIX|expected flag value 1
EOF
  printf 'FIXTURE_UNIX=1\nFIXTURE_URL=https://value-do-not-print.invalid/\000suffix\n' >"$env_path"
  assert_invalid_bootstrap_env FIXTURE_URL 'expected literal KEY=VALUE'
  for invalid_url in http://value-do-not-print.invalid https://user@value-do-not-print.invalid \
    'https://value-do-not-print.invalid/a b' 'https://value-do-not-print.invalid/#fragment' \
    'https://value-do-not-print.invalid/?query' 'https://value-do-not-print..invalid' \
    'https://value-do-not-print.invalid/%ZZ' 'https://value-do-not-print.invalid:' \
    'https://value-do-not-print.invalid:0' 'https://value-do-not-print.invalid:65536' \
    'https://value-do-not-print.invalid:+80' 'https://value-do-not-print.invalid:abc'; do
    printf '%s\n' 'FIXTURE_UNIX=1' "FIXTURE_URL=$invalid_url" >"$env_path"
    assert_invalid_bootstrap_env FIXTURE_URL 'expected a literal HTTPS URL'
  done
  printf '%s\n' 'FIXTURE_UNIX=1' 'FIXTURE_URL=' >"$env_path"
  assert_invalid_bootstrap_env FIXTURE_URL 'expected a literal HTTPS URL'

  # shellcheck disable=SC2016
  for invalid_proxy in '' ',direct' 'off|' 'direct,,off' 'direct|,off' 'direct, off' 'DIRECT' \
    'direct,https://user@value-do-not-print.invalid' 'off|https://value-do-not-print.invalid/?query' \
    'https://value-do-not-print.invalid:65536,direct' 'off,$value-do-not-print' 'direct|`value-do-not-print`'; do
    printf 'FIXTURE_UNIX=1\nFIXTURE_PROXY=%s\n' "$invalid_proxy" >"$env_path"
    assert_invalid_bootstrap_env FIXTURE_PROXY 'expected a Go proxy list of HTTPS URLs, direct, or off'
  done

  for caller_option in nocasematch nocaseglob; do
    (
      shopt -u nocasematch nocaseglob
      shopt -s "$caller_option"
      caller_options="$(shopt -p nocasematch nocaseglob)" || :
      printf '%s\n' 'FIXTURE_UNIX=1' 'fixture_url=https://value-do-not-print.invalid/' >"$env_path"
      assert_invalid_bootstrap_env '<assignment>' 'expected literal KEY=VALUE'
      [[ "$(shopt -p nocasematch nocaseglob)" == "$caller_options" ]] || fail_test 'Parser changed caller options on assignment failure'
      printf '%s\n' $'FIXTURE_URL\tURL\tboth' >"$manifest.bad"
      expect_failure "$env_path.err" load_bootstrap_env "$env_path" "$manifest.bad"
      assert_file_contains "$env_path.err" "rule in '$manifest.bad' on line 1"
      [[ "$(shopt -p nocasematch nocaseglob)" == "$caller_options" ]] || fail_test 'Parser changed caller options on manifest failure'
      printf 'FIXTURE_UNIX=1\n' >"$env_path"
      load_bootstrap_env "$env_path" "$manifest"
      [[ "$FIXTURE_UNIX" == 1 && "$(shopt -p nocasematch nocaseglob)" == "$caller_options" ]] \
        || fail_test 'Parser lost the assignment or changed caller options on success'
    )
  done

  chmod 000 "$env_path"
  if [[ ! -r "$env_path" ]]; then
    expect_failure "$env_path.err" load_bootstrap_env "$env_path" "$manifest"
    assert_file_contains "$env_path.err" "Cannot read bootstrap.env '$env_path'"
  fi
  chmod 600 "$env_path"

  asset_url="$(DOTFILES_GITHUB_BASE_URL=https://mirror.example.invalid/base/// github_asset_url https://github.com/owner/repo)"
  [[ "$asset_url" == https://mirror.example.invalid/base/owner/repo ]] || fail_test 'GitHub mirror path has extra slashes'

  for invalid_rule in $'BAD\tbogus\tboth' $'BAD\tflag\tbogus' $'FIXTURE_UNIX\tflag\tunix' $'BAD\tflag\tboth\textra'; do
    printf '%s\n' $'FIXTURE_UNIX\tflag\tunix' "$invalid_rule" >"$manifest"
    expect_failure "$env_path.err" load_bootstrap_env "$env_path" "$manifest"
    assert_file_contains "$env_path.err" "'$manifest' on line 2"
  done

  # Load the shipped inventory and require each example assignment to follow it.
  manifest="$bootstrap_dir/manifests/bootstrap-env.tsv"
  awk -F '\t' 'FNR == NR { kind[$1] = $2; platform[$1] = $3; next }
    /^# [A-Z_][A-Z0-9_]*=/ {
      key = substr($0, 3, index($0, "=") - 3)
      if (!(key in kind) || example[key]++) exit 1
      if (platform[key] != "windows") print substr($0, 3)
    }
    END { for (key in kind) if (key !~ /^#/ && !(key in example)) exit 1 }
  ' "$manifest" "$repo_root/docs/local-overlay-examples/bootstrap.env.example" >"$env_path" \
    || fail_test 'bootstrap.env example does not match the inventory'
  load_bootstrap_env "$env_path" "$manifest"
)

smoke_phase "Checking bootstrap settings at the Go and Homebrew installers..."
(
  fixture="$tmp_dir/bootstrap-env-consumers"
  fixture_home="$fixture/home"
  overlay_location="$(local_overlay_location bootstrap_env exact unix)"
  overlay_path="$(HOME="$fixture_home" XDG_CONFIG_HOME="$fixture_home/.config" local_overlay_expand "$overlay_location" exact)"
  mkdir -p "$fixture/bin" "${overlay_path%/*}"
  printf '%s\n' \
    'GOPROXY=https://go.example.invalid/proxy,direct' \
    'HOMEBREW_API_DOMAIN=https://brew.example.invalid/api' \
    'HOMEBREW_BOTTLE_DOMAIN=https://brew.example.invalid/bottles' >"$overlay_path"
  printf '%s\n' 'example.invalid/tools/fixture-go@v1.2.3' >"$fixture/go-tools.txt"
  printf '%s\n' 'brew "fixture-package"' >"$fixture/Brewfile"
  cat >"$fixture/bin/mise" <<'STUB'
#!/bin/sh
[ "$*" = 'which go' ] || exit 90
printf '%s\n' "${0%/*}/go"
STUB
  cat >"$fixture/bin/go" <<'STUB'
#!/bin/sh
case "$*" in
  'env GOBIN') printf '%s\n' "$HOME/go-bin" ;;
  'env GOVERSION') printf 'go1.24.0\n' ;;
  'env GOOS') printf 'linux\n' ;;
  'env GOARCH') printf 'amd64\n' ;;
  'install example.invalid/tools/fixture-go@v1.2.3')
    printf '%s|%s\n' "${GOPROXY-unset}" "${GOROOT-unset}" >>"$HOME/go-install.log"
    ;;
  *) exit 91 ;;
esac
STUB
  cat >"$fixture/bin/brew" <<'STUB'
#!/bin/sh
case "$1" in
  shellenv) [ "$#" = 1 ] ;;
  bundle)
    [ "$#" = 3 ] && [ "$2" = install ] && [ "$3" = "--file=${HOME%/*}/Brewfile" ] || exit 92
    printf '%s|%s\n' "${HOMEBREW_API_DOMAIN-unset}" "${HOMEBREW_BOTTLE_DOMAIN-unset}" >>"$HOME/brew-install.log"
    ;;
  *) exit 93 ;;
esac
STUB
  chmod +x "$fixture/bin/"{mise,go,brew}
  run_bootstrap_consumer() {
    env -i HOME="$fixture_home" PATH="$fixture/bin:/usr/bin:/bin" NO_COLOR=1 \
      GOROOT="$fixture/foreign-go" GOPROXY=off HOMEBREW_API_DOMAIN=https://process.example.invalid/ \
      HOMEBREW_BOTTLE_DOMAIN=https://process.example.invalid/ bash "$@"
  }
  run_bootstrap_consumer "$script_dir/install-go-tools.sh" "$fixture/go-tools.txt"
  [[ "$(<"$fixture_home/go-install.log")" == 'https://go.example.invalid/proxy,direct|unset' ]] \
    || fail_test 'Go install did not receive the bootstrap.env GOPROXY with GOROOT removed'
  run_bootstrap_consumer "$script_dir/install-brew-packages.sh" "$fixture/Brewfile"
  [[ "$(<"$fixture_home/brew-install.log")" == 'https://brew.example.invalid/api|https://brew.example.invalid/bottles' ]] \
    || fail_test 'Homebrew Bundle did not receive both bootstrap.env mirror domains'
)
