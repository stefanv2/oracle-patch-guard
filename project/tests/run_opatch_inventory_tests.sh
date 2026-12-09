#!/usr/bin/env bash
# Exercise native OPatch inventory gates with captured fixtures.
set -euo pipefail
umask 077
if (( EUID == 0 )); then
  printf 'Run this fixture as an unprivileged user to test unreadable output.\n' >&2
  exit 1
fi

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/opg-inventory-tests.XXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
# shellcheck source=../lib/opg_core.sh
source "$ROOT/lib/opg_core.sh"
# shellcheck source=/dev/null
source <(sed -n -e '/^inventory_contains_patch() {$/,/^}$/p' \
  -e '/^verify_opatch_inventory() {$/,/^}$/p' \
  -e '/^opatch_version_at() {$/,/^}$/p' -e '/^opatch_upgrade_metadata_value() {$/,/^}$/p' \
  -e '/^validate_active_opatch_after_upgrade() {$/,/^}$/p' \
  -e '/^verify_oem_refresh_patch_status() {$/,/^}$/p' \
  -e '/^preapply_add() {$/,/^}$/p' -e '/^perform_preapply_recheck() {$/,/^}$/p' "$ROOT/patchGD_guard.sh")

RUN_DIR=$WORK/run TARGET_ORACLE_HOME=$WORK/home RUN_ID=INVENTORY
OPATCH_VERSION=12.2.0.1.52 DB_PATCH=39472050 OJVM_PATCH=39222882
EXEC_USER=$(id -un) ORAINST_LOC=$WORK/oraInst.loc LOCK_FILE=$WORK/lock
# Read by perform_preapply_recheck, loaded above.
# shellcheck disable=SC2034
MONTH=OKT2026 PATCH_ROOT=$WORK/media LOCAL_MEDIA_MODE=disabled
# shellcheck disable=SC2034
MIN_HOME_FREE_MB=0 MIN_INVENTORY_FREE_MB=0 MIN_STAGE_FREE_MB=0 MIN_TMP_FREE_MB=0
# shellcheck disable=SC2034
BACKUP_CHECK_COMMAND='' ORACLE_HOME_RECOVERY_CHECK_COMMAND='' DATAGUARD_CHECK_COMMAND='' MAINTENANCE_WINDOW_CHECK_COMMAND=''
mkdir -p "$RUN_DIR" "$TARGET_ORACLE_HOME/OPatch" "$WORK/inventory"
printf 'inventory_loc=%s\n' "$WORK/inventory" >"$ORAINST_LOC"
touch "$TARGET_ORACLE_HOME/OPatch/opatch"
chmod 0700 "$TARGET_ORACLE_HOME/OPatch/opatch"
printf 'old_uid=%s\nold_gid=%s\n' "$(id -u)" "$(id -g)" >"$RUN_DIR/opatch_upgrade_metadata.txt"

opg_run_capture() {
  local complete=clean
  case "$1" in
    preapply_lsinventory|opatch_upgrade_inventory|resume_oem_inventory)
      [[ "$#" == 5 && "$3" == "$TARGET_ORACLE_HOME/OPatch/opatch" && "$4:$5" == lsinventory:-detail ]] || return 99
      if [[ "$1" == resume_oem_inventory ]]; then complete=oem_clean; fi
      case "$fixture" in
        missing) rm -f -- "$2" ;;
        empty) : >"$2" ;;
        unreadable) cp -- "$WORK/$complete" "$2"; chmod 000 "$2" ;;
        exit_nonzero) cp -- "$WORK/$complete" "$2"; return 73 ;;
        *) cp -- "$WORK/$fixture" "$2" ;;
      esac ;;
    preapply_oracle_version) printf 'Oracle Database 19.0.0.0.0\n' >"$2" ;;
    opatch_version|opatch_active_version_after_upgrade) printf 'OPatch Version: %s\n' "$OPATCH_VERSION" >"$2" ;;
    conflict_db_ru|conflict_ojvm) printf 'Prereq passed.\n' >"$2" ;;
    *) return 99 ;;
  esac
}
verify_environment_unchanged() { :; }
approval_public_key_sha256() { printf 'fixture-hash\n'; }
opg_get_json_string() { printf 'fixture-hash\n'; }
opg_get_json_boolean() { printf 'false\n'; }
opg_sha256() { printf 'fixture-hash\n'; }
check_binary_readiness_tools() { :; }
report_home_clients() { :; }
recheck_host_platform() { :; }
compare_opatch_versions() { [[ "$1" == "$2" ]] && printf '0\n'; }
validate_opatch_media() { :; }
preapply_check_space() { :; }
run_optional_check() { :; }
check_datapump_evidence() { :; }
check_ojvm_perl() { :; }
write_preapply_report() { :; }
opg_manifest_sids() { printf 'DB1\n'; }
opg_read_original_state() { [[ "$1:$2" == DB1:running ]] && printf 'true\n'; }
opg_completion_marker_valid() { :; }
validate_datapatch_sqlpatch_output() { printf '%s\n' "$1" >"$WORK/resume_sql_checked"; }
verify_database_state_unchanged() { [[ "$1:$2" == "$RUN_DIR/resume_oem_inventory.log:resume_oem" ]]; }

