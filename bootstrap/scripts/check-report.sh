# shellcheck shell=bash
# Shared by the Unix checker and its report validator.

read_check_catalog() {
  LC_ALL=C awk -F '\t' '
    NR <= 2 {
      label = (NR == 1 ? "layers" : "owners")
      if ($1 != label || NF < 2) exit 1
      for (i = 2; i <= NF; i++) {
        if ($i !~ /^[a-z][a-z0-9-]*$/ || vocabulary[label, $i]++) exit 1
      }
      next
    }
    {
      if (NF != 3 || $1 !~ /^[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*$/) exit 1
      layer = substr($1, 1, index($1, ".") - 1)
      if (!vocabulary["layers", layer] || !vocabulary["owners", $2] ||
          $3 !~ /^(both|unix|windows)$/ || seen[$1]++) exit 1
      print $1 FS layer FS $2 FS $3
    }
    END { if (NR < 3) exit 1 }
  ' "$1"
}

validate_healthy_check_rows() {
  local required='config.selection system.packages managed.files managed.omd runtime.mise shell.assets shell.completions system.version'
  local versions='chezmoi: git: mise:'
  required+=" ${3:-}"
  versions+=" ${4:-}"
  awk -F '\t' -v required="$required" -v versions="$versions" '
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
  ' "$1" "$2"
}

validate_uninstalled_check_rows() {
  awk -F '\t' '
    NR == FNR {
      if ($4 == "unix" || $4 == "both") metadata[$1] = $2 FS $3
      next
    }
    !($1 in metadata) || metadata[$1] != $2 FS $3 || $4 !~ /^(ok|warn|error|skip)$/ { exit 1 }
    $4 == "error" && $1 == "managed.files" && $5 == "missing" { files = 1 }
    $4 == "error" && $1 == "managed.omd" { launcher = 1 }
    $4 == "error" && $1 == "runtime.mise" && $5 == "mise toolchain:" { toolchain = 1 }
    END { if (!files || !launcher || !toolchain) exit 1 }
  ' "$1" "$2"
}

json_string() {
  local LC_ALL=C value="$1" strict="${2:-false}" character escaped
  local continuation=$'[\200-\277]'
  local lead_three=$'(\340[\240-\277]|[\341-\354\356-\357][\200-\277]|\355[\200-\237])'
  local lead_four=$'(\360[\220-\277]|[\361-\363][\200-\277]|\364[\200-\217])'
  local utf8_sequence=$'^([\302-\337]'"$continuation|$lead_three$continuation|$lead_four$continuation$continuation)"
  # Replace the longest valid prefix of an incomplete sequence as one unit.
  local utf8_prefix=$'^([\302-\364]|'"$lead_three|$lead_four$continuation?)"
  printf '"'
  while [[ -n "$value" ]]; do
    character="${value:0:1}"
    case "$character" in
      '"' | \\) printf '\\%s' "$character" ;;
      [[:cntrl:]])
        if [[ "$character" == $'\177' ]]; then
          printf '%s' "$character"
        else
          printf -v escaped '\\u%04x' "'$character"
          printf '%s' "$escaped"
        fi
        ;;
      [$'\200'-$'\377'])
        if [[ "$value" =~ $utf8_sequence ]]; then
          printf '%s' "${BASH_REMATCH[0]}"
          value="${value:${#BASH_REMATCH[0]}}"
          continue
        fi
        [[ "$strict" == false ]] || return 1
        printf '\\ufffd'
        if [[ "$value" =~ $utf8_prefix ]]; then
          value="${value:${#BASH_REMATCH[0]}}"
          continue
        fi
        ;;
      *) printf '%s' "$character" ;;
    esac
    value="${value:1}"
  done
  printf '"'
}

