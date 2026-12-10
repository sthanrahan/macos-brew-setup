#!/bin/bash
set -uo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
FUNCTION_SOURCE=$(/usr/bin/awk '
  /^upgrade_homebrew_packages[(][)] [{]$/ {
    found=1
    capture=1
  }
  capture { print }
  capture && /^}$/ {
    complete=1
    capture=0
    exit
  }
  END {
    if (!found || !complete) exit 1
  }
' "$REPO/shell/scripts/macmaintain.sh") || exit 1

[[ -n "$FUNCTION_SOURCE" ]] || exit 1
eval "$FUNCTION_SOURCE" || exit 1
declare -F upgrade_homebrew_packages >/dev/null || {
  printf 'ERROR: Canonical upgrade function was not loaded.\n'
  exit 1
}
printf 'PASS: Canonical upgrade function loaded.\n'

step() {
  shift
  "$@"
}

brew() {
  case "$1" in
    outdated)
      case "$SCENARIO" in
        empty)
          printf '%s\n' '{"formulae":[],"casks":[]}'
          ;;
        cask-recovered)
          if [[ -f "$TEST_STATE" ]]; then
            printf '%s\n' '{"formulae":[],"casks":[{"name":"manual-test","pinned":false}]}'
          else
            printf '%s\n' '{"formulae":[],"casks":[{"name":"manual-test","pinned":false},{"name":"auto-test","pinned":false}]}'
          fi
          ;;
        reconciliation-failure)
          if [[ -f "$TEST_STATE" ]]; then
            return 11
          fi
          printf '%s\n' '{"formulae":[],"casks":[{"name":"auto-test","pinned":false}]}'
          ;;
        reconciliation-malformed)
          if [[ -f "$TEST_STATE" ]]; then
            printf '%s\n' '{"unexpected":true}'
          else
            printf '%s\n' '{"formulae":[],"casks":[{"name":"auto-test","pinned":false}]}'
          fi
          ;;
        cask-missing)
          if [[ -f "$TEST_STATE" ]]; then
            printf '%s\n' '{"formulae":[],"casks":[]}'
          else
            printf '%s\n' '{"formulae":[],"casks":[{"name":"auto-test","pinned":false}]}'
          fi
          ;;
        malformed)
          printf '%s\n' '{"unexpected":true}'
          ;;
        *)
          printf '%s\n' '{
            "formulae":[],
            "casks":[
              {"name":"manual-test","pinned":false},
              {"name":"auto-test","pinned":false},
              {"name":"pinned-test","pinned":true}
            ]
          }'
          ;;
      esac
      ;;
    info)
      case "$4" in
        manual-test)
          printf '%s\n' '{
            "casks":[{
              "token":"manual-test",
              "installed":"1.0",
              "version":"2.0",
              "artifacts":[{"installer":[{"manual":"Installer.app"}]}]
            }]
          }'
          ;;
        auto-test)
          if [[ "$SCENARIO" == metadata-failure ]]; then
            return 9
          fi
          printf '%s\n' '{
            "casks":[{
              "token":"auto-test",
              "installed":"1.0",
              "version":"2.0",
              "artifacts":[{"app":["Example.app"]}]
            }]
          }'
          ;;
        *)
          printf 'Unexpected metadata request: %s\n' "$4"
          return 1
          ;;
      esac
      ;;
    list)
      [[ "$*" == "list --cask auto-test" ]] || return 1
      [[ "$SCENARIO" != cask-missing ]] || return 1
      printf '%s\n' auto-test
      ;;
    upgrade)
      printf 'SIMULATED: brew %s\n' "$*"
      case "$*" in
        'upgrade --formula')
          [[ "$SCENARIO" != formula-failure ]] || return 7
          ;;
        'upgrade --cask auto-test')
          case "$SCENARIO" in
            cask-failure|cask-recovered|reconciliation-failure|reconciliation-malformed|cask-missing)
              touch "$TEST_STATE"
              return 8
              ;;
          esac
          ;;
        *)
          printf 'ERROR: Unexpected upgrade arguments.\n'
          return 1
          ;;
      esac
      ;;
    *)
      return 1
      ;;
  esac
}

TEST_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mnt04-tests.XXXXXX") || exit 1
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_STATE="$TEST_DIR/upgrade-attempted"

run_test() {
  rm -f "$TEST_STATE"
  SCENARIO="$1"
  expected_rc="$2"
  expected_manual="$3"
  expected_recovery="${4:-0}"

  printf '\n--- TEST: %s ---\n' "$SCENARIO"
  upgrade_homebrew_packages
  rc=$?

  if [[ "$rc" != "$expected_rc" ||
        "$MANUAL_UPDATES" != "$expected_manual" ||
        "$RECOVERED_CASK_UPGRADE" != "$expected_recovery" ]]; then
    printf 'FAIL: rc=%s manual=%s\n' "$rc" "$MANUAL_UPDATES"
    return 1
  fi

  printf 'PASS: rc=%s manual=%s\n' "$rc" "$MANUAL_UPDATES"
}

run_test normal 0 1 || exit 1
run_test empty 0 0 || exit 1
run_test formula-failure 7 1 || exit 1
run_test cask-failure 8 1 || exit 1
run_test cask-recovered 0 1 1 || exit 1
run_test reconciliation-failure 8 0 || exit 1
run_test reconciliation-malformed 8 0 || exit 1
run_test cask-missing 8 0 || exit 1
run_test metadata-failure 9 1 || exit 1

SCENARIO=malformed
printf '\n--- TEST: malformed metadata ---\n'
upgrade_homebrew_packages
rc=$?
[[ "$rc" != 0 ]] || exit 1
printf 'PASS: Invalid metadata rejected.\n'
