#!/usr/bin/env bash
# Reproduceerbare test-harness zonder echte Oracle-opdrachten.
set -u
set -o pipefail
umask 077

ROOT=$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP_BASE=$(mktemp -d "${TMPDIR:-/tmp}/opg-tests.XXXXXX") || exit 1
PASS=0 FAIL=0
TEST_APPROVAL_PRIVATE="$TMP_BASE/test-approval-private.pem"
TEST_APPROVAL_PUBLIC="$TMP_BASE/test-approval-public.pem"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$TEST_APPROVAL_PRIVATE" >/dev/null 2>&1 || exit 1
openssl pkey -in "$TEST_APPROVAL_PRIVATE" -pubout -out "$TEST_APPROVAL_PUBLIC" >/dev/null 2>&1 || exit 1
if [[ ${OPG_KEEP_TEST_TMP:-0} == 1 ]]; then
  printf 'Tijdelijke testmap blijft bewaard: %s\n' "$TMP_BASE"
else
  trap 'rm -rf -- "$TMP_BASE"' EXIT
fi

record() {
  local name=$1 expected=$2 actual=$3 output_file=${4:-} last_line='' result_ok=true
  if [[ -n "$output_file" ]]; then
    last_line=$(tail -n 1 "$output_file" 2>/dev/null || true)
    [[ "$last_line" == OPG_RESULT\|*"|exit_code=${expected}" ]] || result_ok=false
  fi
  if [[ "$expected" == "$actual" && "$result_ok" == true ]]; then
    printf 'ok - %s (rc=%s, OPG_RESULT=ok)\n' "$name" "$actual"; PASS=$((PASS+1))
  else
    printf 'not ok - %s (verwacht=%s actueel=%s result=%s)\n' "$name" "$expected" "$actual" "${last_line:-ONTBREEKT}"; FAIL=$((FAIL+1))
  fi
}

record_precheck() {
  local name=$1 expected=$2 actual=$3 output_file=$4 last_line
  last_line=$(tail -n 1 "$output_file" 2>/dev/null || true)
  if [[ "$expected" == "$actual" && "$last_line" == OPG_PRECHECK_RESULT\|*"|exit_code=${expected}" ]]; then
    printf 'ok - %s (rc=%s, OPG_PRECHECK_RESULT=ok)\n' "$name" "$actual"; PASS=$((PASS+1))
  else
    printf 'not ok - %s (verwacht=%s actueel=%s result=%s)\n' "$name" "$expected" "$actual" "${last_line:-ONTBREEKT}"; FAIL=$((FAIL+1))
  fi
}

assert_no_downtime_started() {
  local name=$1 run=$2
  if compgen -G "$RUN_ROOT/$run/shutdown_*.log" >/dev/null || compgen -G "$RUN_ROOT/$run/listener_stop_*.log" >/dev/null; then
    printf 'not ok - %s (shutdown/listenerstop is ten onrechte gestart)\n' "$name"; FAIL=$((FAIL+1))
  else
    printf 'ok - %s (geen downtime gestart)\n' "$name"; PASS=$((PASS+1))
  fi
}

setup_case() {
  local name=$1 fixture=${2:-healthy_single}
  CASE_DIR="${TMP_BASE}/${name}"; HOME_DIR="${CASE_DIR}/dbhome_1"; RUN_ROOT="${CASE_DIR}/runs"; LOCK_ROOT="${CASE_DIR}/locks"
  PATCH_ROOT="${CASE_DIR}/patches"; OPATCH_ROOT="${PATCH_ROOT}/opatch"; ORATAB="${CASE_DIR}/oratab"
  mkdir -p "$HOME_DIR/bin" "$HOME_DIR/OPatch" "$HOME_DIR/inventory/ContentsXML" "$CASE_DIR/central_inventory/ContentsXML" \
    "$PATCH_ROOT/JUL2026/39472050" "$PATCH_ROOT/JUL2026/39222882" "$OPATCH_ROOT" "$RUN_ROOT" "$LOCK_ROOT" "$CASE_DIR/tmp" "$CASE_DIR/fixture"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME_DIR/bin/sqlplus"; chmod +x "$HOME_DIR/bin/sqlplus"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME_DIR/OPatch/opatch"; chmod +x "$HOME_DIR/OPatch/opatch"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME_DIR/OPatch/datapatch"; chmod +x "$HOME_DIR/OPatch/datapatch"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME_DIR/bin/emctl"; chmod +x "$HOME_DIR/bin/emctl"
  printf '<HOME/>\n' >"$HOME_DIR/inventory/ContentsXML/oraclehomeproperties.xml"
  printf '<INVENTORY/>\n' >"$CASE_DIR/central_inventory/ContentsXML/inventory.xml"
  printf 'README DB RU\n' >"$PATCH_ROOT/JUL2026/39472050/README.txt"
  printf 'README OJVM\n' >"$PATCH_ROOT/JUL2026/39222882/README.txt"
  printf 'db payload\n' >"$PATCH_ROOT/JUL2026/39472050/payload.bin"
  printf 'ojvm payload\n' >"$PATCH_ROOT/JUL2026/39222882/payload.bin"
  printf 'opatch zip\n' >"$OPATCH_ROOT/p6880880_190000_Linux-x86-64.zip"
  printf 'DB1:%s:Y\n' "$HOME_DIR" >"$ORATAB"
  cp -- "$TEST_APPROVAL_PUBLIC" "$CASE_DIR/approval-public.pem"
  sed "s|__TARGET_HOME__|$HOME_DIR|g" "$ROOT/fixtures/$fixture/database_inventory.csv" >"$CASE_DIR/fixture/database_inventory.csv"
  CONFIG="${CASE_DIR}/opg.conf"
  cat >"$CONFIG" <<EOF
PATCH_ROOT=$PATCH_ROOT
OPATCH_ROOT=$OPATCH_ROOT
RUN_ROOT=$RUN_ROOT
LOCK_ROOT=$LOCK_ROOT
ORATAB_FILE=$ORATAB
ASSESSMENT_MAX_AGE_MINUTES=60
MIN_HOME_FREE_MB=0
MIN_INVENTORY_FREE_MB=0
MIN_STAGE_FREE_MB=0
MIN_TMP_FREE_MB=0
COMMAND_TIMEOUT_SECONDS=30
ROLLBACK_RETENTION_HOURS=0
SAFE_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
EMCTL_PATH=$HOME_DIR/bin/emctl
APPROVAL_PUBLIC_KEY=$CASE_DIR/approval-public.pem
ALLOW_TEST_MODE=true
MOCK_CENTRAL_INVENTORY=$CASE_DIR/central_inventory
EOF
  FIXTURE_ENV="${CASE_DIR}/fixture.env"
  cat >"$FIXTURE_ENV" <<'EOF'
MOCK_OPATCH_VERSION=12.2.0.1.52
MOCK_CHECK_BACKUP=VERIFIED
MOCK_CHECK_ORACLE_HOME_RECOVERY=VERIFIED
MOCK_CHECK_DATAPUMP=NONE
MOCK_CHECK_DATAGUARD=HEALTHY
MOCK_CHECK_MAINTENANCE_WINDOW=OK
EOF
  export OPG_TEST_MODE=1 OPG_FIXTURE_FILE="$FIXTURE_ENV" OPG_FIXTURE_DIR="$CASE_DIR/fixture" TMPDIR="$CASE_DIR/tmp"
}

guard() { bash "$ROOT/patchGD_guard.sh" "$@" --config "$CONFIG"; }
enable_local_media() {
  local identity=1111111111111111111111111111111111111111111111111111111111111111 stage
  LOCAL_STAGE="$CASE_DIR/local-stage"; stage="$LOCAL_STAGE/ready/JUL2026/$identity"
  mkdir -p "$stage/media/JUL2026" "$stage/opatch"
  cp -a "$PATCH_ROOT/JUL2026/39472050" "$stage/media/JUL2026/"
  cp -a "$PATCH_ROOT/JUL2026/39222882" "$stage/media/JUL2026/"
  cp "$OPATCH_ROOT/p6880880_190000_Linux-x86-64.zip" "$stage/opatch/"
  LOCAL_MEDIA_HELPER="$CASE_DIR/opg_media_verify"
cat >"$LOCAL_MEDIA_HELPER" <<EOF
#!/usr/bin/env bash
set -u
if [[ \${1:-} == verify-purged-run && \${2:-} == R-PURGED && -f "$CASE_DIR/purge-record-valid" ]]; then exit 0; fi
if [[ \${1:-} == check-stage-capacity && \${3:-} == JUL2026 && \${4:-} == $identity ]]; then
  free=5476712448; required=2147483648; shortfall=0; rc=0
  if [[ -f "$CASE_DIR/stage-capacity-bytes" ]]; then read -r free <"$CASE_DIR/stage-capacity-bytes"; fi
  if (( free < required )); then shortfall=\$((required - free)); rc=20; fi
  printf 'path=$stage/media; available_bytes=%s; required_bytes=%s; shortfall_bytes=%s; phase=%s filesystem=0:1 check=reserve\n' \
    "\$free" "\$required" "\$shortfall" "\$2"
  exit "\$rc"
fi
[[ \${1:-} == verify-active-stage && \${2:-} == JUL2026 ]] || exit 70
db_hash=\$(sha256sum "$stage/media/JUL2026/39472050/payload.bin" | awk '{print \$1}')
ojvm_hash=\$(sha256sum "$stage/media/JUL2026/39222882/payload.bin" | awk '{print \$1}')
zip_hash=\$(sha256sum "$stage/opatch/p6880880_190000_Linux-x86-64.zip" | awk '{print \$1}')
printf 'READY|JUL2026|$identity|$stage/media|$stage/opatch|$identity|2222222222222222222222222222222222222222222222222222222222222222|OPG_TREE_HASH_V2|%s|%s|%s\n' "\$db_hash" "\$ojvm_hash" "\$zip_hash"
EOF
  chmod 0755 "$LOCAL_MEDIA_HELPER"
  printf '\nLOCAL_MEDIA_MODE=required\nLOCAL_STAGE_ROOT=%s\n' "$LOCAL_STAGE" >>"$CONFIG"
  export OPG_TEST_LOCAL_STAGE_ROOT="$LOCAL_STAGE" OPG_TEST_MEDIA_STAGE_HELPER="$LOCAL_MEDIA_HELPER"
}
assess() {
  local run=$1
  guard assess --non-interactive --target-oracle-home "$HOME_DIR" --run-id "$run" 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/${run}.out" 2>&1
}
precheck() {
  local run=$1
  guard precheck --non-interactive --target-oracle-home "$HOME_DIR" --run-id "$run" 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/${run}.out" 2>&1
}
enable_slow_sha256() {
  local delay=${1:-2} mock_bin="$CASE_DIR/mock-bin"
  mkdir -p "$mock_bin"
  cat >"$mock_bin/sha256sum" <<EOF
#!/usr/bin/env bash
sleep $delay
exec /usr/bin/sha256sum "\$@"
EOF
  chmod 0750 "$mock_bin/sha256sum"
  sed -i "s|^SAFE_PATH=.*|SAFE_PATH=$mock_bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin|" "$CONFIG"
}
plan() {
  local run=$1
  guard plan --non-interactive --run-id "$run" >"$CASE_DIR/${run}.plan.out" 2>&1
}
approval() {
  local run=$1 expires=${2:-$(( $(date +%s) + 3600 ))} hash token manifest_signature approval_signature
  token="$RUN_ROOT/$run/approval.json"
  manifest_signature="$RUN_ROOT/$run/patch_manifest.sig"
  approval_signature="$RUN_ROOT/$run/approval.sig"
  hash=$(sha256sum "$RUN_ROOT/$run/patch_manifest.json" | awk '{print $1}')
  cat >"$token" <<EOF
{
  "approved": true,
  "manifest_sha256": "$hash",
  "hostname": "$(hostname -f 2>/dev/null || hostname)",
  "target_oracle_home": "$HOME_DIR",
  "expires_epoch": $expires,
  "accept_SHARED_HOME": "SHARED_HOME",
  "accept_PREEXISTING_INVALIDS": "PREEXISTING_INVALIDS",
  "accept_HOME_RECOVERY_REBUILD_VERIFIED": "HOME_RECOVERY_REBUILD_VERIFIED",
  "accept_OPATCH_SELF_UPGRADE": "OPATCH_SELF_UPGRADE",
  "manifest_signature_file": "$manifest_signature",
  "approval_signature_file": "$approval_signature"
}
EOF
  if [[ ${TEST_SIGN_APPROVAL:-0} == 1 ]]; then
    [[ -r "$CASE_DIR/approval-private.pem" ]] || cp -- "$TEST_APPROVAL_PRIVATE" "$CASE_DIR/approval-private.pem"
    openssl dgst -sha256 -sign "$CASE_DIR/approval-private.pem" -out "$manifest_signature" "$RUN_ROOT/$run/patch_manifest.json"
    openssl dgst -sha256 -sign "$CASE_DIR/approval-private.pem" -out "$approval_signature" "$token"
  fi
  printf '%s' "$token"
}

force_partial_start_state() {
  local run=$1 sid=${2:-DB1}
  sed -i 's/"state": "03_PLAN_GENERATED"/"state": "PARTIAL"/; s/"phase": "PLAN"/"phase": "START_DATABASES"/' "$RUN_ROOT/$run/execution_state.json"
  printf 'ORACLE instance started.\nDatabase mounted.\nDatabase opened.\n' >"$RUN_ROOT/$run/startup_${sid}.log"
  printf '%s|INFO|COMMAND_END|label=startup_%s|started=x|finished=x|exit_code=0|output=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$sid" "$RUN_ROOT/$run/startup_${sid}.log" >>"$RUN_ROOT/$run/commands.log"
  printf '\nMOCK_RESUME_INVENTORY=BOTH\n' >>"$FIXTURE_ENV"
}

mock_datapatch_sqlpatch_rows() {
  printf "\nMOCK_DATAPATCH_SQLPATCH_ROWS='%s'\n" "$1" >>"$FIXTURE_ENV"
}

# 1. Gezonde single-instance database.
setup_case healthy; assess R1; record 'gezonde single-instance met geaccepteerde rebuild-route' 10 $? "$CASE_DIR/R1.out"
[[ ${OPG_STOP_AFTER_FIRST:-0} == 1 ]] && { printf '\nResultaat: %s geslaagd, %s mislukt\n' "$PASS" "$FAIL"; (( FAIL == 0 )); exit $?; }

python3 "$ROOT/tests/run_active_home_tests.py"
record 'Active Home-helpersuite' 0 $?
bash "$ROOT/tests/run_bootstrap_preflight_tests.sh"
record 'BOOTSTRAP-preflight' 0 $?

# 2. Meerdere databases in dezelfde home -> afzonderlijke CONDITIONAL.
setup_case multi multiple_databases; printf 'DB1:%s:Y\nDB2:%s:Y\n' "$HOME_DIR" "$HOME_DIR" >"$ORATAB"; assess R2; record 'meerdere databases zelfde home' 10 $? "$CASE_DIR/R2.out"

# 3. Entry uit andere home wordt niet geselecteerd.
setup_case otherhome; mkdir -p "$CASE_DIR/other"; printf 'DB1:%s:Y\nOTHER:%s:Y\n' "$HOME_DIR" "$CASE_DIR/other" >"$ORATAB"; assess R3; record 'oratab andere home uitgesloten' 10 $? "$CASE_DIR/R3.out"

# 4. ASM/Grid-entry blokkeert de generieke flow.
setup_case asm; printf 'DB1:%s:Y\n+ASM:/u01/app/grid:N\n' "$HOME_DIR" >"$ORATAB"; assess R4; record 'ASM/Grid gedetecteerd' 20 $? "$CASE_DIR/R4.out"

# 5. Oudere OPatch met geldig medium plant een goedgekeurde self-upgrade.
setup_case oldopatch; printf '\nMOCK_OPATCH_VERSION=12.2.0.1.44\n' >>"$FIXTURE_ENV"; assess R5; record 'oudere OPatch plant self-upgrade' 10 $? "$CASE_DIR/R5.out"

# 6. Mislukte DB-RU-conflictcontrole.
setup_case dbconflict; printf '\nMOCK_RC_conflict_db_ru=1\n' >>"$FIXTURE_ENV"; assess R6; record 'DB-RU conflict' 20 $? "$CASE_DIR/R6.out"

# 7. Mislukte OJVM-conflictcontrole.
setup_case ojvmconflict; printf '\nMOCK_RC_conflict_ojvm=1\n' >>"$FIXTURE_ENV"; assess R7; record 'OJVM conflict' 20 $? "$CASE_DIR/R7.out"

# 8. Actieve Data Pump.
setup_case datapump; printf '\nMOCK_CHECK_DATAPUMP=ACTIVE\n' >>"$FIXTURE_ENV"; assess R8; record 'actieve Data Pump' 20 $? "$CASE_DIR/R8.out"

# 9. Ongezonde/niet-ondersteunde Data Guard.
setup_case dg dataguard_unhealthy; printf 'DG1:%s:Y\n' "$HOME_DIR" >"$ORATAB"; assess R9; record 'Data Guard blokkeert' 20 $? "$CASE_DIR/R9.out"

# 10. Bestaande SQL-patchfout.
setup_case sqlpatch; printf '\nMOCK_SQLPATCH_ERROR=true\n' >>"$FIXTURE_ENV"; assess R10; record 'bestaande SQL-patchfout' 20 $? "$CASE_DIR/R10.out"

# 11. Afgebroken run na DB-RU binary apply.
setup_case partial; assess R11 >/dev/null; plan R11 >/dev/null; token=$(approval R11); printf '\nMOCK_RC_apply_ojvm=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R11 --approved-manifest "$RUN_ROOT/R11/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'afgebroken na DB-RU' 40 $? "$CASE_DIR/apply.out"
[[ ${OPG_STOP_AFTER_R11:-0} == 1 ]] && { printf 'R11-map: %s\n' "$CASE_DIR"; exit 0; }

# 12. Autostart N en vooraf gestopt blijft gestopt; er is geen datapatch-log.
setup_case autostartn autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; assess R12 >/dev/null; plan R12 >/dev/null; token=$(approval R12)
guard apply --non-interactive --run-id R12 --approved-manifest "$RUN_ROOT/R12/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; rc=$?; [[ ! -e "$RUN_ROOT/R12/datapatch_DBN.log" ]] || rc=99; record 'autostart N blijft gestopt' 0 "$rc" "$CASE_DIR/apply.out"

