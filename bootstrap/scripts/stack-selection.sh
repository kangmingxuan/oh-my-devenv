# shellcheck shell=bash
# Source after common.sh. Resolve names from this script's source checkout.

read_stack_inventory() {
  local path="${BASH_SOURCE[0]%/*}/../manifests/stacks.txt"
  local row name prompt names=$'\n' prompts=$'\n' line=0
  local -a rows=()
  local name_pattern='^[a-z][a-z0-9-]*$' nonblank='[^[:space:]]'

  while IFS= read -r row || [[ -n "$row" ]]; do
    line=$((line + 1))
    row="${row%$'\r'}"
    name="${row%%$'\t'*}"
    prompt="${row#*$'\t'}"
    if [[ "$row" != *$'\t'* || "$prompt" == *$'\t'* ]]; then
      log_error "$path:$line: expected a name and a prompt separated by one TAB"
      return 1
    fi
    if [[ ! "$name" =~ $name_pattern || ! "$prompt" =~ $nonblank || "$prompt" == *[=,]* || "$prompt" == *$'\r'* ]]; then
      log_error "$path:$line: invalid stack name or prompt"
      return 1
    fi
    if [[ "$names" == *$'\n'"$name"$'\n'* || "$prompts" == *$'\n'"$prompt"$'\n'* ]]; then
      log_error "$path:$line: duplicate stack name or prompt"
      return 1
    fi
    names+="$name"$'\n'
    prompts+="$prompt"$'\n'
    rows+=("$row")
  done <"$path" || return 1

  if (( ${#rows[@]} > 0 )); then
    printf '%s\n' "${rows[@]}"
  fi
}

read_known_stacks() {
  local rows name
  rows="$(read_stack_inventory)" || return 1
  if [[ -n "$rows" ]]; then
    while IFS=$'\t' read -r name _; do
      printf '%s\n' "$name"
    done <<<"$rows"
  fi
}

validate_enabled_stacks() {
  local enabled="$1" known="" stack=""
  local -a selection

  known="$(read_known_stacks)" || return 1
  if [[ "$enabled" == *$'\n'* ]]; then
    log_error "enabled stacks must be space-separated"
    return 1
  fi
  IFS=' ' read -r -a selection <<<"$enabled"
  for stack in ${selection[@]+"${selection[@]}"}; do
    if [[ $'\n'"$known"$'\n' != *$'\n'"$stack"$'\n'* ]]; then
      log_error "unknown enabled stack: '$stack'"
      return 1
    fi
  done
}

read_configured_stacks() {
  local chezmoi_bin="$1" source_dir="$2" config_file="$3"
  local config_args=()

  if [[ -n "$config_file" ]]; then
    config_args=(--config="$config_file")
  fi
  # shellcheck disable=SC2016
  "$chezmoi_bin" "${config_args[@]+"${config_args[@]}"}" --source="$source_dir" execute-template \
    '{{ includeTemplate "enabled-stacks" . }}'
}
