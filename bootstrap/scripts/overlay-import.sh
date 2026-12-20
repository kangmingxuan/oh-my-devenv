# shellcheck shell=bash
# Sourced by omd.sh. The pack supplies slot IDs and bytes, never target paths.

overlay_git() {
  local key
  local -a settings=(LC_ALL=C TMPDIR="$scratch")
  for key in HTTPS_PROXY https_proxy ALL_PROXY all_proxy NO_PROXY no_proxy \
    GIT_SSL_CAINFO GIT_SSL_CAPATH SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE; do
    if [[ -n "${!key:-}" ]]; then settings+=("$key=${!key}"); fi
  done
  env -i "${settings[@]}" PATH="$PATH" HOME="$scratch" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_ALLOW_PROTOCOL=https GIT_TERMINAL_PROMPT=0 GIT_CEILING_DIRECTORIES="${scratch%/*}" \
    git -C "$scratch" -c core.hooksPath=/dev/null -c http.followRedirects=false \
    -c fetch.fsckObjects=true "$@"
}

overlay_fetch() {
  local url="$1" commit="$2" head
  overlay_git clone --quiet --bare --depth=1 --no-tags --no-recurse-submodules --template= -- "$url" repo \
    || fail 'Could not clone the HTTPS pack. Check access or use a local directory.'
  head="$(overlay_git --git-dir=repo rev-parse --verify 'HEAD^{commit}')" \
    || fail 'Could not resolve pack HEAD.'
  [[ "$head" =~ ^[0-9a-f]{40}$ ]] || fail 'Expected a 40-hex pack HEAD.'
  printf 'HEAD %s\n' "$head"
  [[ -z "$commit" || "$head" == "$commit" ]] || fail 'Pack HEAD differs from --commit. Preview again.'
  overlay_git --git-dir=repo ls-tree -r -t -z "$head" >"$scratch/entries" \
    || fail 'Could not enumerate pack HEAD.'
}

overlay_unique_target() (
  local previous
  shopt -s nocasematch
  for previous in ${targets[@]+"${targets[@]}"}; do
    [[ "$previous/" != "$1/"* && "$1/" != "$previous/"* ]] || return 1
  done
)

# Check one NUL-delimited entry. Keep the planned actions separate from publication.
overlay_plan_entry() {
  local path="$1" kind="$2" oid="$3" id="${1%%/*}" leaf='' row _ location match platform sensitivity
  local pattern suffix target parent action mode index="${#targets[@]}"
  [[ "$id" =~ ^[a-z][a-z0-9_]*$ ]] || return 1
  row="$(local_overlay_row "$id")" || return 1
  IFS=$'\t' read -r id _ location match platform sensitivity <<<"$row"
  target="$(local_overlay_expand "$location" exact)" || return 1
  destination="$target"
  if [[ "$sensitivity" == secret ]]; then
    log_error "Provision '$id' separately with overlay init and a secret manager."
    return 1
  fi
  local_overlay_platform_matches "$platform" unix || {
    log_error "Unavailable on Unix: $id"; return 1
  }
  if [[ "$match" == glob ]]; then
    pattern="${target##*/}"
    suffix="${pattern#\*}"
    [[ "$pattern" == '*' || ("$pattern" == '*.'* && "$suffix" =~ ^\.[A-Za-z0-9._-]+$) ]] || return 1
    if [[ "$path" == "$id" ]]; then
      [[ "$kind" == tree ]] || return 1
      directories+=("$id")
      return 0
    fi
    leaf="${path#*/}"
    [[ "$leaf" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$leaf" != *..* && "$leaf" != *. && "$leaf" == *"$suffix" ]] || return 1
    case "$(printf '%s' "${leaf%%.*}" | tr '[:lower:]' '[:upper:]')" in
      CON | PRN | AUX | NUL | COM[0-9] | LPT[0-9]) return 1 ;;
    esac
    target="${target%/*}/$leaf"
    destination="$target"
  else
    [[ "$path" == "$id" ]] || return 1
  fi
  [[ "$kind" == blob ]] || return 1
  case "${target##*/}" in '' | . | ..) return 1 ;; esac
  parent="${target%/*}"
  omd_home_parent "$parent" false overlay || return 1
  overlay_unique_target "$target" || {
    log_error "Duplicate or overlapping target: $target"; return 1
  }
  [[ ! -L "$target" && (! -e "$target" || -f "$target") ]] || return 1
  action=create
  if [[ -f "$target" ]]; then action=conflict-skip; fi
  if [[ "$remote" == true ]]; then
    overlay_git --git-dir=repo cat-file blob "$oid" >"$scratch/$index" || return 1
  else
    [[ ! -L "$pack/$id" && ! -L "$pack/$path" && -f "$pack/$path" ]] || return 1
    cat <"$pack/$path" >"$scratch/$index" || return 1
  fi
  mode="$(overlay_file_mode "$id" "$sensitivity")"
  paths+=("$path")
  targets+=("$target")
  modes+=("$mode")
  actions+=("$action")
  printf '%s\t%s\t%s\n' "$action" "$path" "$target"
}