# 13. Datapatch slaagt voor DB1 en faalt voor DB2.
setup_case dp2 multiple_databases; printf 'DB1:%s:Y\nDB2:%s:Y\n' "$HOME_DIR" "$HOME_DIR" >"$ORATAB"; assess R13 >/dev/null; plan R13 >/dev/null; token=$(approval R13); printf '\nMOCK_RC_datapatch_DB2=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R13 --approved-manifest "$RUN_ROOT/R13/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'datapatch per database fout' 40 $? "$CASE_DIR/apply.out"

# 14. Gewijzigde omgeving vóór resume.
setup_case resumechange; assess R14 >/dev/null; plan R14 >/dev/null; token=$(approval R14); printf '\nMOCK_RC_apply_ojvm=1\n' >>"$FIXTURE_ENV"; guard apply --non-interactive --run-id R14 --approved-manifest "$RUN_ROOT/R14/patch_manifest.json" --approval-token "$token" >/dev/null 2>&1 || true
printf '\nMOCK_ENVIRONMENT_CHANGED=true\n' >>"$FIXTURE_ENV"; guard resume --non-interactive --run-id R14 --approved-manifest "$RUN_ROOT/R14/patch_manifest.json" --approval-token "$(approval R14)" >"$CASE_DIR/resume.out" 2>&1; record 'gewijzigde omgeving voor resume' 50 $? "$CASE_DIR/resume.out"

# 15. Twee jobs voor dezelfde home: een bezette lock blokkeert apply.
setup_case lock; assess R15 >/dev/null; plan R15 >/dev/null; token=$(approval R15); printf '\nMOCK_LOCK_BUSY=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R15 --approved-manifest "$RUN_ROOT/R15/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'exclusieve home-lock' 60 $? "$CASE_DIR/apply.out"

# 16. OEM-time-outmarker plus actieve PID.
setup_case timeout; assess R16 >/dev/null; sleep 5 & sleeper=$!; sed -i "s/\"pid\": [0-9]*/\"pid\": $sleeper/" "$RUN_ROOT/R16/execution_state.json"; printf 'mock timeout\n' >"$RUN_ROOT/R16/oem_timeout.marker"
guard status --run-id R16 >"$CASE_DIR/status.out" 2>&1; rc=$?; grep -q 'PATCH_PROCESS_RUNNING' "$CASE_DIR/status.out" || rc=99; kill "$sleeper" 2>/dev/null || true; wait "$sleeper" 2>/dev/null || true; record 'OEM-time-out proces draait' 30 "$rc" "$CASE_DIR/status.out"

# 17. Ongeldig/verlopen approval-token.
setup_case expired; assess R17 >/dev/null; plan R17 >/dev/null; token=$(approval R17 1)
guard apply --non-interactive --run-id R17 --approved-manifest "$RUN_ROOT/R17/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'verlopen approval-token' 20 $? "$CASE_DIR/apply.out"

# 18. Patchchecksum gewijzigd tussen assessment en apply.
setup_case checksum; assess R18 >/dev/null; plan R18 >/dev/null; token=$(approval R18); printf 'changed\n' >>"$PATCH_ROOT/JUL2026/39472050/payload.bin"
guard apply --non-interactive --run-id R18 --approved-manifest "$RUN_ROOT/R18/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'gewijzigde patchchecksum' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'checksum blokkeert vóór downtime' R18

# 19. Actieve Data Pump ontstaat na assess maar vóór apply.
setup_case preapplydp; assess R19 >/dev/null; plan R19 >/dev/null; token=$(approval R19); printf '\nMOCK_PREAPPLY_DATAPUMP=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R19 --approved-manifest "$RUN_ROOT/R19/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'pre-apply Data Pump hercontrole' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'Data Pump blokkeert vóór downtime' R19

# 20. Back-upvalidatie vervalt na assessment.
setup_case preapplybackup; assess R20 >/dev/null; plan R20 >/dev/null; token=$(approval R20); printf '\nMOCK_CHECK_BACKUP=BLOCKED\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R20 --approved-manifest "$RUN_ROOT/R20/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'pre-apply back-uphercontrole' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'back-up blokkeert vóór downtime' R20

# 21. Vrije ruimte wordt vlak vóór apply onvoldoende.
setup_case preapplyspace; assess R21 >/dev/null; plan R21 >/dev/null; token=$(approval R21); printf '\nMOCK_PREAPPLY_SPACE_LOW=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R21 --approved-manifest "$RUN_ROOT/R21/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'pre-apply vrije-ruimtecontrole' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'ruimte blokkeert vóór downtime' R21

# 22. OJVM-conflict ontstaat pas na assessment.
setup_case preapplyconflict; assess R22 >/dev/null; plan R22 >/dev/null; token=$(approval R22); printf '\nMOCK_RC_conflict_ojvm=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R22 --approved-manifest "$RUN_ROOT/R22/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'pre-apply OJVM-conflictcontrole' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'conflict blokkeert vóór downtime' R22

# 23. Een niet-nul SQLPlus-exitcode mag niet als succes verdwijnen.
setup_case sqlplusexit; assess R23 >/dev/null; plan R23 >/dev/null; token=$(approval R23); printf '\nMOCK_RC_validation_DB1=7\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R23 --approved-manifest "$RUN_ROOT/R23/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'SQLPlus-exitcode blijft behouden' 50 $? "$CASE_DIR/apply.out"

# 24. Semantisch foutieve SQL-patchregistratie blokkeert COMPLETE.
setup_case sqlpatchvalidation; assess R24 >/dev/null; plan R24 >/dev/null; token=$(approval R24); printf '\nMOCK_VALIDATION_SQLPATCH_BAD=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R24 --approved-manifest "$RUN_ROOT/R24/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'SQL-patchregistratie inhoudelijk fout' 50 $? "$CASE_DIR/apply.out"

# 25-26. De echte asymmetrische verificatietak accepteert geldig materiaal en weigert een gewijzigd token.
setup_case signedvalid autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; assess R25 >/dev/null; plan R25 >/dev/null; TEST_SIGN_APPROVAL=1; token=$(approval R25); unset TEST_SIGN_APPROVAL; printf '\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R25 --approved-manifest "$RUN_ROOT/R25/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'asymmetrisch ondertekende approval geldig' 0 $? "$CASE_DIR/apply.out"

setup_case signedtamper; assess R26 >/dev/null; plan R26 >/dev/null; TEST_SIGN_APPROVAL=1; token=$(approval R26); unset TEST_SIGN_APPROVAL; printf '\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"; sed -i 's/"approved": true/"approved": false/' "$token"
guard apply --non-interactive --run-id R26 --approved-manifest "$RUN_ROOT/R26/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'gewijzigd ondertekend approval-token' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'approval blokkeert vóór downtime' R26

# 27. Veilige resume na een DB-RU-applyfout die in inventory toch volledig aanwezig blijkt.
setup_case resumesafe; assess R27 >/dev/null; plan R27 >/dev/null; token=$(approval R27); printf '\nMOCK_RC_apply_db_ru=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R27 --approved-manifest "$RUN_ROOT/R27/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1 || true
guard resume --non-interactive --run-id R27 --approved-manifest "$RUN_ROOT/R27/patch_manifest.json" --approval-token "$(approval R27)" >"$CASE_DIR/resume.out" 2>&1; record 'fasegebonden veilige resume' 0 $? "$CASE_DIR/resume.out"

# 28. Een gemanipuleerd per-SID completion-marker blokkeert resume.
setup_case resumemarker multiple_databases; printf 'DB1:%s:Y\nDB2:%s:Y\n' "$HOME_DIR" "$HOME_DIR" >"$ORATAB"; assess R28 >/dev/null; plan R28 >/dev/null; token=$(approval R28); printf '\nMOCK_RC_datapatch_DB2=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R28 --approved-manifest "$RUN_ROOT/R28/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1 || true
sed -i '/^run_id=/d' "$RUN_ROOT/R28/datapatch_DB1.complete"
guard resume --non-interactive --run-id R28 --approved-manifest "$RUN_ROOT/R28/patch_manifest.json" --approval-token "$(approval R28)" >"$CASE_DIR/resume.out" 2>&1; record 'ongeldig completion-marker blokkeert resume' 50 $? "$CASE_DIR/resume.out"

# 29-33. Fail-closed resultaten voor de drie nieuw ingevulde controles.
setup_case recoveryblocked; printf '\nMOCK_CHECK_ORACLE_HOME_RECOVERY=BLOCKED\n' >>"$FIXTURE_ENV"; assess R29; record 'ongeldige rebuild-route blokkeert' 20 $? "$CASE_DIR/R29.out"
setup_case recoveryunknown; printf '\nMOCK_CHECK_ORACLE_HOME_RECOVERY=UNKNOWN\n' >>"$FIXTURE_ENV"; assess R30; record 'onbetrouwbare rebuild-controle is UNKNOWN' 30 $? "$CASE_DIR/R30.out"
setup_case datapumpunknown; printf '\nMOCK_CHECK_DATAPUMP=UNKNOWN\n' >>"$FIXTURE_ENV"; assess R31; record 'onbetrouwbare Data Pump-query is UNKNOWN' 30 $? "$CASE_DIR/R31.out"
setup_case windowblocked; printf '\nMOCK_CHECK_MAINTENANCE_WINDOW=BLOCKED\n' >>"$FIXTURE_ENV"; assess R32; record 'ongeldig onderhoudsvenster blokkeert' 20 $? "$CASE_DIR/R32.out"
setup_case windowunknown; printf '\nMOCK_CHECK_MAINTENANCE_WINDOW=UNKNOWN\n' >>"$FIXTURE_ENV"; assess R33; record 'onbetrouwbaar onderhoudsvenster is UNKNOWN' 30 $? "$CASE_DIR/R33.out"

setup_case applywindowblocked; assess R33A >/dev/null; plan R33A >/dev/null; token=$(approval R33A); printf '\nMOCK_CHECK_MAINTENANCE_WINDOW=BLOCKED\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R33A --approved-manifest "$RUN_ROOT/R33A/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; apply_window_rc=$?
grep -Fq 'BLOCKED|WINDOW_CHANGED|' "$RUN_ROOT/R33A/preapply_findings.psv" || apply_window_rc=99
record 'ongeldig onderhoudsvenster direct voor APPLY blijft BLOCKED' 20 "$apply_window_rc" "$CASE_DIR/apply.out"
assert_no_downtime_started 'ongeldig onderhoudsvenster start geen patchmutatie' R33A

# 34-35. Regressies: RAC OPTION OFF is geen componentfout en readiness selecteert
# de laatste toestand per patch-ID over alle actions/statussen, met behoud van ties.
setup_case sqlregression; assess R34 >/dev/null
# De enkele quotes zoeken bewust naar de letterlijke SQL-tekst v$option.
# shellcheck disable=SC2016
if grep -Fq "status in ('INVALID','LOADING','UPGRADING','DOWNGRADING','REMOVING')" "$RUN_ROOT/R34/inventory.sql" && ! grep -Fq 'v$option' "$RUN_ROOT/R34/inventory.sql"; then record 'RAC OPTION OFF is geen componentfout' 0 0; else record 'RAC OPTION OFF is geen componentfout' 0 1; fi
if grep -Fq 'where x.patch_id=r.patch_id' "$RUN_ROOT/R34/inventory.sql" && ! grep -Fq 'partition by patch_id, action' "$RUN_ROOT/R34/inventory.sql"; then record 'SQLPATCH-readiness selecteert laatste toestand per patch-ID' 0 0; else record 'SQLPATCH-readiness selecteert laatste toestand per patch-ID' 0 1; fi

# 36. Dry-run onderdrukt de read-only assessmentcontroles niet.
setup_case dryrunassess
guard assess --dry-run --non-interactive --target-oracle-home "$HOME_DIR" --run-id R36 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/R36.out" 2>&1
rc=$?; grep -q 'MOCK label=opatch_lsinventory_before' "$RUN_ROOT/R36/inventory_before.txt" || rc=99
record 'dry-run voert read-only assessment werkelijk uit' 10 "$rc" "$CASE_DIR/R36.out"

# 37. Apply-dry-run stopt vóór iedere downtime- of patchmutatie.
setup_case dryrunapply; assess R37 >/dev/null; plan R37 >/dev/null; token=$(approval R37)
guard apply --dry-run --non-interactive --run-id R37 --approved-manifest "$RUN_ROOT/R37/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -q '"state": "03_PLAN_GENERATED"' "$RUN_ROOT/R37/execution_state.json" || rc=99
record 'apply dry-run respecteert mutatiegrens' 0 "$rc" "$CASE_DIR/apply.out"; assert_no_downtime_started 'apply dry-run veroorzaakt geen downtime' R37

setup_case recoveryapproval
(
  base_image="$CASE_DIR/base-image.zip"
  procedure="$CASE_DIR/rebuild.md"
  zip="$OPATCH_ROOT/p6880880_190000_Linux-x86-64.zip"
  mkdir -p "$HOME_DIR/dbs" "$HOME_DIR/network/admin" "$CASE_DIR/recovery-sql" "$CASE_DIR/approvals/RECOVERY"
  printf 'fixture image\n' >"$base_image"
  printf 'fixture procedure\n' >"$procedure"
  printf 'fixture network config\n' >"$HOME_DIR/network/admin/sqlnet.ora"
  printf 'fixture password-file contents\n' >"$HOME_DIR/dbs/orapwDB1"
  printf 'fixture spfile contents\n' >"$HOME_DIR/dbs/spfileDB1.ora"
  printf 'inventory_loc=%s/central_inventory\n' "$CASE_DIR" >"$CASE_DIR/oraInst.loc"
  printf 'SPFILE|%s/dbs/spfileDB1.ora\nDBPROP|DB1|DB1|PRIMARY|READ WRITE|YES\nSERVICES|DB1_APP\n' \
    "$HOME_DIR" >"$CASE_DIR/recovery-sql/DB1.txt"
  printf '#!/bin/bash\nexit 0\n' >"$CASE_DIR/backup-check"
  chmod 0755 "$CASE_DIR/backup-check"
  cat >>"$CONFIG" <<EOF
ORACLE_HOME_RECOVERY_CHECK_COMMAND=$ROOT/checks/check_oracle_home_recovery
RECOVERY_BASE_IMAGE=$base_image
RECOVERY_BASE_IMAGE_SHA256=$(sha256sum "$base_image" | awk '{print $1}')
OPATCH_ZIP_SHA256=$(sha256sum "$zip" | awk '{print $1}')
ORAINST_LOC=$CASE_DIR/oraInst.loc
HOME_RECOVERY_PROCEDURE=$procedure
HOME_REBUILD_MIN_FREE_MB=0
BACKUP_CHECK_COMMAND=$CASE_DIR/backup-check
EOF
  printf '\nMOCK_CHECK_ORACLE_HOME_RECOVERY=EXECUTE\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"
  export ORACLE_BASE_OVERRIDE="$HOME_DIR" RECOVERY_SQL_FIXTURE_DIR="$CASE_DIR/recovery-sql"
  export RECOVERY_OPATCH_ZIP_VERSION_OVERRIDE=12.2.0.1.52
  export OPG_ROOT="$CASE_DIR" OPG_APPROVAL_ROOT="$CASE_DIR/approvals" OPG_CONFIG_FILE="$CONFIG"
  assess RECOVERY
  [[ $? == 10 ]] || exit 91
  plan RECOVERY || exit 92
  TEST_SIGN_APPROVAL=1 approval RECOVERY >/dev/null || exit 93
  cp "$RUN_ROOT/RECOVERY/"{patch_manifest.json,approval.json} "$OPG_APPROVAL_ROOT/RECOVERY"
  bash "$ROOT/oem_approval_check.sh" RECOVERY DB1 "$HOME_DIR" >"$CASE_DIR/approval-check.out" 2>&1 || exit 94
  cmp "$RUN_ROOT/RECOVERY/"{recovery_manifest.json,preapply_recovery_manifest.json} || exit 95

  printf 'gewijzigd inventorybewijs\n' >>"$HOME_DIR/inventory/ContentsXML/oraclehomeproperties.xml"
  bash "$ROOT/oem_approval_check.sh" RECOVERY DB1 "$HOME_DIR" >"$CASE_DIR/recovery-changed.out" 2>&1
  [[ $? == 20 ]] || exit 96
  grep -q '^BLOCKED|HOME_RECOVERY_CHANGED|' "$RUN_ROOT/RECOVERY/preapply_findings.psv" || exit 97
) >"$CASE_DIR/recovery-fixture.out" 2>&1
rc=$?
if (( rc != 0 )); then
  for log in recovery-fixture.out RECOVERY.out RECOVERY.plan.out approval-check.out recovery-changed.out; do
    if [[ -f "$CASE_DIR/$log" ]]; then tail -10 "$CASE_DIR/$log"; fi
  done
fi
record 'ondertekende OEM approval-check accepteert stabiel recoverybewijs en blokkeert bij echte wijziging' 0 "$rc"
assert_no_downtime_started 'OEM approval-check test start geen downtime' RECOVERY

# 38-41. Startup vereist rc=0, alleen ORA-32004, juiste PMON en een verse OPEN-status.
setup_case startupclean; assess R38 >/dev/null; plan R38 >/dev/null; token=$(approval R38)
guard apply --non-interactive --run-id R38 --approved-manifest "$RUN_ROOT/R38/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'startup zonder waarschuwingen' 0 $? "$CASE_DIR/apply.out"

setup_case startupwarning; assess R39 >/dev/null; plan R39 >/dev/null; token=$(approval R39); printf '\nMOCK_STARTUP_ORA32004=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R39 --approved-manifest "$RUN_ROOT/R39/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'startup met uitsluitend ORA-32004' 0 $? "$CASE_DIR/apply.out"

setup_case startuperror; assess R40 >/dev/null; plan R40 >/dev/null; token=$(approval R40); printf "\nMOCK_STARTUP_ERROR='ORA-01034: ORACLE not available'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R40 --approved-manifest "$RUN_ROOT/R40/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'echte ORA-startupfout blijft fataal' 40 $? "$CASE_DIR/apply.out"

setup_case startupnotopen; assess R41 >/dev/null; plan R41 >/dev/null; token=$(approval R41); printf '\nMOCK_STARTUP_OPEN_MODE=MOUNTED\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R41 --approved-manifest "$RUN_ROOT/R41/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'rc nul maar database niet OPEN' 40 $? "$CASE_DIR/apply.out"

