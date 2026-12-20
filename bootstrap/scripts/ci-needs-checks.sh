#!/usr/bin/env bash
#
# Read changed paths from stdin, one per line. Print "false" only when at least
# one path changed and the smoke and apply jobs consume none of them. Print "true"
# otherwise, so an unknown path or an empty list runs those jobs.
set -euo pipefail

saw_path=false
while IFS= read -r path; do
  saw_path=true
  case "$path" in
    # The checkout owner guard excludes historical links. The Bash
    # compatibility check still selects dot_bash names in Markdown.
    *dot_bash*)
      echo true; exit 0
      ;;
    docs/design/*.md | CHANGELOG.md) ;;
    *)
      echo true; exit 0
      ;;
  esac
done

if [[ "$saw_path" == true ]]; then
  echo false
else
  echo true
fi
