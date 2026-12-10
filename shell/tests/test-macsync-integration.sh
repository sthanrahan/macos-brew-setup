#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
CANDIDATE="$ROOT/shell/scripts/macsync.sh"
SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/macsync-integration.XXXXXX")
trap 'rm -rf "$SANDBOX"' EXIT

ORIGINAL_PATH="$PATH"
PASS=0

fail() {
  printf 'FAIL: %s\n' "$1"
  if [[ -f "${OUTPUT:-/nonexistent}" ]]; then
    cat "$OUTPUT"
  fi
  exit 1
}

pass() {
  printf 'PASS: %s\n' "$1"
  PASS=$((PASS + 1))
}

setup_case() {
  local name="$1"

  CASE="$SANDBOX/$name"
  mkdir -p "$CASE"

  export HOME="$CASE/home"
  export PATH="$CASE/bin:$ORIGINAL_PATH"
  export GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL=/dev/null

  unset ZDOTDIR

  mkdir -p "$HOME/.local/bin" "$CASE/bin"

  REPO="$HOME/.dotfiles"
  REMOTE="$CASE/remote.git"
  AUTHOR="$CASE/author"
  OUTPUT="$CASE/output.log"

  export TEST_STATE="$CASE/state"
  mkdir -p "$TEST_STATE"

  git init -q --bare --initial-branch=main "$REMOTE"
  git init -q -b main "$AUTHOR"

  git -C "$AUTHOR" config user.name "Macsync Integration"
  git -C "$AUTHOR" config user.email "test@example.invalid"
  git -C "$AUTHOR" config commit.gpgsign false

  mkdir -p "$AUTHOR/shell/scripts" "$AUTHOR/brew"

  for item in .zshenv .zprofile .zshrc; do
    printf '# previous %s\n' "$item" > "$AUTHOR/shell/$item"
  done

  for item in fixram.sh memory_diagnostic.sh cleanmac.sh macmaintain.sh; do
    printf '#!/bin/bash\n# previous %s\n' "$item" \
      > "$AUTHOR/shell/scripts/$item"
  done

  # Only machine identification is substituted in the test copy.
  # All deployment logic remains the actual candidate implementation.
  sed \
    's|MACHINE=$(/usr/sbin/scutil --get ComputerName)|MACHINE="PHL MBP 16 - M1X (2021)"|' \
    "$CANDIDATE" > "$AUTHOR/shell/scripts/macsync.sh"

  cat > "$AUTHOR/shell/scripts/run-with-activity.sh" <<'MOCK'
#!/bin/bash
shift
exec "$@"
MOCK

  touch "$AUTHOR/Brewfile"
  touch "$AUTHOR/brew/Brewfile.common"
  touch "$AUTHOR/brew/Brewfile.phl"
  touch "$AUTHOR/brew/Brewfile.shannon"
  touch "$AUTHOR/brew/retired-casks.txt"
  touch "$AUTHOR/brew/retired-mas.txt"

  git -C "$AUTHOR" add .
  git -C "$AUTHOR" commit -qm "Previous baseline"

  OLD=$(git -C "$AUTHOR" rev-parse HEAD)

  git -C "$AUTHOR" remote add origin "$REMOTE"
  git -C "$AUTHOR" push -q origin main

  git clone -q "$REMOTE" "$REPO"

  for item in .zshenv .zprofile .zshrc; do
    cp "$REPO/shell/$item" "$HOME/$item"
  done

  for item in fixram.sh memory_diagnostic.sh; do
    cp "$REPO/shell/scripts/$item" "$HOME/$item"
    chmod 755 "$HOME/$item"
  done

  for item in cleanmac macsync macmaintain; do
    cp "$REPO/shell/scripts/$item.sh" "$HOME/.local/bin/$item"
    chmod 755 "$HOME/.local/bin/$item"
  done

  cat > "$CASE/bin/brew" <<'MOCK'
#!/bin/bash
set -eu

printf '%s\n' "$*" >> "$TEST_STATE/brew.log"

case "${1:-} ${2:-}" in
  "bundle list")
    if [[ -f "$TEST_STATE/required-casks" ]]; then
      cat "$TEST_STATE/required-casks"
    fi
    ;;
  "list --cask")
    if [[ -f "$TEST_STATE/installed-casks" ]]; then
      cat "$TEST_STATE/installed-casks"
    fi
    ;;
  "bundle check")
    if [[ -f "$TEST_STATE/fail-check" ]]; then
      exit 9
    fi
    ;;
  "bundle install")
    if [[ -f "$TEST_STATE/fail-install" ]]; then
      exit 8
    fi
    if [[ -f "$TEST_STATE/fail-final" ]]; then
      touch "$TEST_STATE/fail-check"
    fi
    ;;
  "uninstall --cask")
    printf '%s\n' "$3" >> "$TEST_STATE/removals.log"
    ;;
  *)
    printf 'Unexpected brew invocation: %s\n' "$*" >&2
    exit 97
    ;;
