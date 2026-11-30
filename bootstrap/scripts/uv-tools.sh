# shellcheck shell=bash
# Source after common.sh and stack-selection.sh.

# Resolve from / so project configuration and PATH cannot select another uv.
resolve_mise_uv() {
  local uv_path=""
  if ! uv_path="$(cd / 2>&1 && capture_probe mise which uv)" || [[ "$uv_path" != /* || ! -f "$uv_path" || ! -x "$uv_path" ]]; then
    log_error "could not resolve the mise-selected uv with 'mise which uv' from /" "$uv_path"
    return 1
  fi
  printf '%s\n' "$uv_path"
}

read_uv_tool_requirements() {
  local manifest="$1" enabled="$2"
  local known="" row="" spec="" name="" key="" owner="" seen=" "
  local -a requirements=() owners=()
  local i=0
  local tab=$'\t'
  local blank=$'^[ \t\r]*$'
  local name_pattern='[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?'
  local number='(0|[1-9][0-9]*)'
  local local_part="[a-z0-9]*[a-z][a-z0-9]*|$number"
  local version="([1-9][0-9]*!)?$number(\\.$number)*((a|b|rc)$number)?(\\.post$number)?(\\.dev$number)?(\\+($local_part)(\\.($local_part))*)?"
  local requirement_pattern="^$name_pattern(==$version)?$"
  local contents=""

  if [[ ! -f "$manifest" ]]; then
    log_error "$manifest not found"
    return 1
  fi
  if ! contents="$(cat -- "$manifest" 2>/dev/null)"; then
    log_error "could not read uv tool manifest: $manifest"
    return 1
  fi
  known="$(read_known_stacks)" || return 1

  while IFS= read -r row || [[ -n "$row" ]]; do
    # Keep tabs until after splitting. Ignore blank lines and comments.
    if [[ "$row" =~ ^[[:space:]]*# || "$row" =~ $blank ]]; then
      continue
    fi
    row="${row%%#*}"
    if [[ "$row" == *"$tab"*"$tab"* ]]; then
      log_error "$manifest: expected a requirement and at most one TAB-separated stack: $row"
      return 1
    fi
    IFS=$' \r' read -r spec <<<"${row%%"$tab"*}"
    if [[ ! "$spec" =~ $requirement_pattern ]]; then
      log_error "$manifest: invalid uv tool entry: '$spec'"
      return 1
    fi
    name="${spec%%==*}"
    key="$(printf '%s' "$name" | LC_ALL=C tr '[:upper:]' '[:lower:]' | sed -E 's/[._-]+/-/g')"
    if [[ "$seen" == *" $key "* ]]; then
      log_error "$manifest: duplicate uv tool: '$name'"
      return 1
    fi
    seen+="$key "
    owner=""
    if [[ "$row" == *"$tab"* ]]; then
      IFS=$' \r' read -r owner <<<"${row#*"$tab"}"
      if [[ -z "$owner" || $'\n'"$known"$'\n' != *$'\n'"$owner"$'\n'* ]]; then
        log_error "$manifest: unknown uv tool stack: '$owner'"
        return 1
      fi
    fi
    requirements[i]="$spec"
    owners[i]="$owner"
    i=$((i + 1))
  done <<<"$contents"

  local row_count="$i"
  for ((i = 0; i < row_count; i++)); do
    owner="${owners[i]}"
    if [[ -z "$owner" || " $enabled " == *" $owner "* ]]; then
      printf '%s\n' "${requirements[i]}"
    fi
  done
}
