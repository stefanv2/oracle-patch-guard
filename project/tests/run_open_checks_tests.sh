#!/usr/bin/env bash
# Gerichte tests van de concrete recovery- en windowchecks; geen Oracle-acties.
set -uo pipefail
umask 077
ROOT=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP_BASE=$(mktemp -d "${TMPDIR:-/tmp}/opg-open-checks.XXXXXX") || exit 1
trap 'rm -rf -- "$TMP_BASE"' EXIT
PASS=0 FAIL=0
expect_rc() { local name=$1 expected=$2; shift 2; "$@" >"$TMP_BASE/last.out" 2>&1; local actual=$?; if (( actual == expected )); then printf 'ok - %s (rc=%s)\n' "$name" "$actual"; PASS=$((PASS+1)); else printf 'not ok - %s (verwacht=%s actueel=%s)\n' "$name" "$expected" "$actual"; cat "$TMP_BASE/last.out"; FAIL=$((FAIL+1)); fi; }

HOME_DIR="$TMP_BASE/oracle/base/product/19/dbhome_1"; ORACLE_BASE="$TMP_BASE/oracle/base"; RUN_DIR="$TMP_BASE/run"
PATCH_ROOT="$TMP_BASE/patches"; OPATCH_ROOT="$PATCH_ROOT/opatch"; SQL_FIX="$TMP_BASE/sql"
mkdir -p "$HOME_DIR/bin" "$HOME_DIR/dbs" "$HOME_DIR/network/admin" "$HOME_DIR/inventory/ContentsXML" "$ORACLE_BASE/oraInventory/ContentsXML" "$RUN_DIR" "$PATCH_ROOT/JUL2026/39472050" "$PATCH_ROOT/JUL2026/39222882" "$OPATCH_ROOT" "$SQL_FIX"
printf '<HOME/>\n' >"$HOME_DIR/inventory/ContentsXML/oraclehomeproperties.xml"; printf '<INVENTORY/>\n' >"$ORACLE_BASE/oraInventory/ContentsXML/inventory.xml"
printf 'NAMES.DIRECTORY_PATH=(TNSNAMES)\n' >"$HOME_DIR/network/admin/sqlnet.ora"; printf 'spfile\n' >"$HOME_DIR/dbs/spfileDB1.ora"; printf 'password\n' >"$HOME_DIR/dbs/orapwDB1"
printf 'db ru\n' >"$PATCH_ROOT/JUL2026/39472050/payload"; printf 'ojvm\n' >"$PATCH_ROOT/JUL2026/39222882/payload"
printf 'sort order\n' >"$PATCH_ROOT/JUL2026/39472050/Z"; printf 'sort order\n' >"$PATCH_ROOT/JUL2026/39472050/a"
BASE_IMAGE="$TMP_BASE/LINUX.X64_193000_db_home.zip"; OPATCH_ZIP="$OPATCH_ROOT/p6880880_190000_Linux-x86-64.zip"
printf 'base image\n' >"$BASE_IMAGE"; printf 'opatch zip\n' >"$OPATCH_ZIP"
PROCEDURE="$TMP_BASE/oracle_home_rebuild.md"; printf 'Approved rebuild procedure\n' >"$PROCEDURE"; chmod 0640 "$PROCEDURE"
ORATAB="$TMP_BASE/oratab"; printf 'DB1:%s:Y\n' "$HOME_DIR" >"$ORATAB"; ORAINST="$TMP_BASE/oraInst.loc"; printf 'inventory_loc=%s\n' "$ORACLE_BASE/oraInventory" >"$ORAINST"
cat >"$SQL_FIX/DB1.txt" <<EOF
SPFILE|$HOME_DIR/dbs/spfileDB1.ora
DBPROP|DB1|DB1|PRIMARY|READ WRITE|YES
SERVICES|DB1_APP
EOF
BACKUP="$TMP_BASE/check_backup"; printf '#!/usr/bin/env bash\necho RESULT=READY\nexit 0\n' >"$BACKUP"; chmod +x "$BACKUP"