setup_case startuppmon; assess R42 >/dev/null; plan R42 >/dev/null; token=$(approval R42); printf '\nMOCK_STARTUP_PMON_PRESENT=false\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R42 --approved-manifest "$RUN_ROOT/R42/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'ontbrekende PMON blokkeert startup' 40 $? "$CASE_DIR/apply.out"

# 43-45. Resume reconstrueert alleen aantoonbare database/listenerprogressie.
setup_case resumestarted; assess R43 >/dev/null; plan R43 >/dev/null; token=$(approval R43); force_partial_start_state R43
guard resume --non-interactive --run-id R43 --approved-manifest "$RUN_ROOT/R43/patch_manifest.json" --approval-token "$(approval R43)" >"$CASE_DIR/resume.out" 2>&1
rc=$?; grep -q '^run_id=R43$' "$RUN_ROOT/R43/startup_DB1.complete" || rc=99; ! grep -q 'label=apply_db_ru\|label=apply_ojvm' "$RUN_ROOT/R43/commands.log" || rc=98
record 'PARTIAL START resume met reeds aanwezige binaries' 0 "$rc" "$CASE_DIR/resume.out"

setup_case resumelistenerwrong; printf '\nLISTENER_READY_TIMEOUT_SECONDS=1\nLISTENER_POLL_SECONDS=1\n' >>"$CONFIG"; assess R44 >/dev/null; plan R44 >/dev/null; token=$(approval R44); force_partial_start_state R44; printf '\nMOCK_LISTENER_WRONG_HOME=true\n' >>"$FIXTURE_ENV"
guard resume --non-interactive --run-id R44 --approved-manifest "$RUN_ROOT/R44/patch_manifest.json" --approval-token "$(approval R44)" >"$CASE_DIR/resume.out" 2>&1; record 'listener uit verkeerde home blokkeert resume' 50 $? "$CASE_DIR/resume.out"

setup_case resumelistenernotready; printf '\nLISTENER_READY_TIMEOUT_SECONDS=1\nLISTENER_POLL_SECONDS=1\n' >>"$CONFIG"; assess R45 >/dev/null; plan R45 >/dev/null; token=$(approval R45); force_partial_start_state R45; printf '\nMOCK_LISTENER_SERVICES_READY=false\n' >>"$FIXTURE_ENV"
guard resume --non-interactive --run-id R45 --approved-manifest "$RUN_ROOT/R45/patch_manifest.json" --approval-token "$(approval R45)" >"$CASE_DIR/resume.out" 2>&1; record 'listener zonder READY-services blokkeert resume' 50 $? "$CASE_DIR/resume.out"

# 46-47. Fasecontext blijft strikt; checksumwerk is zichtbaar en begrensd.
setup_case resumecontext; assess R46 >/dev/null; plan R46 >/dev/null; token=$(approval R46); force_partial_start_state R46; printf 'changed\n' >>"$PATCH_ROOT/JUL2026/39472050/payload.bin"
guard resume --non-interactive --run-id R46 --approved-manifest "$RUN_ROOT/R46/patch_manifest.json" --approval-token "$(approval R46)" >"$CASE_DIR/resume.out" 2>&1; rc=$?; grep -q 'STATIC_CONTEXT_MISMATCH|check=db_patch_tree_sha256' "$RUN_ROOT/R46/commands.log" || rc=99; record 'gewijzigde fasecontext blokkeert resume diagnostisch' 50 "$rc" "$CASE_DIR/resume.out"

setup_case integritylog; assess R47 >/dev/null; rc=$?; grep -q 'INTEGRITY_CHECK_START' "$RUN_ROOT/R47/commands.log" && grep -q 'INTEGRITY_CHECK_END.*status=OK' "$RUN_ROOT/R47/commands.log" || rc=99; record 'checksum start/eindlogging' 10 "$rc" "$CASE_DIR/R47.out"

setup_case integritytimeout; printf '\nINTEGRITY_CHECK_TIMEOUT_SECONDS=1\n' >>"$CONFIG"; printf '\nMOCK_TREE_HASH_DELAY_SECONDS=2\n' >>"$FIXTURE_ENV"; assess R48
rc=$?; grep -q 'INTEGRITY_CHECK_END.*status=TIMEOUT' "$RUN_ROOT/R48/commands.log" || rc=99; record 'checksumtimeout faalt gesloten' 30 "$rc" "$CASE_DIR/R48.out"

# 49-51. Expliciete home- en dry-runregressies plus de begrensde stop-wachtlus.
setup_case startupwronghome; assess R49 >/dev/null; plan R49 >/dev/null; token=$(approval R49); printf '\nMOCK_STARTUP_PMON_WRONG_HOME=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R49 --approved-manifest "$RUN_ROOT/R49/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'PMON uit verkeerde home blokkeert startup' 40 $? "$CASE_DIR/apply.out"

setup_case resumedryrun; assess R50 >/dev/null; plan R50 >/dev/null; token=$(approval R50); force_partial_start_state R50; state_hash_before=$(sha256sum "$RUN_ROOT/R50/execution_state.json" | awk '{print $1}')
guard resume --dry-run --non-interactive --run-id R50 >"$CASE_DIR/resume.out" 2>&1
rc=$?; state_hash_after=$(sha256sum "$RUN_ROOT/R50/execution_state.json" | awk '{print $1}'); [[ "$state_hash_before" == "$state_hash_after" && ! -e "$RUN_ROOT/R50/startup_DB1.complete" ]] || rc=99
record 'resume dry-run wijzigt state en markers niet' 0 "$rc" "$CASE_DIR/resume.out"

# De enkele quotes zoeken bewust naar de letterlijke broncodetekst "$listener".
# shellcheck disable=SC2016
if grep -Fq 'wait_for_listener_stopped "$listener"' "$ROOT/patchGD_guard.sh" && grep -Fq 'LISTENER_STOP_WAIT_END' "$ROOT/patchGD_guard.sh"; then record 'listenerstop gebruikt begrensde geobserveerde wachtlus' 0 0; else record 'listenerstop gebruikt begrensde geobserveerde wachtlus' 0 1; fi

# 52-57. De approval-public-key is vanaf ASSESS een immutable trust-anchor.
setup_case trustmanifest; assess R52 >/dev/null
expected_key_hash=$(sha256sum "$CASE_DIR/approval-public.pem" | awk '{print $1}')
grep -Fq '"approval_public_key_sha256": "'"$expected_key_hash"'"' "$RUN_ROOT/R52/patch_manifest.json"
record 'approval-public-keyhash staat in immutable manifest' 0 $?
manifest_hash_before=$(sha256sum "$RUN_ROOT/R52/patch_manifest.json" | awk '{print $1}'); plan R52 >/dev/null; manifest_hash_after=$(sha256sum "$RUN_ROOT/R52/patch_manifest.json" | awk '{print $1}')
[[ "$manifest_hash_before" == "$manifest_hash_after" ]]; record 'PLAN verandert trust-anchor niet' 0 $?

setup_case trustsame autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; assess R53 >/dev/null; plan R53 >/dev/null; TEST_SIGN_APPROVAL=1; token=$(approval R53); unset TEST_SIGN_APPROVAL; printf '\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"
guard apply --dry-run --non-interactive --run-id R53 --approved-manifest "$RUN_ROOT/R53/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
record 'ongewijzigde approval trust-anchor is PREAPPLY READY' 0 $? "$CASE_DIR/apply.out"

setup_case trustchanged autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; assess R54 >/dev/null; plan R54 >/dev/null
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$CASE_DIR/approval-private.pem" >/dev/null 2>&1
openssl pkey -in "$CASE_DIR/approval-private.pem" -pubout -out "$CASE_DIR/approval-public.pem" >/dev/null 2>&1
TEST_SIGN_APPROVAL=1; token=$(approval R54); unset TEST_SIGN_APPROVAL; printf '\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R54 --approved-manifest "$RUN_ROOT/R54/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'approval public key differs from PLAN trust binding' "$CASE_DIR/apply.out" || rc=99
record 'vervangen key met eigen geldige signatures blijft BLOCKED' 20 "$rc" "$CASE_DIR/apply.out"; assert_no_downtime_started 'trust-anchorwijziging blokkeert vóór downtime' R54

setup_case trustmissing; rm -f -- "$CASE_DIR/approval-public.pem"; assess R55
rc=$?; grep -Fq 'APPROVAL_TRUST_UNAVAILABLE' "$RUN_ROOT/R55/findings.psv" || rc=99; record 'ontbrekende public key blokkeert ASSESS' 20 "$rc" "$CASE_DIR/R55.out"

setup_case trustunreadable; chmod 000 "$CASE_DIR/approval-public.pem"
if [[ -r "$CASE_DIR/approval-public.pem" ]]; then
  # De enkele quotes zoeken bewust naar de letterlijke broncodetekst met variabelenaam.
  # shellcheck disable=SC2016
  grep -Fq '[[ -f "$APPROVAL_PUBLIC_KEY" && -r "$APPROVAL_PUBLIC_KEY" && ! -L "$APPROVAL_PUBLIC_KEY" ]]' "$ROOT/patchGD_guard.sh"; record 'onleesbare public key (statische regressie onder privileged testuser)' 0 $?
else
  assess R56; rc=$?; grep -Fq 'APPROVAL_TRUST_UNAVAILABLE' "$RUN_ROOT/R56/findings.psv" || rc=99; record 'onleesbare public key blokkeert ASSESS' 20 "$rc" "$CASE_DIR/R56.out"
fi

setup_case trustsymlink; key_real="$CASE_DIR/approval-public.real"; mv -- "$CASE_DIR/approval-public.pem" "$key_real"; ln -s "$key_real" "$CASE_DIR/approval-public.pem" 2>/dev/null || true
if [[ -L "$CASE_DIR/approval-public.pem" ]]; then
  assess R57; rc=$?; grep -Fq 'APPROVAL_TRUST_UNAVAILABLE' "$RUN_ROOT/R57/findings.psv" || rc=99; record 'symlink public key blokkeert ASSESS' 20 "$rc" "$CASE_DIR/R57.out"
else
  # De enkele quotes zoeken bewust naar de letterlijke broncodetekst met variabelenaam.
  # shellcheck disable=SC2016
  grep -Fq '! -L "$APPROVAL_PUBLIC_KEY"' "$ROOT/patchGD_guard.sh"; record 'symlink public key (statische regressie op filesystem zonder symlinks)' 0 $?
fi

# Pilot07: PLAN/APPLY gebruiken uitsluitend de manifestgebonden lokale stage.
setup_case localonly autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; enable_local_media; assess R58 >/dev/null; plan R58 >/dev/null; token=$(approval R58); mv "$PATCH_ROOT" "$CASE_DIR/remote.offline"
guard apply --non-interactive --run-id R58 --approved-manifest "$RUN_ROOT/R58/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq '"media_mode": "LOCAL_IMMUTABLE_V2"' "$RUN_ROOT/R58/patch_manifest.json" || rc=99; record 'Pilot07 apply gebruikt lokale immutable media zonder share-fallback' 0 "$rc" "$CASE_DIR/apply.out"

setup_case localspace; enable_local_media
printf '\nMIN_STAGE_FREE_MB=15360\n' >>"$CONFIG"
precheck R-STAGE-PC; rc=$?
grep -Eq '^READY\|STAGE_SPACE\|.*phase=PRECHECK ' "$RUN_ROOT/R-STAGE-PC/findings.psv" || rc=99
record_precheck 'immutable PRECHECK accepteert 5223 MiB bij de standaardrestmarge' 10 "$rc" "$CASE_DIR/R-STAGE-PC.out"
printf '%s\n' "$((2048 * 1024 * 1024))" >"$CASE_DIR/stage-capacity-bytes"
assess R-STAGE-CAP; rc=$?
grep -Eq '^READY\|STAGE_SPACE\|.*phase=ASSESS ' "$RUN_ROOT/R-STAGE-CAP/findings.psv" || rc=99
record 'immutable ASSESS accepteert exact de restmarge' 10 "$rc" "$CASE_DIR/R-STAGE-CAP.out"
plan R-STAGE-CAP >/dev/null; token=$(approval R-STAGE-CAP)
printf '%s\n' "$((2047 * 1024 * 1024))" >"$CASE_DIR/stage-capacity-bytes"
guard apply --non-interactive --run-id R-STAGE-CAP --approved-manifest "$RUN_ROOT/R-STAGE-CAP/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Eq '^BLOCKED\|STAGE_SPACE_CHANGED\|.*phase=PREAPPLY ' "$RUN_ROOT/R-STAGE-CAP/preapply_findings.psv" || rc=99
record 'immutable PREAPPLY blokkeert zodra de vrije ruimte is gedaald' 20 "$rc" "$CASE_DIR/apply.out"
assert_no_downtime_started 'stagecapaciteitsblokkade bereikt geen downtime' R-STAGE-CAP

setup_case localtamper autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; enable_local_media; assess R59 >/dev/null; plan R59 >/dev/null; token=$(approval R59); printf tamper >>"$LOCAL_STAGE/ready/JUL2026/1111111111111111111111111111111111111111111111111111111111111111/media/JUL2026/39472050/payload.bin"
guard apply --non-interactive --run-id R59 --approved-manifest "$RUN_ROOT/R59/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'Pilot07 lokale mediamutatie blokkeert vóór downtime' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'lokale mediamutatie bereikt geen downtime' R59

setup_case localreplace autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; enable_local_media; assess R62 >/dev/null; plan R62 >/dev/null; token=$(approval R62); identity=1111111111111111111111111111111111111111111111111111111111111111
mv "$LOCAL_STAGE/ready/JUL2026/$identity" "$LOCAL_STAGE/ready/JUL2026/${identity}.original"; cp -a "$LOCAL_STAGE/ready/JUL2026/${identity}.original" "$LOCAL_STAGE/ready/JUL2026/$identity"; printf replacement-tamper >>"$LOCAL_STAGE/ready/JUL2026/$identity/media/JUL2026/39472050/payload.bin"
guard apply --non-interactive --run-id R62 --approved-manifest "$RUN_ROOT/R62/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'Pilot07 inhoudelijk vervangen stagepad blokkeert vóór downtime' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'vervangen stagepad bereikt geen downtime' R62

setup_case localpathbinding; enable_local_media
assess R-STAGE-PATH; plan R-STAGE-PATH
token=$(TEST_SIGN_APPROVAL=1 approval R-STAGE-PATH)
printf '\nTEST_REQUIRE_SIGNATURES=true\n' >>"$FIXTURE_ENV"
alternate_stage=$CASE_DIR/alternate-stage
cp -a "$LOCAL_STAGE" "$alternate_stage"
sed -i "s|$LOCAL_STAGE|$alternate_stage|g" "$LOCAL_MEDIA_HELPER"
export OPG_TEST_LOCAL_STAGE_ROOT="$alternate_stage"
guard apply --dry-run --non-interactive --run-id R-STAGE-PATH --approved-manifest "$RUN_ROOT/R-STAGE-PATH/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'STATIC_CONTEXT_MISMATCH|check=local_stage_root' "$RUN_ROOT/R-STAGE-PATH/commands.log" || rc=99
record 'ondertekende run weigert dezelfde media op een andere stage-root' 20 "$rc" "$CASE_DIR/apply.out"
assert_no_downtime_started 'gewijzigde stagebinding bereikt geen downtime' R-STAGE-PATH

setup_case localresume autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; enable_local_media; assess R60 >/dev/null; plan R60 >/dev/null; token=$(approval R60); printf '\nMOCK_RC_apply_db_ru=1\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R60 --approved-manifest "$RUN_ROOT/R60/patch_manifest.json" --approval-token "$token" >/dev/null 2>&1 || true
mv "$PATCH_ROOT" "$CASE_DIR/remote.offline"; sed -i '/MOCK_RC_apply_db_ru=1/d' "$FIXTURE_ENV"
guard resume --non-interactive --run-id R60 --approved-manifest "$RUN_ROOT/R60/patch_manifest.json" --approval-token "$(approval R60)" >"$CASE_DIR/resume.out" 2>&1; rc=$?
record 'Pilot07 resume gebruikt dezelfde lokale stage zonder share' 0 "$rc" "$CASE_DIR/resume.out"

setup_case localkeychange autostart_n; printf 'DBN:%s:N\n' "$HOME_DIR" >"$ORATAB"; enable_local_media; assess R61 >/dev/null; plan R61 >/dev/null; token=$(approval R61); sed -i 's/2222222222222222222222222222222222222222222222222222222222222222/3333333333333333333333333333333333333333333333333333333333333333/' "$LOCAL_MEDIA_HELPER"
guard apply --non-interactive --run-id R61 --approved-manifest "$RUN_ROOT/R61/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'Pilot07 gewijzigde artifact-keyidentiteit blokkeert vóór downtime' 20 $? "$CASE_DIR/apply.out"; assert_no_downtime_started 'artifact-keywijziging bereikt geen downtime' R61

unset OPG_TEST_LOCAL_STAGE_ROOT OPG_TEST_MEDIA_STAGE_HELPER

