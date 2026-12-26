# Security Policy

## Supported Versions

This repository is maintained on a best-effort basis by a single maintainer.
Security fixes land on `main` and ship in the next release tag, which advances
`stable`.

## Trust Model & Bootstrap Security

- **What runs**. `bootstrap/install.sh` and `bootstrap/install.ps1` install
  missing prerequisites through Homebrew, apt-get, pacman, or WinGet. On
  apt-based Linux, the Unix installer gets chezmoi from <https://get.chezmoi.io>.
  Bootstrap runs the upstream Homebrew installer when Homebrew is missing on
  macOS and the upstream mise installer when mise is missing on Linux.
  The installers clone the source when needed and run `chezmoi init --apply`
  on first install. Apply executes the ordered hooks under `.chezmoiscripts/`.
  The hooks install pinned runtimes via mise and install tools via uv. They
  also clone Oh My Zsh and its plugins on Unix, verify the pinned Maple Mono
  font archive by SHA-256 on Linux and Windows desktops, and run `go install`
  for pinned Go tools when the Go stack is enabled. Only when you explicitly
  enable `stacks.agents` (off by default in interactive init and in every
  preset in [`presets.tsv`](../bootstrap/manifests/presets.tsv)) does Hook 51
  run the official vendor installer scripts in
  [`agent-clis.txt`](../bootstrap/manifests/ecosystem/agent-clis.txt).
- **Inspect before applying**. Download the installer to a file and inspect it.
  Use `--dry-run` or `-DryRun` to preview bootstrap actions. To review managed
  file changes, run `chezmoi init --branch stable <url>` and then `chezmoi diff`
  before `chezmoi apply`. Review the [hook list](../docs/02-reference.md#bootstrap-hooks)
  for the installation steps that apply runs.
- **GitHub attestations**. The managed mise configuration disables
  `github_attestations` and `aqua.github_attestations` by default to avoid
  anonymous GitHub API rate-limit failures on shared egress IPs. The
  [mise reference](../docs/02-reference.md#mise) shows how to enable verification
  for one run or persistently in `config.local.toml`.
- **Local secrets**. Keep credentials, tokens, and private hosts in
  [local overlays](../docs/local-overlay-examples/README.md). Keep the public
  baseline free of these values.

## Reporting a Vulnerability

Please do not report suspected vulnerabilities in a public issue, pull request,
or discussion.

Use GitHub's private vulnerability reporting for this repository when available.
If private reporting is not available to you, contact the maintainer through the
public GitHub profile at <https://github.com/kangmingxuan> and ask for a private
security disclosure channel before sharing sensitive details.

Helpful reports include:

- affected operating system and version
- exact command sequence or configuration involved
- expected behavior and observed behavior
- impact assessment, including whether secrets, local files, or network access
  could be exposed

The maintainer will acknowledge actionable reports as availability permits and
will coordinate a fix or mitigation when the issue affects the shared public
baseline.