export OPG_TEST_MODE=1 TARGET_ORACLE_HOME="$HOME_DIR" RUN_DIR RUN_ID=REC1 HOST_NAME=pilot.example
RECOVERY_BASE_IMAGE_SHA256=$(sha256sum "$BASE_IMAGE" | awk '{print $1}')
OPATCH_ZIP_SHA256=$(sha256sum "$OPATCH_ZIP" | awk '{print $1}')
export RECOVERY_BASE_IMAGE="$BASE_IMAGE" RECOVERY_BASE_IMAGE_SHA256
export OPATCH_ROOT OPATCH_ZIPFILE=p6880880_190000_Linux-x86-64.zip OPATCH_ZIP_SHA256 OPATCH_VERSION=12.2.0.1.52 RECOVERY_OPATCH_ZIP_VERSION_OVERRIDE=12.2.0.1.52
export PATCH_ROOT MONTH=JUL2026 DB_PATCH=39472050 OJVM_PATCH=39222882 ORATAB_FILE="$ORATAB" ORAINST_LOC="$ORAINST"
export ORACLE_BASE_OVERRIDE="$ORACLE_BASE" RECOVERY_SQL_FIXTURE_DIR="$SQL_FIX" RECOVERY_TEST_RUNNING=true BACKUP_CHECK_COMMAND="$BACKUP" HOME_RECOVERY_PROCEDURE="$PROCEDURE" HOME_REBUILD_MIN_FREE_MB=0 RECOVERY_MANIFEST_FILE="$RUN_DIR/recovery_manifest.json"

expect_rc 'geldige base image en volledige rebuild-route' 0 bash "$ROOT/checks/check_oracle_home_recovery"
first_manifest_hash=$(sha256sum "$RECOVERY_MANIFEST_FILE" | awk '{print $1}')
export RECOVERY_MANIFEST_FILE="$RUN_DIR/preapply_recovery_manifest.json"
expect_rc 'ongewijzigde rebuild-route is bij pre-apply identiek' 0 bash "$ROOT/checks/check_oracle_home_recovery"
second_manifest_hash=$(sha256sum "$RECOVERY_MANIFEST_FILE" | awk '{print $1}')
if [[ "$first_manifest_hash" == "$second_manifest_hash" ]]; then printf 'ok - recovery-identiteit is deterministisch\n'; PASS=$((PASS+1)); else printf 'not ok - recovery-identiteit wijzigde zonder inputwijziging\n'; FAIL=$((FAIL+1)); fi

verify_recovery_tree() (
  set -e
  local tree="$PATCH_ROOT/$MONTH/$DB_PATCH" locale_dir="$TMP_BASE/locale"
  export LC_ALL=C
  bash "$ROOT/checks/check_oracle_home_recovery" > /dev/null
  cp "$RECOVERY_MANIFEST_FILE" "$TMP_BASE/stable-recovery.json"
  mkdir "$locale_dir"
  if localedef -i en_US -f UTF-8 "$locale_dir/en_US.UTF-8" 2>/dev/null; then
    LOCPATH="$locale_dir" LC_ALL=en_US.UTF-8 TMPDIR="$tree" bash "$ROOT/checks/check_oracle_home_recovery" >/dev/null
  else
    printf 'skip - tweede sorteerlocale ontbreekt; TMPDIR-variant wordt wel getest\n'
    TMPDIR="$tree" bash "$ROOT/checks/check_oracle_home_recovery" >/dev/null
  fi
  cmp "$TMP_BASE/stable-recovery.json" "$RECOVERY_MANIFEST_FILE"
  printf 'wijziging\n' >>"$tree/payload"
  bash "$ROOT/checks/check_oracle_home_recovery" >/dev/null
  python3 - "$TMP_BASE/stable-recovery.json" "$RECOVERY_MANIFEST_FILE" <<'PY'
import json
import sys

with open(sys.argv[1]) as source, open(sys.argv[2]) as changed:
    before, after = json.load(source), json.load(changed)
assert before.pop('db_ru_tree_sha256') != after.pop('db_ru_tree_sha256')
assert before == after
PY
)
expect_rc 'recoveryhash blijft gelijk bij andere locale en TMPDIR; echte mediawijziging verandert alleen de RU-hash' 0 verify_recovery_tree