printf 'Oracle Home       : %s\nInstalled Top-level Products (1):\nOracle Database 19c\n' "$TARGET_ORACLE_HOME" >"$WORK/header"
{
  cat "$WORK/header"
  printf '\nThere are no Interim patches installed in this Oracle Home.\n\nOPatch succeeded.\n'
} >"$WORK/clean"
sed '$d' "$WORK/clean" >"$WORK/clean_body"
{
  cat "$WORK/header"
  printf '\nInterim patches (1) :\nPatch 12345678 : applied on a fixture date\n  Files Touched:\n'
  for file in srdc_db_ORA-20.sql srdc_db_undo_ora-30036.sql srdc_db_undo_ora-1628.sql ORA-04031.sql; do
    printf '    %s --> ORACLE_HOME/suptools/tfa/release/tfa_home/resources/sql/%s\n' "$file" "$file"
  done
} >"$WORK/tfa_body"
{ cat "$WORK/tfa_body"; printf '\nOPatch succeeded.\n'; } >"$WORK/tfa"
{ cat "$WORK/clean_body"; printf '  ORA-00600: internal error code\n\nOPatch succeeded.\n'; } >"$WORK/ora"
{ cat "$WORK/clean_body"; printf 'SP2-0310: unable to open file\n\nOPatch succeeded.\n'; } >"$WORK/sp2"
{ cat "$WORK/clean_body"; printf 'OPatch failed with error code 73\n\nOPatch succeeded.\n'; } >"$WORK/opatch_failure"
{ cat "$WORK/clean_body"; printf 'LsInventorySession failed. See inventory log.\n\nOPatch succeeded.\n'; } >"$WORK/conflicting"
{ cat "$WORK/clean_body"; printf 'Error from the inventory session: ORA-00600: internal error\n\nOPatch succeeded.\n'; } >"$WORK/embedded_error"
{ cat "$WORK/clean"; printf 'OPatch failed with error code 73\n'; } >"$WORK/error_after_success"
{ cat "$WORK/clean_body"; printf 'OPatch succee'; } >"$WORK/truncated"
printf 'OPatch succeeded.\n' >"$WORK/footer_only"
{ cat "$WORK/header"; printf '\nInterim patches (2) :\nPatch 12345678 : applied on a fixture date\n\nOPatch succeeded.\n'; } >"$WORK/missing_patch_row"
{ cat "$WORK/header"; printf '\nInterim patches (1) :\nPatch %s : applied on a fixture date\n\nOPatch succeeded.\n' "$DB_PATCH"; } >"$WORK/installed"
sed 's/^Patch /PATCH /' "$WORK/installed" >"$WORK/unrecognized_patch_row"
{
  cat "$WORK/header"
  printf '\nInterim patches (2) :\n'
  printf 'Patch %s : applied on a fixture date\n' "$DB_PATCH" "$OJVM_PATCH"
} >"$WORK/oem_body"
{ cat "$WORK/oem_body"; printf '\nOPatch succeeded.\n'; } >"$WORK/oem_clean"
{ cat "$WORK/oem_body"; sed -n '/^  Files Touched:/,$p' "$WORK/tfa_body"; printf '\nOPatch succeeded.\n'; } >"$WORK/oem_tfa"
{ cat "$WORK/oem_body"; printf '\nOPatch failed with error code 73\n\nOPatch succeeded.\n'; } >"$WORK/oem_failure"
{ cat "$WORK/oem_body"; printf '\nOPatch succee'; } >"$WORK/oem_truncated"
sed -e 's/Interim patches (2)/Interim patches (1)/' -e "/^Patch $OJVM_PATCH /d" "$WORK/oem_clean" >"$WORK/oem_missing_ojvm"
sed -e 's/Interim patches (2)/Interim patches (1)/' -e "/^Patch $DB_PATCH /d" "$WORK/oem_clean" >"$WORK/oem_missing_ru"

