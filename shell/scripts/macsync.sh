#!/bin/bash
set -euo pipefail

REPO="$HOME/.dotfiles"
ACTION="${1:-status}"
MACHINE=$(/usr/sbin/scutil --get ComputerName)

case "$MACHINE" in
  "Shannon MBP 13 - M1 (2020)") PROFILE=shannon ;;
  "PHL MBP 16 - M1X (2021)") PROFILE=phl ;;
  *) printf 'STOP: Unrecognised machine: %s\n' "$MACHINE"; exit 1 ;;
esac

case "$ACTION" in
  status|apply|verify-pending) ;;
  *) printf 'Usage: macsync status | macsync apply\n'; exit 1 ;;
esac

export MAC_ENV_PROFILE="$PROFILE"
export HOMEBREW_NO_AUTO_UPDATE=1

cd "$REPO"
[[ "$(git branch --show-current)" == main ]] || {
  printf 'STOP: Repository must be on main.\n'
  exit 1
}

git fetch origin
printf '\nMACSYNC — %s\nProfile: %s\n' "$MACHINE" "$PROFILE"
git --no-pager status --short --branch
git --no-pager log -1 --oneline

read -r AHEAD BEHIND <<< \
  "$(git rev-list --left-right --count HEAD...origin/main)"
printf 'Ahead: %s | Behind: %s\n' "$AHEAD" "$BEHIND"

MANAGED_FILES=(
  .zshenv .zprofile .zshrc
  fixram.sh memory_diagnostic.sh
  cleanmac.sh macsync.sh macmaintain.sh
)

STATE_DIR="$REPO/.git"
TRANSACTION="$STATE_DIR/macsync-pending"
PREVIOUS=""
TARGET=""
LOCK="$STATE_DIR/macsync-apply.lock"
LOCK_HELD=0

release_lock() {
  if [[ "$LOCK_HELD" == 1 ]]; then
    rm -f "$LOCK/pid"
    rmdir "$LOCK"
    LOCK_HELD=0
  fi
}

acquire_lock() {
  if ! mkdir -m 700 "$LOCK"; then
    printf 'STOP: Another deployment or stale lock exists.\n'
    printf 'Inspect lock: %s\n' "$LOCK"
    return 1
  fi

  LOCK_HELD=1
  trap 'release_lock' EXIT

  printf '%s\n' "$$" > "$LOCK/pid"
}


managed_paths() {
  local item="$1"
  case "$item" in
    .*) SOURCE="shell/$item"; LIVE="$HOME/$item" ;;
    cleanmac.sh|macsync.sh|macmaintain.sh)
      SOURCE="shell/scripts/$item"
      LIVE="$HOME/.local/bin/${item%.sh}"
      ;;
    *) SOURCE="shell/scripts/$item"; LIVE="$HOME/$item" ;;
  esac
}

repository_clean() {
  local state
  state=$(git status --porcelain) || return 1
  [[ -z "$state" ]]
}

valid_commit() {
  local commit="$1"
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
  [[ "$(git cat-file -t "$commit")" == commit ]]
}

matches_commit() {
  local commit="$1" source="$2" live="$3"
  git cat-file blob "${commit}:${source}" |
    cmp -s "$live" -
}

verify_live_files() {
  # Bash uses dynamic scoping for local variables.
  # Preserve the calling deployment loop's selected paths.
  local item SOURCE LIVE
  for item in "${MANAGED_FILES[@]}"; do
    managed_paths "$item"

    if [[ -L "$LIVE" ]]; then
      printf 'STOP: Managed path is a symbolic link: %s\n' "$LIVE"
      return 1
    fi

    if [[ -e "$LIVE" ]]; then
      [[ -f "$LIVE" ]] || {
        printf 'STOP: Managed path is not a regular file: %s\n' "$LIVE"
        return 1
      }

      if ! matches_commit "$PREVIOUS" "$SOURCE" "$LIVE" &&
         ! matches_commit "$TARGET" "$SOURCE" "$LIVE"; then
        printf 'STOP: Unrecorded live edits: %s\n' "$LIVE"
        return 1
      fi
    fi
  done
}

