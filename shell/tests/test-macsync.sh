#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SOURCE_SCRIPT="$ROOT/shell/scripts/macsync.sh"

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/macsync-tests.XXXXXX")
trap 'rm -rf "$SANDBOX"' EXIT

export HOME="$SANDBOX/home"
mkdir -p "$HOME/.local/bin"

REPO="$HOME/.dotfiles"
mkdir -p "$REPO"
cd "$REPO"

git init -q -b main
git config user.name "Macsync Regression"
git config user.email "regression@example.invalid"
git config commit.gpgsign false

mkdir -p shell/scripts

for item in .zshenv .zprofile .zshrc; do
  printf '# previous %s\n' "$item" > "shell/$item"
done

for item in fixram.sh memory_diagnostic.sh cleanmac.sh macsync.sh macmaintain.sh; do
  printf '# previous %s\n' "$item" > "shell/scripts/$item"
done

git add shell
git commit -qm "Previous baseline"
OLD=$(git rev-parse HEAD)

printf '# target macmaintain\n' > shell/scripts/macmaintain.sh
printf '# target macsync\n' > shell/scripts/macsync.sh

git add shell
git commit -qm "Reviewed target"
NEW=$(git rev-parse HEAD)

git update-ref refs/remotes/origin/main "$NEW"

# Extract the actual production helper functions.
awk '
  /^MANAGED_FILES=\(/ {capture=1}
  capture && /^if \[\[ "\$ACTION" == apply \]\]; then/ {exit}
  capture {print}
' "$SOURCE_SCRIPT" > "$SANDBOX/helpers.sh"

[[ -s "$SANDBOX/helpers.sh" ]]

source "$SANDBOX/helpers.sh"

PREVIOUS="$OLD"
TARGET="$NEW"

PASS=0

pass() {
  printf 'PASS: %s\n' "$1"
  PASS=$((PASS + 1))
}

fail() {
  printf 'FAIL: %s\n' "$1"
  exit 1
}

restore_files() {
  local item
  for item in "${MANAGED_FILES[@]}"; do
    managed_paths "$item"
    rm -f "$LIVE"
    git cat-file blob "${OLD}:${SOURCE}" > "$LIVE"
  done
}

restore_files

verify_live_files || fail "previous baseline"
pass "Previous committed files accepted"

managed_paths macmaintain.sh
git cat-file blob "${NEW}:${SOURCE}" > "$LIVE"

verify_live_files || fail "mixed baseline"
pass "Partially deployed previous and target files accepted"

managed_paths macsync.sh
git cat-file blob "${NEW}:${SOURCE}" > "$LIVE"

verify_live_files || fail "self-update"
pass "Incoming macsync version accepted"

printf '# unrecorded edit\n' >> "$LIVE"

if verify_live_files; then
  fail "unrecorded edit accepted"
fi
pass "Genuine unrecorded live edit rejected"

restore_files

managed_paths .zshrc
rm "$LIVE"
ln -s "$REPO/$SOURCE" "$LIVE"

if verify_live_files; then
  fail "symbolic link accepted"
fi
pass "Symbolic-link destination rejected"

restore_files

managed_paths .zprofile
rm "$LIVE"

verify_live_files || fail "missing managed file"
pass "Missing managed file accepted for restoration"

restore_files

record_transaction || fail "transaction creation"
[[ -f "$TRANSACTION" ]] || fail "transaction missing"
[[ "$(stat -f '%Lp' "$TRANSACTION")" == 600 ]] ||
  fail "transaction permissions"

pass "Private persistent transaction created"

PREVIOUS=""
TARGET=""

load_transaction || fail "transaction reload"
[[ "$PREVIOUS" == "$OLD" && "$TARGET" == "$NEW" ]] ||
  fail "incorrect transaction contents"

pass "Exact previous and target commits recovered"

git reset --hard -q "$OLD"

load_transaction || fail "pre-merge recovery"
pass "Transaction accepted before fast-forward"

git merge --ff-only "$NEW" >/dev/null

load_transaction || fail "post-merge recovery"
pass "Transaction accepted after fast-forward"

printf 'invalid transaction\n' > "$TRANSACTION"

if load_transaction; then
  fail "invalid transaction accepted"
fi
pass "Malformed transaction rejected"

printf '%s %s\n' "$OLD" "$NEW" > "$TRANSACTION"
chmod 644 "$TRANSACTION"

if load_transaction; then
  fail "insecure transaction accepted"
fi
pass "Insecure transaction permissions rejected"

chmod 600 "$TRANSACTION"

printf '%s %s\nextra\n' "$OLD" "$NEW" > "$TRANSACTION"

if load_transaction; then
  fail "multiline transaction accepted"
fi
pass "Unexpected transaction contents rejected"

printf '%s %s\n' "$OLD" "$NEW" > "$TRANSACTION"

printf '# newer remote version\n' >> shell/.zshrc
git add shell/.zshrc
git commit -qm "Newer remote version"
NEWER=$(git rev-parse HEAD)

git update-ref refs/remotes/origin/main "$NEWER"
git reset --hard -q "$NEW"

load_transaction || fail "advanced remote recovery"
[[ "$TARGET" == "$NEW" ]] || fail "target silently advanced"

pass "Remote advancement preserves reviewed target"

git update-ref refs/remotes/origin/main "$OLD"

if load_transaction; then
  fail "withdrawn target accepted"
fi
pass "Target removed from remote history rejected"

git update-ref refs/remotes/origin/main "$NEW"

repository_clean || fail "clean repository"
pass "Clean repository accepted"

printf '# dirty repository\n' >> shell/.zshrc

if repository_clean; then
  fail "dirty repository accepted"
fi
pass "Dirty repository rejected"

git reset --hard -q "$NEW"

acquire_lock || fail "initial lock"
trap 'release_lock; rm -rf "$SANDBOX"' EXIT
[[ -d "$LOCK" ]] || fail "lock missing"

if (acquire_lock); then
  fail "concurrent lock accepted"
fi
pass "Concurrent deployment lock rejected"

release_lock
[[ ! -e "$LOCK" ]] || fail "lock not removed"

pass "Deployment lock released"

trap 'rm -rf "$SANDBOX"' EXIT

printf '\nPASS: All %s macsync helper scenarios passed.\n' "$PASS"
