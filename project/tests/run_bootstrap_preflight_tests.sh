#!/usr/bin/env bash
# Test BOOTSTRAP source readability and stage parents without root.
set -euo pipefail
umask 077

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
WORK=$(mktemp -d /tmp/opg-bootstrap-sudoers-tests.XXXXXX)
trap 'rm -rf -- "$WORK"' EXIT

sed -n -e '/^validate_prepare_sources() {$/,/^}$/p' \
  -e '/^validate_stage_ancestors() {$/,/^}$/p' \
  "$ROOT/oem-tasks/opg_bootstrap_host.sh" >"$WORK/install.sh"
# shellcheck disable=SC1091
source "$WORK/install.sh"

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