load_transaction() {
  local extra owner mode

  [[ -f "$TRANSACTION" && ! -L "$TRANSACTION" ]] || {
    printf 'STOP: Invalid synchronisation transaction file.\n'
    return 1
  }

  owner=$(stat -f '%u' "$TRANSACTION") || return 1
  mode=$(stat -f '%Lp' "$TRANSACTION") || return 1

  [[ "$owner" == "$(id -u)" && "$mode" == 600 ]] || {
    printf 'STOP: Transaction ownership or permissions are invalid.\n'
    return 1
  }

  IFS=' ' read -r PREVIOUS TARGET extra < "$TRANSACTION" ||
    return 1

  [[ -z "$extra" ]] || return 1
  [[ "$(wc -l < "$TRANSACTION" | tr -d ' ')" == 1 ]] ||
    return 1

  valid_commit "$PREVIOUS" || return 1
  valid_commit "$TARGET" || return 1

  git merge-base --is-ancestor "$PREVIOUS" "$TARGET" ||
    return 1

  local current
  current=$(git rev-parse HEAD) || return 1

  [[ "$current" == "$PREVIOUS" || "$current" == "$TARGET" ]] ||
    return 1

  local remote
  remote=$(git rev-parse origin/main) || return 1

  git merge-base --is-ancestor "$TARGET" "$remote" || {
    printf 'STOP: Pending target is no longer in remote history.\n'
    return 1
  }

  if [[ "$remote" != "$TARGET" ]]; then
    printf 'NOTICE: Remote has advanced beyond the pending target.\n'
    printf 'Only the previously authorised target will be deployed.\n'
  fi
}

record_transaction() {
  local staged
  staged=$(mktemp "$STATE_DIR/.macsync-pending.XXXXXX") ||
    return 1

  if ! chmod 600 "$staged" ||
     ! printf '%s %s\n' "$PREVIOUS" "$TARGET" > "$staged" ||
     ! ln "$staged" "$TRANSACTION"; then
    rm -f "$staged"
    printf 'STOP: Could not create deployment transaction.\n'
    return 1
  fi

  rm -f "$staged"
}

if [[ "$ACTION" == apply ]]; then
  acquire_lock || exit 1

  repository_clean || {
    printf 'STOP: Repository is dirty or its state cannot be verified.\n'
    exit 1
  }

  [[ "$AHEAD" == 0 ]] || {
    printf 'STOP: Review local commits before applying.\n'
    exit 1
  }

  if [[ -e "$TRANSACTION" || -L "$TRANSACTION" ]]; then
    load_transaction || {
      printf 'STOP: Pending deployment could not be validated.\n'
      exit 1
    }

    printf '\nResuming verified synchronisation transaction.\n'
    printf 'Previous: %s\nTarget:   %s\n' "$PREVIOUS" "$TARGET"

    verify_live_files || exit 1

    printf 'Resume this pending deployment? [y/N] '
    read -r ANSWER
    case "$ANSWER" in y|Y|yes|YES) ;; *) exit 1 ;; esac
  else
    PREVIOUS=$(git rev-parse HEAD)
    TARGET=$(git rev-parse origin/main)

    valid_commit "$PREVIOUS" || exit 1
    valid_commit "$TARGET" || exit 1
    git merge-base --is-ancestor "$PREVIOUS" "$TARGET" ||
      exit 1

    verify_live_files || exit 1

    if [[ "$PREVIOUS" != "$TARGET" ]]; then
      printf '\nIncoming repository changes:\n'
      git --no-pager diff --stat "$PREVIOUS" "$TARGET"

      printf 'Synchronise to this reviewed commit? [y/N] '
      read -r ANSWER
      case "$ANSWER" in y|Y|yes|YES) ;; *) exit 1 ;; esac
    fi

    record_transaction || exit 1
  fi

  # Revalidate after confirmation and before repository advancement.
  repository_clean || exit 1
  load_transaction || exit 1
  verify_live_files || exit 1

  if [[ "$(git rev-parse HEAD)" != "$TARGET" ]]; then
    git merge --ff-only "$TARGET"

    [[ "$(git rev-parse HEAD)" == "$TARGET" ]] || exit 1

    # Release before restarting. The pending transaction remains.
    release_lock
    exec /bin/bash "$REPO/shell/scripts/macsync.sh" apply
  fi

  [[ "$(git rev-parse HEAD)" == "$TARGET" ]] || exit 1
  repository_clean || exit 1
  verify_live_files || exit 1

