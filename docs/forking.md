# When to fork

Keep the upstream checkout if you only need machine or team settings.
Run `omd overlay list` to find supported slots. Start one file with
`omd overlay init <id>`. Use a [reviewed overlay pack](local-overlay-examples/README.md#import-an-overlay-pack)
to fill missing files on several machines. Keep credentials in a local
secret manager. Never commit them to a pack.

Fork to maintain a different shared baseline, such as a different package
inventory, managed shell defaults, or installation policy. You will own
updates, testing, release channels, and security fixes for that baseline.

## Set up the fork

1. Choose the checkout URL and release branches. For a single installation,
   pass `--repo` to [install.sh](../bootstrap/install.sh) or `-Repo` to
   [install.ps1](../bootstrap/install.ps1). To make the fork the default,
   change `repo=` in the Unix installer and `$repo` in the Windows installer.
   Keep both branch defaults in sync. Publish the selected branches before
   directing users to them. Existing installations follow their configured
   upstream. Check `omd where` and `git remote -v` in the source checkout.
2. Update HTTPS and SSH commands and CI badges in both root READMEs.
   Check [the reference](02-reference.md), the demo Dockerfile, and
   `docs/assets/demo/demo.tape.tmpl`. Regenerate demo assets that show
   the old checkout. Update the Unreleased and future comparison links in
   `CHANGELOG.md`. Preserve historical links and copyright notices.
3. Assign reviewers in `.github/CODEOWNERS`. Update maintainer contacts in
   `.github/SECURITY.md` and `.github/CODE_OF_CONDUCT.md`. Check private
   vulnerability reporting, Actions permissions, required checks, and
   branch protections in the fork.
4. Run the [local checks](../CONTRIBUTING.md#local-validation). Verify CI
   and the [release channels](02-reference.md#release-channels) in the fork.

## What the owner check covers

The [smoke suite](../bootstrap/tests/smoke/docs.sh) reads the owner
from the Unix installer's default HTTPS GitHub URL. It checks every literal
`github.com/<owner>/oh-my-devenv`, `github.com:<owner>/oh-my-devenv`, and
`raw.githubusercontent.com/<owner>/oh-my-devenv` reference in tracked text
files, including hidden files and badge links.
It compares owners without regard to case and reads working tree content.
Stage new files before running it.

The scan excludes `CHANGELOG.md` and Markdown under `docs/design/` to
preserve release history and links to past CI runs. Check those files
manually for new links. Review owner handles, contact URLs, generated media,
and dynamically constructed URLs separately. If you change the repository
name or host, update the check and its synthetic fork tests too.