passed=0 failed=0
for fixture in tfa clean ora sp2 opatch_failure exit_nonzero empty missing unreadable truncated footer_only missing_patch_row conflicting embedded_error error_after_success installed unrecognized_patch_row; do
  expected=20 finding=INVENTORY_RECHECK_FAILED
  case "$fixture" in
    tfa|clean) expected=0; finding= ;;
    installed) finding=TARGET_PATCH_ALREADY_INSTALLED ;;
  esac
  # Only synthetic evidence is replaced between scenarios.
  rm -f -- "$RUN_DIR/preapply_inventory.txt"
  rc=0; perform_preapply_recheck >"$WORK/preapply.log" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]] &&
     { [[ -z "$finding" ]] || grep -Fq "BLOCKED|$finding|" "$RUN_DIR/preapply_findings.psv"; }; then
    printf 'ok - %s (PREAPPLY=%s)\n' "$fixture" "$rc"
    passed=$((passed + 1))
  else
    printf 'not ok - %s (PREAPPLY=%s expected=%s)\n' "$fixture" "$rc" "$expected"
    cat "$RUN_DIR/preapply_findings.psv" "$WORK/preapply.log"
    failed=$((failed + 1))
  fi
done

for fixture in tfa clean opatch_failure conflicting truncated exit_nonzero missing unreadable; do
  expected=1
  case "$fixture" in tfa|clean) expected=0 ;; esac
  rm -f -- "$RUN_DIR/opatch_upgrade_inventory.txt"
  rc=0; validate_active_opatch_after_upgrade >"$WORK/upgrade.log" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]]; then
    printf 'ok - OPATCH_UPGRADE %s (rc=%s)\n' "$fixture" "$rc"
    passed=$((passed + 1))
  else
    printf 'not ok - OPATCH_UPGRADE %s (rc=%s expected=%s)\n' "$fixture" "$rc" "$expected"
    cat "$WORK/upgrade.log"
    failed=$((failed + 1))
  fi
done

for fixture in oem_tfa oem_clean oem_failure oem_truncated oem_missing_ru oem_missing_ojvm exit_nonzero missing unreadable; do
  expected=1
  case "$fixture" in oem_tfa|oem_clean) expected=0 ;; esac
  rm -f -- "$RUN_DIR/resume_oem_inventory.log" "$WORK/resume_sql_checked"
  rc=0; verify_oem_refresh_patch_status >"$WORK/oem-resume.log" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]] &&
     { if (( expected == 0 )); then
         grep -Fxq 'DB1' "$WORK/resume_sql_checked"
       else
         [[ ! -e "$WORK/resume_sql_checked" ]] && grep -Fq 'OEM_REFRESH_RESUME_BLOCKED|check=binary_inventory' "$WORK/oem-resume.log"
       fi; }; then
    printf 'ok - OEM_REFRESH_RESUME %s (rc=%s)\n' "$fixture" "$rc"
    passed=$((passed + 1))
  else
    printf 'not ok - OEM_REFRESH_RESUME %s (rc=%s expected=%s)\n' "$fixture" "$rc" "$expected"
    cat "$WORK/oem-resume.log"
    failed=$((failed + 1))
  fi
done
printf '\nOPatch inventory results: %s passed, %s failed\n' "$passed" "$failed"
(( failed == 0 ))