elif [[ "$BEHIND" != 0 ]]; then
  printf '\nIncoming changes:\n'
  git --no-pager diff --stat HEAD..origin/main
  printf '\nChecks below use the current local baseline.\n'
  printf 'Run macsync apply to review and pull the incoming baseline.\n'
fi

if [[ "$ACTION" == status &&
      ( -e "$TRANSACTION" || -L "$TRANSACTION" ) ]]; then
  printf '\nNOTICE: A synchronisation transaction remains pending.\n'
  printf 'Run macsync apply to review and resume it.\n'
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/macsync.XXXXXX")
trap 'rm -rf "$WORK"; release_lock' EXIT

POLICY="$REPO/brew/retired-casks.txt"
[[ -f "$POLICY" ]] || {
  printf 'STOP: Retirement policy is missing.\n'
  exit 1
}

# Validate every policy entry before using it as an uninstall argument.
while IFS= read -r ENTRY || [[ -n "$ENTRY" ]]; do
  case "$ENTRY" in ''|\#*) continue ;; esac
  [[ "$ENTRY" =~ ^[a-z0-9][a-z0-9@+._-]*$ ]] || {
    printf 'STOP: Invalid retired cask: %s\n' "$ENTRY"
    exit 1
  }
  printf '%s\n' "$ENTRY"
done < "$POLICY" | sort -u > "$WORK/retired"

# Reject shared retirements that are required by either machine profile.
for CHECK_PROFILE in shannon phl; do
  MAC_ENV_PROFILE="$CHECK_PROFILE" brew bundle list --cask \
    --file="$REPO/Brewfile" > "$WORK/required-$CHECK_PROFILE"
  while IFS= read -r ENTRY; do
    if grep -Fxq "$ENTRY" "$WORK/required-$CHECK_PROFILE"; then
      printf 'STOP: %s is both retired and required by %s.\n' \
        "$ENTRY" "$CHECK_PROFILE"
      exit 1
    fi
  done < "$WORK/retired"
done

brew list --cask | sort -u > "$WORK/installed"
sort -u "$WORK/required-$PROFILE" > "$WORK/required"

printf '\n=== SHARED FILES ===\n'
DRIFT=0
for item in .zshenv .zprofile .zshrc fixram.sh memory_diagnostic.sh cleanmac.sh macsync.sh macmaintain.sh; do
  case "$item" in
    .*) SOURCE="shell/$item"; LIVE="$HOME/$item" ;;
    cleanmac.sh|macsync.sh|macmaintain.sh)
      SOURCE="shell/scripts/$item"
      LIVE="$HOME/.local/bin/${item%.sh}"
      ;;
    *) SOURCE="shell/scripts/$item"; LIVE="$HOME/$item" ;;
  esac
  if [[ -f "$LIVE" && ! -L "$LIVE" ]] &&
     cmp -s "$REPO/$SOURCE" "$LIVE" &&
     { [[ "$item" != *.sh ]] || [[ -x "$LIVE" ]]; }; then
    printf 'IDENTICAL: %s\n' "$LIVE"
  else
    printf 'INSTALL OR UPDATE: %s\n' "$LIVE"
    DRIFT=1
  fi
done

printf '\n=== REQUIRED PACKAGES ===\n'
if ! brew bundle check --no-upgrade --verbose --file="$REPO/Brewfile"; then
  DRIFT=1
fi

printf '\n=== RETIRED CASKS STILL INSTALLED ===\n'
comm -12 "$WORK/retired" "$WORK/installed" > "$WORK/removals"
if [[ -s "$WORK/removals" ]]; then
  cat "$WORK/removals"
  DRIFT=1
else
  printf 'None.\n'
fi

