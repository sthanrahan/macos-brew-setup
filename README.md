# macos-brew-setup

Canonical repository: git@github.com:sthanrahan/macos-brew-setup.git
Canonical clone: ~/.dotfiles on both managed Macs. Branch: main.

## Alignment

The root Brewfile loads brew/Brewfile.common plus Brewfile.shannon or
Brewfile.phl according to ComputerName. Unknown machines require
MAC_ENV_PROFILE=shannon or MAC_ENV_PROFILE=phl explicitly.
Alignment and reproducibility are the goals; identical inventories are not.

Profiles preserve the reviewed top-level software and role differences.
Dependencies are otherwise resolved by Homebrew. Shannon uses NVM Node;
PHL uses Homebrew Node. The active FFmpeg declaration uses the verified Homebrew core source. Historical custom FFmpeg options remain in the legacy reference.

Aptos, Roboto and Roboto Flex belong to the shared font baseline.
Plain Envy Code R and JetBrains Mono Nerd Font remain PHL-specific.
App Store IDs are retained as reported. The two Shannon Pages IDs remain
distinct pending a specific review.

## Verify and restore

Check installed state:
    brew bundle check --no-upgrade --verbose --file="$HOME/.dotfiles/Brewfile"

For an authorised restoration:
    brew bundle install --no-upgrade --file="$HOME/.dotfiles/Brewfile"

On a replacement personal Mac:
    MAC_ENV_PROFILE=shannon brew bundle install --no-upgrade --file="$HOME/.dotfiles/Brewfile"

No-upgrade avoids blanket upgrades; installations can still update required
dependencies. Profiles record intent, not pinned versions. Fresh-machine
restoration and all third-party tap discovery have not been tested.

## npm and shell

npm-global.txt records the shared npm tool outside Homebrew Bundle.
After the appropriate Node environment is active:
    npm install --global @pnp/cli-microsoft365

This avoids introducing Homebrew Node through Bundle on Shannon.
npm package versions may remain different.

Shared shell files remain under shell/. Preserve shellsync safeguards.
Use shellsync status, pull and push for shell work.
For Brewfile-only updates, use git pull --ff-only.

## Maintenance and retained references

Do not use bundle cleanup to enforce parity or overwrite profiles with
brew bundle dump --force.

brew/Brewfile.legacy-20261001 retains the previous Brewfile.
Code2002 is retired. Ark Pixel 16px and ChatGPT Atlas were absent from both
reported cask inventories and are excluded from active profiles.
Historical explicit dependency entries remain available in the legacy file.

The 12 named shared fonts refreshed successfully on both Macs on
1 October 2026. Persistent greedy latest-to-latest reports remain a
verification limitation; do not repeat successful refreshes solely for this.

Shannon's stale duplicate clone is archived intact under ~/Projects/Archive/.
See docs/Current-State-20261001.md for its location.
~/.dotfiles is the sole canonical working clone.
Private SSH keys never belong in this repository.

## Shannon FFmpeg workflow

Standard Homebrew ffmpeg remains the default.
Shannon retains ffmpeg@7 for subtitle burn-in and text rendering.
Invoke /opt/homebrew/opt/ffmpeg@7/bin/ffmpeg directly when needed;
no global unlinking or relinking is required.

## Telegram policy

Retain telegram-downloader and telegram-send on both Macs.
Telegram GUI applications are excluded from active profiles.

## Portable maintenance command

Run macmaintain on either managed Mac. It verifies alignment, updates and
upgrades Homebrew packages, runs brew doctor, invokes the current user's
fixram.sh and runs cleanmac. Preflight failures stop maintenance.
After a failed automatic cask upgrade, package state is reconciled against
the targeted casks. Recovery requires successful verification that those
casks are installed and no longer outdated. Unresolved package failures
remain non-zero while independent diagnostics and final alignment checks
continue. Cleanup is deferred when an earlier stage fails. Manual installer
updates are reported separately. Output, errors and exit codes are copied
to the macOS clipboard. Logs remain in a temporary file.

The command is stored in shell/scripts/macmaintain.sh and deployed to
~/.local/bin/macmaintain. macsync checks and deploys it alongside its other
managed commands. Incoming repository changes require macsync apply first,
preserving the existing review and backup safeguards.

Maintenance does not create commits for package-version changes. Changes
to the managed scripts themselves are committed and pushed deliberately.


## Guarded synchronisation transactions

Use `macsync apply` for shared environment deployment. It verifies managed
files against the current and reviewed incoming commits before advancing
the repository. A private transaction record under `.git/macsync-pending`
preserves those exact commits across a restart or interrupted deployment.

A pending deployment may be resumed only after repository and live-file
validation. If the remote advances, the previously authorised target may
be completed, provided it remains in remote history. Newer changes require
a separate review. Unexpected repository state, invalid transactions and
unrecorded live edits stop deployment.

An exclusive apply lock prevents simultaneous deployments. An interrupted
process may leave a stale lock; inspect the recorded PID and process state
before removing it. Never remove an active deployment lock.

All eight managed files are backed up before installation. Files are
staged, syntax-checked and compared against the authorised target before
individual atomic replacement. The deployment does not delegate to
`shellsync pull` or perform a second repository pull.

Package installation remains no-upgrade. Existing retirement policies
remain authoritative. A successful final verification closes the
transaction. Retain transaction records and backups when investigating
an interrupted or unsuccessful deployment.

The standalone shellsync command remains available for deliberate shell
configuration work. Do not use it to bypass a pending macsync transaction.

## GitHub Copilot retirement

github-copilot-app is deliberately retired on both managed Macs.
It is excluded from active Brewfiles and listed in retired-casks.txt.
Microsoft 365 Copilot is a separate application and remains unchanged.

## Shared Spotify application

Spotify is deliberately retained on both managed Macs.
Brewfile.common declares cask "spotify"; it is not retired.
spotify_player is a separate CLI tool.
