#!/usr/bin/env bash
#
# Read changed paths from stdin, one per line. Print the most extensive check
# scope required by any path. Run full CI for unknown paths or an empty list.
set -euo pipefail

scope=''
while IFS= read -r path || [[ -n "$path" ]]; do
  case "$path" in
    # The checkout owner guard excludes historical links. The Bash
    # compatibility check still selects dot_bash names in Markdown.
    *dot_bash*)
      echo full
      exit 0
      ;;
    docs/design/*.md | CHANGELOG.md)
      scope="${scope:-none}"
      ;;
    # Only the documentation smoke phase reads these files.
    .github/CODE_OF_CONDUCT.md | .github/PULL_REQUEST_TEMPLATE.md | .github/SECURITY.md | \
      AGENTS.md | CONTRIBUTING.md | docs/01-onboarding.md | docs/02-reference.md | \
      docs/03-maintenance.md | docs/04-macos-preflight.md | docs/05-windows-dev-setup.md | \
      docs/README.md | docs/forking.md)
      scope=docs
      ;;
    *)
      echo full
      exit 0
      ;;
  esac
done

printf '%s\n' "${scope:-full}"