printf '\n=== EXTRA CASKS — PRESERVED FOR REVIEW ===\n'
comm -23 "$WORK/installed" "$WORK/required" |
  comm -23 - "$WORK/retired"


printf '\n=== RETIRED APP STORE APPS STILL INSTALLED ===\n'
: > "$WORK/retired-mas"
if [[ -f "$REPO/brew/retired-mas.txt" ]]; then
  while IFS= read -r ENTRY || [[ -n "$ENTRY" ]]; do
    case "$ENTRY" in ''|\#*) continue ;; esac
    [[ "$ENTRY" =~ ^[0-9]+$ ]] || {
      printf 'STOP: Invalid retired App Store ID: %s\n' "$ENTRY"
      exit 1
    }
    if grep -Eq "^[[:space:]]*mas .*id:[[:space:]]*$ENTRY([,[:space:]]|$)" \
      "$REPO/brew/Brewfile.common" \
      "$REPO/brew/Brewfile.shannon" \
      "$REPO/brew/Brewfile.phl"; then
      printf 'STOP: App Store ID %s is both required and retired.\n' "$ENTRY"
      exit 1
    fi
    printf '%s\n' "$ENTRY" >> "$WORK/retired-mas"
  done < "$REPO/brew/retired-mas.txt"
fi

mas list > "$WORK/mas-installed"
awk '{print $1}' "$WORK/mas-installed" |
  sort -u > "$WORK/mas-installed-ids"
sort -u "$WORK/retired-mas" > "$WORK/mas-retired-ids"
comm -12 "$WORK/mas-retired-ids" "$WORK/mas-installed-ids" \
  > "$WORK/mas-removals"

if [[ -s "$WORK/mas-removals" ]]; then
  while IFS= read -r ENTRY; do
    awk -v id="$ENTRY" '$1 == id' "$WORK/mas-installed"
  done < "$WORK/mas-removals"
  DRIFT=1
else
  printf 'None.\n'
fi

if [[ "$ACTION" == verify-pending ]]; then
  load_transaction || exit 1
  repository_clean || exit 1
  [[ "$(git rev-parse HEAD)" == "$TARGET" ]] || exit 1
  [[ "$DRIFT" == 0 ]] || exit 1

  for item in "${MANAGED_FILES[@]}"; do
    managed_paths "$item"
    [[ -f "$LIVE" && ! -L "$LIVE" ]] || exit 1
    matches_commit "$TARGET" "$SOURCE" "$LIVE" || exit 1

    case "$item" in
      *.sh) [[ -x "$LIVE" ]] || exit 1 ;;
    esac
  done

  printf 'PASS: Pending target and declared packages verified.\n'
  exit 0
fi

if [[ "$ACTION" == status ]]; then
  printf '\nCoverage: declared Brewfile packages and listed shared files.\n'
  printf 'Unmanaged apps, extra formulae and NVM are not reconciled.\n'
  [[ "$AHEAD" == 0 && "$BEHIND" == 0 && "$DRIFT" == 0 ]] &&
    repository_clean &&
    [[ ! -e "$TRANSACTION" && ! -L "$TRANSACTION" ]]
  exit $?
fi

printf '\nApply shared files, install missing requirements without upgrades,\n'
printf 'and uninstall only the retired casks and App Store apps listed above? [y/N] '
read -r ANSWER
case "$ANSWER" in y|Y|yes|YES) ;; *) exit 1 ;; esac

for item in .zshenv .zprofile .zshrc; do
  /bin/zsh -n "$REPO/shell/$item"
done
for item in fixram.sh memory_diagnostic.sh; do
  /bin/zsh -n "$REPO/shell/scripts/$item"
done
/bin/bash -n "$REPO/shell/scripts/cleanmac.sh"
/bin/bash -n "$REPO/shell/scripts/macsync.sh"
/bin/bash -n "$REPO/shell/scripts/macmaintain.sh"

# Recheck the authorised baseline immediately before deployment.
repository_clean || exit 1
[[ "$(git rev-parse HEAD)" == "$TARGET" ]] || exit 1
load_transaction || exit 1
verify_live_files || exit 1

BACKUP="$HOME/.zsh-backups/macsync-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$HOME/.zsh-backups" "$HOME/.local/bin"
mkdir -m 700 "$BACKUP"