# P0-contract: user-PDB's staan tijdens datapatch READ WRITE. Daarna wordt de
# oorspronkelijke state idempotent hersteld en opnieuw uit de database gelezen.
setup_case pdbalreadyrw; assess R63 >/dev/null; plan R63 >/dev/null; token=$(approval R63); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=READ WRITE'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R63 --approved-manifest "$RUN_ROOT/R63/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; ! grep -qi '^alter pluggable database' "$RUN_ROOT/R63/prepare_datapatch_pdb_DB1.sql" || rc=99; ! grep -qi '^alter pluggable database' "$RUN_ROOT/R63/restore_pdb_DB1.sql" || rc=98
record 'PDB reeds READ WRITE blijft UNCHANGED zonder ALTER' 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbmountedtorw; assess R64 >/dev/null; plan R64 >/dev/null; token=$(approval R64); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R64 --approved-manifest "$RUN_ROOT/R64/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx 'alter pluggable database "PDB1" open read write;' "$RUN_ROOT/R64/prepare_datapatch_pdb_DB1.sql" || rc=99; ! grep -qi '^alter pluggable database' "$RUN_ROOT/R64/restore_pdb_DB1.sql" || rc=98
record 'PDB MOUNTED wordt vóór datapatch gericht READ WRITE' 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbalreadyro; sed -i 's/PDB1=READ WRITE/PDB1=READ ONLY/' "$CASE_DIR/fixture/database_inventory.csv"; assess R65 >/dev/null; plan R65 >/dev/null; token=$(approval R65); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=READ ONLY'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R65 --approved-manifest "$RUN_ROOT/R65/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx 'alter pluggable database "PDB1" open read write;' "$RUN_ROOT/R65/prepare_datapatch_pdb_DB1.sql" || rc=99; grep -Fqx 'alter pluggable database "PDB1" open read only;' "$RUN_ROOT/R65/restore_pdb_DB1.sql" || rc=98
record 'PDB READ ONLY wordt tijdelijk READ WRITE en daarna READ ONLY' 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbalreadymounted; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess R66 >/dev/null; plan R66 >/dev/null; token=$(approval R66); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R66 --approved-manifest "$RUN_ROOT/R66/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx 'alter pluggable database "PDB1" open read write;' "$RUN_ROOT/R66/prepare_datapatch_pdb_DB1.sql" || rc=99; grep -Fqx 'alter pluggable database "PDB1" close immediate;' "$RUN_ROOT/R66/restore_pdb_DB1.sql" || rc=98
record 'PDB oorspronkelijk MOUNTED wordt na datapatch weer MOUNTED' 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbfinalmismatch; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess R67 >/dev/null; plan R67 >/dev/null; token=$(approval R67); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\nMOCK_PDB_RESTORE_FINAL_STATES='PDB1=READ WRITE'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R67 --approved-manifest "$RUN_ROOT/R67/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; [[ -e "$RUN_ROOT/R67/datapatch_DB1.log" ]] || rc=99; grep -Fq '"phase": "RESTORE_PDB"' "$RUN_ROOT/R67/execution_state.json" || rc=98
record 'afwijkende PDB-eindstate na datapatch faalt gesloten' 50 "$rc" "$CASE_DIR/apply.out"

setup_case pdbseed; assess R68 >/dev/null; plan R68 >/dev/null; token=$(approval R68); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=READ WRITE'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R68 --approved-manifest "$RUN_ROOT/R68/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'where con_id > 2' "$RUN_ROOT/R68/pdb_state_DB1.sql" || rc=99; ! grep -Fq "PDB\$SEED" "$RUN_ROOT/R68/restore_pdb_DB1.sql" || rc=98
record "PDB\$SEED blijft buiten restore-mutaties" 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbmultiple; sed -i 's/PDB1=READ WRITE/PDB1=READ WRITE;PDB2=READ ONLY/' "$CASE_DIR/fixture/database_inventory.csv"; assess R69 >/dev/null; plan R69 >/dev/null; token=$(approval R69); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED;PDB2=READ ONLY'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R69 --approved-manifest "$RUN_ROOT/R69/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx 'alter pluggable database "PDB1" open read write;' "$RUN_ROOT/R69/prepare_datapatch_pdb_DB1.sql" || rc=99; grep -Fqx 'alter pluggable database "PDB2" open read write;' "$RUN_ROOT/R69/prepare_datapatch_pdb_DB1.sql" || rc=98; grep -Fqx 'alter pluggable database "PDB2" open read only;' "$RUN_ROOT/R69/restore_pdb_DB1.sql" || rc=97
record 'multiple PDBs tijdelijk READ WRITE en exact hersteld' 0 "$rc" "$CASE_DIR/apply.out"

setup_case pdbrace65019; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess R70 >/dev/null; plan R70 >/dev/null; token=$(approval R70); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\nMOCK_RC_restore_pdb_DB1=1\nMOCK_PDB_RESTORE_FINAL_STATES='PDB1=MOUNTED'\nMOCK_PDB_RESTORE_ERROR='ORA-65019: pluggable database PDB1 already open'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id R70 --approved-manifest "$RUN_ROOT/R70/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'ORA-65019' "$RUN_ROOT/R70/restore_pdb_DB1.log" || rc=99; grep -Fq 'PDB_RESTORE_COMMAND_FAILED_BUT_FINAL_STATE_VERIFIED' "$RUN_ROOT/R70/commands.log" || rc=98
record 'ORA-65019 met exact correcte verse eindstate blijft idempotent' 0 "$rc" "$CASE_DIR/apply.out"

# P0: exacte expected-container x expected-patch cardinaliteit.
p0_ts=20260830120000000000
p0_root_ru="CDB_SQLPATCH|1|CDB\$ROOT|39472050|APPLY|SUCCESS|${p0_ts}"
p0_root_ojvm="CDB_SQLPATCH|1|CDB\$ROOT|39222882|APPLY|SUCCESS|${p0_ts}"
p0_pdb1_ru="CDB_SQLPATCH|3|PDB1|39472050|APPLY|SUCCESS|${p0_ts}"
p0_pdb1_ojvm="CDB_SQLPATCH|3|PDB1|39222882|APPLY|SUCCESS|${p0_ts}"

setup_case p0noncdb; sed -i 's/"YES","PDB1=READ WRITE"/"NO",""/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R1 >/dev/null; plan P0R1 >/dev/null; token=$(approval P0R1)
guard apply --non-interactive --run-id P0R1 --approved-manifest "$RUN_ROOT/P0R1/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
record 'P0 non-CDB behoudt geldige datapatch-flow' 0 $? "$CASE_DIR/apply.out"

setup_case p0rootonly; sed -i 's/"PDB1=READ WRITE"/""/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R2 >/dev/null; plan P0R2 >/dev/null; token=$(approval P0R2)
guard apply --non-interactive --run-id P0R2 --approved-manifest "$RUN_ROOT/P0R2/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx "1|CDB\$ROOT" "$RUN_ROOT/P0R2/datapatch_expected_containers_DB1.psv" || rc=99; record "P0 CDB met alleen CDB\$ROOT slaagt" 0 "$rc" "$CASE_DIR/apply.out"

setup_case p0multiopen; sed -i 's/PDB1=READ WRITE/PDB1=READ WRITE;PDB2=READ WRITE/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R3 >/dev/null; plan P0R3 >/dev/null; token=$(approval P0R3)
guard apply --non-interactive --run-id P0R3 --approved-manifest "$RUN_ROOT/P0R3/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; [[ $(grep -c '^CDB_SQLPATCH|' "$RUN_ROOT/P0R3/datapatch_sqlpatch_DB1.log") -eq 6 ]] || rc=99; record 'P0 meerdere OPEN PDBs hebben RU overal SUCCESS' 0 "$rc" "$CASE_DIR/apply.out"

setup_case p0ruojvm; assess P0R4 >/dev/null; plan P0R4 >/dev/null; token=$(approval P0R4)
guard apply --non-interactive --run-id P0R4 --approved-manifest "$RUN_ROOT/P0R4/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'result=PASS|containers=2|patches=2' "$RUN_ROOT/P0R4/commands.log" || rc=99; record 'P0 RU en OJVM slagen voor iedere container' 0 "$rc" "$CASE_DIR/apply.out"

setup_case p0mounted; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R5 >/dev/null; plan P0R5 >/dev/null; token=$(approval P0R5); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id P0R5 --approved-manifest "$RUN_ROOT/P0R5/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fqx 'alter pluggable database "PDB1" open read write;' "$RUN_ROOT/P0R5/prepare_datapatch_pdb_DB1.sql" || rc=99; grep -Fqx 'alter pluggable database "PDB1" close immediate;' "$RUN_ROOT/P0R5/restore_pdb_DB1.sql" || rc=98; grep -Fqx 'PDB_STATE|PDB1|MOUNTED' "$RUN_ROOT/P0R5/pdb_state_after_DB1.log" || rc=97
record 'P0 oorspronkelijk MOUNTED wordt gepatcht en exact hersteld' 0 "$rc" "$CASE_DIR/apply.out"

setup_case p0missingru; assess P0R6 >/dev/null; plan P0R6 >/dev/null; token=$(approval P0R6); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm};${p0_pdb1_ojvm}"
guard apply --non-interactive --run-id P0R6 --approved-manifest "$RUN_ROOT/P0R6/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 ontbrekende RU voor één PDB faalt gesloten' 50 $? "$CASE_DIR/apply.out"

# Permanente reproductie van de oorspronkelijke false-PASS: root is volledig,
# maar de verwachte PDB mist OJVM. De oude generieke greps zouden beide patch-ID's zien.
setup_case p0originalfalsepass; assess P0R7 >/dev/null; plan P0R7 >/dev/null; token=$(approval P0R7); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm};${p0_pdb1_ru}"
guard apply --non-interactive --run-id P0R7 --approved-manifest "$RUN_ROOT/P0R7/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'container=PDB1|con_id=3|patch_type=OJVM|patch_id=39222882|status=MISSING' "$RUN_ROOT/P0R7/commands.log" || rc=99; record 'P0 oorspronkelijke false-PASS mist OJVM en faalt gesloten' 50 "$rc" "$CASE_DIR/apply.out"

setup_case p0missingpdb; assess P0R8 >/dev/null; plan P0R8 >/dev/null; token=$(approval P0R8); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm}"
guard apply --non-interactive --run-id P0R8 --approved-manifest "$RUN_ROOT/P0R8/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 volledig ontbrekende PDB faalt gesloten' 50 $? "$CASE_DIR/apply.out"

setup_case p0badstatus; assess P0R9 >/dev/null; plan P0R9 >/dev/null; token=$(approval P0R9); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm};${p0_pdb1_ru};CDB_SQLPATCH|3|PDB1|39222882|APPLY|WITH ERRORS|${p0_ts}"
guard apply --non-interactive --run-id P0R9 --approved-manifest "$RUN_ROOT/P0R9/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 laatste status niet SUCCESS faalt gesloten' 50 $? "$CASE_DIR/apply.out"

setup_case p0duplicate; assess P0R10 >/dev/null; plan P0R10 >/dev/null; token=$(approval P0R10); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm};${p0_pdb1_ru};${p0_pdb1_ojvm};${p0_pdb1_ojvm}"
guard apply --non-interactive --run-id P0R10 --approved-manifest "$RUN_ROOT/P0R10/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 dubbele container-patchregistratie is ambigu en faalt' 50 $? "$CASE_DIR/apply.out"

setup_case p0badconid; assess P0R11 >/dev/null; plan P0R11 >/dev/null; token=$(approval P0R11); mock_datapatch_sqlpatch_rows "${p0_root_ru};${p0_root_ojvm};CDB_SQLPATCH|X|PDB1|39472050|APPLY|SUCCESS|${p0_ts};${p0_pdb1_ojvm}"
guard apply --non-interactive --run-id P0R11 --approved-manifest "$RUN_ROOT/P0R11/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 onparseerbare con_id faalt gesloten' 50 $? "$CASE_DIR/apply.out"

setup_case p0unknownset; assess P0R12 >/dev/null; plan P0R12 >/dev/null; token=$(approval P0R12); printf "\nMOCK_DATAPATCH_CONTAINER_ROWS='DATAPATCH_CONTAINER|1|CDB\$ROOT|READ WRITE'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id P0R12 --approved-manifest "$RUN_ROOT/P0R12/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 onbetrouwbare verwachte containerset faalt gesloten' 50 $? "$CASE_DIR/apply.out"

setup_case p0openfail; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R13 >/dev/null; plan P0R13 >/dev/null; token=$(approval P0R13); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\nMOCK_RC_prepare_datapatch_pdb_DB1=1\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id P0R13 --approved-manifest "$RUN_ROOT/P0R13/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 noodzakelijke PDB kan niet worden geopend en faalt gesloten' 50 $? "$CASE_DIR/apply.out"

setup_case p0restorefail; sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"; assess P0R14 >/dev/null; plan P0R14 >/dev/null; token=$(approval P0R14); printf "\nMOCK_PDB_CURRENT_STATES='PDB1=MOUNTED'\nMOCK_PDB_RESTORE_FINAL_STATES='PDB1=READ WRITE'\n" >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id P0R14 --approved-manifest "$RUN_ROOT/P0R14/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/apply.out" 2>&1; record 'P0 oorspronkelijke PDB-state kan niet worden hersteld en faalt gesloten' 50 $? "$CASE_DIR/apply.out"

# PRECHECK gebruikt exact de bestaande assessmentfunctie, maar publiceert geen
# formele state of manifest en kan daardoor nooit een APPLY autoriseren.
setup_case precheckready
(
  # De productiefixture bevat bewust een verplichte CONDITIONAL voor home
  # recovery. Valideer READY daarom rechtstreeks via dezelfde statusengine.
  # shellcheck source=project/lib/opg_core.sh
  source "$ROOT/lib/opg_core.sh"
  # De ingeladen statusfunctie leest deze variabelen indirect.
  # shellcheck disable=SC2034
  BLOCKED_COUNT=0 UNKNOWN_COUNT=0 CONDITIONAL_COUNT=0
  opg_determine_assessment_status
  [[ "$ASSESSMENT_STATUS" == READY && "$ASSESSMENT_EXIT" == 0 ]]
)
record 'PRECHECK READY-classificatie gebruikt bestaande assessmentstatus' 0 $?

setup_case precheckconditional; precheck PC1; rc=$?
[[ ! -e "$RUN_ROOT/PC1/execution_state.json" && ! -e "$RUN_ROOT/PC1/patch_manifest.json" && ! -e "$RUN_ROOT/PC1/approval.json" ]] || rc=99
grep -Fq 'CONDITIONAL|HOME_RECOVERY_REBUILD_VERIFIED|' "$RUN_ROOT/PC1/findings.psv" || rc=98
record_precheck 'PRECHECK CONDITIONAL zonder formele state/approval' 10 "$rc" "$CASE_DIR/PC1.out"
summary_rc=0
for summary_id in PATCH_CONFLICT_READINESS TOPOLOGY_READINESS DATABASE_RUNTIME_READINESS LISTENER_READINESS INVALID_OBJECT_READINESS DATAPUMP_READINESS DATAGUARD_READINESS CAPACITY_READINESS RUN_COORDINATION_READINESS MAINTENANCE_WINDOW_READINESS; do
  grep -Fq "OPG_PRECHECK_FINDING|run_id=PC1|severity=READY|id=${summary_id}" "$CASE_DIR/PC1.out" || summary_rc=99
done
record 'succesvolle PRECHECK-controles tonen compacte READY-summary' 0 "$summary_rc"

platform_identity() {
  local definition
  definition=$(sed -n '/^read_os_release() {$/,/^}$/p' "$ROOT/patchGD_guard.sh") || return 1
  bash -c "$definition"$'\n''read_os_release "$1"' _ "$1"
}
printf 'ID="ol"\nVERSION_ID="7.9"\n' >"$CASE_DIR/os-release"
[[ $(platform_identity "$CASE_DIR/os-release") == 'ol|7.9' ]]
record 'os-release levert de exacte OL7-identiteit' 0 $?
printf 'ID=rhel\n' >>"$CASE_DIR/os-release"
platform_identity "$CASE_DIR/os-release" >/dev/null
record 'Dubbele os-release-identiteit wordt geweigerd' 1 $?

while IFS='|' read -r label id version arch kernel expected finding; do
  setup_case "platform-$label"
  printf '\nMOCK_OS_ID=%s\nMOCK_OS_VERSION=%s\nMOCK_ARCH=%s\nMOCK_KERNEL_RELEASE=%s\n' \
    "$id" "$version" "$arch" "$kernel" >>"$FIXTURE_ENV"
  precheck PLATFORM; rc=$?
  grep -Fxq "kernel=$kernel" "$RUN_ROOT/PLATFORM/host_info.txt" || rc=99
  if [[ -n "$finding" ]]; then
    grep -Fq "BLOCKED|$finding|" "$RUN_ROOT/PLATFORM/findings.psv" || rc=98
  elif grep -Eq 'BLOCKED\|(OS_UNSUPPORTED|ARCH_UNSUPPORTED)\|' "$RUN_ROOT/PLATFORM/findings.psv"; then
    rc=97
  fi
  record_precheck "PRECHECK-platform $label" "$expected" "$rc" "$CASE_DIR/PLATFORM.out"
done <<'EOF'
OL7-UEK6|ol|7.9|x86_64|5.4.17-2136.338.4.2.el7uek.x86_64|10|
OL7-UEK6-minimum|ol|7.9|x86_64|5.4.17-2011.4.4.el7uek.x86_64|10|
OL8|ol|8.10|x86_64|5.4.17-2136.300.7.el8uek.x86_64|10|
OL9|ol|9.6|x86_64|5.15.0-300.163.18.el9uek.x86_64|10|
OL9-zonder-kernelbewijs|ol|9.6|x86_64||10|
OL7-RHCK|ol|7.9|x86_64|3.10.0-1160.119.1.el7.x86_64|20|OS_UNSUPPORTED
OL7-oude-UEK6|ol|7.9|x86_64|5.4.17-2011.4.3.el7uek.x86_64|20|OS_UNSUPPORTED
OL7-andere-kernelreeks|ol|7.9|x86_64|5.15.0-300.163.18.el7uek.x86_64|20|OS_UNSUPPORTED
OL7-ARM|ol|7.9|aarch64|5.4.17-2011.4.4.el7uek.x86_64|20|ARCH_UNSUPPORTED
OL7-afwijkende-kernelsuffix|ol|7.9|x86_64|5.4.17-2011.4.4.el7uek.x86_64.debug|20|OS_UNSUPPORTED
OL7-kernel-onbekend|ol|7.9|x86_64||20|OS_UNSUPPORTED
OL7-oude-release|ol|7.8|x86_64|5.4.17-2011.4.4.el7uek.x86_64|20|OS_UNSUPPORTED
RHEL7|rhel|7.9|x86_64|5.4.17-2011.4.4.el7uek.x86_64|20|OS_UNSUPPORTED
OL9-ARM|ol|9.6|aarch64|5.15.0-300.163.18.el9uek.aarch64|20|ARCH_UNSUPPORTED
OL10|ol|10.0|x86_64|6.12.0-100.el10uek.x86_64|20|OS_UNSUPPORTED
EOF

setup_case platform-apply
printf '\nMOCK_OS_VERSION=7.9\nMOCK_KERNEL_RELEASE=5.4.17-2136.338.4.2.el7uek.x86_64\n' >>"$FIXTURE_ENV"
assess PLATFORM-APPLY; rc=$?
record 'ASSESS accepteert OL7.9 met UEK6' 10 "$rc" "$CASE_DIR/PLATFORM-APPLY.out"
plan PLATFORM-APPLY; token=$(approval PLATFORM-APPLY)
guard apply --dry-run --non-interactive --run-id PLATFORM-APPLY \
  --approved-manifest "$RUN_ROOT/PLATFORM-APPLY/patch_manifest.json" --approval-token "$token" \
  >"$CASE_DIR/platform-apply.out" 2>&1; rc=$?