# Pilot05f: voer de echte RMAN-checkfuncties uit met gecontroleerde binaries.
SBT_LIBRARY="$TMP_BASE/libddobk.so"; printf 'fixture library\n' >"$SBT_LIBRARY"
cat >"$HOME_DIR/bin/rman" <<'EOF'
#!/usr/bin/env bash
case "${RMAN_FIXTURE_MODE:-valid}" in
  wrong_library) library=/wrong/libddobk.so; host=$EXPECTED_BACKUP_HOST; storage=$EXPECTED_STORAGE_UNIT ;;
  wrong_host) library=$EXPECTED_SBT_LIBRARY; host=wrong.example; storage=$EXPECTED_STORAGE_UNIT ;;
  wrong_storage) library=$EXPECTED_SBT_LIBRARY; host=$EXPECTED_BACKUP_HOST; storage=/wrong-unit ;;
  *) library=$EXPECTED_SBT_LIBRARY; host=$EXPECTED_BACKUP_HOST; storage=$EXPECTED_STORAGE_UNIT ;;
esac
printf "CONFIGURE CHANNEL DEVICE TYPE 'SBT_TAPE' PARMS 'SBT_LIBRARY=%s, ENV=(STORAGE_UNIT=%s, BACKUP_HOST=%s)';\n" "$library" "$storage" "$host"
case "${RMAN_FIXTURE_MODE:-valid}" in
  large) head -c 1048576 /dev/zero | tr '\0' X; printf '\n' ;;
  error_stdout) printf 'RMAN-03002: failure of show command\n' ;;
  error_stderr) printf 'ORA-19511: media management software error\n' >&2 ;;
esac
exit 0
EOF
cat >"$HOME_DIR/bin/sqlplus" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' 'LEVEL0|2026-08-18 12:00:00|1.00' 'DATABASE_BACKUP|2026-08-18 12:00:00|1.00' 'ARCHIVELOG_BACKUP|2026-08-18 12:00:00|1.00' 'RECENT_SBT_PIECES|4'
exit 0
EOF
chmod +x "$HOME_DIR/bin/rman" "$HOME_DIR/bin/sqlplus"
RMAN_DRIVER="$TMP_BASE/check_rman_fixture"
cat >"$RMAN_DRIVER" <<'EOF'
#!/usr/bin/env bash
# Alleen functiedefinities laden; de productie-main begint bij de oratabcontrole.
source <(sed '/^if \[\[ ! -r "\$ORATAB_FILE" \]\]; then/,$d' "$PILOT05F_ROOT/checks/check_rman_backup")
check_rman_configuration DB1 "$TARGET_ORACLE_HOME" || true
check_backup_metadata DB1 "$TARGET_ORACLE_HOME" || true
if (( blocked_count > 0 )); then exit 2; fi
if (( unknown_count > 0 )); then exit 3; fi
printf 'RESULT=READY\n'
exit 0
EOF
chmod +x "$RMAN_DRIVER"
stub_backup=$BACKUP_CHECK_COMMAND
export PILOT05F_ROOT="$ROOT" EXPECTED_SBT_LIBRARY="$SBT_LIBRARY" EXPECTED_BACKUP_HOST=ddboost.example EXPECTED_STORAGE_UNIT=/oracle-backups
export BACKUP_CHECK_COMMAND="$RMAN_DRIVER" RMAN_FIXTURE_MODE=valid OPG_CHECK_PHASE=preapply
expect_rc 'geldige DD Boost-configuratie en backups zijn READY' 0 "$RMAN_DRIVER"
if grep -Fq "EXPECTED_SBT_LIBRARY=<$SBT_LIBRARY> length=${#SBT_LIBRARY}" "$TMP_BASE/last.out"; then printf 'ok - DD Boost-input is bytebewust diagnosticeerbaar\n'; PASS=$((PASS+1)); else printf 'not ok - DD Boost-inputdiagnostiek ontbreekt\n'; FAIL=$((FAIL+1)); fi
export RMAN_FIXTURE_MODE=wrong_library; expect_rc 'verkeerde SBT_LIBRARY is BLOCKED' 2 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=wrong_host; expect_rc 'verkeerde BACKUP_HOST is BLOCKED' 2 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=wrong_storage; expect_rc 'verkeerde STORAGE_UNIT is BLOCKED' 2 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=large; expect_rc 'grote RMAN-output met vroege match blijft READY' 0 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=error_stdout; expect_rc 'RMAN-error op stdout is UNKNOWN' 3 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=error_stderr; expect_rc 'ORA-error op stderr is fail-closed UNKNOWN' 3 "$RMAN_DRIVER"
export RMAN_FIXTURE_MODE=valid
expect_rc 'PREAPPLY directe backupcheck is READY' 0 "$BACKUP_CHECK_COMMAND"
export RECOVERY_MANIFEST_FILE="$RUN_DIR/pilot05f_preapply_recovery_manifest.json"
expect_rc 'PREAPPLY geneste recoverycheck geeft met identieke input dezelfde uitkomst' 0 bash "$ROOT/checks/check_oracle_home_recovery"

