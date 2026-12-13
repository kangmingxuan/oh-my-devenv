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
    # The smoke suite checks the Git prerequisite, checkout defaults, and local overlay examples.
    README.md | README.zh.md | docs/01-onboarding.md | docs/02-reference.md | docs/local-overlay-examples/*) echo true; exit 0 ;;
    # The Bash compatibility check selects these names even in Markdown files.
    *dot_bash*) echo true; exit 0 ;;
    # Only Markdown: that check scans the content of every other file type.
    docs/*.md | CHANGELOG.md | CONTRIBUTING.md | AGENTS.md) ;;
    *) echo true; exit 0 ;;
  esac
done

if [[ "$saw_path" == true ]]; then
  echo false
else
  echo true
fi