esac
MOCK

  cat > "$CASE/bin/mas" <<'MOCK'
#!/bin/bash
case "${1:-}" in
  list) exit 0 ;;
  uninstall) exit 0 ;;
  *) exit 97 ;;
esac
MOCK

  chmod 755 "$CASE/bin/brew" "$CASE/bin/mas"

  TARGET="$OLD"
  PENDING="$REPO/.git/macsync-pending"
  LOCK="$REPO/.git/macsync-apply.lock"
}

publish_target() {
  printf '# reviewed target\n' >> \
    "$AUTHOR/shell/scripts/macmaintain.sh"

  printf '# reviewed shell update\n' >> \
    "$AUTHOR/shell/.zshrc"

  printf '# reviewed self-update\n' >> \
    "$AUTHOR/shell/scripts/macsync.sh"

  git -C "$AUTHOR" add .
  git -C "$AUTHOR" commit -qm "Reviewed target"
  git -C "$AUTHOR" push -q origin main

  TARGET=$(git -C "$AUTHOR" rev-parse HEAD)
}

run_apply() {
  local expected="$1"
  local rc

  set +e
  printf 'y\ny\ny\ny\ny\n' |
    /bin/bash "$HOME/.local/bin/macsync" apply \
      > "$OUTPUT" 2>&1

  rc=$?
  set -e

  if [[ "$expected" == success ]]; then
    [[ "$rc" == 0 ]] || fail "Expected successful deployment"
  else
    [[ "$rc" != 0 ]] || fail "Expected deployment rejection"
  fi
}

verify_target() {
  [[ "$(git -C "$REPO" rev-parse HEAD)" == "$TARGET" ]] ||
    fail "Incorrect repository target"

  for item in .zshenv .zprofile .zshrc; do
    cmp -s "$HOME/$item" "$REPO/shell/$item" ||
      fail "Shell file mismatch: $item"
  done

  for item in fixram.sh memory_diagnostic.sh; do
    cmp -s "$HOME/$item" "$REPO/shell/scripts/$item" ||
      fail "Diagnostic script mismatch: $item"

    [[ -x "$HOME/$item" ]] ||
      fail "Diagnostic script not executable: $item"
  done

  for item in cleanmac macsync macmaintain; do
    cmp -s \
      "$HOME/.local/bin/$item" \
      "$REPO/shell/scripts/$item.sh" ||
      fail "Installed command mismatch: $item"

    [[ -x "$HOME/.local/bin/$item" ]] ||
      fail "Command not executable: $item"
  done
}

verify_installations() {
  local item destination count

  for item in .zshenv .zprofile .zshrc fixram.sh memory_diagnostic.sh; do
    destination="$HOME/$item"
    count=$(grep -Fxc "INSTALLED: $destination" "$OUTPUT" || true)

    [[ "$count" == 1 ]] ||
      fail "Expected exactly one installation of $destination; found $count"
  done

  for item in cleanmac macsync macmaintain; do
    destination="$HOME/.local/bin/$item"
    count=$(grep -Fxc "INSTALLED: $destination" "$OUTPUT" || true)

    [[ "$count" == 1 ]] ||
      fail "Expected exactly one installation of $destination; found $count"
  done
}

verify_closed() {
  [[ ! -e "$PENDING" ]] || fail "Transaction not closed"
  [[ ! -e "$LOCK" ]] || fail "Lock not released"
}