export BACKUP_CHECK_COMMAND=$stub_backup OPG_CHECK_PHASE=preapply
good_base=$RECOVERY_BASE_IMAGE; export RECOVERY_BASE_IMAGE="$TMP_BASE/missing-base-image.zip"
expect_rc 'ontbrekende base image' 2 bash "$ROOT/checks/check_oracle_home_recovery"
export RECOVERY_BASE_IMAGE=$good_base RECOVERY_OPATCH_ZIP_VERSION_OVERRIDE=12.2.0.1.44
expect_rc 'verkeerde OPatch-versie in staged zip' 2 bash "$ROOT/checks/check_oracle_home_recovery"
export RECOVERY_OPATCH_ZIP_VERSION_OVERRIDE=12.2.0.1.52; good_procedure=$HOME_RECOVERY_PROCEDURE; export HOME_RECOVERY_PROCEDURE="$TMP_BASE/missing-procedure.md"
expect_rc 'ontbrekende herstelprocedure' 2 bash "$ROOT/checks/check_oracle_home_recovery"
export HOME_RECOVERY_PROCEDURE=$good_procedure
BACKUP_BLOCKED="$TMP_BASE/check_backup_blocked"; printf '#!/usr/bin/env bash\necho RESULT=BLOCKED\nexit 2\n' >"$BACKUP_BLOCKED"; chmod +x "$BACKUP_BLOCKED"; good_backup=$BACKUP_CHECK_COMMAND; export BACKUP_CHECK_COMMAND=$BACKUP_BLOCKED
expect_rc 'RMAN-check niet READY' 2 bash "$ROOT/checks/check_oracle_home_recovery"
export BACKUP_CHECK_COMMAND=$good_backup
good_checksum=$RECOVERY_BASE_IMAGE_SHA256; export RECOVERY_BASE_IMAGE_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
expect_rc 'ongeldige base-imagechecksum' 2 bash "$ROOT/checks/check_oracle_home_recovery"
export RECOVERY_BASE_IMAGE_SHA256=$good_checksum RECOVERY_SQL_FIXTURE_DIR="$TMP_BASE/missing-sql"
expect_rc 'onbetrouwbare database-recoveryquery' 3 bash "$ROOT/checks/check_oracle_home_recovery"