record 'PREAPPLY accepteert OL7.9 met UEK6 in dry-run' 0 "$rc" "$CASE_DIR/platform-apply.out"
printf '\nMOCK_KERNEL_RELEASE=3.10.0-1160.119.1.el7.x86_64\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id PLATFORM-APPLY \
  --approved-manifest "$RUN_ROOT/PLATFORM-APPLY/patch_manifest.json" --approval-token "$token" \
  >"$CASE_DIR/platform-apply.out" 2>&1; rc=$?
grep -Fq 'BLOCKED|PLATFORM_CHANGED|' "$RUN_ROOT/PLATFORM-APPLY/preapply_findings.psv" || rc=99
record 'PREAPPLY blokkeert een niet-ondersteunde kernel' 20 "$rc" "$CASE_DIR/platform-apply.out"
assert_no_downtime_started 'Niet-ondersteunde OL7-kernel start geen downtime' PLATFORM-APPLY

setup_case preapply-evidence-write
assess EVIDENCE-WRITE; plan EVIDENCE-WRITE; token=$(approval EVIDENCE-WRITE)
mock_bin="$CASE_DIR/mock-bin"; mkdir "$mock_bin"
cat >"$mock_bin/mv" <<'EOF'
#!/bin/bash
[[ ${!#} != */preapply_assessment.json ]] || exit 1
exec /usr/bin/mv "$@"
EOF
chmod 0750 "$mock_bin/mv"
sed -i "s|^SAFE_PATH=.*|SAFE_PATH=$mock_bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin|" "$CONFIG"
guard apply --non-interactive --run-id EVIDENCE-WRITE \
  --approved-manifest "$RUN_ROOT/EVIDENCE-WRITE/patch_manifest.json" --approval-token "$token" \
  >"$CASE_DIR/preapply-evidence.out" 2>&1; rc=$?
grep -Fq 'PREAPPLY_EVIDENCE_WRITE_FAILED' "$CASE_DIR/preapply-evidence.out" || rc=99
record 'PREAPPLY blokkeert bij mislukte evidencepublicatie' 30 "$rc" "$CASE_DIR/preapply-evidence.out"
assert_no_downtime_started 'Mislukte PREAPPLY-evidencepublicatie start geen downtime' EVIDENCE-WRITE

setup_case ojvm-perl
perl_check_bin="$CASE_DIR/opatch-path"
perl_check_lib="$CASE_DIR/perl-lib"
mkdir -p "$perl_check_bin" "$perl_check_lib"
ln -s -- "$(type -P perl)" "$perl_check_bin/perl"
printf '\nSAFE_PATH=%s:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n' "$perl_check_bin" >>"$CONFIG"
printf '\nMOCK_EXECUTE_OJVM_PERL_CHECK=true\nMOCK_OS_VERSION=9.6\n' >>"$FIXTURE_ENV"

PERL5LIB="$perl_check_lib" PERL5OPT='' precheck PERL-OK; rc=$?
perl_evidence="$RUN_ROOT/PERL-OK/ojvm_perl.log"
grep -Fq 'severity=READY|id=OJVM_PERL_FILE_COPY|' "$CASE_DIR/PERL-OK.out" &&
  grep -Fxq "perl_executable=$perl_check_bin/perl" "$perl_evidence" &&
  grep -Fxq "PERL5LIB=$perl_check_lib" "$perl_evidence" &&
  grep -Eq '^perl_version=[0-9]+\.[0-9]+\.[0-9]+$' "$perl_evidence" &&
  grep -Fxq 'file_copy_import=OK' "$perl_evidence" || rc=99
record_precheck 'PRECHECK importeert File::Copy met Perl uit het OPatch-PATH' 10 "$rc" "$CASE_DIR/PERL-OK.out"

# Laat dezelfde Perl het bestand als ontbrekend ervaren zonder de host aan te passen.
cat >"$perl_check_lib/WithoutFileCopy.pm" <<'EOF'
package WithoutFileCopy;
@INC = grep { !-e "$_/File/Copy.pm" } @INC;
1;
EOF
PERL5LIB="$perl_check_lib" PERL5OPT=-MWithoutFileCopy precheck PERL-MISSING-MODULE; rc=$?
grep -Fq 'severity=BLOCKED|id=OJVM_PERL_FILE_COPY|message=' "$CASE_DIR/PERL-MISSING-MODULE.out" &&
  grep -Fq "Can't locate File/Copy.pm" "$RUN_ROOT/PERL-MISSING-MODULE/ojvm_perl.log" || rc=99
record_precheck 'PRECHECK blokkeert wanneer File::Copy ontbreekt' 20 "$rc" "$CASE_DIR/PERL-MISSING-MODULE.out"

mkdir -p "$perl_check_lib/File"
cat >"$perl_check_lib/File/Copy.pm" <<'EOF'
package File::Copy;
sub import { die "File::Copy import failed in test fixture\n"; }
1;
EOF
PERL5LIB="$perl_check_lib" PERL5OPT='' precheck PERL-BROKEN-IMPORT; rc=$?
grep -Fq 'BLOCKED|OJVM_PERL_FILE_COPY|' "$RUN_ROOT/PERL-BROKEN-IMPORT/findings.psv" &&
  grep -Fxq 'File::Copy import failed in test fixture' "$RUN_ROOT/PERL-BROKEN-IMPORT/ojvm_perl.log" || rc=99
record_precheck 'PRECHECK blokkeert wanneer de aanwezige module niet importeert' 20 "$rc" "$CASE_DIR/PERL-BROKEN-IMPORT.out"
rm -- "$perl_check_lib/File/Copy.pm"

PERL5LIB="$perl_check_lib" PERL5OPT='' assess PERL-APPLY
plan PERL-APPLY; token=$(approval PERL-APPLY)
PERL5LIB="$perl_check_lib" PERL5OPT=-MWithoutFileCopy guard apply --non-interactive --run-id PERL-APPLY \
  --approved-manifest "$RUN_ROOT/PERL-APPLY/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/perl-apply.out" 2>&1; rc=$?
grep -Fq '|status=BLOCKED|phase=PREAPPLY|' "$CASE_DIR/perl-apply.out" &&
  grep -Fq 'BLOCKED|OJVM_PERL_FILE_COPY|' "$RUN_ROOT/PERL-APPLY/preapply_findings.psv" &&
  grep -Fq "Can't locate File/Copy.pm" "$RUN_ROOT/PERL-APPLY/preapply_ojvm_perl.log" &&
  ! grep -Eq 'COMMAND_START\|label=(shutdown_|listener_stop_|apply_db_ru\||apply_ojvm\|)' "$RUN_ROOT/PERL-APPLY/commands.log" || rc=99
record 'PREAPPLY blokkeert een goedgekeurde run wanneer File::Copy verdwijnt' 20 "$rc" "$CASE_DIR/perl-apply.out"
assert_no_downtime_started 'PREAPPLY met ontbrekende File::Copy start geen downtime' PERL-APPLY

setup_case ojvm-perl-absent
perl_free_bin="$CASE_DIR/no-perl-bin"
mkdir -p "$perl_free_bin" "$HOME_DIR/perl/bin"
ln -s -- "$(type -P perl)" "$HOME_DIR/perl/bin/perl"
perl_free_tools=()
for tool_path in /usr/bin/*; do
  [[ ${tool_path##*/} == perl ]] || perl_free_tools+=("$tool_path")
done
ln -s -t "$perl_free_bin" -- "${perl_free_tools[@]}"
printf '\nSAFE_PATH=%s\n' "$perl_free_bin" >>"$CONFIG"
printf '\nMOCK_EXECUTE_OJVM_PERL_CHECK=true\n' >>"$FIXTURE_ENV"
precheck PERL-MISSING; rc=$?
perl_evidence="$RUN_ROOT/PERL-MISSING/ojvm_perl.log"
grep -Fq 'BLOCKED|OJVM_PERL_FILE_COPY|' "$RUN_ROOT/PERL-MISSING/findings.psv" &&
  grep -Fxq 'perl_version=unavailable' "$perl_evidence" &&
  grep -Fxq 'file_copy_exit_code=127' "$perl_evidence" || rc=99
record_precheck 'PRECHECK blokkeert wanneer Perl ontbreekt op het OPatch-PATH' 20 "$rc" "$CASE_DIR/PERL-MISSING.out"

setup_case precheckalreadypatched
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|37960098|APPLY|WITH ERRORS|20200101120000000000;SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
EOF
precheck PA1; rc=$?
grep -Fq 'READY|TARGET_PATCHLEVEL_ALREADY_APPLIED|De verwachte DB-RU en OJVM zijn al geïnstalleerd en staan voor iedere database op APPLY/SUCCESS.|' "$RUN_ROOT/PA1/findings.psv" || rc=99
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PA1|severity=READY|id=TARGET_PATCHLEVEL_ALREADY_APPLIED|message=De verwachte DB-RU en OJVM zijn al geïnstalleerd en staan voor iedere database op APPLY/SUCCESS.' "$CASE_DIR/PA1.out" || rc=98
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PA1|severity=READY|id=TARGET_PATCHLEVEL_READINESS' "$CASE_DIR/PA1.out" || rc=97
grep -Fq 'READY|REGISTRY_SQLPATCH_READINESS|' "$RUN_ROOT/PA1/precheck_summary.psv" || rc=95
grep -Fq 'BLOCKED|SQLPATCH_ERROR|' "$RUN_ROOT/PA1/findings.psv" && rc=94
grep -Fqx '1|CDB$ROOT' "$RUN_ROOT/PA1/datapatch_expected_containers_DB1.psv" || rc=93
grep -Fqx '3|PDB1' "$RUN_ROOT/PA1/datapatch_expected_containers_DB1.psv" || rc=92
[[ $(grep -c '^CDB_SQLPATCH|' "$RUN_ROOT/PA1/datapatch_sqlpatch_DB1.log") -eq 4 ]] || rc=91
[[ ! -e "$RUN_ROOT/PA1/execution_state.json" && ! -e "$RUN_ROOT/PA1/patch_manifest.json" ]] || rc=96
record_precheck 'PRECHECK rapporteert volledig actieve cycle expliciet als reeds toegepast' 10 "$rc" "$CASE_DIR/PA1.out"

setup_case precheckalreadypatchednoncdb
sed -i 's/"YES","PDB1=READ WRITE"/"NO",""/' "$CASE_DIR/fixture/database_inventory.csv"
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
EOF
precheck PA-NONCDB; rc=$?
grep -Fq 'READY|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-NONCDB/findings.psv" || rc=99
record_precheck 'non-CDB volledig target behoudt ALREADY_APPLIED' 10 "$rc" "$CASE_DIR/PA-NONCDB.out"

setup_case precheckcdbmissingru
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
MOCK_DATAPATCH_SQLPATCH_ROWS='CDB_SQLPATCH|1|CDB$ROOT|39472050|APPLY|SUCCESS|20260901090000000000;CDB_SQLPATCH|1|CDB$ROOT|39222882|APPLY|SUCCESS|20260901090100000000;CDB_SQLPATCH|3|PDB1|39222882|APPLY|SUCCESS|20260901090100000000'
EOF
precheck PA-CDB-MISSING-RU; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCHLEVEL_SQL_INCOMPLETE|' "$RUN_ROOT/PA-CDB-MISSING-RU/findings.psv" || rc=99
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-CDB-MISSING-RU/findings.psv" && rc=98
record_precheck 'CDB-PDB zonder RU is niet ALREADY_APPLIED' 20 "$rc" "$CASE_DIR/PA-CDB-MISSING-RU.out"

setup_case assesscdbmissingojvm
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
MOCK_DATAPATCH_SQLPATCH_ROWS='CDB_SQLPATCH|1|CDB$ROOT|39472050|APPLY|SUCCESS|20260901090000000000;CDB_SQLPATCH|1|CDB$ROOT|39222882|APPLY|SUCCESS|20260901090100000000;CDB_SQLPATCH|3|PDB1|39472050|APPLY|SUCCESS|20260901090000000000'
EOF
assess PA-CDB-MISSING-OJVM; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCHLEVEL_SQL_INCOMPLETE|' "$RUN_ROOT/PA-CDB-MISSING-OJVM/findings.psv" || rc=99
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-CDB-MISSING-OJVM/findings.psv" && rc=98
record 'CDB-PDB zonder OJVM blokkeert ASSESS als SQL_INCOMPLETE' 20 "$rc" "$CASE_DIR/PA-CDB-MISSING-OJVM.out"

setup_case precheckcdbclosed
sed -i 's/PDB1=READ WRITE/PDB1=MOUNTED/' "$CASE_DIR/fixture/database_inventory.csv"
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
EOF
precheck PA-CDB-CLOSED; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCHLEVEL_SQL_INCOMPLETE|' "$RUN_ROOT/PA-CDB-CLOSED/findings.psv" || rc=99
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-CDB-CLOSED/findings.psv" && rc=98
record_precheck 'gesloten verwachte PDB is niet ALREADY_APPLIED' 20 "$rc" "$CASE_DIR/PA-CDB-CLOSED.out"

setup_case assesscdbconflict
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
MOCK_DATAPATCH_SQLPATCH_ROWS='CDB_SQLPATCH|1|CDB$ROOT|39472050|APPLY|SUCCESS|20260901090000000000;CDB_SQLPATCH|1|CDB$ROOT|39222882|APPLY|SUCCESS|20260901090100000000;CDB_SQLPATCH|3|PDB1|39472050|APPLY|SUCCESS|20260901090000000000;CDB_SQLPATCH|3|PDB1|39222882|APPLY|SUCCESS|20260901090100000000;CDB_SQLPATCH|3|PDB1|39222882|ROLLBACK|WITH ERRORS|20260901090100000000'
EOF
assess PA-CDB-CONFLICT; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCHLEVEL_SQL_INCOMPLETE|' "$RUN_ROOT/PA-CDB-CONFLICT/findings.psv" || rc=99
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-CDB-CONFLICT/findings.psv" && rc=98
record 'conflicterende CDB SQLPATCH-records falen gesloten' 20 "$rc" "$CASE_DIR/PA-CDB-CONFLICT.out"

setup_case prechecksupersededhistory
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE_ROWS='Patch 39034528 : applied;Patch 38906621 : applied'
MOCK_SQLPATCH_BEFORE='SQLPATCH|37960098|APPLY|WITH ERRORS|20200101120000000000;SQLPATCH|39034528|APPLY|SUCCESS|20260901090000000000;SQLPATCH|38906621|APPLY|SUCCESS|20260901090100000000;SQLPATCH|39472050|ROLLBACK|SUCCESS|20260901090200000000;SQLPATCH|39222882|ROLLBACK|SUCCESS|20260901090300000000'
EOF
precheck PA-FUTURE; rc=$?
grep -Fq 'READY|REGISTRY_SQLPATCH_READINESS|' "$RUN_ROOT/PA-FUTURE/precheck_summary.psv" || rc=99
grep -Fq 'READY|reason=target_not_installed|patch_id=39472050|action=ROLLBACK|status=SUCCESS|' "$RUN_ROOT/PA-FUTURE/sqlpatch_readiness_DB1.psv" || rc=96
grep -Fq 'READY|reason=target_not_installed|patch_id=39222882|action=ROLLBACK|status=SUCCESS|' "$RUN_ROOT/PA-FUTURE/sqlpatch_readiness_DB1.psv" || rc=95
grep -Fq 'BLOCKED|SQLPATCH_ERROR|' "$RUN_ROOT/PA-FUTURE/findings.psv" && rc=98
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-FUTURE/findings.psv" && rc=97
record_precheck 'succesvol teruggedraaide targetpatches laten toekomstige targetcycle toe' 10 "$rc" "$CASE_DIR/PA-FUTURE.out"

setup_case planupgradeafterrollback
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE_ROWS='Patch 39034528 : applied;Patch 38906621 : applied'
MOCK_SQLPATCH_BEFORE='SQLPATCH|39034528|APPLY|SUCCESS|20260901090000000000;SQLPATCH|38906621|APPLY|SUCCESS|20260901090100000000;SQLPATCH|39472050|ROLLBACK|SUCCESS|20260901090200000000;SQLPATCH|39222882|ROLLBACK|SUCCESS|20260901090300000000'
EOF
guard plan --non-interactive --target-oracle-home "$HOME_DIR" --run-id PA-UPGRADE 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/PA-UPGRADE.out" 2>&1; rc=$?
[[ -f "$RUN_ROOT/PA-UPGRADE/proposed_runbook.sh" ]] || rc=99
grep -Fq '|TARGET_PATCHLEVEL_ALREADY_APPLIED|' "$RUN_ROOT/PA-UPGRADE/findings.psv" && rc=98
record 'PLAN staat normale upgrade toe na succesvolle target-rollback' 0 "$rc" "$CASE_DIR/PA-UPGRADE.out"

setup_case precheckcurrenterror
printf "\nMOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|WITH ERRORS|20260901090000000000'\n" >>"$FIXTURE_ENV"
precheck PA-ERROR; rc=$?
grep -Fq 'BLOCKED|SQLPATCH_ERROR|' "$RUN_ROOT/PA-ERROR/findings.psv" || rc=99
record_precheck 'actuele APPLY WITH ERRORS blijft BLOCKED' 20 "$rc" "$CASE_DIR/PA-ERROR.out"

setup_case prechecksqlpatchtie
printf "\nMOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39472050|ROLLBACK|WITH ERRORS|20260901090000000000'\n" >>"$FIXTURE_ENV"
precheck PA-TIE; rc=$?
grep -Fq 'BLOCKED|reason=ambiguous_latest_state|' "$RUN_ROOT/PA-TIE/sqlpatch_readiness_DB1.psv" || rc=99
record_precheck 'conflicterende SQLPATCH-records op laatste timestamp falen gesloten' 20 "$rc" "$CASE_DIR/PA-TIE.out"

