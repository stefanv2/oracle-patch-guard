#!/usr/bin/env bash
# Test the BOOTSTRAP candidate with real visudo parsers, without installing anything.
set -euo pipefail
umask 077

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
WORK=$(mktemp -d /tmp/opg-bootstrap-sudoers-tests.XXXXXX)
trap 'rm -rf -- "$WORK"' EXIT

sed -n -e '/^log() {$/,/^}$/p' -e '/^cleanup() {$/,/^}$/p' \
  -e '/^install_privileged_active_home() {$/,/^}$/p' \
  "$ROOT/oem-tasks/opg_bootstrap_host.sh" >"$WORK/install.sh"
# shellcheck disable=SC1091
source "$WORK/install.sh"

run_case() (
  local parser=$1 fixture=$2
  local BASE="$fixture/release" SOURCE_STAGE="$fixture/staged" ACTIVE_HELPER="$fixture/helper"
  # Used by the extracted BOOTSTRAP function.
  # shellcheck disable=SC2034
  local ACTIVE_ROOT=$fixture ACTIVE_RELEASE=$BASE ACTIVE_SCANNER="$fixture/libexec/opg_active_home.py" \
    ACTIVE_SUDOERS="$fixture/etc/sudoers.d/oracle-patch-guard-active-home" VISUDO_BIN=check_sudoers
  check_sudoers() {
    if [[ $# == 1 && $1 == -c ]]; then
      "$parser" -cf "$fixture/etc/sudoers"
    else
      [[ $# == 2 && $1 == -cf && $2 == "$SOURCE_STAGE/combined-sudoers" ]] || return 1
      "$parser" "$@"
    fi
  }
  fail() { printf '%s\n' "$1" >&2; exit 30; }
  install_active_home_file() {
    # Reaching the first installation call proves the full candidate passed.
    [[ "$2" == "$ACTIVE_HELPER" ]] || exit 1
    : >"$fixture/validation-passed"
    exit 0
  }
  install_privileged_active_home
)

run_recovery_cases() (
  local fixture="$WORK/recovery" verdict
  mkdir -- "$fixture"
  local ACTIVE_SUDOERS="$fixture/sudoers" ACTIVE_POLICY="$fixture/policy.json" ACTIVE_POLICY_BACKUP=
  # Used by the extracted cleanup function. All its destinations are fixtures.
  # shellcheck disable=SC2034
  local ACTIVE_COMMITTED=false ACTIVE_NEW_SUDOERS=true ACTIVE_TEMP='' SOURCE_STAGE='' SUDOERS_TEMP='' CONFIG_TEMP=''

  printf 'new policy fragment\n' >"$ACTIVE_SUDOERS"
  cleanup
  [[ ! -e "$ACTIVE_SUDOERS" ]]
  printf 'PASS: failed fresh installation withdraws new sudoers fragment\n'

  # shellcheck disable=SC2034
  ACTIVE_NEW_SUDOERS=false
  ACTIVE_POLICY_BACKUP="$fixture/previous.json"
  printf 'existing policy fragment\n' >"$ACTIVE_SUDOERS"
  printf 'previous JSON policy\n' >"$ACTIVE_POLICY_BACKUP"
  printf 'candidate JSON policy\n' >"$ACTIVE_POLICY"
  cleanup
  grep -Fxq 'existing policy fragment' "$ACTIVE_SUDOERS"
  grep -Fxq 'previous JSON policy' "$ACTIVE_POLICY"
  [[ ! -e "$ACTIVE_POLICY_BACKUP" ]]
  printf 'PASS: failed update restores previous JSON policy and keeps existing sudoers\n'

  printf 'previous JSON policy\n' >"$ACTIVE_POLICY_BACKUP"
  printf 'candidate JSON policy\n' >"$ACTIVE_POLICY"
  mv() { return 1; }
  verdict=$(cleanup)
  [[ "$verdict" == "OPG_BOOTSTRAP|RECOVERY_REQUIRED|backup=$ACTIVE_POLICY_BACKUP" ]]
  grep -Fxq 'previous JSON policy' "$ACTIVE_POLICY_BACKUP"
  grep -Fxq 'candidate JSON policy' "$ACTIVE_POLICY"
  printf 'PASS: failed restore reports recovery and preserves the backup\n'
)

run_recovery_cases
printf 'BOOTSTRAP recovery results: 3 passed\n'

if (( $# == 0 )); then
  if [[ -x /usr/sbin/visudo ]]; then
    set -- /usr/sbin/visudo
  else
    printf 'SKIP: /usr/sbin/visudo ontbreekt voor BOOTSTRAP-parsercontroles\n'
  fi
fi
count=0
for parser in "$@"; do
  [[ "$parser" == /* && -x "$parser" ]]
  "$parser" -V
  fixture=$(mktemp -d "$WORK/parser.XXXXXX")
  mkdir -p "$fixture"/{release,staged,libexec,etc/sudoers.d}
  printf 'root ALL=(ALL) ALL\n#include %s\n' "$fixture/etc/site-policy" >"$fixture/etc/sudoers"
  printf '# Simulated existing site policy\n' >"$fixture/etc/site-policy"
  fragment="$fixture/staged/oracle-patch-guard-active-home.sudoers"
  cp -- "$ROOT/config/examples/oracle-patch-guard-active-home.sudoers" "$fragment"

  run_case "$parser" "$fixture"
  [[ -f "$fixture/validation-passed" ]]
  printf '#include %s\n#include %s\n' "$fixture/etc/sudoers" "$fragment" | \
    cmp - "$fixture/staged/combined-sudoers"
  printf 'PASS: combined sudoers candidate accepted before installation\n'

  rm -- "$fixture/validation-passed"
  printf 'Cmnd_Alias OPG_ACTIVE_HOME_INSPECTION = /bin/false\n' >"$fixture/etc/site-policy"
  rc=0
  run_case "$parser" "$fixture" >"$fixture/rejected.log" 2>&1 || rc=$?
  [[ "$rc" == 30 && ! -e "$fixture/validation-passed" ]]
  grep -Fxq 'volledige sudoers-candidate ongeldig' "$fixture/rejected.log"
  printf 'PASS: combined candidate rejects alias collision before installation\n'
  count=$((count + 2))
done
printf 'BOOTSTRAP sudoers results: %s passed\n' "$count"