WINDOW="$TMP_BASE/maintenance_window.conf"; export MAINTENANCE_WINDOW_MANIFEST="$WINDOW" OPG_CHECK_PHASE=preapply OPG_NOW_EPOCH_OVERRIDE=1785931200 RUN_ID=REC1 HOST_NAME=pilot.example TARGET_ORACLE_HOME="$HOME_DIR"
cat >"$WINDOW" <<EOF
hostname=pilot.example
change_id=DEMO-2026-001
start=2026-08-05T10:00:00Z
end=2026-08-05T14:00:00Z
allowed_oracle_home=$HOME_DIR
run_id=REC1
min_remaining_minutes=30
EOF
chmod 0640 "$WINDOW"
expect_rc 'geldig actief onderhoudsvenster' 0 bash "$ROOT/checks/check_maintenance_window"
sed -i 's/run_id=REC1/run_id=OLDER-FORMAL-RUN/' "$WINDOW"
export OPG_WINDOW_BINDING_MODE=precheck
expect_rc 'PRECHECK accepteert geldige readiness van anders gebonden formeel venster' 0 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=formal
expect_rc 'formele windowvalidatie behoudt strikte RUN_ID-binding' 2 bash "$ROOT/checks/check_maintenance_window"
sed -i 's/run_id=OLDER-FORMAL-RUN/run_id=REC1/' "$WINDOW"
export OPG_NOW_EPOCH_OVERRIDE=1785942000
expect_rc 'verlopen onderhoudsvenster' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_NOW_EPOCH_OVERRIDE=1785937500
expect_rc 'onvoldoende resterende venstertijd' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_NOW_EPOCH_OVERRIDE=1785931200
sed -i 's/hostname=pilot.example/hostname=other.example/' "$WINDOW"
expect_rc 'verkeerde host in venster' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=precheck
expect_rc 'PRECHECK versoepelt inhoudelijk ongeldige window niet' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=formal
sed -i 's/hostname=other.example/hostname=pilot.example/' "$WINDOW"
chmod 0666 "$WINDOW"
if [[ $(stat -c '%a' "$WINDOW") == 666 ]]; then expect_rc 'onveilige venstermanifestrechten' 2 bash "$ROOT/checks/check_maintenance_window"
elif grep -Fq 'group/other-writable' "$ROOT/checks/check_maintenance_window"; then printf 'ok - onveilige venstermanifestrechten (statische regressie; NTFS emuleert mode niet)\n'; PASS=$((PASS+1)); else printf 'not ok - rechtencontrole ontbreekt\n'; FAIL=$((FAIL+1)); fi
chmod 0640 "$WINDOW"; WINDOW_REAL=$WINDOW; WINDOW_LINK="$TMP_BASE/maintenance_window.link"; ln -s "$WINDOW_REAL" "$WINDOW_LINK"; export MAINTENANCE_WINDOW_MANIFEST=$WINDOW_LINK
# De enkele quotes zoeken bewust naar de letterlijke broncodetekst "$manifest".
# shellcheck disable=SC2016
if [[ -L "$WINDOW_LINK" ]]; then expect_rc 'symlink als venstermanifest' 3 bash "$ROOT/checks/check_maintenance_window"
elif grep -Fq '! -L "$manifest"' "$ROOT/checks/check_maintenance_window"; then printf 'ok - symlink als venstermanifest (statische regressie; NTFS maakte geen symlink)\n'; PASS=$((PASS+1)); else printf 'not ok - symlinkcontrole ontbreekt\n'; FAIL=$((FAIL+1)); fi
export MAINTENANCE_WINDOW_MANIFEST=$WINDOW_REAL
sed -i "s|allowed_oracle_home=.*|allowed_oracle_home=$TMP_BASE|" "$WINDOW"
expect_rc 'verkeerde Oracle Home in venster' 2 bash "$ROOT/checks/check_maintenance_window"
sed -i "s|allowed_oracle_home=.*|allowed_oracle_home=$HOME_DIR|; s|start=.*|start=2026-99-99T10:00:00Z|" "$WINDOW"
expect_rc 'onbetrouwbare venstertijd' 3 bash "$ROOT/checks/check_maintenance_window"

