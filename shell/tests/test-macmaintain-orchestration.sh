#!/bin/bash
set -uo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SOURCE="$REPO/shell/scripts/macmaintain.sh"

MAIN_SOURCE=$(/usr/bin/awk '
  /^main[(][)] [{]$/ {
    found=1
    capture=1
  }
  capture { print }
  capture && /^}$/ {
    complete=1
    exit
  }
  END {
    if (!found || !complete) exit 1
  }
' "$SOURCE") || exit 1

[[ -n "$MAIN_SOURCE" ]] || exit 1

# Replace only the absolute machine-name command in the
# isolated test copy. Production code remains unchanged.
MAIN_SOURCE="${MAIN_SOURCE//\/usr\/sbin\/scutil/mock_scutil}"

eval "$MAIN_SOURCE" || exit 1

declare -F main >/dev/null || exit 1

TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mnt04-orchestration.XXXXXX") ||
  exit 1

trap 'rm -rf "$TEST_DIR"' EXIT

TRACE="$TEST_DIR/trace"
OUTPUT="$TEST_DIR/output"

mock_scutil() {
  if [[ "$SCENARIO" == unknown-machine ]]; then
    printf '%s\n' 'Unmanaged Mac'
  else
    printf '%s\n' 'PHL MBP 16 - M1X (2021)'
  fi
}

git() {
  case "$*" in
    *'branch --show-current')
      printf '%s\n' main
      ;;
    *'status --porcelain')
      if [[ "$SCENARIO" == dirty-repository ]]; then
        printf '%s\n' ' M example'
      fi
      ;;
    *'rev-list --left-right --count HEAD...origin/main')
      case "$SCENARIO" in
        ahead) printf '1\t0\n' ;;
        behind) printf '0\t1\n' ;;
        *) printf '0\t0\n' ;;
      esac
      ;;
    *)
      printf 'ERROR: Unexpected git invocation.\n' >&2
      return 99
      ;;
  esac
}

step() {
  local label="$1"

  printf '%s\n' "$label" >> "$TRACE"
  printf 'SIMULATED: %s\n' "$label"

  case "$label" in
    'Fetch GitHub')
      [[ "$SCENARIO" != fetch-failure ]] || return 2
      ;;
    'Verify managed files and packages')
      [[ "$SCENARIO" != alignment-preflight ]] || return 3
      ;;
    'Update Homebrew')
      [[ "$SCENARIO" != update-failure ]] || return 4
      ;;
    'Upgrade Homebrew packages')
      case "$SCENARIO" in
        recovered)
          RECOVERED_CASK_UPGRADE=1
          ;;
        manual)
          MANUAL_UPDATES=1
          MANUAL_REPORT='manual-test: 1.0 -> 2.0'
          ;;
        recovered-manual)
          RECOVERED_CASK_UPGRADE=1
          MANUAL_UPDATES=1
          MANUAL_REPORT='manual-test: 1.0 -> 2.0'
          ;;
        upgrade-failure|multiple-failures)
          return 8
          ;;
      esac
      ;;
    'Homebrew health')
      case "$SCENARIO" in
        doctor-failure|multiple-failures) return 5 ;;
      esac
      ;;
    'Memory and disk diagnostics')
      [[ "$SCENARIO" != diagnostics-failure ]] || return 6
      ;;
    'Safe cleanup')
      [[ "$SCENARIO" != cleanup-failure ]] || return 7
      ;;
    'Final alignment verification')
      [[ "$SCENARIO" != final-alignment-failure ]] || return 9
      ;;
    *)
      printf 'ERROR: Unexpected step: %s\n' "$label"
      return 99
      ;;
  esac

  return 0
}

run_test() {
  SCENARIO="$1"
  expected_rc="$2"
  expected_status="$3"
  expected_cleanup="$4"
  expected_final="$5"

  : > "$TRACE"

  printf '\n--- TEST: %s ---\n' "$SCENARIO"

  main > "$OUTPUT" 2>&1
  rc=$?

  cat "$OUTPUT"

  if [[ "$rc" != "$expected_rc" ]]; then
    printf 'FAIL: Expected exit %s, received %s\n' \
      "$expected_rc" "$rc"
    return 1
  fi

  if [[ -n "$expected_status" ]]; then
    grep -Fxq "Maintenance status: $expected_status" \
      "$OUTPUT" || return 1
  fi

  if [[ "$expected_cleanup" == yes ]]; then
    grep -Fxq 'Safe cleanup' "$TRACE" || return 1
  elif grep -Fxq 'Safe cleanup' "$TRACE"; then
    printf 'FAIL: Cleanup should not have run.\n'
    return 1
  fi

  if [[ "$expected_final" == yes ]]; then
    grep -Fxq 'Homebrew health' "$TRACE" || return 1
    grep -Fxq 'Memory and disk diagnostics' "$TRACE" || return 1
    grep -Fxq 'Final alignment verification' "$TRACE" || return 1
  else
    if grep -Fxq 'Upgrade Homebrew packages' "$TRACE"; then
      printf 'FAIL: Upgrade should not have run.\n'
      return 1
    fi

    if grep -Fxq 'Final alignment verification' "$TRACE"; then
      printf 'FAIL: Final verification should not have run.\n'
      return 1
    fi
  fi

  printf 'PASS: %s; exit=%s\n' "$SCENARIO" "$rc"
}

run_test normal 0 'COMPLETE' yes yes || exit 1
run_test recovered 0 'COMPLETE - RECOVERED' yes yes || exit 1
run_test manual 0 'COMPLETE WITH MANUAL ACTION' yes yes || exit 1
run_test recovered-manual 0 'COMPLETE WITH MANUAL ACTION' yes yes || exit 1

run_test upgrade-failure 8 'INCOMPLETE' no yes || exit 1
run_test doctor-failure 5 'INCOMPLETE' no yes || exit 1
run_test diagnostics-failure 6 'INCOMPLETE' no yes || exit 1
run_test cleanup-failure 7 'INCOMPLETE' yes yes || exit 1
run_test final-alignment-failure 9 'INCOMPLETE' yes yes || exit 1
run_test multiple-failures 8 'INCOMPLETE' no yes || exit 1

run_test unknown-machine 1 '' no no || exit 1
run_test dirty-repository 1 '' no no || exit 1
run_test ahead 1 '' no no || exit 1
run_test behind 1 '' no no || exit 1
run_test fetch-failure 2 '' no no || exit 1
run_test alignment-preflight 3 '' no no || exit 1
run_test update-failure 4 '' no no || exit 1

printf '\nPASS: All 17 orchestration scenarios passed.\n'
