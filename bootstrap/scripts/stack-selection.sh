# shellcheck shell=bash
# Source after common.sh. Resolve names from this script's source checkout.

read_known_stacks() {
  cat "${BASH_SOURCE[0]%/*}/../manifests/stacks.txt"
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