setup_case planalreadypatched
cat >>"$FIXTURE_ENV" <<'EOF'
MOCK_INVENTORY_BEFORE=BOTH
MOCK_SQLPATCH_BEFORE='SQLPATCH|39472050|APPLY|SUCCESS|20260901090000000000;SQLPATCH|39222882|APPLY|SUCCESS|20260901090100000000'
EOF
guard plan --non-interactive --target-oracle-home "$HOME_DIR" --run-id PA2 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/PA2.out" 2>&1; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCHLEVEL_ALREADY_APPLIED|De verwachte DB-RU en OJVM zijn al volledig geïnstalleerd; een nieuw muterend patchplan is niet toegestaan.|' "$RUN_ROOT/PA2/findings.psv" || rc=99
[[ ! -e "$RUN_ROOT/PA2/proposed_runbook.sh" ]] || rc=98
record 'PLAN blokkeert een nieuw muterend plan voor reeds toegepaste targetpatches' 20 "$rc" "$CASE_DIR/PA2.out"

setup_case applybecamepatched; assess PA3 >/dev/null; plan PA3 >/dev/null; token=$(approval PA3)
printf '\nMOCK_PREAPPLY_INVENTORY=BOTH\n' >>"$FIXTURE_ENV"
guard apply --non-interactive --run-id PA3 --approved-manifest "$RUN_ROOT/PA3/patch_manifest.json" --approval-token "$token" >"$CASE_DIR/PA3.apply.out" 2>&1; rc=$?
grep -Fq 'BLOCKED|TARGET_PATCH_ALREADY_INSTALLED|' "$RUN_ROOT/PA3/preapply_findings.psv" || rc=99
[[ ! -e "$RUN_ROOT/PA3/apply_db_ru.log" && ! -e "$RUN_ROOT/PA3/apply_ojvm.log" ]] || rc=98
record 'APPLY blokkeert vóór downtime als targetpatches inmiddels al geïnstalleerd zijn' 20 "$rc" "$CASE_DIR/PA3.apply.out"
assert_no_downtime_started 'reeds geïnstalleerde targetpatches starten geen downtime' PA3

setup_case precheckwindowinvalid; printf '\nMOCK_CHECK_MAINTENANCE_WINDOW=BLOCKED\n' >>"$FIXTURE_ENV"; precheck PWI; rc=$?
grep -Fq 'CONDITIONAL|WINDOW_INVALID|Maintenance window ontbreekt of is nog niet geldig; vereist vóór PLAN/APPLY.|' "$RUN_ROOT/PWI/findings.psv" || rc=99
grep -Fq 'CONDITIONAL|MAINTENANCE_WINDOW_READINESS|Maintenance window readiness is nog niet voldaan; vereist vóór PLAN/APPLY.|' "$RUN_ROOT/PWI/precheck_summary.psv" || rc=98
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PWI|severity=CONDITIONAL|id=WINDOW_INVALID|message=Maintenance window ontbreekt of is nog niet geldig; vereist vóór PLAN/APPLY.' "$CASE_DIR/PWI.out" || rc=97
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PWI|severity=CONDITIONAL|id=MAINTENANCE_WINDOW_READINESS|message=Maintenance window readiness is nog niet voldaan; vereist vóór PLAN/APPLY.' "$CASE_DIR/PWI.out" || rc=96
record_precheck 'PRECHECK verzacht beide maintenance-window findings naar CONDITIONAL' 10 "$rc" "$CASE_DIR/PWI.out"

setup_case precheckstageblocked; printf '\nMIN_STAGE_FREE_MB=999999999\n' >>"$CONFIG"; precheck PSB; rc=$?
grep -Fq 'BLOCKED|STAGE_SPACE|' "$RUN_ROOT/PSB/findings.psv" || rc=99
record_precheck 'PRECHECK behoudt echte capacity-blocker' 20 "$rc" "$CASE_DIR/PSB.out"

setup_case precheckblocked; printf '\nMOCK_RC_conflict_db_ru=1\n' >>"$FIXTURE_ENV"; precheck PB1; rc=$?
grep -Fq 'BLOCKED|DB_RU_CONFLICT|' "$RUN_ROOT/PB1/findings.psv" || rc=99
record_precheck 'PRECHECK BLOCKED toont blocker machineleesbaar' 20 "$rc" "$CASE_DIR/PB1.out"
blocked_summary_rc=0
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PB1|severity=BLOCKED|id=PATCH_CONFLICT_READINESS' "$CASE_DIR/PB1.out" || blocked_summary_rc=99
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PB1|severity=READY|id=PATCH_CONFLICT_READINESS' "$CASE_DIR/PB1.out" && blocked_summary_rc=98
record 'BLOCKED onderliggende check krijgt nooit misleidende READY-summary' 0 "$blocked_summary_rc"

setup_case precheckunknown; printf '\nMOCK_CHECK_ORACLE_HOME_RECOVERY=UNKNOWN\n' >>"$FIXTURE_ENV"; precheck PU1; rc=$?
grep -Fq 'UNKNOWN|HOME_RECOVERY_UNKNOWN|' "$RUN_ROOT/PU1/findings.psv" || rc=99
[[ ! -e "$RUN_ROOT/PU1/execution_state.json" && ! -e "$RUN_ROOT/PU1/patch_manifest.json" && ! -e "$RUN_ROOT/PU1/approval.json" ]] || rc=98
record_precheck 'PRECHECK UNKNOWN blijft fail-closed' 30 "$rc" "$CASE_DIR/PU1.out"
unknown_summary_rc=0
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PU1|severity=UNKNOWN|id=BACKUP_RECOVERY_READINESS' "$CASE_DIR/PU1.out" || unknown_summary_rc=99
grep -Fq 'OPG_PRECHECK_FINDING|run_id=PU1|severity=READY|id=BACKUP_RECOVERY_READINESS' "$CASE_DIR/PU1.out" && unknown_summary_rc=98
record 'UNKNOWN onderliggende check blijft UNKNOWN in PRECHECK-summary' 0 "$unknown_summary_rc"

setup_case precheckrepeat; precheck PR1 >/dev/null; first_rc=$?; precheck PR2; second_rc=$?
[[ "$first_rc" == 10 && -d "$RUN_ROOT/PR1" && -d "$RUN_ROOT/PR2" ]] || second_rc=99
record_precheck 'twee PRECHECK-runs gebruiken onafhankelijke directories' 10 "$second_rc" "$CASE_DIR/PR2.out"

setup_case precheckcollision
guard precheck --non-interactive --target-oracle-home "$HOME_DIR" --run-id PCRACE 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/race-a.out" 2>&1 & race_a=$!
guard precheck --non-interactive --target-oracle-home "$HOME_DIR" --run-id PCRACE 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/race-b.out" 2>&1 & race_b=$!
wait "$race_a"; race_a_rc=$?; wait "$race_b"; race_b_rc=$?
race_rc=0
if [[ "$race_a_rc:$race_b_rc" != 10:20 && "$race_a_rc:$race_b_rc" != 20:10 ]]; then race_rc=99; fi
[[ -d "$RUN_ROOT/PCRACE" && ! -e "$RUN_ROOT/PCRACE/execution_state.json" && ! -e "$RUN_ROOT/PCRACE/patch_manifest.json" ]] || race_rc=98
[[ $(find "$RUN_ROOT" -mindepth 1 -maxdepth 1 -type d -name PCRACE | wc -l) -eq 1 ]] || race_rc=97
record 'gelijke PRECHECK RUN_ID wordt atomisch eenmaal geclaimd' 0 "$race_rc"

setup_case precheckresolved; printf '\nMOCK_RC_conflict_db_ru=1\n' >>"$FIXTURE_ENV"; precheck PF1 >/dev/null; blocked_rc=$?
sed -i '/MOCK_RC_conflict_db_ru=1/d' "$FIXTURE_ENV"; precheck PF2; fixed_rc=$?
[[ "$blocked_rc" == 20 && "$fixed_rc" == 10 && ! -e "$RUN_ROOT/PF2/execution_state.json" ]] || fixed_rc=99
record_precheck 'opgelost probleem wordt door nieuwe PRECHECK opnieuw beoordeeld' 10 "$fixed_rc" "$CASE_DIR/PF2.out"

setup_case precheckplan; precheck PP-CHECK >/dev/null; guard plan --non-interactive --target-oracle-home "$HOME_DIR" --run-id PP-FORMAL 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/PP-FORMAL.out" 2>&1; rc=$?
[[ "$rc" == 0 && -f "$RUN_ROOT/PP-FORMAL/patch_manifest.json" && -f "$RUN_ROOT/PP-FORMAL/execution_state.json" && ! -e "$RUN_ROOT/PP-CHECK/patch_manifest.json" ]] || rc=99
grep -Fq '"run_id": "PP-FORMAL"' "$RUN_ROOT/PP-FORMAL/patch_manifest.json" || rc=98
grep -Fq 'PP-CHECK' "$RUN_ROOT/PP-FORMAL/patch_manifest.json" && rc=97
record 'PLAN na PRECHECK maakt een eigen formeel manifest' 0 "$rc" "$CASE_DIR/PP-FORMAL.out"
plan_summary_rc=0
[[ ! -e "$RUN_ROOT/PP-FORMAL/precheck_summary.psv" ]] || plan_summary_rc=99
grep -Fq '_READINESS' "$CASE_DIR/PP-FORMAL.out" && plan_summary_rc=98
record 'PLAN produceert geen PRECHECK-summary-findings' 0 "$plan_summary_rc"

setup_case precheckrerun; precheck PR-CHECK >/dev/null; printf '\nMOCK_RC_conflict_db_ru=1\n' >>"$FIXTURE_ENV"
guard plan --non-interactive --target-oracle-home "$HOME_DIR" --run-id PR-FORMAL 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/PR-FORMAL.out" 2>&1; rc=$?
grep -Fq 'BLOCKED|DB_RU_CONFLICT|' "$RUN_ROOT/PR-FORMAL/findings.psv" || rc=99
record 'PLAN vertrouwt PRECHECK niet en voert checks opnieuw uit' 20 "$rc" "$CASE_DIR/PR-FORMAL.out"

setup_case precheckwindow
window_manifest="$CASE_DIR/maintenance_window.conf"
window_start=$(date -u -d "@$(( $(date +%s) + 600 ))" '+%Y-%m-%dT%H:%M:%SZ')
window_end=$(date -u -d "@$(( $(date +%s) + 7200 ))" '+%Y-%m-%dT%H:%M:%SZ')
cat >"$window_manifest" <<EOF
hostname=$(hostname -f 2>/dev/null || hostname)
change_id=PRECHECK-WINDOW-TEST
start=$window_start
end=$window_end
allowed_oracle_home=$HOME_DIR
run_id=OLDER-FORMAL-RUN
min_remaining_minutes=30
EOF
chmod 0640 "$window_manifest"
printf '\nMAINTENANCE_WINDOW_CHECK_COMMAND=%s/checks/check_maintenance_window\nMAINTENANCE_WINDOW_MANIFEST=%s\n' "$ROOT" "$window_manifest" >>"$CONFIG"
sed -i 's/^MOCK_CHECK_MAINTENANCE_WINDOW=.*/MOCK_CHECK_MAINTENANCE_WINDOW=EXECUTE/' "$FIXTURE_ENV"
printf '{"run_id":"FORMAL-RUN","state":"APPROVED"}\n' >"$CASE_DIR/current_run.json"
mkdir "$CASE_DIR/approval-root"; printf 'signed-approval-sentinel\n' >"$CASE_DIR/approval-root/approval.sig"
context_before=$(sha256sum "$CASE_DIR/current_run.json" | awk '{print $1}')
approval_before=$(sha256sum "$CASE_DIR/approval-root/approval.sig" | awk '{print $1}')
precheck PWINDOW; precheck_window_rc=$?
[[ $precheck_window_rc -eq 10 ]] || precheck_window_rc=99
grep -Fq 'READY: change_id=PRECHECK-WINDOW-TEST' "$RUN_ROOT/PWINDOW/maintenance_window.txt" || precheck_window_rc=98
grep -Fq 'WINDOW_INVALID' "$RUN_ROOT/PWINDOW/findings.psv" && precheck_window_rc=97
grep -Fq 'READY|MAINTENANCE_WINDOW_READINESS|' "$RUN_ROOT/PWINDOW/precheck_summary.psv" || precheck_window_rc=94
[[ ! -e "$RUN_ROOT/PWINDOW/execution_state.json" && ! -e "$RUN_ROOT/PWINDOW/patch_manifest.json" && ! -e "$RUN_ROOT/PWINDOW/approval.json" ]] || precheck_window_rc=96
[[ "$context_before" == "$(sha256sum "$CASE_DIR/current_run.json" | awk '{print $1}')" && "$approval_before" == "$(sha256sum "$CASE_DIR/approval-root/approval.sig" | awk '{print $1}')" ]] || precheck_window_rc=95
record_precheck 'PRECHECK valideert window-readiness zonder formele RUN_ID-binding' 10 "$precheck_window_rc" "$CASE_DIR/PWINDOW.out"

guard assess --non-interactive --target-oracle-home "$HOME_DIR" --run-id PWINDOW-FORMAL 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/PWINDOW-FORMAL.out" 2>&1; formal_window_rc=$?
grep -Fq 'BLOCKED: run_id mismatch:' "$RUN_ROOT/PWINDOW-FORMAL/maintenance_window.txt" || formal_window_rc=99
grep -Fq 'BLOCKED|WINDOW_INVALID|' "$RUN_ROOT/PWINDOW-FORMAL/findings.psv" || formal_window_rc=98
record 'formele ASSESS behoudt strikte maintenance-window RUN_ID-binding' 20 "$formal_window_rc" "$CASE_DIR/PWINDOW-FORMAL.out"

cp "$window_manifest" "$window_manifest.future"
sed -i 's/^start=.*/start=2026-01-01T10:00:00Z/;s/^end=.*/end=2026-01-01T16:00:00Z/' "$window_manifest"
export OPG_PRECHECK_COMPLETED_RUN_ID=OLDER-FORMAL-RUN OPG_PRECHECK_COMPLETED_WINDOW_ID=PRECHECK-WINDOW-TEST
precheck PWINDOW-HISTORY; rc=$?
grep -Fq 'CONDITIONAL|MAINTENANCE_WINDOW_READINESS|' "$RUN_ROOT/PWINDOW-HISTORY/precheck_summary.psv" || rc=99
grep -Fq 'NOT_CURRENT:' "$RUN_ROOT/PWINDOW-HISTORY/maintenance_window.txt" || rc=98
[[ "$context_before" == "$(sha256sum "$CASE_DIR/current_run.json" | awk '{print $1}')" && ! -e "$RUN_ROOT/PWINDOW-HISTORY/execution_state.json" ]] || rc=97
record_precheck 'PRECHECK bewezen historisch verlopen window is CONDITIONAL' 10 "$rc" "$CASE_DIR/PWINDOW-HISTORY.out"
guard assess --non-interactive --target-oracle-home "$HOME_DIR" --run-id OLDER-FORMAL-RUN 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/history-formal.out" 2>&1; rc=$?
grep -Fq 'BLOCKED|WINDOW_INVALID|' "$RUN_ROOT/OLDER-FORMAL-RUN/findings.psv" || rc=99
record 'formele ASSESS negeert historische PRECHECK hints' 20 "$rc" "$CASE_DIR/history-formal.out"
unset OPG_PRECHECK_COMPLETED_RUN_ID OPG_PRECHECK_COMPLETED_WINDOW_ID
mv "$window_manifest.future" "$window_manifest"
mv "$window_manifest" "$window_manifest.saved"
precheck PWINDOW-MISSING; rc=$?
grep -Fq 'CONDITIONAL|MAINTENANCE_WINDOW_READINESS|' "$RUN_ROOT/PWINDOW-MISSING/precheck_summary.psv" || rc=99
grep -Fq 'WINDOW_UNKNOWN' "$RUN_ROOT/PWINDOW-MISSING/findings.psv" && rc=98
[[ ! -e "$window_manifest" && ! -e "$RUN_ROOT/PWINDOW-MISSING/execution_state.json" && ! -e "$RUN_ROOT/PWINDOW-MISSING/patch_manifest.json" ]] || rc=97
record_precheck 'PRECHECK ontbrekend window is CONDITIONAL zonder creatie of lifecyclemutatie' 10 "$rc" "$CASE_DIR/PWINDOW-MISSING.out"
for action in assess plan; do
  guard "$action" --non-interactive --target-oracle-home "$HOME_DIR" --run-id "PW-MISSING-$action" 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/window-$action.out" 2>&1; rc=$?
  grep -Fq 'UNKNOWN|WINDOW_UNKNOWN|' "$RUN_ROOT/PW-MISSING-$action/findings.psv" || rc=99
  record "formele $action blijft niet-ready zonder window" 30 "$rc" "$CASE_DIR/window-$action.out"
done
printf 'malformed manifest\n' >"$window_manifest"; chmod 0640 "$window_manifest"
precheck PWINDOW-MALFORMED; rc=$?
grep -Fq 'UNKNOWN|WINDOW_UNKNOWN|' "$RUN_ROOT/PWINDOW-MALFORMED/findings.psv" || rc=99
record_precheck 'PRECHECK bestaand malformed window blijft UNKNOWN' 30 "$rc" "$CASE_DIR/PWINDOW-MALFORMED.out"

setup_case precheckapply; precheck PA1 >/dev/null
guard apply --non-interactive --run-id PA1 --approved-manifest "$RUN_ROOT/PA1/patch_manifest.json" --approval-token "$RUN_ROOT/PA1/approval.json" >"$CASE_DIR/apply.out" 2>&1
rc=$?; grep -Fq 'Bestaande runcontext ontbreekt.' "$CASE_DIR/apply.out" || rc=99
record 'PRECHECK kan APPLY nooit autoriseren' 20 "$rc"; assert_no_downtime_started 'PRECHECK-APPLY bereikt geen downtime' PA1

setup_case precheckmulti multiple_databases; printf 'DB1:%s:Y\nDB2:%s:Y\n' "$HOME_DIR" "$HOME_DIR" >"$ORATAB"; precheck PM1 >/dev/null; assess PM2 >/dev/null
cut -d'|' -f1,2 "$RUN_ROOT/PM1/findings.psv" | sort >"$CASE_DIR/precheck.findings"
cut -d'|' -f1,2 "$RUN_ROOT/PM2/findings.psv" | sort >"$CASE_DIR/assess.findings"
cmp -s "$CASE_DIR/precheck.findings" "$CASE_DIR/assess.findings"; record 'multi-SID PRECHECK en ASSESS gebruiken identieke regels' 0 $?