import_overlays() (
  local LC_ALL=C pack="${1:-}" apply=false commit='' remote=false scratch entry path kind oid destination
  local invalid=false id found index metadata
  local -a paths=() targets=() modes=() actions=() directories=()
  export LC_ALL
  [[ -n "$pack" && "$pack" != -* ]] || usage_error 'Expected a pack directory or HTTPS Git URL.'
  shift
  while (($#)); do
    case "$1" in
      --apply)
        [[ "$apply" == false ]] || usage_error 'Duplicate --apply.'
        apply=true
        ;;
      --commit)
        [[ -z "$commit" && $# -ge 2 && "$2" =~ ^[0-9a-fA-F]{40}$ ]] \
          || usage_error 'Expected one --commit <40-hex SHA>. Preview again.'
        commit="$(printf '%s' "$2" | tr A-F a-f)"
        shift
        ;;
      *) usage_error 'Unexpected overlay import argument.' ;;
    esac
    shift
  done
  local url_pattern='^https://([A-Za-z0-9][A-Za-z0-9.-]*|\[[0-9a-fA-F:.]*:[0-9a-fA-F:.]+\])(:[0-9]+)?/([A-Za-z0-9._~/-]|%[0-9a-fA-F]{2})+$'
  if [[ "$pack" =~ $url_pattern ]]; then
    remote=true
    [[ "$apply" == false || -n "$commit" ]] || usage_error 'Remote apply requires --commit <40-hex SHA>. Preview again.'
  else
    [[ "$pack" != *:* && -z "$commit" ]] || usage_error 'Use a local directory or a credential-free HTTPS Git URL without a query or fragment. Only HTTPS accepts --commit.'
    # A trailing slash or /. makes -L follow the final link.
    while [[ "$pack" != / && ("$pack" == */ || "$pack" == */.) ]]; do
      pack="${pack%/.}"
      pack="${pack%/}"
    done
    [[ -d "$pack" && ! -L "$pack" ]] || fail 'Expected a non-linked local pack directory.'
    pack="$(CDPATH='' cd -P -- "$pack" && printf '%s.' "$PWD")" || exit 1
    pack="${pack%.}"
  fi
  prepare_overlay_environment
  [[ "$HOME" == /* ]] || fail 'Expected an absolute HOME.'
  local_overlay_load || exit 1
  printf 'Review before applying. Imported overlays may contain executable configuration.\n'
  umask 077
  local temp_root="${TMPDIR:-/tmp}"
  scratch="$(mktemp -d "${temp_root%/}/omd-import.XXXXXXXX")" || exit 1
  scratch="$(CDPATH='' cd -P -- "$scratch" && pwd -P)" || exit 1
  trap 'rm -rf -- "$scratch"' EXIT
  if [[ "$remote" == true ]]; then
    overlay_fetch "$pack" "$commit"
  else
    find -P "$pack" -mindepth 1 -maxdepth 2 -print0 >"$scratch/entries" || fail 'Cannot enumerate local pack.'
  fi
  while IFS= read -r -d '' entry; do
    kind=invalid
    oid=''
    if [[ "$remote" == true ]]; then
      metadata="${entry%%$'\t'*}"
      path="${entry#*$'\t'}"
      oid="${metadata##* }"
      case "$metadata" in
        '100644 blob '* | '100755 blob '*) kind=blob ;;
        '040000 tree '*) kind=tree ;;
      esac
    else
      path="${entry#"$pack"/}"
      if [[ ! -L "$entry" ]]; then
        if [[ -d "$entry" ]]; then
          kind=tree
        elif [[ -f "$entry" ]]; then
          kind=blob
        fi
      fi
    fi
    destination=-
    if ! overlay_plan_entry "$path" "$kind" "$oid"; then
      printf 'reject\t%q\t%s\n' "$path" "$destination" >&2
      invalid=true
    fi
  done <"$scratch/entries"
  for id in ${directories[@]+"${directories[@]}"}; do
    found=false
    for path in ${paths[@]+"${paths[@]}"}; do
      if [[ "$path" == "$id/"* ]]; then
        found=true; break
      fi
    done
    if [[ "$found" == false ]]; then
      log_error "reject: no valid leaves in '$id'."
      invalid=true
    fi
  done
  [[ "$invalid" == false && ${#targets[@]} -gt 0 ]] \
    || fail 'Fix rejected entries or supply a nonempty pack for this platform. No overlays written.'
  if [[ " ${actions[*]} " == *' conflict-skip '* ]]; then
    printf 'Inspect conflict-skip paths and merge manually if needed.\n'
  fi
  [[ "$apply" == true ]] || return 0
  for index in "${!targets[@]}"; do
    [[ "${actions[index]}" == create ]] || continue
    publish_omd_file "$scratch/$index" "${targets[index]}" "${modes[index]}" '' overlay \
      || fail "Failed to create '${targets[index]}'. Earlier files remain. Preview again."
    printf 'created\t%s\t%s\n' "${paths[index]}" "${targets[index]}"
  done
)
