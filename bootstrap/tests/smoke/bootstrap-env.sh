# shellcheck shell=bash

smoke_phase "Testing data-only bootstrap settings..."
(
  env_path="$tmp_dir/bootstrap-env.fixture"
  manifest="$tmp_dir/bootstrap-env-allowlist.tsv"
  printf '%s\n' $'FIXTURE_URL\turl\tboth' $'FIXTURE_UNIX\tflag\tunix' $'FIXTURE_WINDOWS\tflag\twindows' >"$manifest"

  export FIXTURE_URL=https://process.example.invalid/ FIXTURE_UNIX=0 FIXTURE_WINDOWS=process
  printf '\r\n \t# comment\r\nFIXTURE_URL=https://file.example.invalid/a/b\r\nFIXTURE_UNIX=1' >"$env_path"
  load_bootstrap_env "$env_path" "$manifest"
  # shellcheck disable=SC2016
  [[ "$(bash -c 'printf "%s %s %s" "$FIXTURE_URL" "$FIXTURE_UNIX" "$FIXTURE_WINDOWS"')" \
    == 'https://file.example.invalid/a/b 1 process' ]] || fail_test 'Bootstrap settings did not override or preserve the expected process values'

  export FIXTURE_URL=https://process.example.invalid/ FIXTURE_UNIX=0
  : >"$env_path"
  load_bootstrap_env "$env_path" "$manifest"
  [[ "$FIXTURE_URL" == https://process.example.invalid/ ]] || fail_test 'An empty file changed the process environment'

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
    'https://value-do-not-print.invalid/%ZZ'; do
    printf '%s\n' 'FIXTURE_UNIX=1' "FIXTURE_URL=$invalid_url" >"$env_path"
    assert_invalid_bootstrap_env FIXTURE_URL 'expected a literal HTTPS URL'
  done
  printf '%s\n' 'FIXTURE_UNIX=1' 'FIXTURE_URL=' >"$env_path"
  assert_invalid_bootstrap_env FIXTURE_URL 'expected a literal HTTPS URL'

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
