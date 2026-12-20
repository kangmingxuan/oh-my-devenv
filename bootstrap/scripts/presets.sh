# shellcheck shell=bash
# Source after common.sh and stack-selection.sh.

preset_answers() (
  shopt -u nocasematch nocaseglob
  local requested="$1" path="${BASH_SOURCE[0]%/*}/../manifests/presets.tsv"
  local content='' row header expected names=$'\n' ids='' selected='' fields rest id value prompt
  local count=0 header_seen=false result='' stack_rows known
  local -a values=() preset_prompts=('Install desktop baseline')
  local LC_ALL=C
  stack_rows="$(read_stack_inventory)" || return 1
  known="$(read_known_stacks)" || return 1
  expected=$'preset\tdesktopBaseline'
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    expected+=$'\t'"$id"
  done <<<"$known"
  while IFS=$'\t' read -r id prompt; do
    [[ -n "$id" ]] || continue
    preset_prompts+=("$prompt")
  done <<<"$stack_rows"
  {
    if IFS= read -r -d '' content; then
      log_error "$path: unexpected NUL byte"
      return 1
    fi
  } <"$path" || return 1
  [[ "$content" != *$'\r'* ]] || {
    log_error "$path: unexpected CR byte"; return 1
  }
  while IFS= read -r row; do
    case "$row" in \#*) continue ;; esac
    if [[ "$header_seen" == false ]]; then
      header_seen=true
      header="$row"
      if [[ "$header" != "$expected" ]]; then
        log_error "$path: header does not match the stack inventory"
        return 1
      fi
      continue
    fi
    id="${row%%$'\t'*}"
    if [[ ! "$id" =~ ^[a-z][a-z0-9-]*$ || "$row" != *$'\t'* || "$names" == *$'\n'"$id"$'\n'* ]]; then
      log_error "$path: invalid or duplicate preset ID"
      return 1
    fi
    names+="$id"$'\n'
    ids+="${ids:+, }$id"
    rest="${row#*$'\t'}"
    fields=0
    values=()
    while :; do
      value="${rest%%$'\t'*}"
      [[ "$value" == true || "$value" == false ]] || {
        log_error "$path: invalid boolean in $id"; return 1
      }
      values+=("$value")
      fields=$((fields + 1))
      [[ "$rest" == *$'\t'* ]] || break
      rest="${rest#*$'\t'}"
    done
    [[ "$fields" -eq "${#preset_prompts[@]}" ]] || {
      log_error "$path: wrong column count in $id"; return 1
    }
    count=$((count + 1))
    if [[ "$id" == "$requested" ]]; then
      result=''
      for ((fields = 0; fields < ${#preset_prompts[@]}; fields++)); do
        result+="${result:+,}${preset_prompts[$fields]}=${values[$fields]}"
      done
      selected="$result"
    fi
  done <<<"${content%$'\n'}"
  [[ "$header_seen" == true && "$count" -gt 0 ]] || {
    log_error "$path: missing header or presets"; return 1
  }
  [[ -n "$selected" ]] || {
    log_error "Unknown preset '$requested'. Valid presets: $ids"; return 2
  }
  printf '%s\n' "$selected"
)