setup_case precheckreadonly; precheck PRO1 >/dev/null; rc=$?
if compgen -G "$RUN_ROOT/PRO1/shutdown_*.log" >/dev/null || compgen -G "$RUN_ROOT/PRO1/listener_stop_*.log" >/dev/null || compgen -G "$RUN_ROOT/PRO1/apply_*.log" >/dev/null || compgen -G "$RUN_ROOT/PRO1/datapatch_*.log" >/dev/null; then rc=99; fi
[[ ! -e "$RUN_ROOT/PRO1/patch_manifest.sha256" ]] || rc=98
record 'PRECHECK blijft read-only en publiceert geen manifesthash' 10 "$rc"

setup_case resumepurged; enable_local_media; assess R-PURGED >/dev/null; plan R-PURGED >/dev/null; token=$(approval R-PURGED); guard apply --non-interactive --run-id R-PURGED --approved-manifest "$RUN_ROOT/R-PURGED/patch_manifest.json" --approval-token "$token" >/dev/null 2>&1; apply_rc=$?; touch "$CASE_DIR/purge-record-valid"; mv "$LOCAL_STAGE/ready/JUL2026/1111111111111111111111111111111111111111111111111111111111111111" "$CASE_DIR/purged-stage"; guard resume --non-interactive --run-id R-PURGED >"$CASE_DIR/resume-purged.out" 2>&1; resume_rc=$?; [[ $apply_rc -eq 0 && $resume_rc -eq 0 ]] && grep -q 'status=COMPLETE' "$CASE_DIR/resume-purged.out"; record 'COMPLETE-run blijft na bewezen purge raadpleegbaar zonder media-initialisatie' 0 $?

for signal in TERM INT; do
  setup_case "prechecksignal${signal,,}"
  enable_slow_sha256 2
  signal_run="PS${signal}"
  signal_context="$CASE_DIR/current_run.json"
  signal_approval_root="$CASE_DIR/approvals"
  mkdir -p "$signal_approval_root/FORMAL-RUN"
  printf '{"run_id":"FORMAL-RUN","state":"APPROVED"}\n' >"$signal_context"
  printf 'signed-approval-sentinel\n' >"$signal_approval_root/FORMAL-RUN/approval.sig"
  context_before=$(sha256sum "$signal_context" | awk '{print $1}')
  approval_before=$(find "$signal_approval_root" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)
  guard precheck --non-interactive --target-oracle-home "$HOME_DIR" --run-id "$signal_run" 39472050 39222882 JUL2026 12.2.0.1.52 p6880880_190000_Linux-x86-64.zip >"$CASE_DIR/${signal_run}.out" 2>&1 & signal_pid=$!
  for _ in {1..200}; do
    [[ -d "$RUN_ROOT/$signal_run" ]] && break
    kill -0 "$signal_pid" 2>/dev/null || break
    sleep 0.01
  done
  kill -s "$signal" "$signal_pid" 2>/dev/null || true
  wait "$signal_pid"; signal_rc=$?
  isolation_rc=0
  [[ "$signal_rc" -ne 0 && -d "$RUN_ROOT/$signal_run" ]] || isolation_rc=99
  [[ ! -e "$RUN_ROOT/$signal_run/execution_state.json" && ! -e "$RUN_ROOT/$signal_run/patch_manifest.json" && ! -e "$RUN_ROOT/$signal_run/approval.json" ]] || isolation_rc=98
  [[ "$context_before" == "$(sha256sum "$signal_context" | awk '{print $1}')" ]] || isolation_rc=97
  [[ "$approval_before" == "$(find "$signal_approval_root" -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum)" ]] || isolation_rc=96
  record "${signal} tijdens PRECHECK schrijft geen formele lifecycle-artifacts" 0 "$isolation_rc"
done

set_platform_ol7_uek6() {
  printf '\nMOCK_OS_VERSION=7.9\nMOCK_KERNEL_RELEASE=5.4.17-2136.338.4.2.el7uek.x86_64\n' >>"$FIXTURE_ENV"
}

set_platform_ol7_rhck() {
  printf '\nMOCK_OS_VERSION=7.9\nMOCK_KERNEL_RELEASE=3.10.0-1160.119.1.el7.x86_64\n' >>"$FIXTURE_ENV"
}

prepare_active_home_case() {
  setup_case "$1"
  if [[ ${2:-} == ol7 ]]; then set_platform_ol7_uek6; fi
  assess ACTIVE >/dev/null
  plan ACTIVE >/dev/null
  ACTIVE_TOKEN=$(approval ACTIVE)
  ACTIVE_RUN="$RUN_ROOT/ACTIVE"
}

active_home_apply() {
  local route=${1:-apply}
  guard "$route" --non-interactive --run-id ACTIVE --approved-manifest "$ACTIVE_RUN/patch_manifest.json" \
    --approval-token "$ACTIVE_TOKEN" >"$CASE_DIR/active.out" 2>&1
}

active_run_state_and_approval_hashes() {
  sha256sum -- "$ACTIVE_RUN/execution_state.json" "$ACTIVE_RUN/state_history.log" \
    "$ACTIVE_RUN/patch_manifest.json" "$ACTIVE_TOKEN"
}

for verdict in AMBIGUOUS EMPTY UNKNOWN_TEXT PASSED_WITH_ERROR; do
  prepare_active_home_case "active-native-$verdict"
  prereq_rc=0
  case "$verdict" in
    EMPTY) verdict='' ;;
    PASSED_WITH_ERROR) verdict=PASSED; prereq_rc=73 ;;
  esac
  printf '\nMOCK_PREREQ_active_files_before_db_39472050=%s\nMOCK_RC_active_files_before_db_39472050=%s\nMOCK_CLIENT_home_clients_before_db=true\n' \
    "$verdict" "$prereq_rc" >>"$FIXTURE_ENV"
  active_home_apply; rc=$?
  grep -Fq 'result=UNKNOWN|check=opatch|patch_id=39472050' "$ACTIVE_RUN/last_error.txt" &&
    grep -Fq 'BLOCKED|check=opatch|reason=prerequisite_unconfirmed|patch_id=39472050' "$CASE_DIR/active.out" &&
    grep -Fq '|status=PARTIAL|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
    ! grep -Fq 'OEM Retry : ALLOWED' "$CASE_DIR/active.out" &&
    [[ ! -e "$ACTIVE_RUN/apply_db_ru.log" && ! -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
  record "native prereq '${verdict:-lege uitvoer}' met exit $prereq_rc stopt vóór DB-RU" 40 "$rc" "$CASE_DIR/active.out"
done

for mode in missing noexec; do
  prepare_active_home_case "native-preapply-$mode"
  case "$mode" in
    missing) mv -- "$HOME_DIR/OPatch/opatch" "$HOME_DIR/OPatch/offline" ;;
    noexec) chmod a-x "$HOME_DIR/OPatch/opatch" ;;
  esac
  active_home_apply; rc=$?
  grep -Fq 'BINARY_TOOL_UNAVAILABLE' "$ACTIVE_RUN/preapply_findings.psv" || rc=99
  record "PREAPPLY meldt OPatch $mode" 30 "$rc" "$CASE_DIR/active.out"
  assert_no_downtime_started "PREAPPLY OPatch $mode stopt vóór downtime" ACTIVE
done

prepare_active_home_case active-ojvm-upfront
printf '\nMOCK_PREREQ_active_files_before_db_39222882=FAILED\n' >>"$FIXTURE_ENV"
active_home_apply; rc=$?
grep -Fq 'result=BLOCKED|check=opatch|patch_id=39222882' "$ACTIVE_RUN/last_error.txt" &&
  grep -Fq 'CheckActiveFilesAndExecutables failed for patch 39222882' "$CASE_DIR/active.out" &&
  grep -Fq 'OEM Retry : ALLOWED' "$CASE_DIR/active.out" &&
  [[ ! -e "$ACTIVE_RUN/apply_db_ru.log" ]] || rc=99
record 'OJVM-prereq blokkeert ook vóór de eerste DB-RU-apply zonder zichtbare client' 40 "$rc" "$CASE_DIR/active.out"

setup_case client-precheck
printf '\nMOCK_CLIENT_home_clients_precheck=true\nMOCK_RC_home_clients_precheck=1\n' >>"$FIXTURE_ENV"
precheck CLIENT; rc=$?
grep -Fq 'OPG_PRECHECK_FINDING|run_id=CLIENT|severity=WARN|id=HOME_CLIENT_ACTIVE' "$CASE_DIR/CLIENT.out" &&
  grep -Fq 'OPG_PRECHECK_FINDING|run_id=CLIENT|severity=WARN|id=HOME_PROCESS_VISIBILITY_LIMITED' "$CASE_DIR/CLIENT.out" &&
  grep -Fq 'pid=123|user="oracle"|process="sqlplus"|home=' "$CASE_DIR/CLIENT.out" &&
  grep -Fxq 'FINDING|severity=WARN|id=HOME_CLIENT_ACTIVE' "$RUN_ROOT/CLIENT/precheck_result.psv" &&
  ! grep -Fq HOME_CLIENT_ACTIVE "$RUN_ROOT/CLIENT/findings.psv" || rc=99
record_precheck 'PRECHECK rapporteert client en beperkt proceszicht als WARN, met dezelfde status' 10 "$rc" "$CASE_DIR/CLIENT.out"

prepare_active_home_case active-advisory
cat >>"$FIXTURE_ENV" <<'EOF'

