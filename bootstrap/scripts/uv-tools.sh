# shellcheck shell=bash
# Source after common.sh and stack-selection.sh.

read_uv_tool_requirements() {
  local manifest="$1" enabled="$2"
  local known="" row="" spec="" name="" key="" owner="" seen=" "
  local -a requirements=() owners=()
  local i=0
  local blank=$'^[ \r]*$'
  local tab=$'\t'
  local specifier='(===|==|~=|!=|<=|>=|<|>)[ ]*[^ ,;()]+'
  local constraints="$specifier([ ]*,[ ]*$specifier)*"
  local suffix="^[ ]*(\\[[A-Za-z0-9._, -]+\\][ ]*)?(@[ ]*[^ ;]+|$constraints|\\([ ]*${constraints}[ ]*\\))?([ ]*;[ ]*[^ ].*)?$"
  local name_pattern='^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'

  if [[ ! -f "$manifest" ]]; then
    log_error "$manifest not found"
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
    name="$(uv_tool_binary_name "$spec")"
    if [[ ! "$name" =~ $name_pattern || ! "${spec#"$name"}" =~ $suffix ]]; then
      log_error "$manifest: invalid uv tool entry: '$spec'"
      return 1
    fi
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
  done <"$manifest"

  local row_count="$i"
  for ((i = 0; i < row_count; i++)); do
    owner="${owners[i]}"
    if [[ -z "$owner" || " $enabled " == *" $owner "* ]]; then
      printf '%s\n' "${requirements[i]}"
    fi
  done
}
