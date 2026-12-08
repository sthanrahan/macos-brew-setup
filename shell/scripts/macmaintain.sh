#!/bin/bash
set -uo pipefail

REPO="$HOME/.dotfiles"
LOG=$(mktemp "${TMPDIR:-/tmp}/macmaintain.XXXXXX") || exit 1

step() {
  local label="$1" rc
  shift
  printf '\n=== %s ===\n' "$label"
  "$@"
  rc=$?
  printf '%s exit code: %s\n' "$label" "$rc"
  return "$rc"
}

upgrade_homebrew_packages() {
  local outdated names token metadata classification rc
  local -a automatic
  automatic=()
  MANUAL_UPDATES=0
  MANUAL_REPORT=""

  command -v jq >/dev/null || {
    printf 'ERROR: Required JSON processor jq is unavailable.\n'
    return 1
  }

  outdated=$(brew outdated --json=v2) || return $?

  names=$(printf '%s\n' "$outdated" | jq -r '
    if (.casks | type) != "array" or
       (.formulae | type) != "array" then
      error("Invalid outdated-package metadata")
    else
      .casks[] |
      if (.name | type) != "string" or
         (.pinned | type) != "boolean" then
        error("Invalid cask record")
      else
        select(.pinned == false) | .name
      end
    end
  ') || return $?

  while IFS= read -r token; do
    [[ -n "$token" ]] || continue

    [[ "$token" =~ ^[a-zA-Z0-9][a-zA-Z0-9@+._/-]*$ ]] || {
      printf 'ERROR: Invalid cask token: %s\n' "$token"
      return 1
    }

    metadata=$(brew info --json=v2 --cask "$token") || return $?

    classification=$(printf '%s\n' "$metadata" | jq -r '
      if (.casks | type) != "array" or
         (.casks | length) != 1 then
        error("Unexpected cask metadata")
      else
        .casks[0] |
        if (.artifacts | type) != "array" then
          error("Missing installer metadata")
        else
          if any(.artifacts[]?;
            any(.installer[]?;
              type == "object" and has("manual")
            )
          ) then
            "manual"
          else
            "automatic"
          end
        end
      end
    ') || return $?

    case "$classification" in
      manual)
        local description
        description=$(printf '%s\n' "$metadata" | jq -r '
          .casks[0] |
          "\(.token): \(.installed) -> \(.version)"
        ') || return $?

        MANUAL_UPDATES=$((MANUAL_UPDATES + 1))
        MANUAL_REPORT="${MANUAL_REPORT}${description}"$'\n'
        printf 'MANUAL UPDATE REQUIRED: %s\n' "$description"
        ;;
      automatic)
        automatic+=("$token")
        ;;
      *)
        printf 'ERROR: Unrecognised installer classification.\n'
        return 1
        ;;
    esac
  done <<< "$names"

  step 'Upgrade Homebrew formulae' brew upgrade --formula || return $?

  if [[ ${#automatic[@]} -gt 0 ]]; then
    step 'Upgrade automatic casks' \
      brew upgrade --cask "${automatic[@]}" || return $?
  else
    printf '\nNo automatic cask upgrades required.\n'
  fi

  return 0
}

main() {
  local machine ahead behind
  machine=$(/usr/sbin/scutil --get ComputerName) || return 1
  printf 'MAC MAINTENANCE — %s\n' "$machine"
  case "$machine" in
    'Shannon MBP 13 - M1 (2020)') export MAC_ENV_PROFILE=shannon ;;
    'PHL MBP 16 - M1X (2021)') export MAC_ENV_PROFILE=phl ;;
    *) printf 'STOP: Unrecognised machine.\n'; return 1 ;;
  esac
  [[ "$(git -C "$REPO" branch --show-current)" == main ]] || return 1
  [[ -z "$(git -C "$REPO" status --porcelain)" ]] || {
    printf 'STOP: Repository has local changes.\n'; return 1;
  }
  step 'Fetch GitHub' git -C "$REPO" fetch origin || return $?
  read -r ahead behind <<< "$(git -C "$REPO" rev-list --left-right --count HEAD...origin/main)"
  [[ "$ahead" == 0 ]] || {
    printf 'STOP: Review local commits before maintenance.\n'; return 1;
  }
  if [[ "$behind" != 0 ]]; then
    printf 'Incoming changes require the existing guarded sync workflow.\n'
    printf 'Run macsync apply, then run macmaintain again.\n'
    return 1
  fi
  step 'Verify managed files and packages' /bin/bash "$REPO/shell/scripts/macsync.sh" status || return $?
  step 'Update Homebrew' brew update || return $?
  export HOMEBREW_NO_AUTO_UPDATE=1
  step 'Upgrade Homebrew packages' upgrade_homebrew_packages || return $?
  step 'Homebrew health' brew doctor || return $?
  step 'Memory and disk diagnostics' "$HOME/fixram.sh" || return $?
  step 'Safe cleanup' "$HOME/.local/bin/cleanmac" || return $?
  step 'Final alignment verification' /bin/bash "$REPO/shell/scripts/macsync.sh" status || return $?
  if [[ "$MANUAL_UPDATES" -gt 0 ]]; then
    printf '\n=== MANUAL UPDATES OUTSTANDING ===\n'
    printf '%s' "$MANUAL_REPORT"
    printf 'Manual updates outstanding: %s\n' "$MANUAL_UPDATES"
    printf '\nMaintenance status: COMPLETE WITH MANUAL ACTION\n'
  else
    printf '\nMaintenance status: COMPLETE\n'
  fi
}

{
  main
  result=$?
  printf '\nMaintenance outcome exit code: %s\n' "$result"
  exit "$result"
} 2>&1 | tee "$LOG"
result=${PIPESTATUS[0]}
if /usr/bin/pbcopy < "$LOG"; then
  printf '\nResults copied to clipboard. Log: %s\n' "$LOG"
else
  printf '\nClipboard copy failed. Log: %s\n' "$LOG"
  [[ "$result" != 0 ]] || result=1
fi
exit "$result"