mv "$WINDOW" "$WINDOW.saved"
export OPG_WINDOW_BINDING_MODE=formal OPG_CHECK_PHASE=preapply
expect_rc 'PREAPPLY ontbrekend window blijft UNKNOWN en niet-ready' 3 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=precheck
expect_rc 'PREAPPLY ontbrekend window wordt ook met precheck binding niet versoepeld' 3 bash "$ROOT/checks/check_maintenance_window"
export OPG_CHECK_PHASE=assess
expect_rc 'PRECHECK ontbrekend window geeft conditionele exitcode' 2 bash "$ROOT/checks/check_maintenance_window"
ln -s "$WINDOW.absent" "$WINDOW"
expect_rc 'PRECHECK dangling window symlink blijft UNKNOWN' 3 bash "$ROOT/checks/check_maintenance_window"
rm "$WINDOW"
printf 'malformed\n' >"$WINDOW"; chmod 0640 "$WINDOW"
expect_rc 'PRECHECK malformed bestaand window blijft UNKNOWN' 3 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=formal OPG_CHECK_PHASE=preapply
expect_rc 'PREAPPLY malformed bestaand window blijft BLOCKED' 2 bash "$ROOT/checks/check_maintenance_window"
cat >"$WINDOW" <<EOF
hostname=pilot.example
change_id=OLD-WINDOW
start=2026-01-01T10:00:00Z
end=2026-01-01T16:00:00Z
allowed_oracle_home=$HOME_DIR
run_id=REC1
min_remaining_minutes=30
EOF
export OPG_PRECHECK_COMPLETED_RUN_ID=REC1 OPG_PRECHECK_COMPLETED_WINDOW_ID=OLD-WINDOW
expect_rc 'PREAPPLY negeert COMPLETE-window hints en weigert verlopen window' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_CHECK_PHASE=assess
expect_rc 'formele ASSESS negeert COMPLETE-window hints' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_WINDOW_BINDING_MODE=precheck
expect_rc 'PRECHECK exact historisch verlopen window is conditioneel' 2 bash "$ROOT/checks/check_maintenance_window"
export OPG_PRECHECK_COMPLETED_WINDOW_ID=OTHER-WINDOW
expect_rc 'PRECHECK verlopen window met andere change_id blijft UNKNOWN' 3 bash "$ROOT/checks/check_maintenance_window"
unset OPG_PRECHECK_COMPLETED_RUN_ID OPG_PRECHECK_COMPLETED_WINDOW_ID
export OPG_WINDOW_BINDING_MODE=formal OPG_CHECK_PHASE=preapply
mv "$WINDOW.saved" "$WINDOW"

ENV_CAPTURE="$TMP_BASE/site/project/checks/capture_backup_expectations"
mkdir -p "${ENV_CAPTURE%/*}"
cat >"$ENV_CAPTURE" <<'EOF'
#!/usr/bin/env bash
printf 'SBT=%s\nHOST=%s\nUNIT=%s\n' "$EXPECTED_SBT_LIBRARY" "$EXPECTED_BACKUP_HOST" "$EXPECTED_STORAGE_UNIT"
EOF
chmod 0755 "$ENV_CAPTURE"
(
  export -n EXPECTED_SBT_LIBRARY EXPECTED_BACKUP_HOST EXPECTED_STORAGE_UNIT
  EXPECTED_SBT_LIBRARY=/opt/example/lib/libbackup.so
  EXPECTED_BACKUP_HOST=backup.example
  EXPECTED_STORAGE_UNIT=/example-backups
  OPG_TEST_MODE=0
  SCRIPT_DIR="$ROOT"
  RUN_DIR="$TMP_BASE/config-export"
  mkdir -p "$RUN_DIR"
  opg_run_capture() { local label=$1 output=$2; shift 2; "$@" >"$output" 2>&1; }
  # Alleen de productie-implementatie van deze begrensde aanroep wordt geladen.
  source <(sed -n '/^run_optional_check() {/,/^}/p' "$ROOT/patchGD_guard.sh")
  run_optional_check backup "$ENV_CAPTURE" true
) || export_rc=$?
export_rc=${export_rc:-0}
grep -Fxq 'SBT=/opt/example/lib/libbackup.so' "$TMP_BASE/config-export/backup.txt" || export_rc=99
grep -Fxq 'HOST=backup.example' "$TMP_BASE/config-export/backup.txt" || export_rc=98
grep -Fxq 'UNIT=/example-backups' "$TMP_BASE/config-export/backup.txt" || export_rc=97
if [[ $export_rc -eq 0 ]]; then printf 'ok - root-configured RMAN-verwachtingen bereiken externe backupcheck\n'; PASS=$((PASS+1)); else printf 'not ok - RMAN-configexport ontbreekt (actual=%s)\n' "$export_rc"; FAIL=$((FAIL+1)); fi