# The checker and report tests initialize this state before recording findings.
# shellcheck disable=SC2030,SC2031,SC2154
report_check() {
  [[ "$check_format" == json ]] || return 0
  local id="$1" status="$2" detail="$3" repair="${4:-}" row layer owner platform
  row="$(awk -F '\t' -v id="$id" '$1 == id { print; exit }' <<<"$check_catalog" 3>&-)"
  IFS=$'\t' read -r _ layer owner platform <<<"$row"
  if [[ "$platform" != unix && "$platform" != both ]]; then
    printf 'Unknown Unix check ID: %s\n' "$id" >&2
    exit 1
  fi
  case "$status" in
    ok | warn | skip) ;;
    error) check_has_error=true ;;
    *)
      printf 'Invalid check status: %s\n' "$status" >&2; exit 1
      ;;
  esac
  if [[ -z "$repair" ]]; then
    repair=null
  elif ! repair="$(json_string "$repair" true)"; then
    repair=null
    detail+=' The repair command contains an invalid UTF-8 path or argument. Use the diagnostics to perform the repair manually.'
  fi
  check_records+=("{\"id\":\"$id\",\"layer\":\"$layer\",\"owner\":\"$owner\",\"status\":\"$status\",\"detail\":$(json_string "$detail"),\"repair\":$repair}")
}

write_check_report() {
  local IFS=,
  printf '{"schemaVersion":1,"checks":[%s]}\n' "${check_records[*]-}"
}

# shellcheck disable=SC2154
finish_check_report() {
  local status="$1"
  trap - EXIT
  if [[ "$check_complete" != true || -z "${check_records[0]-}" ]]; then
    printf 'Could not produce an environment check report.\n' >&2
    exit 1
  fi
  if [[ "$check_has_error" == true ]]; then
    write_check_report >&3
    exit 1
  fi
  if ((status != 0)); then
    printf 'The environment check stopped without a diagnostic record.\n' >&2
    exit 1
  fi
  write_check_report >&3
}

# Chezmoi is already required on every apply image. Parse a complete document
# before exporting only catalog tokens and known subject patterns to awk.
check_report_rows() {
  local config="$1"
  # shellcheck disable=SC2016
  chezmoi --config="$config" execute-template --with-stdin '
    {{- $report := mustFromJson .chezmoi.stdin -}}
    {{- /* Preserve number tokens as strings in a second parse. The original
           parse still distinguishes JSON numbers from strings. */ -}}
    {{- $numberTokens := regexReplaceAll `"([^"\\]*(?:\\.[^"\\]*)*)"|(-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)` .chezmoi.stdin `"${1}${2}"` | mustFromJson -}}
    {{- if not (and (kindIs "map" $report) (eq (len $report) 2)
        (eq (mustToJson $report.schemaVersion) "1") (eq $numberTokens.schemaVersion "1")
        (kindIs "slice" $report.checks) $report.checks) -}}
      {{- fail "Invalid environment check report envelope" -}}
    {{- end -}}
    {{- range $record := $report.checks -}}
      {{- if not (and (kindIs "map" $record) (eq (len $record) 6) (kindIs "string" $record.detail)
          $record.detail (hasKey $record "repair") (or (kindIs "invalid" $record.repair)
          (and (kindIs "string" $record.repair) $record.repair))) -}}
        {{- fail "Invalid environment check record" -}}
      {{- end -}}
      {{- range $token := list $record.id $record.layer $record.owner $record.status -}}
        {{- if not (and (kindIs "string" $token) (regexMatch "^[a-z][a-z0-9.-]*$" $token)) -}}
          {{- fail "Invalid environment check record token" -}}
        {{- end -}}
      {{- end -}}
      {{- $subject := "" -}}
      {{- if eq $record.id "agents.cli" -}}
        {{- $subject = regexFind "^Agent CLI [^[:space:][:cntrl:]:]+:" $record.detail -}}
      {{- else if eq $record.id "managed.files" -}}
        {{- if hasPrefix "Missing managed file " $record.detail -}}
          {{- $subject = "missing" -}}
        {{- end -}}
      {{- else if or (eq $record.id "system.version") (eq $record.id "runtime.mise") -}}
        {{- $subject = regexFind "^[a-z][a-z0-9 .-]*:" $record.detail -}}
      {{- end -}}
      {{- printf "%s\t%s\t%s\t%s\t%s\n" $record.id $record.layer $record.owner $record.status $subject -}}
    {{- end -}}'
}