MOCK_CLIENT_home_clients_preapply=true
MOCK_RC_home_clients_preapply=1
MOCK_CLIENT_home_clients_before_db=true
MOCK_RC_home_clients_before_db=124
MOCK_CLIENT_home_clients_before_ojvm=true
MOCK_RC_home_clients_before_ojvm=1
EOF
active_home_apply; rc=$?
grep -Fq '"severity":"WARN","id":"HOME_CLIENT_ACTIVE"' "$ACTIVE_RUN/preapply_assessment.json" &&
  grep -Fq '"severity":"WARN","id":"HOME_PROCESS_VISIBILITY_LIMITED"' "$ACTIVE_RUN/preapply_assessment.json" &&
  grep -Fq '"status": "READY"' "$ACTIVE_RUN/preapply_assessment.json" &&
  grep -Fq 'HOME_PROCESS_VISIBILITY_LIMITED|stage=before_db|Clientscan heeft beperkt proceszicht (exit 124)' "$CASE_DIR/active.out" &&
  grep -Fq 'HOME_CLIENT_ACTIVE|stage=before_ojvm' "$CASE_DIR/active.out" &&
  grep -Fq 'pid=123|user="oracle"|process="sqlplus"|home=' "$CASE_DIR/active.out" &&
  ! grep -Fq '|OPG_RETRY:' "$ACTIVE_RUN/state_history.log" &&
  [[ -e "$ACTIVE_RUN/apply_db_ru.log" && -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
record 'SQL*Plus en beperkte zichtbaarheid of timeout blokkeren PREAPPLY, RU en OJVM niet' 0 "$rc" "$CASE_DIR/active.out"

prepare_active_home_case active-shutdown
printf '\nMOCK_SHUTDOWN_STILL_ACTIVE=true\n' >>"$FIXTURE_ENV"
active_home_apply; rc=$?
grep -Fq 'result=BLOCKED|check=shutdown' "$ACTIVE_RUN/last_error.txt" &&
  [[ ! -e "$ACTIVE_RUN/active_files_before_db_39472050.log" && ! -e "$ACTIVE_RUN/apply_db_ru.log" ]] || rc=99
record 'onvolledige shutdown stopt ook de native prereq' 40 "$rc" "$CASE_DIR/active.out"

for state in OPATCH_READY 06_DB_BINARY_APPLIED; do
  prepare_active_home_case "active-resume-$state"
  if [[ "$state" == OPATCH_READY ]]; then
    phase=OPATCH_UPGRADE; stage=before_db; ojvm_log=apply_ojvm.log
  else
    phase=DB_BINARY; stage=resume_ojvm; ojvm_log=apply_ojvm_resume.log
  fi
  sed -i "s/\"state\": \"03_PLAN_GENERATED\"/\"state\": \"$state\"/; s/\"phase\": \"PLAN\"/\"phase\": \"$phase\"/" "$ACTIVE_RUN/execution_state.json"
  printf '\nMOCK_CLIENT_home_clients_%s=true\nMOCK_RC_home_clients_%s=1\n' "$stage" "$stage" >>"$FIXTURE_ENV"
  if [[ "$stage" == resume_ojvm ]]; then
    before=$(active_run_state_and_approval_hashes)
    for verdict in FAILED AMBIGUOUS; do
      printf 'MOCK_PREREQ_active_files_resume_ojvm_39222882=%s\n' "$verdict" >>"$FIXTURE_ENV"
      active_home_apply resume; rc=$?
      grep -Fq '|status=PARTIAL|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
        grep -Fq 'BLOCKED|check=opatch|reason=prerequisite_' "$CASE_DIR/active.out" &&
        [[ ! -e "$ACTIVE_RUN/$ojvm_log" && "$(active_run_state_and_approval_hashes)" == "$before" ]] || rc=99
      record "RESUME respecteert OJVM-prereq $verdict en behoudt het RU-checkpoint" 40 "$rc" "$CASE_DIR/active.out"
      sed -i '$d' "$FIXTURE_ENV"
    done
  fi
  active_home_apply resume; rc=$?
  grep -Fq "HOME_CLIENT_ACTIVE|stage=$stage" "$CASE_DIR/active.out" &&
    [[ -e "$ACTIVE_RUN/$ojvm_log" ]] || rc=99
  if [[ "$stage" == resume_ojvm && -e "$ACTIVE_RUN/apply_db_ru.log" ]]; then rc=99; fi
  record "RESUME uit $state gaat na positieve OPatch-prereq door met client-WARN" 0 "$rc" "$CASE_DIR/active.out"
done

prepare_active_home_case ojvm-perl-resume
sed -i 's/"state": "03_PLAN_GENERATED"/"state": "OPATCH_READY"/; s/"phase": "PLAN"/"phase": "OPATCH_UPGRADE"/' "$ACTIVE_RUN/execution_state.json"
perl_resume_state=$(sha256sum "$ACTIVE_RUN/execution_state.json")
printf '\nMOCK_RC_resume_ojvm_perl=2\n' >>"$FIXTURE_ENV"
active_home_apply resume; rc=$?
grep -Fq '|status=BLOCKED|phase=PREAPPLY|' "$CASE_DIR/active.out" &&
  grep -Fxq 'file_copy_import=FAILED' "$ACTIVE_RUN/resume_ojvm_perl.log" &&
  [[ "$perl_resume_state" == "$(sha256sum "$ACTIVE_RUN/execution_state.json")" ]] || rc=99
record 'resume vóór shutdown blokkeert bij importfout en behoudt het checkpoint' 20 "$rc" "$CASE_DIR/active.out"
assert_no_downtime_started 'resume met ontbrekende File::Copy start geen downtime' ACTIVE

for state in PARTIAL 06_DB_BINARY_APPLIED; do
  prepare_active_home_case "ojvm-perl-binary-resume-$state"
  if [[ "$state" == PARTIAL ]]; then
    printf '\nMOCK_RC_apply_db_ru=73\n' >>"$FIXTURE_ENV"
    expected=40
  else
    printf '\nMOCK_RC_ojvm_perl_before_ojvm=2\n' >>"$FIXTURE_ENV"
    expected=20
  fi
  active_home_apply; rc=$?
  grep -Fq "\"state\": \"$state\"" "$ACTIVE_RUN/execution_state.json" &&
    [[ -e "$ACTIVE_RUN/shutdown_DB1.log" && ! -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
  record "APPLY laat $state achter voor RESUME" "$expected" "$rc" "$CASE_DIR/active.out"
  sed -i '/^MOCK_RC_apply_db_ru=/d; /^MOCK_RC_ojvm_perl_before_ojvm=/d' "$FIXTURE_ENV"

  before=$(active_run_state_and_approval_hashes)
  printf '\nMOCK_EXECUTE_OJVM_PERL_CHECK=true\n' >>"$FIXTURE_ENV"
  PERL5LIB="$perl_check_lib" PERL5OPT=-MWithoutFileCopy active_home_apply resume; rc=$?
  grep -Fq '|status=BLOCKED|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
    grep -Fq 'Hervat na herstel dezelfde run via RESUME' "$CASE_DIR/active.out" &&
    grep -Fq 'De databases blijven gestopt.' "$CASE_DIR/active.out" &&
    grep -Fq "Can't locate File/Copy.pm" "$ACTIVE_RUN/ojvm_perl_resume_ojvm.log" &&
    ! grep -Eq 'COMMAND_START\|label=(apply_ojvm\||startup_)' "$ACTIVE_RUN/commands.log" &&
    [[ "$before" == "$(active_run_state_and_approval_hashes)" ]] || rc=99
  record "RESUME $state: ontbrekende File::Copy bewaart state en blokkeert OJVM" 20 "$rc" "$CASE_DIR/active.out"

  PERL5LIB="$perl_check_lib" PERL5OPT='' active_home_apply resume; rc=$?
  [[ $(grep -Fc 'COMMAND_START|label=apply_db_ru|' "$ACTIVE_RUN/commands.log") == 1 &&
     $(grep -Fc 'COMMAND_START|label=apply_ojvm|' "$ACTIVE_RUN/commands.log") == 1 &&
     $(grep -Fc 'COMMAND_START|label=shutdown_DB1|' "$ACTIVE_RUN/commands.log") == 1 ]] || rc=99
  record "RESUME $state voltooit na herstel van File::Copy" 0 "$rc" "$CASE_DIR/active.out"
done

prepare_active_home_case active-sequence
active_home_apply; rc=$?
actual=$(sed -nE 's/.*COMMAND_START\|label=((active_files|home_clients_before|apply_db_ru|apply_ojvm|ojvm_perl_before_ojvm)[^|]*)\|.*/\1/p' "$ACTIVE_RUN/commands.log" | paste -sd, -)
[[ "$actual" == home_clients_before_db,active_files_before_db_39472050,active_files_before_db_39222882,apply_db_ru,home_clients_before_ojvm,active_files_before_ojvm_39222882,ojvm_perl_before_ojvm,apply_ojvm ]] || rc=99
record 'vrijgegeven home behoudt de DB-RU en OJVM-volgorde' 0 "$rc" "$CASE_DIR/active.out"

for stage in before_db before_ojvm; do
  prepare_active_home_case "retry-$stage" ol7
  patch=39472050
  [[ "$stage" != before_ojvm ]] || patch=39222882
  printf '\nMOCK_PREREQ_active_files_%s_%s=FAILED\nMOCK_CLIENT_home_clients_%s=true\n' "$stage" "$patch" "$stage" >>"$FIXTURE_ENV"
  active_home_apply; rc=$?
  grep -Fq 'OEM Retry : ALLOWED' "$CASE_DIR/active.out" &&
    grep -Fq "CheckActiveFilesAndExecutables failed for patch $patch" "$CASE_DIR/active.out" &&
    grep -Fq 'pid=123' "$CASE_DIR/active.out" &&
    [[ ! -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
  record "OEM markeert $stage als Failed met DBA-instructie" 40 "$rc" "$CASE_DIR/active.out"
  active_home_apply; rc=$?
  grep -Fq 'OEM Retry : ALLOWED' "$CASE_DIR/active.out" && [[ ! -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
  record "retry $stage blijft geblokkeerd zolang OPatch de prerequisite afwijst" 40 "$rc" "$CASE_DIR/active.out"
  sed -i "/^MOCK_PREREQ_active_files_${stage}_${patch}=/d" "$FIXTURE_ENV"
  before=$(active_run_state_and_approval_hashes)
  set_platform_ol7_rhck
  active_home_apply; rc=$?
  if [[ "$stage" == before_db && -e "$ACTIVE_RUN/apply_db_ru.log" ]]; then rc=99; fi
  grep -Fq 'PLATFORM_CHANGED|' "$CASE_DIR/active.out" &&
    grep -Fq '|status=BLOCKED|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
    [[ ! -e "$ACTIVE_RUN/apply_ojvm.log" && "$before" == "$(active_run_state_and_approval_hashes)" ]] || rc=99
  record "retry $stage blokkeert RHCK en bewaart het checkpoint" 20 "$rc" "$CASE_DIR/active.out"
  set_platform_ol7_uek6
  printf '\nMOCK_EXECUTE_OJVM_PERL_CHECK=true\n' >>"$FIXTURE_ENV"
  PERL5LIB="$perl_check_lib" PERL5OPT=-MWithoutFileCopy active_home_apply; rc=$?
  if [[ "$stage" == before_db && -e "$ACTIVE_RUN/apply_db_ru.log" ]]; then
    rc=99
  fi
  grep -Fq '|status=BLOCKED|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
    grep -Fq 'De databases blijven gestopt.' "$CASE_DIR/active.out" &&
    grep -Fq 'Gebruik na herstel OEM Retry voor dezelfde run' "$CASE_DIR/active.out" &&
    grep -Fq "Can't locate File/Copy.pm" "$ACTIVE_RUN/ojvm_perl_$stage.log" &&
    ! grep -Eq 'COMMAND_START\|label=(apply_ojvm\||startup_)' "$ACTIVE_RUN/commands.log" &&
    [[ "$before" == "$(active_run_state_and_approval_hashes)" ]] || rc=99
  record "retry $stage: ontbrekende File::Copy blokkeert en bewaart het checkpoint" 20 "$rc" "$CASE_DIR/active.out"

  PERL5LIB="$perl_check_lib" PERL5OPT='' active_home_apply; rc=$?
  [[ $(grep -c 'COMMAND_START|label=apply_db_ru|' "$ACTIVE_RUN/commands.log") == 1 &&
     $(grep -c 'COMMAND_START|label=apply_ojvm|' "$ACTIVE_RUN/commands.log") == 1 &&
     $(grep -c 'COMMAND_START|label=shutdown_DB1|' "$ACTIVE_RUN/commands.log") == 1 ]] || rc=99
  record "retry $stage hervat dezelfde run en past RU eenmaal toe" 0 "$rc" "$CASE_DIR/active.out"
done

prepare_active_home_case retry-perl-late ol7
printf '\nMOCK_PREREQ_active_files_before_db_39472050=FAILED\n' >>"$FIXTURE_ENV"
active_home_apply; rc=$?
grep -Fq 'OEM Retry : ALLOWED' "$CASE_DIR/active.out" || rc=99
record 'retry before_db: readiness publiceert het checkpoint' 40 "$rc" "$CASE_DIR/active.out"
sed -i '/^MOCK_PREREQ_active_files_before_db_39472050=/d' "$FIXTURE_ENV"
printf '\nMOCK_RC_ojvm_perl_before_ojvm=2\n' >>"$FIXTURE_ENV"
active_home_apply; rc=$?
grep -Fq '|status=BLOCKED|phase=PRE_BINARY_CHECK|' "$CASE_DIR/active.out" &&
  grep -Fq 'Hervat na herstel dezelfde run via RESUME' "$CASE_DIR/active.out" &&
  grep -Fxq 'file_copy_import=OK' "$ACTIVE_RUN/ojvm_perl_before_db.log" &&
  grep -Fxq 'file_copy_import=FAILED' "$ACTIVE_RUN/ojvm_perl_before_ojvm.log" &&
  grep -Fq '"state": "06_DB_BINARY_APPLIED"' "$ACTIVE_RUN/execution_state.json" &&
  tail -1 "$ACTIVE_RUN/state_history.log" | grep -Fq '|RETRY_BINARY_STARTED|06_DB_BINARY_APPLIED|DB_BINARY|' &&
  ! grep -Eq 'COMMAND_START\|label=(apply_ojvm\||startup_)' "$ACTIVE_RUN/commands.log" || rc=99
record 'retry before_db hercontroleert vóór OJVM en bewaart de voltooide RU-state' 20 "$rc" "$CASE_DIR/active.out"

sed -i '/^MOCK_RC_ojvm_perl_before_ojvm=/d' "$FIXTURE_ENV"
before=$(active_run_state_and_approval_hashes)
set_platform_ol7_rhck
active_home_apply resume; rc=$?
grep -Fq 'PLATFORM_CHANGED|' "$CASE_DIR/active.out" &&
  grep -Fq '|status=BLOCKED|phase=RESUME|' "$CASE_DIR/active.out" &&
  [[ ! -e "$ACTIVE_RUN/apply_ojvm.log" && "$before" == "$(active_run_state_and_approval_hashes)" ]] || rc=99
record 'RESUME blokkeert RHCK en bewaart de voltooide RU-state' 20 "$rc" "$CASE_DIR/active.out"
set_platform_ol7_uek6
active_home_apply resume; rc=$?
[[ $(grep -Fc 'COMMAND_START|label=apply_db_ru|' "$ACTIVE_RUN/commands.log") == 1 &&
   $(grep -Fc 'COMMAND_START|label=apply_ojvm|' "$ACTIVE_RUN/commands.log") == 1 &&
   $(grep -Fc 'COMMAND_START|label=shutdown_DB1|' "$ACTIVE_RUN/commands.log") == 1 ]] || rc=99
record 'RESUME voltooit na herstel zonder RU of shutdown te herhalen' 0 "$rc" "$CASE_DIR/active.out"

for case_name in approval window inventory media lock history binary; do
  prepare_active_home_case "retry-deny-$case_name"
  printf '\nMOCK_PREREQ_active_files_before_db_39472050=FAILED\n' >>"$FIXTURE_ENV"
  active_home_apply
  sed -i '/^MOCK_PREREQ_active_files_before_db_39472050=/d' "$FIXTURE_ENV"
  expected=20
  case "$case_name" in
    approval) ACTIVE_TOKEN=$(approval ACTIVE "$(( $(date +%s) - 60 ))") ;;
    window) printf '\nMOCK_CHECK_MAINTENANCE_WINDOW=BLOCKED\n' >>"$FIXTURE_ENV" ;;
    inventory) printf '\nMOCK_RETRY_INVENTORY_EXTRA="1234;Unexpected patch"\n' >>"$FIXTURE_ENV" ;;
    media) printf 'changed\n' >>"$PATCH_ROOT/JUL2026/39472050/payload.bin" ;;
    lock) printf '\nMOCK_LOCK_BUSY=true\n' >>"$FIXTURE_ENV"; expected=60 ;;
    history) printf 'incomplete publication\n' >>"$ACTIVE_RUN/state_history.log" ;;
    binary)
      printf '\nMOCK_RC_apply_db_ru=73\n' >>"$FIXTURE_ENV"
      active_home_apply; rc=$?
      grep -Fq 'OEM Retry : NOT ALLOWED' "$CASE_DIR/active.out" &&
        grep -Fq 'exit_code=73' "$ACTIVE_RUN/commands.log" || rc=99
      record 'mislukte DB-RU na retry verbruikt checkpoint' 40 "$rc" "$CASE_DIR/active.out" ;;
  esac
  active_home_apply; rc=$?
  [[ ! -e "$ACTIVE_RUN/apply_ojvm.log" ]] || rc=99
  if [[ "$case_name" == binary ]]; then
    [[ $(grep -c 'COMMAND_START|label=apply_db_ru|' "$ACTIVE_RUN/commands.log") == 1 ]] || rc=99
  else
    [[ ! -e "$ACTIVE_RUN/apply_db_ru.log" ]] || rc=99
  fi
  record "retry weigert $case_name" "$expected" "$rc" "$CASE_DIR/active.out"
done

setup_case oemrefresh_resume
assess OEM-REFRESH >/dev/null; plan OEM-REFRESH >/dev/null
token=$(TEST_SIGN_APPROVAL=1 approval OEM-REFRESH)
printf '\nTEST_REQUIRE_SIGNATURES=true\nMOCK_RC_oem_refresh=1\nMOCK_RESUME_INVENTORY=BOTH\n' >>"$FIXTURE_ENV"
refresh_run="$RUN_ROOT/OEM-REFRESH"
refresh_out="$CASE_DIR/resume-refresh.out"
guard apply --non-interactive --run-id OEM-REFRESH --approved-manifest "$refresh_run/patch_manifest.json" --approval-token "$token" >"$refresh_out" 2>&1
rc=$?; grep -Fq '|10_UTLRP_COMPLETE|MANUAL_INTERVENTION_REQUIRED|OEM_REFRESH||1|' "$refresh_run/state_history.log" || rc=99
record 'OEM-uploadfout na toegepaste patches levert OEM_REFRESH-herstelcontext' 50 "$rc" "$refresh_out"

refresh_resume() {
  guard resume --non-interactive --run-id OEM-REFRESH --approved-manifest "$refresh_run/patch_manifest.json" --approval-token "$token" "$@" >"$refresh_out" 2>&1
}
refresh_evidence() {
  sha256sum -- "$refresh_run/"{execution_state.json,state_history.log,last_error.txt,oem_refresh.log}
}
before=$(refresh_evidence)
refresh_resume --dry-run; rc=$?
[[ $(refresh_evidence) == "$before" && ! -e "$refresh_run/resume_oem_refresh.log" ]] || rc=99
record 'OEM_REFRESH dry-run verifieert patchstatus zonder upload of statewijziging' 0 "$rc" "$refresh_out"

# Model only the obsolete RESUME state transition in the isolated fixture.
(
  source "$ROOT/lib/opg_core.sh"
  RUN_DIR=$refresh_run RUN_ID=OEM-REFRESH EXEC_USER=$(id -un)
  HOST_NAME=$(hostname -f 2>/dev/null || hostname) TARGET_ORACLE_HOME=$HOME_DIR
  opg_load_state && opg_mark_failure MANUAL_INTERVENTION_REQUIRED RESUME \
    'Niet-ondersteunde resume-state MANUAL_INTERVENTION_REQUIRED/OEM_REFRESH; er is niet aangetoond dat statische context wijzigde.' 1
)
refresh_log_start=$(wc -l <"$refresh_run/commands.log")
before=$(refresh_evidence)
for fault in approval binary sqlpatch history validation upload; do
  expected=50
  case "$fault" in
    approval)
      expected=20; cp -- "$refresh_run/approval.sig" "$CASE_DIR/approval.saved"
      printf 'invalid\n' >"$refresh_run/approval.sig" ;;
    binary) printf '\nMOCK_RESUME_INVENTORY=DB_ONLY\n' >>"$FIXTURE_ENV" ;;
    sqlpatch)
      cp -- "$refresh_run/validation_sqlpatch_DB1.log" "$CASE_DIR/sqlpatch.saved"
      printf 'onvolledig SQL-patchbewijs\n' >"$refresh_run/validation_sqlpatch_DB1.log" ;;
    history)
      cp -- "$refresh_run/state_history.log" "$CASE_DIR/history.saved"
      sed 's/|OEM_REFRESH||1|/|VALIDATION||1|/' "$CASE_DIR/history.saved" >"$refresh_run/state_history.log" ;;
    validation) printf '\nMOCK_VALIDATION_INVALID_COUNT=1\n' >>"$FIXTURE_ENV" ;;
    upload) printf '\nMOCK_RC_resume_oem_refresh=1\n' >>"$FIXTURE_ENV" ;;
  esac
  attempt_evidence=$(refresh_evidence)
  refresh_resume; rc=$?
  [[ $(refresh_evidence) == "$attempt_evidence" ]] || rc=98
  case "$fault" in
    approval) grep -Fq 'approval signature' "$refresh_out" || rc=97; cp -- "$CASE_DIR/approval.saved" "$refresh_run/approval.sig" ;;
    binary) grep -Fq 'OEM_REFRESH_RESUME_BLOCKED|check=binary_inventory' "$refresh_run/commands.log" || rc=97; sed -i '$d' "$FIXTURE_ENV" ;;
    sqlpatch) grep -Fq 'OEM_REFRESH_RESUME_BLOCKED|check=sqlpatch' "$refresh_run/commands.log" || rc=97; cp -- "$CASE_DIR/sqlpatch.saved" "$refresh_run/validation_sqlpatch_DB1.log" ;;
    history) grep -Fq 'OEM_REFRESH_RESUME_BLOCKED|check=state_history' "$refresh_run/commands.log" || rc=97; cp -- "$CASE_DIR/history.saved" "$refresh_run/state_history.log" ;;
    validation) grep -Fq 'Eindvalidatie is niet voor iedere database geslaagd.' "$refresh_run/commands.log" || rc=97; sed -i '$d' "$FIXTURE_ENV" ;;
    upload) grep -Fq 'COMMAND_END|label=resume_oem_refresh|' "$refresh_run/commands.log" || rc=97; sed -i '$d' "$FIXTURE_ENV" ;;
  esac
  [[ $(refresh_evidence) == "$before" ]] || rc=96
  record "OEM-refresh-RESUME blokkeert bij $fault en bewaart de herstelreden" "$expected" "$rc" "$refresh_out"
done

original_upload_hash=$(sha256sum "$refresh_run/oem_refresh.log")
refresh_resume; rc=$?
[[ $(sha256sum "$refresh_run/oem_refresh.log") == "$original_upload_hash" ]] &&
  grep -Fq '|MANUAL_INTERVENTION_REQUIRED|12_COMPLETE|COMPLETE|' "$refresh_run/state_history.log" || rc=98
tail -n "+$((refresh_log_start + 1))" "$refresh_run/commands.log" >"$CASE_DIR/resume-commands.log"
if grep -Eq 'COMMAND_START\|label=(apply_(db_ru|ojvm)|datapatch_|utlrp_|startup_|shutdown_|listener_(start|stop))' "$CASE_DIR/resume-commands.log"; then rc=99; fi
[[ $(grep -Fc 'COMMAND_START|label=resume_oem_refresh|' "$CASE_DIR/resume-commands.log") == 2 ]] || rc=97
record 'OEM-refresh-RESUME vanuit oude RESUME-state voltooit uitsluitend validatie en upload' 0 "$rc" "$refresh_out"

(
  set -e
  source "$ROOT/lib/opg_core.sh"
  # shellcheck source=/dev/null
  source <(sed -n -e '/^inventory_contains_patch() {$/,/^}$/p' \
    -e '/^verify_opatch_inventory() {$/,/^}$/p' \
    -e '/^validate_sqlpatch_readiness_output() {$/,/^}$/p' \
    -e '/^verify_database_state_unchanged() {$/,/^}$/p' \
    -e '/^verify_oem_refresh_patch_status() {$/,/^}$/p' "$ROOT/patchGD_guard.sh")
  OPG_TEST_MODE=0 RUN_DIR="$CASE_DIR/fresh-inventory" TARGET_ORACLE_HOME=$HOME_DIR DB_PATCH=39472050 OJVM_PATCH=39222882
  mkdir "$RUN_DIR"
  printf '"DB1","%s","Y","true","PRIMARY"\n' "$HOME_DIR" >"$RUN_DIR/database_state_before.csv"
  printf 'No target patches installed.\n' >"$RUN_DIR/preapply_inventory.txt"
  opg_manifest_sids() { echo DB1; }
  opg_read_original_state() {
    case "$2" in running) echo true ;; open_mode) echo 'READ WRITE' ;; cdb) echo NO ;; esac
  }
  pgrep() { echo 12345; }
  readlink() { printf '%s/bin/oracle\n' "$TARGET_ORACLE_HOME"; }
  opg_run_capture() {
    printf 'Oracle Home : %s\nInterim patches (2) :\nPatch %s : applied\nPatch %s : applied\n\nOPatch succeeded.\n' \
      "$TARGET_ORACLE_HOME" "$DB_PATCH" "$OJVM_PATCH" >"$2"
  }
  opg_sqlplus() {
    printf 'DB|DB1|PRIMARY|READ WRITE|NO\nPDB|\nSERVICES|\nCOMPONENT_INVALID|0\nASM_FILES|0\n' >"$4"
    printf 'SQLPATCH|%s|%s|SUCCESS|20261204091500123456\n' "$DB_PATCH" "${fixture_action:-APPLY}" >>"$4"
    printf 'SQLPATCH|%s|APPLY|SUCCESS|20261204091500123456\n' "$OJVM_PATCH" >>"$4"
  }
  opg_completion_marker_valid() { :; }
  validate_datapatch_sqlpatch_output() { :; }
  compare_registry_with_baseline() { :; }
  verify_no_unexpected_home_processes() { :; }
  verify_database_state_unchanged && exit 91
  verify_oem_refresh_patch_status
  grep -Fq 'READY|patch_id=39472050|action=APPLY|status=SUCCESS' "$RUN_DIR/sqlpatch_readiness_resume_oem_DB1.psv"
  fixture_action=ROLLBACK
  if verify_oem_refresh_patch_status; then exit 92; fi
)
record 'OEM-refresh-RESUME vergelijkt actuele SQL-patchstatus met de verse binary inventory' 0 "$?"

printf '\nResultaat: %s geslaagd, %s mislukt\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
