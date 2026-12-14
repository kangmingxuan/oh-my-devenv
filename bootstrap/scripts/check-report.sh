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
    NF != 4 || index($1, $2 ".") != 1 ||
      $1 !~ /^[a-z][a-z0-9-]*\.[a-z][a-z0-9-]*$/ ||
      !vocabulary["layers", $2] || !vocabulary["owners", $3] ||
      $4 !~ /^(both|unix|windows)$/ || seen[$1]++ { exit 1 }
    { print }
    END { if (NR < 3) exit 1 }
  ' "$1"
}

json_string() {
  local LC_ALL=C value="$1" character escaped index
  printf '"'
  for (( index=0; index<${#value}; index++ )); do
    character="${value:index:1}"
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
      *) printf '%s' "$character" ;;
    esac
  done
  printf '"'
}

# The checker and report tests initialize this state before recording findings.
# shellcheck disable=SC2030,SC2031,SC2154
report_check() {
  [[ "$check_format" == json ]] || return 0
  local id="$1" status="$2" detail="$3" repair="${4:-}" row layer owner platform
  row="$(awk -F '\t' -v id="$id" '$1 == id { print; exit }' <<<"$check_catalog")"
  IFS=$'\t' read -r _ layer owner platform <<<"$row"
  if [[ "$platform" != unix && "$platform" != both ]]; then
    printf 'Unknown Unix check ID: %s\n' "$id" >&2
    exit 1
  fi
  case "$status" in
    ok | warn | skip) ;;
    error) check_has_error=true ;;
    *) printf 'Invalid check status: %s\n' "$status" >&2; exit 1 ;;
  esac
  if [[ -n "$repair" ]]; then repair="$(json_string "$repair")"; else repair=null; fi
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
  if [[ "$check_complete" != true ]]; then
    printf 'Could not produce an environment check report.\n' >&2
    exit 1
  fi
  if [[ "$check_has_error" == true ]]; then
    write_check_report >&3
    exit 1
  fi
  if (( status != 0 )); then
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
    {{- if not (and (kindIs "map" $report) (eq (len $report) 2)
        (eq (mustToJson $report.schemaVersion) "1") (kindIs "slice" $report.checks) $report.checks) -}}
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
      {{- printf "%s\t%s\t%s\t%s\t%s\n" $record.id $record.layer $record.owner $record.status
          (regexFind "^(Agent CLI [^[:space:][:cntrl:]:]+:|chezmoi:)" $record.detail) -}}
    {{- end -}}'
}