printf '\n=== BACK UP ALL MANAGED FILES ===\n'

for item in "${MANAGED_FILES[@]}"; do
  managed_paths "$item"

  if [[ -f "$LIVE" ]]; then
    cp -p "$LIVE" "$BACKUP/$item"
    cmp -s "$LIVE" "$BACKUP/$item" || exit 1
    printf 'BACKED UP: %s\n' "$LIVE"
  fi
done

printf 'Backup: %s\n' "$BACKUP"

printf '\n=== INSTALL VERIFIED MANAGED FILES ===\n'

for item in "${MANAGED_FILES[@]}"; do
  managed_paths "$item"

  verify_live_files || exit 1

  staged=$(mktemp "$(dirname "$LIVE")/.macsync.XXXXXX")

  if ! cp -p "$REPO/$SOURCE" "$staged"; then
    rm -f "$staged"
    exit 1
  fi

  case "$item" in
    .zshenv|.zprofile|.zshrc)
      /bin/zsh -n "$staged" || {
        rm -f "$staged"
        exit 1
      }
      ;;
    fixram.sh|memory_diagnostic.sh)
      /bin/zsh -n "$staged" || {
        rm -f "$staged"
        exit 1
      }
      chmod 755 "$staged"
      ;;
    *)
      /bin/bash -n "$staged" || {
        rm -f "$staged"
        exit 1
      }
      chmod 755 "$staged"
      ;;
  esac

  if ! matches_commit "$TARGET" "$SOURCE" "$staged"; then
    rm -f "$staged"
    printf 'STOP: Staged file does not match target commit.\n'
    exit 1
  fi

  if [[ -L "$LIVE" ]]; then
    rm -f "$staged"
    printf 'STOP: Managed path changed to a symbolic link.\n'
    exit 1
  fi

  if [[ -e "$LIVE" ]]; then
    if ! matches_commit "$PREVIOUS" "$SOURCE" "$LIVE" &&
       ! matches_commit "$TARGET" "$SOURCE" "$LIVE"; then
      rm -f "$staged"
      printf 'STOP: Managed file changed during deployment.\n'
      exit 1
    fi
  fi

  mv -f "$staged" "$LIVE"
  cmp -s "$REPO/$SOURCE" "$LIVE" || exit 1

  printf 'INSTALLED: %s\n' "$LIVE"
done

/bin/bash "$REPO/shell/scripts/run-with-activity.sh" "Package installation" brew bundle install --no-upgrade --verbose --file="$REPO/Brewfile"

while IFS= read -r ENTRY; do
  brew uninstall --cask "$ENTRY"
done < "$WORK/removals"

while IFS= read -r ENTRY; do
  # A cask removal may already have removed the same app bundle.
  mas list > "$WORK/mas-current"
  if awk -v id="$ENTRY" '$1 == id {found=1} END {exit !found}' \
    "$WORK/mas-current"; then
    mas uninstall "$ENTRY"
  fi
done < "$WORK/mas-removals"

brew bundle check --no-upgrade --verbose --file="$REPO/Brewfile"

printf '\n=== VERIFY COMPLETED DEPLOYMENT ===\n'

repository_clean || exit 1
[[ "$(git rev-parse HEAD)" == "$TARGET" ]] || exit 1

for item in "${MANAGED_FILES[@]}"; do
  managed_paths "$item"
  matches_commit "$TARGET" "$SOURCE" "$LIVE" || exit 1
done

# Verify while the transaction remains intact.
if ! /bin/bash "$REPO/shell/scripts/macsync.sh" verify-pending; then
  printf 'STOP: Final verification failed. Transaction retained.\n'
  exit 1
fi

rm "$TRANSACTION"

if [[ "$(git rev-parse origin/main)" != "$TARGET" ]]; then
  printf 'NOTICE: Newer incoming changes remain for a separate review.\n'
fi

printf '\nBackup: %s\n' "$BACKUP"
printf 'Apply complete. Open a new login shell after shell-file changes.\n'
printf 'Synchronisation transaction closed successfully.\n'
