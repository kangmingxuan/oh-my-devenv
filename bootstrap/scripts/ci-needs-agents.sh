#!/usr/bin/env bash
# Read pull request paths from stdin. The workflow handles other events.
set -euo pipefail

while IFS= read -r path; do
  # bootstrap/tests/* includes the smoke phases sourced by the entry point.
  case "$path" in
    .chezmoi.toml.tmpl | .chezmoiignore | .chezmoitemplates/* | \
      .chezmoiscripts/*50-* | .chezmoiscripts/*51-* | .chezmoiscripts/*55-* | .chezmoiscripts/*60-* | .chezmoiscripts/*15-* | \
      .chezmoiscripts/*22-* | bootstrap/manifests/desktop/* | \
      bootstrap/scripts/install-apt-packages.sh | bootstrap/scripts/install-pacman-packages.sh | bootstrap/scripts/install-brew-packages.sh | \
      bootstrap/scripts/install-maple-mono-font.sh | bootstrap/scripts/desktop-font.sh | \
      bootstrap/manifests/stacks.txt | bootstrap/manifests/checks.tsv | bootstrap/manifests/ecosystem/agent-clis.txt | \
      bootstrap/scripts/check.sh | bootstrap/scripts/check-report.sh | bootstrap/scripts/omd.sh | \
      bootstrap/scripts/common.sh | \
      bootstrap/scripts/local-overlays.sh | bootstrap/manifests/local-overlays.tsv | \
      bootstrap/scripts/go-tools.sh | \
      bootstrap/scripts/install-agent-clis.sh | \
      bootstrap/manifests/shell/completions.txt | bootstrap/scripts/install-shell-completions.sh | \
      bootstrap/scripts/stack-selection.sh | \
      bootstrap/scripts/ci-apply.sh | \
      bootstrap/scripts/ci-needs-agents.sh | \
      bootstrap/scripts/run-smoke-tests.sh | bootstrap/tests/* | \
      bootstrap/windows/check.ps1 | bootstrap/windows/check-report.ps1 | bootstrap/windows/backup.ps1 | \
      bootstrap/windows/check-user-path.ps1 | bootstrap/windows/omd.ps1 | bootstrap/windows/profile-probe.ps1 | \
      bootstrap/windows/common.ps1 | bootstrap/windows/local-overlays.ps1 | \
      bootstrap/windows/desktop.ps1 | bootstrap/windows/system-packages.ps1 | \
      bootstrap/windows/install-agent-clis.ps1 | \
      bootstrap/windows/completions.ps1 | bootstrap/windows/install-shell-completions.ps1 | \
      bootstrap/windows/profile.ps1 | \
      bootstrap/windows/stack-selection.ps1 | \
      bootstrap/windows/user-path.ps1 | \
      bootstrap/windows/tests/* | .github/workflows/ci.yml | \
      dot_bash* | dot_profile | dot_zsh* | dot_local/bin/* | dot_local/share/oh-my-devenv/* | dot_config/oh-my-devenv/powershell/*)
      echo true
      exit 0
      ;;
  esac
done
echo false