setup_case aligned
run_apply success
verify_target
verify_installations
verify_closed
pass "Aligned repository applies successfully"

setup_case incoming
publish_target
run_apply success
verify_target
verify_installations
verify_closed

grep -q 'Resuming verified synchronisation transaction' "$OUTPUT" ||
  fail "Restart did not resume transaction"

pass "Incoming update and macsync self-update survive restart"

setup_case local-edit
publish_target

printf '# unrecorded local edit\n' >> "$HOME/.zshrc"

run_apply failure

[[ "$(git -C "$REPO" rev-parse HEAD)" == "$OLD" ]] ||
  fail "Repository advanced despite live edit"

[[ ! -e "$PENDING" ]] || fail "Unexpected transaction"

grep -q 'unrecorded local edit' "$HOME/.zshrc" ||
  fail "Local edit was overwritten"

verify_closed
pass "Unrecorded live edit blocks repository advancement"

setup_case interrupted
publish_target

touch "$TEST_STATE/fail-install"

run_apply failure

[[ -f "$PENDING" ]] || fail "Pending transaction lost"
[[ ! -e "$LOCK" ]] || fail "Lock retained after failure"

verify_target

rm "$TEST_STATE/fail-install"

run_apply success
verify_target
verify_installations
verify_closed

pass "Package failure retains transaction and permits recovery"

setup_case final-verification
publish_target

touch "$TEST_STATE/fail-final"

run_apply failure

[[ -f "$PENDING" ]] || fail "Transaction lost on verification failure"
[[ ! -e "$LOCK" ]] || fail "Lock retained"

rm "$TEST_STATE/fail-final" "$TEST_STATE/fail-check"

run_apply success
verify_target
verify_installations
verify_closed

pass "Failed final package check permits safe recovery"

setup_case remote-advanced
publish_target

touch "$TEST_STATE/fail-install"
run_apply failure

[[ -f "$PENDING" ]] || fail "Pending transaction missing"

printf '# newer unreviewed update\n' >> "$AUTHOR/shell/.zshrc"
git -C "$AUTHOR" add shell/.zshrc
git -C "$AUTHOR" commit -qm "Newer remote target"
git -C "$AUTHOR" push -q origin main

rm "$TEST_STATE/fail-install"

run_apply success
verify_target
verify_installations
verify_closed

if grep -q 'newer unreviewed update' "$HOME/.zshrc"; then
  fail "Unreviewed remote update was installed"
fi

pass "Pending deployment completes without adopting newer remote"

setup_case dirty
publish_target

printf '# uncommitted change\n' >> "$REPO/Brewfile"

run_apply failure

[[ "$(git -C "$REPO" rev-parse HEAD)" == "$OLD" ]] ||
  fail "Dirty repository advanced"

verify_closed
pass "Dirty repository blocks deployment"

setup_case concurrent
publish_target

mkdir "$LOCK"
printf '%s\n' "$$" > "$LOCK/pid"

run_apply failure

[[ -d "$LOCK" ]] || fail "Existing lock was removed"

[[ "$(git -C "$REPO" rev-parse HEAD)" == "$OLD" ]] ||
  fail "Concurrent deployment advanced repository"

pass "Existing deployment lock prevents interference"

setup_case symlink
publish_target

rm "$HOME/.zshrc"
ln -s "$REPO/shell/.zshrc" "$HOME/.zshrc"

run_apply failure

[[ -L "$HOME/.zshrc" ]] || fail "Symbolic link overwritten"

verify_closed
pass "Symbolic-link managed destination rejected"

setup_case retirement-conflict

printf 'conflict-test\n' > "$AUTHOR/brew/retired-casks.txt"
git -C "$AUTHOR" add brew/retired-casks.txt
git -C "$AUTHOR" commit -qm "Conflicting retirement policy"
git -C "$AUTHOR" push -q origin main

printf 'conflict-test\n' > "$TEST_STATE/required-casks"

run_apply failure

[[ ! -e "$TEST_STATE/removals.log" ]] ||
  fail "Conflicting required package removed"

pass "Required-package retirement conflict blocks removal"

printf '\nPASS: All %s deployment integration scenarios passed.\n' "$PASS"
