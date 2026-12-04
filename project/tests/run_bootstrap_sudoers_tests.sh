#!/usr/bin/env bash
# Test the BOOTSTRAP candidate with real visudo parsers, without installing anything.
set -euo pipefail
umask 077

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
WORK=$(mktemp -d /tmp/opg-bootstrap-sudoers-tests.XXXXXX)
trap 'rm -rf -- "$WORK"' EXIT

sed -n -e '/^log() {$/,/^}$/p' -e '/^cleanup() {$/,/^}$/p' \
  -e '/^install_privileged_active_home() {$/,/^}$/p' \
  -e '/^validate_prepare_sources() {$/,/^}$/p' \
  -e '/^validate_stage_ancestors() {$/,/^}$/p' \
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

run_prepare_source_cases() (
  # RUN_USER is used by the extracted BOOTSTRAP function.
  # shellcheck disable=SC2034
  local OPG_ROOT="$WORK/acceptance" RUN_USER=oracle verdict rejected=0
  local SRC_CONFIG="$OPG_ROOT/config/patchGD_guard.conf" SRC_KEY="$OPG_ROOT/config/approval_public.pem" \
    SRC_PROCEDURE="$OPG_ROOT/config/oracle_home_rebuild.md"
  mkdir -p "$OPG_ROOT/config"
  chmod 0750 "$OPG_ROOT/config"
  printf 'OPG_ROOT=/old\nAPPROVAL_ROOT=/approved/fixtures\nLOCAL_STAGE_ROOT=/u01/stage/oracle-patch-guard\nORACLE_HOME_RECOVERY_CHECK_COMMAND=/old/current/project/checks/check_oracle_home_recovery\nBACKUP_CHECK_COMMAND=/site/check_backup\n' >"$WORK/site.conf"
  bash "$ROOT/tools/opg_prepare_bootstrap_config.sh" "$OPG_ROOT" "$WORK/site.conf" >"$SRC_CONFIG"
  grep -Fxq "OPG_ROOT=$OPG_ROOT" "$SRC_CONFIG"
  grep -Fxq "ORACLE_HOME_RECOVERY_CHECK_COMMAND=$OPG_ROOT/current/project/checks/check_oracle_home_recovery" "$SRC_CONFIG"
  grep -Fxq 'BACKUP_CHECK_COMMAND=/site/check_backup' "$SRC_CONFIG"
  grep -Fxq 'APPROVAL_ROOT=/approved/fixtures' "$SRC_CONFIG"
  grep -Fxq 'LOCAL_STAGE_ROOT=/var/lib/oracle-patch-guard/stage' "$SRC_CONFIG"
  printf 'OPG_ROOT=/duplicate\n' >>"$WORK/site.conf"
  bash "$ROOT/tools/opg_prepare_bootstrap_config.sh" "$OPG_ROOT" "$WORK/site.conf" >/dev/null || rejected=$?
  [[ "$rejected" == 70 ]]
  printf 'PASS: deployment config uses the acceptance root and preserves site paths\n'

  touch "$SRC_KEY" "$SRC_PROCEDURE"
  chmod 0640 "$SRC_CONFIG" "$SRC_KEY" "$SRC_PROCEDURE"
  # Simulate root ownership and the Oracle user's access, without elevating the test.
  stat() { printf '0:%s\n' "$(command stat -c '%a' -- "${@: -1}")"; }
  runuser() {
    [[ "$1:$2:$3:$4" == '-u:oracle:--:/bin/test' ]] || return 99
    case "$5" in
      -x) [[ "$6" == "$OPG_ROOT/config" ]] ;;
      -r) [[ "$6" != "${unreadable:-}" ]] ;;
      -w) [[ "$6" == "${writable:-}" ]] ;;
      *) return 99 ;;
    esac
  }
  fail() { printf '%s\n' "$1"; exit 30; }
  validate_prepare_sources
  for verdict in unreadable writable; do
    rejected=0
    ( printf -v "$verdict" '%s' "$SRC_CONFIG"; validate_prepare_sources ) >"$WORK/$verdict.log" || rejected=$?
    [[ "$rejected" == 30 ]]
  done
  grep -Fq 'niet leesbaar voor oracle' "$WORK/unreadable.log"
  grep -Fq 'schrijfbaar voor oracle' "$WORK/writable.log"
  printf 'PASS: BOOTSTRAP accepts readable sources and rejects unreadable or writable sources\n'
)

run_prepare_source_cases
printf 'BOOTSTRAP config results: 2 passed\n'

run_stage_parent_cases() (
  # Used by the extracted BOOTSTRAP function.
  # shellcheck disable=SC2034
  local ACTIVE_ROOT="$WORK/stage-host"
  local rejected=0
  fail() { printf '%s\n' "$1"; exit 30; }
  stat() { printf '0:%s\n' "$(command stat -c '%a' -- "${@: -1}")"; }
  mkdir -p "$ACTIVE_ROOT/var/lib" "$ACTIVE_ROOT/u01"
  validate_stage_ancestors "$ACTIVE_ROOT/var/lib"
  chmod 0775 "$ACTIVE_ROOT/u01"
  ( validate_stage_ancestors "$ACTIVE_ROOT/u01" ) >"$WORK/stage-parent.log" || rejected=$?
  [[ "$rejected" == 30 ]]
  grep -Fq 'onveilige stage-parent owner/mode' "$WORK/stage-parent.log"
)
run_stage_parent_cases
printf 'BOOTSTRAP stage-parent results: 2 passed\n'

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