verify_check_routing() (
  set -e
  SCRIPT_DIR="$ROOT" OPG_ROOT="$TMP_BASE/candidate" RUN_DIR="$TMP_BASE/check-routing" OPG_TEST_MODE=0
  mkdir "$RUN_DIR"
  opg_run_capture() { printf '%s\n' "$3" >"$2"; }
  # shellcheck source=/dev/null
  source <(sed -n '/^run_optional_check() {/,/^}/p' "$ROOT/patchGD_guard.sh")
  run_optional_check window "$OPG_ROOT/current/project/checks/check_maintenance_window" true
  grep -Fxq "$SCRIPT_DIR/checks/check_maintenance_window" "$RUN_DIR/window.txt"
  local rejected=0
  run_optional_check window "$TMP_BASE/old/current/project/checks/check_maintenance_window" true || rejected=$?
  [[ "$rejected" == 3 ]]
  grep -Fxq CHECK_RELEASE_MISMATCH "$RUN_DIR/window.txt"
)
expect_rc 'klassieke current-hook blijft binnen de lopende release; een andere release wordt geweigerd' 0 verify_check_routing

example_rc=0
grep -q '^EXPECTED_SBT_LIBRARY=$' "$ROOT/patchGD_guard.conf.example" || example_rc=99
grep -q '^EXPECTED_BACKUP_HOST=$' "$ROOT/patchGD_guard.conf.example" || example_rc=98
grep -q '^EXPECTED_STORAGE_UNIT=$' "$ROOT/patchGD_guard.conf.example" || example_rc=97
if [[ $example_rc -eq 0 ]]; then printf 'ok - publiek configvoorbeeld biedt uitsluitend lege RMAN-sitewaarden\n'; PASS=$((PASS+1)); else printf 'not ok - generieke RMAN-configinterface ontbreekt (actual=%s)\n' "$example_rc"; FAIL=$((FAIL+1)); fi

exercise_window_writer() (
  set -e
  local fixture="$TMP_BASE/window-writer" instant
  mkdir -p "$fixture/bin"
  export WINDOW_FIXTURE="$fixture/window.conf" PATH="$fixture/bin:$PATH" TZ=Europe/Amsterdam
  export MAINTENANCE_WINDOW_MANIFEST="$WINDOW_FIXTURE" OPG_CHECK_PHASE=preapply OPG_WINDOW_BINDING_MODE=formal
  HOST_NAME=$(hostname -f)
  export HOST_NAME RUN_ID=WINDOW-TEST
  cat >"$fixture/bin/date" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == +%s ]]; then printf '%s\n' "$OPG_NOW_EPOCH_OVERRIDE"; exit 0; fi
if [[ "$1" == --iso-8601=seconds ]]; then printf '2026-12-03T14:52:54+0100\n'; exit 0; fi
exec /usr/bin/date "$@"
EOF
  cat >"$fixture/bin/sudo" <<'EOF'
#!/usr/bin/env bash
[[ "$1:$2:${@: -1}" == '-n:install:/etc/oracle-patch-guard/maintenance_window.conf' ]] || exit 99
cp -- "${@: -2:1}" "$WINDOW_FIXTURE"
chmod 0640 "$WINDOW_FIXTURE"
EOF
  chmod 0755 "$fixture/bin/"*
  for instant in '2026-01-03T14:52:54+01:00' '2026-07-03T14:52:54+02:00' '2026-03-29T01:30:00+01:00'; do
    OPG_NOW_EPOCH_OVERRIDE=$(/usr/bin/date -d "$instant" +%s)
    export OPG_NOW_EPOCH_OVERRIDE
    bash "$ROOT/../oem-tasks/opg_create_window.sh" "$RUN_ID" "$TARGET_ORACLE_HOME"
    grep -Fx "start=$(/usr/bin/date -u -d "@$OPG_NOW_EPOCH_OVERRIDE" '+%Y-%m-%dT%H:%M:%SZ')" "$WINDOW_FIXTURE"
    bash "$ROOT/checks/check_maintenance_window" | grep -q '^READY: .*remaining_minutes=360 '
  done
)
expect_rc 'CREATE-WINDOW schrijft UTC die de echte validator accepteert in CET, CEST en bij zomertijdwisseling' 0 exercise_window_writer

printf '\nResultaat open checks: %s geslaagd, %s mislukt\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
