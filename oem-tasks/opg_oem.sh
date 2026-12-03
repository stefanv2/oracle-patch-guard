#!/usr/bin/env bash
# Oracle Patch Guard generic OEM entrypoint.
# Discovery/context/routing only; all safety and patch decisions remain in core.
set -u
set -o pipefail
umask 077
IFS=$'\n\t'

readonly EXIT_CONDITIONAL=10 EXIT_BLOCKED=20 EXIT_UNKNOWN=30 EXIT_USAGE=70
readonly SAFE_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH=$SAFE_PATH

SCRIPT_NAME=${0##*/}
COMMAND=${1:-}
CLEANUP_RUN_ID=
BLACKOUT_RUN_ID=
BLACKOUT_DURATION=
EXPECTED_RUN_ID=
if [[ "$COMMAND" == cleanup-stage && $# -eq 3 && ${2:-} == --run-id ]]; then
  CLEANUP_RUN_ID=$3
elif [[ "$COMMAND" == blackout-stop && $# -eq 3 && ${2:-} == --run-id ]]; then
  BLACKOUT_RUN_ID=$3
elif [[ "$COMMAND" == blackout-start && $# -eq 3 && ${2:-} == --duration ]]; then
  BLACKOUT_DURATION=$3
elif [[ "$COMMAND" == apply && $# -eq 3 && ${2:-} == --run-id ]]; then
  EXPECTED_RUN_ID=$3
elif [[ $# -ne 1 ]]; then
  COMMAND=
fi

fail() {
  local code=$1 phase=$2 message=$3 reason=${4:-} status=BLOCKED
  (( code == EXIT_UNKNOWN )) && status=UNKNOWN
  printf 'OPG OEM %s: %s\n' "$status" "$message" >&2
  if [[ -n "$reason" ]]; then
    printf 'OPG_OEM_RESULT|status=%s|phase=%s|reason=%s|exit_code=%s\n' "$status" "$phase" "$reason" "$code"
  else
    printf 'OPG_OEM_RESULT|status=%s|phase=%s|exit_code=%s\n' "$status" "$phase" "$code"
  fi
  exit "$code"
}

usage() {
  printf 'Gebruik: %s {version|precheck|prepare|stage-media|create-window|assess|plan|stage|apply [--run-id RUN_ID]|blackout-start [--duration HH:MM]|blackout-stop --run-id RUN_ID|publish-completion|approval-check|show-context|new-run|cleanup-stage --run-id RUN_ID}\n' "$SCRIPT_NAME" >&2
  exit "$EXIT_USAGE"
}

case "$COMMAND" in
  version|precheck|prepare|stage-media|create-window|assess|plan|stage|apply|publish-completion|approval-check|show-context|new-run|cleanup-stage|blackout-start|blackout-stop) ;;
  *) usage ;;
esac

emit_version() {
  local script_path release_root release_id wrapper_sha256
  script_path=$(readlink -f -- "$0" 2>/dev/null) || fail "$EXIT_UNKNOWN" VERSION 'Wrapperpad kon niet betrouwbaar worden opgelost.'
  [[ -f "$script_path" && -r "$script_path" && ! -L "$script_path" ]] || fail "$EXIT_UNKNOWN" VERSION 'Uitgevoerde wrapper is niet veilig leesbaar.'
  wrapper_sha256=$(sha256sum -- "$script_path" 2>/dev/null | awk '{print $1}') || fail "$EXIT_UNKNOWN" VERSION 'Wrapper-SHA256 kon niet worden berekend.'
  [[ "$wrapper_sha256" =~ ^[a-f0-9]{64}$ ]] || fail "$EXIT_UNKNOWN" VERSION 'Wrapper-SHA256 is ongeldig.'
  release_root=$(cd -P -- "${script_path%/*}/.." 2>/dev/null && pwd -P) || fail "$EXIT_UNKNOWN" VERSION 'Release-root kon niet betrouwbaar worden opgelost.'
  release_id=${release_root##*/}
  [[ "$release_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ ]] || fail "$EXIT_UNKNOWN" VERSION 'Release-identificatie is ongeldig.'
  printf 'OPG_VERSION|release=%s|wrapper_sha256=%s\n' "$release_id" "$wrapper_sha256"
}

if [[ "$COMMAND" == version ]]; then
  emit_version
  exit 0
fi

trim() {
  local value=$1
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

config_path_value() {
  local config=$1 wanted=$2 raw key value found='' line_no=0 mode perm owner
  [[ -f "$config" && -r "$config" && ! -L "$config" ]] || fail "$EXIT_BLOCKED" CONFIG "Centrale Patch Guard-config ontbreekt of is onveilig: ${config}"
  mode=$(stat -c '%a' "$config" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONFIG 'Configmode kon niet worden bepaald.'
  [[ "$mode" =~ ^[0-7]{3,4}$ ]] || fail "$EXIT_UNKNOWN" CONFIG 'Configmode is ongeldig.'
  perm=$((8#$mode)); (( (perm & 0022) == 0 )) || fail "$EXIT_BLOCKED" CONFIG 'Centrale config is group/world-writable.'
  if [[ ${TEST_MODE:-false} != true ]]; then owner=$(stat -c '%U' "$config" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONFIG 'Configowner kon niet worden bepaald.'; [[ "$owner" == root ]] || fail "$EXIT_BLOCKED" CONFIG 'Live config moet root-owned zijn.'; fi
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line_no=$((line_no + 1)); raw=${raw%$'\r'}; raw=$(trim "$raw")
    [[ -n "$raw" && ${raw:0:1} != '#' ]] || continue
    [[ "$raw" == *=* ]] || continue
    key=$(trim "${raw%%=*}"); value=$(trim "${raw#*=}")
    [[ "$key" == "$wanted" ]] || continue
    [[ -z "$found" ]] || fail "$EXIT_BLOCKED" CONFIG "Dubbele sleutel ${wanted} in ${config}."
    found=$value
  done <"$config"
  [[ -n "$found" ]] || fail "$EXIT_BLOCKED" CONFIG "Verplichte configsleutel ontbreekt of is leeg: ${wanted}"
  [[ "$found" == /* && "$found" =~ ^/[A-Za-z0-9_./-]+$ && "$found" != *'//'*
     && "$found" != */../* && "$found" != */./* && "$found" != */.. && "$found" != */. ]] || fail "$EXIT_BLOCKED" CONFIG "Ongeldig absoluut pad voor ${wanted}."
  printf '%s' "$found"
}

pin_release() {
  local release_root wrapper_path
  release_root=$(cd -P -- "${OPG_ROOT}/current" 2>/dev/null && pwd -P) ||
    fail "$EXIT_BLOCKED" ROUTING 'Geconfigureerde current-release ontbreekt.'
  wrapper_path=$(readlink -f -- "$1") || fail "$EXIT_UNKNOWN" ROUTING 'Wrapperpad kon niet worden opgelost.'
  TASK_ROOT=${release_root}/oem-tasks
  PROJECT_ROOT=${release_root}/project
  [[ "$wrapper_path" == "$TASK_ROOT/opg_oem.sh" && -d "$TASK_ROOT" && ! -L "$TASK_ROOT" &&
      -d "$PROJECT_ROOT" && ! -L "$PROJECT_ROOT" ]] ||
    fail "$EXIT_BLOCKED" ROUTING 'Wrapper en geconfigureerde current horen niet bij dezelfde release.'
}

TEST_MODE=false
if [[ ${OPG_WRAPPER_TEST_MODE:-0} == 1 ]]; then
  TEST_MODE=true
  [[ ${OPG_TEST_ROOT:-} == /tmp/opg-oem-wrapper-tests.* ]] || fail "$EXIT_USAGE" INIT 'Ongeldige testroot.'
  CONFIG_FILE=${OPG_TEST_CONFIG:-${OPG_TEST_ROOT}/etc/patchGD_guard.conf}
  if [[ -n ${OPG_TEST_OPG_ROOT:-} ]]; then OPG_ROOT=$OPG_TEST_OPG_ROOT; else OPG_ROOT=$(config_path_value "$CONFIG_FILE" OPG_ROOT) || exit $?; fi
  if [[ -n ${OPG_TEST_APPROVAL_ROOT:-} ]]; then APPROVAL_ROOT=$OPG_TEST_APPROVAL_ROOT; elif [[ -n ${OPG_TEST_OPG_ROOT:-} ]]; then APPROVAL_ROOT=${OPG_ROOT}/approvals; else APPROVAL_ROOT=$(config_path_value "$CONFIG_FILE" APPROVAL_ROOT) || exit $?; fi
  CONTEXT_ROOT=${OPG_TEST_CONTEXT_ROOT:-${OPG_TEST_ROOT}/var/lib/oracle-patch-guard}
  TASK_ROOT=${OPG_TEST_TASK_ROOT:-${OPG_ROOT}/current/oem-tasks}
  PROJECT_ROOT=${OPG_TEST_PROJECT_ROOT:-${OPG_TEST_ROOT}/current/project}
  DISCOVERY_FIXTURE=${OPG_TEST_DISCOVERY_FIXTURE:-${OPG_TEST_ROOT}/discovery.psv}
  CONTEXT_OWNER=${OPG_TEST_CONTEXT_OWNER:-$(id -un)}
  CONTEXT_GROUP=${OPG_TEST_CONTEXT_GROUP:-$(id -gn)}
  SUDO_BIN=${OPG_TEST_SUDO_BIN:-${OPG_TEST_ROOT}/mock-sudo}
  CONTEXT_HELPER=${OPG_TEST_CONTEXT_HELPER:-${OPG_TEST_ROOT}/local-sbin/opg_context_root.sh}
  CONTEXT_HELPER_OWNER=${OPG_TEST_CONTEXT_HELPER_OWNER:-$(id -un)}
  CONTEXT_HELPER_GROUP=${OPG_TEST_CONTEXT_HELPER_GROUP:-$(id -gn)}
  CONTEXT_HELPER_PARENT_STOP=${OPG_TEST_CONTEXT_HELPER_PARENT_STOP:-${OPG_TEST_ROOT}/local-sbin}
  MEDIA_STAGE_HELPER=${OPG_TEST_MEDIA_STAGE_HELPER:-${OPG_TEST_ROOT}/local-sbin/opg_media_stage_root.sh}
  MEDIA_STAGE_HELPER_OWNER=${OPG_TEST_MEDIA_STAGE_HELPER_OWNER:-$(id -un)}
  MEDIA_STAGE_HELPER_GROUP=${OPG_TEST_MEDIA_STAGE_HELPER_GROUP:-$(id -gn)}
  MEDIA_STAGE_HELPER_PARENT_STOP=${OPG_TEST_MEDIA_STAGE_HELPER_PARENT_STOP:-${OPG_TEST_ROOT}/local-sbin}
else
  CONFIG_FILE=/etc/oracle-patch-guard/patchGD_guard.conf
  OPG_ROOT=$(config_path_value "$CONFIG_FILE" OPG_ROOT) || exit $?
  APPROVAL_ROOT=$(config_path_value "$CONFIG_FILE" APPROVAL_ROOT) || exit $?
  CONTEXT_ROOT=/var/lib/oracle-patch-guard
  pin_release "${BASH_SOURCE[0]}"
  DISCOVERY_FIXTURE=
  CONTEXT_OWNER=root
  CONTEXT_GROUP=oinstall
  SUDO_BIN=/usr/bin/sudo
  CONTEXT_HELPER=/usr/local/sbin/opg_context_root.sh
  CONTEXT_HELPER_OWNER=root
  CONTEXT_HELPER_GROUP=root
  CONTEXT_HELPER_PARENT_STOP=/
  MEDIA_STAGE_HELPER=/usr/local/sbin/opg_media_stage_root.sh
  MEDIA_STAGE_HELPER_OWNER=root
  MEDIA_STAGE_HELPER_GROUP=root
  MEDIA_STAGE_HELPER_PARENT_STOP=/
fi

for deployment_path in "$OPG_ROOT" "$APPROVAL_ROOT"; do
  [[ "$deployment_path" == /* && "$deployment_path" =~ ^/[A-Za-z0-9_./-]+$ && "$deployment_path" != *'//'*
     && "$deployment_path" != */../* && "$deployment_path" != */./* && "$deployment_path" != */.. && "$deployment_path" != */. ]] || fail "$EXIT_BLOCKED" CONFIG 'Relatief of ongeldig deploymentpad geweigerd.'
done

CONTEXT_FILE=${CONTEXT_ROOT}/current_run.json
ACTIVE_CYCLE_FILE=${OPG_ROOT}/config/active_cycle
PREPARE_SCRIPT=${TASK_ROOT}/opg_prepare_host.sh
WINDOW_SCRIPT=${TASK_ROOT}/opg_create_window.sh
ASSESS_SCRIPT=${TASK_ROOT}/opg_assess_task.sh
STAGE_SCRIPT=${TASK_ROOT}/opg_stage_approval.sh
CORE_SCRIPT=${PROJECT_ROOT}/patchGD_guard.sh
APPLY_SCRIPT=${PROJECT_ROOT}/oem_apply.sh
APPROVAL_CHECK_SCRIPT=${PROJECT_ROOT}/oem_approval_check.sh
SUMMARY_SCRIPT=${PROJECT_ROOT}/lib/opg_result_summary_v1.1.sh
BLACKOUT_SCRIPT=${TASK_ROOT}/opg_blackout.py

PATCH_ROOT=
OPATCH_ROOT=
RUN_ROOT=/var/log/oracle-patch-guard
ORATAB_FILE=/etc/oratab
LOCAL_MEDIA_MODE=disabled

require_safe_file() {
  local path=$1 description=$2 mode perm
  [[ -f "$path" && -r "$path" && ! -L "$path" ]] || fail "$EXIT_BLOCKED" DISCOVERY "${description} ontbreekt, is niet leesbaar/regulier of is een symlink: ${path}"
  mode=$(stat -c '%a' "$path" 2>/dev/null) || fail "$EXIT_UNKNOWN" DISCOVERY "Modes konden niet worden bepaald voor ${path}."
  [[ "$mode" =~ ^[0-7]{3,4}$ ]] || fail "$EXIT_UNKNOWN" DISCOVERY "Ongeldige mode voor ${path}."
  perm=$((8#$mode))
  (( (perm & 0022) == 0 )) || fail "$EXIT_BLOCKED" DISCOVERY "${description} is group/world-writable: ${path} (${mode})."
}

load_local_paths() {
  local raw key value line_no=0 scope=${1:-all}
  declare -A seen=()
  [[ -f "$CONFIG_FILE" && -r "$CONFIG_FILE" && ! -L "$CONFIG_FILE" ]] || fail "$EXIT_BLOCKED" CONFIG "Centrale Patch Guard-config ontbreekt of is onveilig: ${CONFIG_FILE}"
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line_no=$((line_no + 1)); raw=${raw%$'\r'}
    raw=$(trim "$raw")
    [[ -n "$raw" && ${raw:0:1} != '#' ]] || continue
    [[ "$raw" == *=* ]] || continue
    key=$(trim "${raw%%=*}"); value=$(trim "${raw#*=}")
    [[ "$scope" != cleanup || "$key" == RUN_ROOT ]] || continue
    if [[ "$value" == '"'*'"' && ${#value} -ge 2 ]]; then value=${value:1:${#value}-2}; fi
    case "$key" in
      PATCH_ROOT|OPATCH_ROOT|RUN_ROOT|ORATAB_FILE)
        [[ -z ${seen[$key]+x} ]] || fail "$EXIT_BLOCKED" CONFIG "Dubbele sleutel ${key} in ${CONFIG_FILE}."
        [[ "$value" == /* && "$value" =~ ^/[A-Za-z0-9_./-]+$ ]] || fail "$EXIT_BLOCKED" CONFIG "Ongeldig absoluut pad voor ${key} op regel ${line_no}."
        printf -v "$key" '%s' "$value"; seen[$key]=1
        ;;
      LOCAL_MEDIA_MODE)
        [[ -z ${seen[$key]+x} ]] || fail "$EXIT_BLOCKED" CONFIG "Dubbele sleutel ${key} in ${CONFIG_FILE}."
        [[ "$value" == disabled || "$value" == required ]] || fail "$EXIT_BLOCKED" CONFIG 'LOCAL_MEDIA_MODE moet disabled of required zijn.'
        LOCAL_MEDIA_MODE=$value; seen[$key]=1
        ;;
      *) ;;
    esac
  done <"$CONFIG_FILE"
  if [[ "$scope" == cleanup ]]; then
    [[ -n ${seen[RUN_ROOT]+x} ]] || fail "$EXIT_BLOCKED" CONFIG 'Verplichte configsleutel ontbreekt: RUN_ROOT.'
    return
  fi
  for key in PATCH_ROOT OPATCH_ROOT RUN_ROOT; do
    [[ -n ${seen[$key]+x} ]] || fail "$EXIT_BLOCKED" CONFIG "Verplichte configsleutel ontbreekt: ${key}."
  done
  if [[ "$TEST_MODE" != true && "$LOCAL_MEDIA_MODE" != required ]]; then fail "$EXIT_BLOCKED" CONFIG 'Pilot07 productie vereist LOCAL_MEDIA_MODE=required; share-fallback is geweigerd.'; fi
}

load_cycle() {
  local raw cycle_file key value line_no=0
  declare -A values=() seen=()
  require_safe_file "$ACTIVE_CYCLE_FILE" active-cycle
  mapfile -t active_lines < <(sed 's/\r$//' "$ACTIVE_CYCLE_FILE" | awk '{$1=$1} NF && $1 !~ /^#/ {print}')
  [[ ${#active_lines[@]} -eq 1 ]] || fail "$EXIT_BLOCKED" CYCLE 'active_cycle moet exact één niet-lege waarde bevatten.'
  PATCH_CYCLE=${active_lines[0]}
  [[ "$PATCH_CYCLE" =~ ^[A-Z][A-Z0-9_-]{2,31}$ ]] || fail "$EXIT_BLOCKED" CYCLE "Ongeldige actieve patchcycle: ${PATCH_CYCLE}"
  CYCLE_DIR=${PATCH_ROOT}/${PATCH_CYCLE}
  [[ -d "$CYCLE_DIR" && ! -L "$CYCLE_DIR" ]] || fail "$EXIT_BLOCKED" CYCLE "Cycle-directory ontbreekt of is een symlink: ${CYCLE_DIR}"
  cycle_file=${CYCLE_DIR}/opg_cycle.conf
  require_safe_file "$cycle_file" opg_cycle.conf
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line_no=$((line_no + 1)); raw=${raw%$'\r'}; raw=$(trim "$raw")
    [[ -n "$raw" && ${raw:0:1} != '#' ]] || continue
    [[ "$raw" == *=* ]] || fail "$EXIT_BLOCKED" CYCLE "Ongeldige metadataregel ${line_no}."
    key=$(trim "${raw%%=*}"); value=$(trim "${raw#*=}")
    case "$key" in PATCH_CYCLE|DB_RU_PATCH_ID|OJVM_PATCH_ID|OPATCH_VERSION|OPATCH_ZIP|DB_RU_ZIP|DB_RU_ZIP_SHA256|OJVM_ZIP|OJVM_ZIP_SHA256|OPATCH_ZIP_SHA256|ARTIFACT_MANIFEST|ARTIFACT_MANIFEST_SIG) ;; *) fail "$EXIT_BLOCKED" CYCLE "Onbekende cycle-key: ${key}" ;; esac
    [[ -z ${seen[$key]+x} ]] || fail "$EXIT_BLOCKED" CYCLE "Dubbele cycle-key: ${key}"
    [[ -n "$value" ]] || fail "$EXIT_BLOCKED" CYCLE "Lege cycle-waarde: ${key}"
    values[$key]=$value; seen[$key]=1
  done <"$cycle_file"
  for key in PATCH_CYCLE DB_RU_PATCH_ID OJVM_PATCH_ID OPATCH_VERSION OPATCH_ZIP; do
    [[ -n ${values[$key]+x} ]] || fail "$EXIT_BLOCKED" CYCLE "Verplichte cycle-key ontbreekt: ${key}"
  done
  [[ ${values[PATCH_CYCLE]} == "$PATCH_CYCLE" ]] || fail "$EXIT_BLOCKED" CYCLE 'active_cycle en opg_cycle.conf conflicteren.'
  DB_RU_PATCH_ID=${values[DB_RU_PATCH_ID]}; OJVM_PATCH_ID=${values[OJVM_PATCH_ID]}
  OPATCH_VERSION=${values[OPATCH_VERSION]}; OPATCH_ZIP=${values[OPATCH_ZIP]}
  [[ "$DB_RU_PATCH_ID" =~ ^[0-9]{6,10}$ ]] || fail "$EXIT_BLOCKED" CYCLE 'DB RU patch-ID is niet numeriek/geldig.'
  [[ "$OJVM_PATCH_ID" =~ ^[0-9]{6,10}$ ]] || fail "$EXIT_BLOCKED" CYCLE 'OJVM patch-ID is niet numeriek/geldig.'
  [[ "$DB_RU_PATCH_ID" != "$OJVM_PATCH_ID" ]] || fail "$EXIT_BLOCKED" CYCLE 'DB RU en OJVM patch-ID zijn gelijk.'
  [[ "$OPATCH_VERSION" =~ ^[0-9]+([.][0-9]+){3,5}$ ]] || fail "$EXIT_BLOCKED" CYCLE 'Ongeldige OPatch-versie.'
  [[ "$OPATCH_ZIP" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*[.]zip$ && "$OPATCH_ZIP" != */* ]] || fail "$EXIT_BLOCKED" CYCLE 'Ongeldige OPatch ZIP-bestandsnaam.'
  if [[ "$LOCAL_MEDIA_MODE" == required ]]; then
    for key in DB_RU_ZIP DB_RU_ZIP_SHA256 OJVM_ZIP OJVM_ZIP_SHA256 OPATCH_ZIP_SHA256 ARTIFACT_MANIFEST ARTIFACT_MANIFEST_SIG; do
      [[ -n ${values[$key]+x} ]] || fail "$EXIT_BLOCKED" CYCLE "Verplichte Pilot07 cycle-key ontbreekt: ${key}"
    done
    [[ ${values[DB_RU_ZIP]} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*[.]zip$ && -f "$CYCLE_DIR/${values[DB_RU_ZIP]}" && ! -L "$CYCLE_DIR/${values[DB_RU_ZIP]}" ]] || fail "$EXIT_BLOCKED" CYCLE 'DB RU transport-ZIP ontbreekt of is onveilig.'
    [[ ${values[OJVM_ZIP]} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*[.]zip$ && -f "$CYCLE_DIR/${values[OJVM_ZIP]}" && ! -L "$CYCLE_DIR/${values[OJVM_ZIP]}" ]] || fail "$EXIT_BLOCKED" CYCLE 'OJVM transport-ZIP ontbreekt of is onveilig.'
  else
    [[ -d "$CYCLE_DIR/$DB_RU_PATCH_ID" && ! -L "$CYCLE_DIR/$DB_RU_PATCH_ID" ]] || fail "$EXIT_BLOCKED" CYCLE 'DB RU patch-directory ontbreekt of is een symlink.'
    [[ -d "$CYCLE_DIR/$OJVM_PATCH_ID" && ! -L "$CYCLE_DIR/$OJVM_PATCH_ID" ]] || fail "$EXIT_BLOCKED" CYCLE 'OJVM patch-directory ontbreekt of is een symlink.'
  fi
  [[ -f "$OPATCH_ROOT/$OPATCH_ZIP" && -r "$OPATCH_ROOT/$OPATCH_ZIP" && ! -L "$OPATCH_ROOT/$OPATCH_ZIP" ]] || fail "$EXIT_BLOCKED" CYCLE "OPatch ZIP ontbreekt in de door core geconfigureerde OPATCH_ROOT: ${OPATCH_ROOT}/${OPATCH_ZIP}"
}

canonical_home() {
  local home=$1
  [[ "$home" == /* && -d "$home" && ! -L "$home" && -x "$home/bin/oracle" ]] || return 1
  (cd -P -- "$home" 2>/dev/null && pwd -P)
}

discover_from_fixture() {
  local sid home active extra canonical
  require_safe_file "$DISCOVERY_FIXTURE" discovery-fixture
  DISCOVERED_TARGETS=()
  while IFS='|' read -r sid home active extra; do
    [[ -z "$extra" && -n "$sid" ]] || fail "$EXIT_BLOCKED" TARGET 'Ongeldige discovery-fixture.'
    [[ "$sid" =~ ^[A-Za-z0-9_#$]+$ && "$sid" != +ASM* ]] || continue
    canonical=$(canonical_home "$home") || continue
    [[ "$active" == "$canonical" ]] || continue
    DISCOVERED_TARGETS+=("${sid}|${canonical}")
  done <"$DISCOVERY_FIXTURE"
}

discover_from_oratab() {
  local raw sid home autostart extra canonical process_dir process_name exe matched
  [[ -f "$ORATAB_FILE" && -r "$ORATAB_FILE" && ! -L "$ORATAB_FILE" ]] || fail "$EXIT_BLOCKED" TARGET "oratab ontbreekt of is onveilig: ${ORATAB_FILE}"
  DISCOVERED_TARGETS=()
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    raw=${raw%$'\r'}; raw=$(trim "$raw")
    [[ -n "$raw" && ${raw:0:1} != '#' ]] || continue
    IFS=: read -r sid home autostart extra <<<"$raw"
    [[ -z ${extra:-} && "$autostart" =~ ^[YN]$ && "$sid" =~ ^[A-Za-z0-9_#$]+$ && "$sid" != +ASM* ]] || continue
    [[ ! "$home" =~ /grid([/]|$) ]] || continue
    canonical=$(canonical_home "$home") || continue
    matched=false
    for process_dir in /proc/[0-9]*; do
      [[ -r "$process_dir/cmdline" ]] || continue
      process_name=
      IFS= read -r -d '' process_name <"$process_dir/cmdline" 2>/dev/null || true
      [[ ${process_name##*/} == "ora_pmon_${sid}" ]] || continue
      exe=$(readlink -f "$process_dir/exe" 2>/dev/null || true)
      [[ "$exe" == "$canonical/bin/oracle" ]] && matched=true
    done
    [[ "$matched" == true ]] && DISCOVERED_TARGETS+=("${sid}|${canonical}")
  done <"$ORATAB_FILE"
}

discover_target() {
  local sid home extra joined
  if [[ "$TEST_MODE" == true ]]; then discover_from_fixture; else discover_from_oratab; fi
  [[ ${#DISCOVERED_TARGETS[@]} -eq 1 ]] || {
    if [[ ${#DISCOVERED_TARGETS[@]} -eq 0 ]]; then fail "$EXIT_BLOCKED" TARGET 'Geen unieke actieve non-ASM Oracle database target gevonden.'; fi
    joined=$(IFS=,; printf '%s' "${DISCOVERED_TARGETS[*]}")
    fail "$EXIT_BLOCKED" TARGET "Meerdere actieve Oracle targets gevonden; automatische keuze geweigerd: ${joined}"
  }
  IFS='|' read -r sid home extra <<<"${DISCOVERED_TARGETS[0]}"
  [[ -z "$extra" ]] || fail "$EXIT_UNKNOWN" TARGET 'Interne targetparserfout.'
  ORACLE_SID=$sid; ORACLE_HOME=$home
  set_target_environment
}

set_target_environment() {
  SHORT_HOST=${OPG_TEST_SHORT_HOST:-$(hostname -s 2>/dev/null || true)}
  FQDN=${OPG_TEST_FQDN:-$(hostname -f 2>/dev/null || hostname 2>/dev/null || true)}
  [[ "$SHORT_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$ ]] || fail "$EXIT_BLOCKED" TARGET 'Short hostname is ongeldig.'
  [[ "$FQDN" =~ ^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$ ]] || fail "$EXIT_BLOCKED" TARGET 'FQDN is ongeldig.'
  LD_LIBRARY_PATH=${ORACLE_HOME}/lib:/lib:/usr/lib
}

discover_all() {
  load_local_paths
  load_cycle
  discover_target
}

context_get() {
  local key=$1
  python3 - "$CONTEXT_FILE" "$key" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
value = data.get(sys.argv[2])
if not isinstance(value, str) or not value:
    raise SystemExit(1)
print(value)
PY
}

read_context_file() {
  local identity
  [[ -f "$CONTEXT_FILE" && -r "$CONTEXT_FILE" && ! -L "$CONTEXT_FILE" ]] || fail "$EXIT_BLOCKED" CONTEXT 'current_run.json ontbreekt, is onleesbaar of is een symlink.'
  identity=$(stat -c '%U:%G:%a' "$CONTEXT_FILE" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONTEXT 'Contextpermissions konden niet worden bepaald.'
  [[ "$identity" == "${CONTEXT_OWNER}:${CONTEXT_GROUP}:640" ]] || fail "$EXIT_BLOCKED" CONTEXT "Contextpermissions wijken af: ${identity}."
  RUN_ID=$(context_get run_id) || fail "$EXIT_BLOCKED" CONTEXT 'RUN_ID ontbreekt in current_run.json.'
  CTX_SHORT_HOST=$(context_get short_hostname) || fail "$EXIT_BLOCKED" CONTEXT 'short_hostname ontbreekt.'
  CTX_FQDN=$(context_get fqdn) || fail "$EXIT_BLOCKED" CONTEXT 'fqdn ontbreekt.'
  CTX_SID=$(context_get oracle_sid) || fail "$EXIT_BLOCKED" CONTEXT 'oracle_sid ontbreekt.'
  CTX_HOME=$(context_get oracle_home) || fail "$EXIT_BLOCKED" CONTEXT 'oracle_home ontbreekt.'
  CTX_CYCLE=$(context_get patch_cycle) || fail "$EXIT_BLOCKED" CONTEXT 'patch_cycle ontbreekt.'
  CTX_DB=$(context_get db_ru_patch_id) || fail "$EXIT_BLOCKED" CONTEXT 'db_ru_patch_id ontbreekt.'
  CTX_OJVM=$(context_get ojvm_patch_id) || fail "$EXIT_BLOCKED" CONTEXT 'ojvm_patch_id ontbreekt.'
  CTX_OPATCH_VERSION=$(context_get opatch_version) || fail "$EXIT_BLOCKED" CONTEXT 'opatch_version ontbreekt.'
  CTX_OPATCH_ZIP=$(context_get opatch_zip) || fail "$EXIT_BLOCKED" CONTEXT 'opatch_zip ontbreekt.'
  CTX_CONFIG=$(context_get config_path) || fail "$EXIT_BLOCKED" CONTEXT 'config_path ontbreekt.'
  WINDOW_ID=$(context_get window_id) || fail "$EXIT_BLOCKED" CONTEXT 'window_id ontbreekt.'
  [[ "$RUN_ID" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]] || fail "$EXIT_BLOCKED" CONTEXT 'RUN_ID in context is ongeldig.'
}

fail_context_metadata_mismatch() {
  local message=$1
  if [[ "$COMMAND" == apply ]]; then
    fail "$EXIT_BLOCKED" CONTEXT "$message" CONTEXT_METADATA_MISMATCH
  fi
  fail "$EXIT_BLOCKED" CONTEXT "$message"
}

validate_context_file() {
  read_context_file
  [[ "$CTX_SHORT_HOST" == "$SHORT_HOST" && "$CTX_FQDN" == "$FQDN" && "$CTX_SID" == "$ORACLE_SID" && "$CTX_HOME" == "$ORACLE_HOME" ]] || fail_context_metadata_mismatch 'Opgeslagen targetcontext wijkt af van verse discovery.'
  [[ "$CTX_CYCLE" == "$PATCH_CYCLE" && "$CTX_DB" == "$DB_RU_PATCH_ID" && "$CTX_OJVM" == "$OJVM_PATCH_ID" && "$CTX_OPATCH_VERSION" == "$OPATCH_VERSION" && "$CTX_OPATCH_ZIP" == "$OPATCH_ZIP" ]] || fail_context_metadata_mismatch 'Opgeslagen patchcyclecontext wijkt af van centrale metadata.'
  [[ "$CTX_CONFIG" == "$CONFIG_FILE" ]] || fail_context_metadata_mismatch 'Opgeslagen configpad wijkt af.'
}

ensure_context_root() {
  require_context_helper
  sudo_context_helper prepare-root || fail "$EXIT_UNKNOWN" CONTEXT 'Contextroot kon niet via de begrensde sudo-helper worden voorbereid.'
  [[ -d "$CONTEXT_ROOT" && ! -L "$CONTEXT_ROOT" ]] || fail "$EXIT_BLOCKED" CONTEXT 'Contextroot is geen veilige directory.'
  local identity
  identity=$(stat -c '%U:%G:%a' "$CONTEXT_ROOT" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONTEXT 'Contextrootpermissions konden niet worden bepaald.'
  [[ "$identity" == "${CONTEXT_OWNER}:${CONTEXT_GROUP}:750" ]] || fail "$EXIT_BLOCKED" CONTEXT "Contextrootpermissions wijken af: ${identity}."
}

derive_new_context() {
  local stamp run_stamp
  stamp=${OPG_TEST_NOW_ISO:-$(date -u '+%Y-%m-%dT%H:%M:%SZ')}
  run_stamp=${OPG_TEST_RUN_STAMP:-$(date -u '+%Y%m%dT%H%M%SZ')}
  [[ "$stamp" =~ ^[0-9T:Z-]+$ && "$run_stamp" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || fail "$EXIT_UNKNOWN" CONTEXT 'Run-tijdstempel is ongeldig.'
  RUN_ID=${SHORT_HOST}-${ORACLE_SID}-${PATCH_CYCLE}-OEM-${run_stamp}
  WINDOW_ID=OPG-${PATCH_CYCLE}-${run_stamp}
  [[ "$RUN_ID" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]] || fail "$EXIT_BLOCKED" CONTEXT 'Afgeleide RUN_ID is ongeldig of te lang.'
  [[ ! -e "${RUN_ROOT}/${RUN_ID}" ]] || fail "$EXIT_BLOCKED" CONTEXT "Afgeleide RUN_ID bestaat al in RUN_ROOT; stil hergebruik is geweigerd: ${RUN_ID}"
  CONTEXT_CREATED_AT=$stamp
}

emit_context_json() {
  printf '{\n  "schema_version": "1",\n  "run_id": "%s",\n  "short_hostname": "%s",\n  "fqdn": "%s",\n  "oracle_sid": "%s",\n  "oracle_home": "%s",\n  "patch_cycle": "%s",\n  "db_ru_patch_id": "%s",\n  "ojvm_patch_id": "%s",\n  "opatch_version": "%s",\n  "opatch_zip": "%s",\n  "config_path": "%s",\n  "window_id": "%s",\n  "created_at": "%s"\n}\n' \
    "$RUN_ID" "$SHORT_HOST" "$FQDN" "$ORACLE_SID" "$ORACLE_HOME" "$PATCH_CYCLE" "$DB_RU_PATCH_ID" "$OJVM_PATCH_ID" "$OPATCH_VERSION" "$OPATCH_ZIP" "$CONFIG_FILE" "$WINDOW_ID" "$CONTEXT_CREATED_AT"
}

create_context() {
  ensure_context_root
  [[ ! -e "$CONTEXT_FILE" ]] || fail "$EXIT_BLOCKED" CONTEXT 'Actieve run-context bestaat al.'
  derive_new_context
  if ! emit_context_json | sudo_context_helper publish; then fail "$EXIT_UNKNOWN" CONTEXT 'Context kon niet via de begrensde sudo-helper worden gepubliceerd.'; fi
  read_context_file
  printf 'OPG_CONTEXT_CREATED|run_id=%s|sid=%s|home=%s|cycle=%s\n' "$RUN_ID" "$ORACLE_SID" "$ORACLE_HOME" "$PATCH_CYCLE"
}

run_state() {
  local state_file=${RUN_ROOT}/${RUN_ID}/execution_state.json
  if [[ ! -e "$state_file" ]]; then printf 'NONE'; return 0; fi
  [[ -f "$state_file" && -r "$state_file" && ! -L "$state_file" ]] || fail "$EXIT_BLOCKED" CONTEXT 'Run-state bestaat maar is niet veilig leesbaar.'
  python3 - "$state_file" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    state = json.load(handle).get("state")
if not isinstance(state, str) or not state:
    raise SystemExit(1)
print(state)
PY
}

run_phase() {
  local state_file=${RUN_ROOT}/${RUN_ID}/execution_state.json
  [[ -f "$state_file" && -r "$state_file" && ! -L "$state_file" ]] || return 1
  python3 - "$state_file" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    phase = json.load(handle).get("phase")
if not isinstance(phase, str) or not phase:
    raise SystemExit(1)
print(phase)
PY
}

require_state() {
  local expected=$1 actual
  actual=$(run_state) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-state kon niet betrouwbaar worden gelezen.'
  [[ "$actual" == "$expected" ]] || fail "$EXIT_BLOCKED" CONTEXT "Fase ${COMMAND} vereist state ${expected}; gevonden ${actual}."
}

validate_lifecycle_neutral_context() {
  local rc=0 result state phase same_cycle=false
  LIFECYCLE_CONTEXT_SCOPE=NONE
  [[ -e "$CONTEXT_FILE" || -L "$CONTEXT_FILE" ]] || return 0
  read_context_file
  if [[ "$CTX_CYCLE" == "$PATCH_CYCLE" ]]; then
    validate_context_file
    state=$(run_state) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-state kon niet betrouwbaar worden gelezen.'
    if [[ "$state" != 12_COMPLETE ]]; then
      if [[ "$state" == BLOCKED ]]; then
        phase=$(run_phase) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-phase kon niet betrouwbaar worden gelezen.'
        if [[ "$phase" == ASSESS ]]; then
          LIFECYCLE_CONTEXT_SCOPE=SAME_CYCLE_BLOCKED_ASSESS
          return 0
        fi
      fi
      LIFECYCLE_CONTEXT_SCOPE=SAME_CYCLE
      return 0
    fi
    same_cycle=true
  else
    [[ "$CTX_SHORT_HOST" == "$SHORT_HOST" && "$CTX_FQDN" == "$FQDN" &&
       "$CTX_SID" == "$ORACLE_SID" && "$CTX_HOME" == "$ORACLE_HOME" ]] ||
      fail "$EXIT_BLOCKED" CONTEXT 'Historische context hoort niet bij het actueel ontdekte target.'
  fi
  require_media_stage_helper
  result=$("$SUDO_BIN" -n "$MEDIA_STAGE_HELPER" validate-completion "$RUN_ID") || rc=$?
  (( rc == 0 )) || fail "$EXIT_BLOCKED" CONTEXT 'Context is niet aantoonbaar COMPLETE/SUCCESS.'
  [[ "$result" == "COMPLETE|${RUN_ID}|${CTX_CYCLE}" ]] ||
    fail "$EXIT_BLOCKED" CONTEXT 'Completion-validator gaf geen eenduidig historisch resultaat.'
  if [[ "$same_cycle" == true ]]; then
    LIFECYCLE_CONTEXT_SCOPE=SAME_CYCLE_COMPLETE
  else
    LIFECYCLE_CONTEXT_SCOPE=HISTORICAL_COMPLETE
  fi
}

load_or_create_context() {
  local allow_create=$1
  if [[ "$allow_create" == true ]]; then
    archive_context_for_new_run
    return 0
  fi
  discover_all
  if [[ -e "$CONTEXT_FILE" ]]; then validate_context_file
  else fail "$EXIT_BLOCKED" CONTEXT "Geen actieve run-context; start eerst prepare, create-window of assess."
  fi
}

load_apply_plan_context() {
  local actual phase selected_run
  load_local_paths
  load_cycle
  if [[ ! -e "$CONTEXT_FILE" && ! -L "$CONTEXT_FILE" ]]; then
    fail "$EXIT_BLOCKED" CONTEXT 'APPLY vereist eerst een geldige PLAN-run voor de actieve patchcycle.' PLAN_CONTEXT_MISSING
  fi
  read_context_file
  selected_run=$RUN_ID
  actual=$(run_state) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-state kon niet betrouwbaar worden gelezen.'
  phase=$(run_phase) || phase=
  if [[ "$COMMAND:$actual:$phase" == apply:PARTIAL:PRE_BINARY_CHECK ]]; then
    ORACLE_HOME=$(canonical_home "$CTX_HOME") || fail "$EXIT_BLOCKED" TARGET 'Opgeslagen doelhome is ongeldig.'
    [[ "$CTX_SID" =~ ^[A-Za-z0-9_#$]+$ ]] || fail "$EXIT_BLOCKED" TARGET 'Opgeslagen SID is ongeldig.'
    ORACLE_SID=$CTX_SID
    set_target_environment
  else
    discover_target
  fi
  if [[ "$CTX_SHORT_HOST" == "$SHORT_HOST" && "$CTX_FQDN" == "$FQDN" &&
        "$CTX_SID" == "$ORACLE_SID" && "$CTX_HOME" == "$ORACLE_HOME" &&
        "$CTX_CYCLE" != "$PATCH_CYCLE" ]]; then
    fail "$EXIT_BLOCKED" CONTEXT 'APPLY vereist eerst een geldige PLAN-run voor de actieve patchcycle.' PLAN_CONTEXT_MISSING
  fi
  validate_context_file
  [[ "$RUN_ID" == "$selected_run" ]] || fail "$EXIT_BLOCKED" CONTEXT 'Actieve run wijzigde tijdens APPLY-routing.' CONTEXT_METADATA_MISMATCH
  [[ "$actual" == 03_PLAN_GENERATED || "$COMMAND:$actual:$phase" == apply:PARTIAL:PRE_BINARY_CHECK ]] ||
    fail "$EXIT_BLOCKED" CONTEXT 'APPLY vereist eerst een geldige PLAN-run voor de actieve patchcycle.' PLAN_CONTEXT_MISSING
}

require_script() {
  local path=$1 label=$2
  [[ -f "$path" && -r "$path" && ! -L "$path" ]] || fail "$EXIT_BLOCKED" ROUTING "Onderliggend ${label}-script ontbreekt of is onveilig: ${path}"
}

require_context_helper() {
  local identity parent parent_identity parent_owner parent_mode
  [[ -x "$SUDO_BIN" && -f "$SUDO_BIN" && ! -L "$SUDO_BIN" ]] || fail "$EXIT_UNKNOWN" CONTEXT "sudo is niet veilig beschikbaar: ${SUDO_BIN}"
  [[ -x "$CONTEXT_HELPER" && -f "$CONTEXT_HELPER" && -r "$CONTEXT_HELPER" && ! -L "$CONTEXT_HELPER" ]] || fail "$EXIT_UNKNOWN" CONTEXT "Root-context-helper ontbreekt of is onveilig: ${CONTEXT_HELPER}"
  identity=$(stat -c '%U:%G:%a' "$CONTEXT_HELPER" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONTEXT 'Root-context-helperpermissions konden niet worden bepaald.'
  [[ "$identity" == "${CONTEXT_HELPER_OWNER}:${CONTEXT_HELPER_GROUP}:755" ]] || fail "$EXIT_UNKNOWN" CONTEXT "Root-context-helperpermissions wijken af: ${identity}."
  if [[ ${OPG_WRAPPER_TEST_MODE:-0} != 1 && -w "$CONTEXT_HELPER" ]]; then
    fail "$EXIT_UNKNOWN" CONTEXT 'Root-context-helper is schrijfbaar door de wrappergebruiker.'
  fi
  parent=${CONTEXT_HELPER%/*}
  while :; do
    [[ -d "$parent" && ! -L "$parent" ]] || fail "$EXIT_UNKNOWN" CONTEXT "Helper-parentdirectory ontbreekt of is een symlink: ${parent}"
    parent_identity=$(stat -c '%U:%G:%a' "$parent" 2>/dev/null) || fail "$EXIT_UNKNOWN" CONTEXT "Helper-parentpermissions konden niet worden bepaald: ${parent}"
    parent_owner=${parent_identity%%:*}
    parent_mode=${parent_identity##*:}
    [[ "$parent_owner" == "$CONTEXT_HELPER_OWNER" ]] || fail "$EXIT_UNKNOWN" CONTEXT "Helper-parent is niet van ${CONTEXT_HELPER_OWNER}: ${parent_identity}|${parent}"
    (( (8#$parent_mode & 0022) == 0 )) || fail "$EXIT_UNKNOWN" CONTEXT "Helper-parent is group/world-writable: ${parent_identity}|${parent}"
    if [[ ${OPG_WRAPPER_TEST_MODE:-0} != 1 && -w "$parent" ]]; then
      fail "$EXIT_UNKNOWN" CONTEXT "Helper-parent is schrijfbaar door de wrappergebruiker: ${parent}"
    fi
    [[ "$parent" == "$CONTEXT_HELPER_PARENT_STOP" ]] && break
    [[ "$parent" != / ]] || fail "$EXIT_UNKNOWN" CONTEXT 'Helper-parentgrens werd niet veilig bereikt.'
    parent=${parent%/*}
    [[ -n "$parent" ]] || parent=/
  done
}

require_media_stage_helper() {
  local identity parent parent_identity parent_owner parent_mode
  [[ "$LOCAL_MEDIA_MODE" == required ]] || fail "$EXIT_BLOCKED" MEDIA 'stage-media vereist LOCAL_MEDIA_MODE=required.'
  [[ -x "$SUDO_BIN" && -f "$SUDO_BIN" && ! -L "$SUDO_BIN" ]] || fail "$EXIT_UNKNOWN" MEDIA "sudo is niet veilig beschikbaar: ${SUDO_BIN}"
  [[ -x "$MEDIA_STAGE_HELPER" && -f "$MEDIA_STAGE_HELPER" && -r "$MEDIA_STAGE_HELPER" && ! -L "$MEDIA_STAGE_HELPER" ]] || fail "$EXIT_UNKNOWN" MEDIA "Lokale media-helper ontbreekt of is onveilig: ${MEDIA_STAGE_HELPER}"
  identity=$(stat -c '%U:%G:%a' "$MEDIA_STAGE_HELPER" 2>/dev/null) || fail "$EXIT_UNKNOWN" MEDIA 'Media-helperpermissions konden niet worden bepaald.'
  [[ "$identity" == "${MEDIA_STAGE_HELPER_OWNER}:${MEDIA_STAGE_HELPER_GROUP}:755" ]] || fail "$EXIT_UNKNOWN" MEDIA "Media-helperpermissions wijken af: ${identity}."
  if [[ ${OPG_WRAPPER_TEST_MODE:-0} != 1 && -w "$MEDIA_STAGE_HELPER" ]]; then fail "$EXIT_UNKNOWN" MEDIA 'Media-helper is schrijfbaar door de wrappergebruiker.'; fi
  parent=${MEDIA_STAGE_HELPER%/*}
  while :; do
    [[ -d "$parent" && ! -L "$parent" ]] || fail "$EXIT_UNKNOWN" MEDIA "Media-helper-parent ontbreekt of is een symlink: ${parent}"
    parent_identity=$(stat -c '%U:%G:%a' "$parent" 2>/dev/null) || fail "$EXIT_UNKNOWN" MEDIA "Media-helper-parentpermissions onbekend: ${parent}"
    parent_owner=${parent_identity%%:*}; parent_mode=${parent_identity##*:}
    [[ "$parent_owner" == "$MEDIA_STAGE_HELPER_OWNER" ]] || fail "$EXIT_UNKNOWN" MEDIA "Media-helper-parent heeft verkeerde owner: ${parent_identity}|${parent}"
    (( (8#$parent_mode & 0022) == 0 )) || fail "$EXIT_UNKNOWN" MEDIA "Media-helper-parent is group/world-writable: ${parent_identity}|${parent}"
    [[ "$parent" == "$MEDIA_STAGE_HELPER_PARENT_STOP" ]] && break
    [[ "$parent" != / ]] || fail "$EXIT_UNKNOWN" MEDIA 'Media-helper-parentgrens werd niet bereikt.'
    parent=${parent%/*}; [[ -n "$parent" ]] || parent=/
  done
}

sudo_context_helper() {
  "$SUDO_BIN" -n "$CONTEXT_HELPER" "$@"
}

publish_completion_evidence() {
  local rc=0
  require_context_helper
  sudo_context_helper publish-completion "$RUN_ID" || rc=$?
  if (( rc != 0 )); then
    printf 'OPG_COMPLETION_PUBLISH|run_id=%s|status=FAILED|reason=helper_exit_%s\n' "$RUN_ID" "$rc" >&2
    printf 'OPG_OEM_RESULT|status=UNKNOWN|phase=PUBLISH_COMPLETION|exit_code=%s|run_id=%s\n' "$EXIT_UNKNOWN" "$RUN_ID"
    return "$EXIT_UNKNOWN"
  fi
  printf 'OPG_COMPLETION_PUBLISH|run_id=%s|status=SUCCESS\n' "$RUN_ID"
  return 0
}

cleanup_stage_media() {
  local run_id=$1 mode=${2:-manual} rc=0 output status
  [[ "$run_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]] || fail "$EXIT_USAGE" CLEANUP_STAGE 'Ongeldige cleanup RUN_ID.'
  load_local_paths
  if [[ "$LOCAL_MEDIA_MODE" != required ]]; then
    printf 'OPG_STAGE_CLEANUP|run_id=%s|status=NOT_REQUIRED|mode=%s\n' "$run_id" "$mode"
    return 0
  fi
  require_media_stage_helper
  output=$("$SUDO_BIN" -n "$MEDIA_STAGE_HELPER" purge-run "$run_id") || rc=$?
  printf '%s\n' "$output"
  status=$(printf '%s\n' "$output" | awk -F'|' '/^OPG_MEDIA_CLEANUP\|/{for(i=1;i<=NF;i++)if($i~/^status=/){sub(/^status=/,"",$i);print $i}}' | tail -1)
  if (( rc == 0 )); then
    printf 'OPG_STAGE_CLEANUP|run_id=%s|status=%s|mode=%s\n' "$run_id" "${status:-PURGED}" "$mode"
    return 0
  fi
  printf 'OPG_STAGE_CLEANUP|run_id=%s|status=%s|mode=%s|helper_exit=%s\n' "$run_id" "${status:-FAILED_RETAINED}" "$mode" "$rc" >&2
  return "$rc"
}

automatic_stage_cleanup() {
  local rc=0
  cleanup_stage_media "$RUN_ID" automatic || rc=$?
  if (( rc != 0 )); then
    printf 'OPG_OEM_RESULT|status=COMPLETE|phase=COMPLETE|exit_code=0|run_id=%s|completion=PUBLISHED|cleanup=FAILED_RETAINED\n' "$RUN_ID"
    return 0
  fi
  printf 'OPG_OEM_RESULT|status=COMPLETE|phase=COMPLETE|exit_code=0|run_id=%s|completion=PUBLISHED|cleanup=PURGED\n' "$RUN_ID"
}

clean_oracle_env() {
  /usr/bin/env -i HOME="${HOME:-/tmp}" USER="${USER:-unknown}" LOGNAME="${LOGNAME:-${USER:-unknown}}" LANG=C \
    ORACLE_HOME="$ORACLE_HOME" ORACLE_SID="$ORACLE_SID" LD_LIBRARY_PATH="$LD_LIBRARY_PATH" PATH="$SAFE_PATH" \
    OPG_ROOT="$OPG_ROOT" OPG_APPROVAL_ROOT="$APPROVAL_ROOT" OPG_CONFIG_FILE="$CONFIG_FILE" "$@"
}

run_precheck() {
  local run_stamp precheck_run_id patch_guard_rc=0 oem_rc status
  local completed_run_id='' completed_window_id=''
  discover_all
  validate_lifecycle_neutral_context
  if [[ "$LIFECYCLE_CONTEXT_SCOPE" == SAME_CYCLE_COMPLETE || "$LIFECYCLE_CONTEXT_SCOPE" == HISTORICAL_COMPLETE ]]; then
    completed_run_id=$RUN_ID
    completed_window_id=$WINDOW_ID
  fi
  run_stamp=${OPG_TEST_PRECHECK_RUN_STAMP:-$(date -u '+%Y%m%dT%H%M%SZ')}
  [[ "$run_stamp" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || fail "$EXIT_UNKNOWN" PRECHECK 'PRECHECK-tijdstempel is ongeldig.'
  precheck_run_id=${SHORT_HOST}-${ORACLE_SID}-${PATCH_CYCLE}-PRECHECK-${run_stamp}
  [[ "$precheck_run_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]] || fail "$EXIT_BLOCKED" PRECHECK 'Afgeleide PRECHECK RUN_ID is ongeldig of te lang.'
  [[ ! -e "${RUN_ROOT}/${precheck_run_id}" ]] || fail "$EXIT_BLOCKED" PRECHECK "Afgeleide PRECHECK RUN_ID bestaat al: ${precheck_run_id}"
  require_script "$CORE_SCRIPT" core
  clean_oracle_env /usr/bin/env OPG_PRECHECK_COMPLETED_RUN_ID="$completed_run_id" \
    OPG_PRECHECK_COMPLETED_WINDOW_ID="$completed_window_id" \
    /bin/bash "$CORE_SCRIPT" precheck --non-interactive --target-oracle-home "$ORACLE_HOME" \
    --run-id "$precheck_run_id" --config "$CONFIG_FILE" "$DB_RU_PATCH_ID" "$OJVM_PATCH_ID" "$PATCH_CYCLE" "$OPATCH_VERSION" "$OPATCH_ZIP" || patch_guard_rc=$?
  oem_rc=$patch_guard_rc
  case "$patch_guard_rc" in
    0) status=READY ;;
    "$EXIT_CONDITIONAL") status=CONDITIONAL; oem_rc=0 ;;
    "$EXIT_BLOCKED") status=BLOCKED ;;
    *) status=UNKNOWN ;;
  esac
  printf 'OPG_OEM_PRECHECK_RESULT|status=%s|patch_guard_exit_code=%s|oem_exit_code=%s\n' "$status" "$patch_guard_rc" "$oem_rc"
  return "$oem_rc"
}

run_assess() {
  local output rc=0 core_result core_status core_phase core_exit reason='' line
  output=$(clean_oracle_env /bin/bash "$ASSESS_SCRIPT" "$ORACLE_HOME" "$RUN_ID" "$DB_RU_PATCH_ID" "$OJVM_PATCH_ID" "$PATCH_CYCLE" "$OPATCH_VERSION" "$OPATCH_ZIP" "$CONFIG_FILE") || rc=$?
  core_result=$(printf '%s\n' "$output" | awk '/^OPG_RESULT\|/{line=$0} END{print line}')
  core_status=$(printf '%s\n' "$core_result" | awk -F'|' '{for(i=1;i<=NF;i++)if($i~/^status=/){sub(/^status=/,"",$i);print $i;exit}}')
  core_phase=$(printf '%s\n' "$core_result" | awk -F'|' '{for(i=1;i<=NF;i++)if($i~/^phase=/){sub(/^phase=/,"",$i);print $i;exit}}')
  core_exit=$(printf '%s\n' "$core_result" | awk -F'|' '{for(i=1;i<=NF;i++)if($i~/^exit_code=/){sub(/^exit_code=/,"",$i);print $i;exit}}')
  if (( rc == EXIT_BLOCKED )) && [[ "$core_status" == BLOCKED && "$core_phase" == ASSESS && "$core_exit" == "$EXIT_BLOCKED" ]]; then
    reason=$(printf '%s\n' "$core_result" | awk -F'|' '{for(i=1;i<=NF;i++)if($i~/^reason=/){sub(/^reason=/,"",$i);print $i;exit}}')
    if [[ -z "$reason" && -r "${RUN_ROOT}/${RUN_ID}/findings.psv" ]]; then
      reason=$(awk -F'|' '$1=="BLOCKED" && $2~/^[A-Z][A-Z0-9_]{1,79}$/ {print $2; exit}' "${RUN_ROOT}/${RUN_ID}/findings.psv")
    fi
    [[ -z "$reason" || "$reason" =~ ^[A-Z][A-Z0-9_]{1,79}$ ]] || reason=
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" == OPG_OEM_ASSESS_RESULT\|* ]] && continue
      printf '%s\n' "$line"
    done <<<"$output"
    printf 'OPG_OEM_ASSESS_RESULT|status=BLOCKED|patch_guard_exit_code=20|oem_exit_code=20'
    [[ -z "$reason" ]] || printf '|reason=%s' "$reason"
    printf '\n'
    return "$rc"
  fi
  printf '%s\n' "$output"
  return "$rc"
}

valid_new_run_reason() {
  local value=$1 pattern='^[A-Za-z0-9][A-Za-z0-9_.:,/@+>-]*( [A-Za-z0-9_.:,/@+>-]+)*$'
  [[ -n "$value" && ${#value} -le 160 && "$value" =~ $pattern ]]
}

archive_context_for_new_run() {
  local reason=${OPG_NEW_RUN_REASON:-} state phase old_run old_cycle result_status=ROTATED
  load_local_paths
  discover_all
  if [[ ! -e "$CONTEXT_FILE" && ! -L "$CONTEXT_FILE" ]]; then
    [[ -n "$reason" ]] || reason="Initial OEM run context for ${PATCH_CYCLE}"
    valid_new_run_reason "$reason" || fail "$EXIT_USAGE" CONTEXT 'new-run reden is onveilig (maximaal 160 tekens).'
    create_context
    printf 'OPG_NEW_RUN_RESULT|status=CREATED|run_id=%s|cycle=%s|reason=%s\n' "$RUN_ID" "$PATCH_CYCLE" "$reason"
    return 0
  fi
  read_context_file
  old_run=$RUN_ID
  old_cycle=$CTX_CYCLE
  if [[ "$CTX_SHORT_HOST" == "$SHORT_HOST" && "$CTX_FQDN" == "$FQDN" &&
        "$CTX_SID" == "$ORACLE_SID" && "$CTX_HOME" == "$ORACLE_HOME" &&
        "$CTX_CYCLE" == "$PATCH_CYCLE" && "$CTX_DB" == "$DB_RU_PATCH_ID" &&
        "$CTX_OJVM" == "$OJVM_PATCH_ID" && "$CTX_OPATCH_VERSION" == "$OPATCH_VERSION" &&
        "$CTX_OPATCH_ZIP" == "$OPATCH_ZIP" && "$CTX_CONFIG" == "$CONFIG_FILE" ]]; then
    state=$(run_state) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-state kon niet worden gelezen.'
    case "$state" in
      12_COMPLETE)
        validate_lifecycle_neutral_context
        [[ "$LIFECYCLE_CONTEXT_SCOPE" == SAME_CYCLE_COMPLETE ]] ||
          fail "$EXIT_BLOCKED" CONTEXT 'Same-cycle COMPLETE-context kon niet eenduidig worden gevalideerd.'
        [[ -n "$reason" ]] || reason='Previous same-cycle run is COMPLETE: new lifecycle created'
        result_status=CREATED
        ;;
      BLOCKED)
        phase=$(run_phase) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-phase kon niet worden gelezen.'
        if [[ "$phase" == ASSESS ]]; then
          [[ -n "$reason" ]] || reason='Previous same-cycle ASSESS run is BLOCKED: new lifecycle created'
          result_status=CREATED
        else
          [[ -n "$reason" ]] || reason="Existing OEM run context for ${PATCH_CYCLE} reused"
          valid_new_run_reason "$reason" || fail "$EXIT_USAGE" CONTEXT 'new-run reden is onveilig (maximaal 160 tekens).'
          printf 'OPG_NEW_RUN_RESULT|status=REUSED|run_id=%s|cycle=%s|reason=%s\n' "$RUN_ID" "$PATCH_CYCLE" "$reason"
          return 0
        fi
        ;;
      *)
        [[ -n "$reason" ]] || reason="Existing OEM run context for ${PATCH_CYCLE} reused"
        valid_new_run_reason "$reason" || fail "$EXIT_USAGE" CONTEXT 'new-run reden is onveilig (maximaal 160 tekens).'
        printf 'OPG_NEW_RUN_RESULT|status=REUSED|run_id=%s|cycle=%s|reason=%s\n' "$RUN_ID" "$PATCH_CYCLE" "$reason"
        return 0
        ;;
    esac
  else
    if [[ "$CTX_CYCLE" == "$PATCH_CYCLE" ]]; then
      fail "$EXIT_BLOCKED" CONTEXT 'Bestaande context gebruikt dezelfde cycle maar wijkt af in target- of patchmetadata; rotatie is geweigerd.'
    fi
    state=$(run_state) || fail "$EXIT_UNKNOWN" CONTEXT 'Run-state kon niet worden gelezen.'
    case "$state" in 12_COMPLETE|BLOCKED|UNKNOWN|MANUAL_INTERVENTION_REQUIRED) ;; *) fail "$EXIT_BLOCKED" CONTEXT "Context kan niet worden vernieuwd vanuit niet-terminale state ${state}." ;; esac
    [[ -n "$reason" ]] || reason="Automatic OEM run rotation: ${old_cycle} -> ${PATCH_CYCLE}"
  fi
  valid_new_run_reason "$reason" || fail "$EXIT_USAGE" CONTEXT 'new-run reden is onveilig (maximaal 160 tekens).'
  derive_new_context
  [[ "$RUN_ID" != "$old_run" ]] || fail "$EXIT_BLOCKED" CONTEXT 'Nieuwe RUN_ID is gelijk aan de terminale oude RUN_ID.'
  require_context_helper
  if ! emit_context_json | sudo_context_helper rotate "$reason"; then fail "$EXIT_UNKNOWN" CONTEXT 'Terminale context kon niet via de begrensde sudo-helper worden geroteerd.'; fi
  read_context_file
  printf 'OPG_CONTEXT_CREATED|run_id=%s|sid=%s|home=%s|cycle=%s\n' "$RUN_ID" "$ORACLE_SID" "$ORACLE_HOME" "$PATCH_CYCLE"
  printf 'OPG_NEW_RUN_RESULT|status=%s|run_id=%s|cycle=%s|reason=%s\n' "$result_status" "$RUN_ID" "$PATCH_CYCLE" "$reason"
}

blackout_call() {
  require_script "$BLACKOUT_SCRIPT" blackout
  python3 -B "$BLACKOUT_SCRIPT" "$@" --config "$CONFIG_FILE"
}

case "$COMMAND" in
  blackout-start)
    load_apply_plan_context
    blackout_args=(start --run-id "$RUN_ID" --run-root "$RUN_ROOT" --host "$FQDN" --sid "$ORACLE_SID" --home "$ORACLE_HOME")
    [[ -z "$BLACKOUT_DURATION" ]] || blackout_args+=(--duration "$BLACKOUT_DURATION")
    blackout_call "${blackout_args[@]}"
    ;;
  blackout-stop)
    [[ -n "$BLACKOUT_RUN_ID" ]] || fail "$EXIT_USAGE" BLACKOUT 'blackout-stop vereist --run-id van de START-uitvoering.'
    load_local_paths cleanup
    blackout_call stop --run-id "$BLACKOUT_RUN_ID" --run-root "$RUN_ROOT"
    ;;
  precheck)
    run_precheck
    ;;
  prepare)
    require_script "$PREPARE_SCRIPT" prepare
    /bin/bash "$PREPARE_SCRIPT" || exit $?
    load_or_create_context true
    ;;
  stage-media)
    rc=0
    discover_all
    validate_lifecycle_neutral_context
    case "$LIFECYCLE_CONTEXT_SCOPE" in
      SAME_CYCLE) require_state NONE; stage_subject="run_id=${RUN_ID}" ;;
      SAME_CYCLE_BLOCKED_ASSESS) stage_subject="cycle=${PATCH_CYCLE}" ;;
      SAME_CYCLE_COMPLETE) stage_subject="run_id=${RUN_ID}" ;;
      *) stage_subject="cycle=${PATCH_CYCLE}" ;;
    esac
    require_media_stage_helper
    "$SUDO_BIN" -n "$MEDIA_STAGE_HELPER" stage-active-cycle || rc=$?
    if (( rc != 0 )); then
      if (( rc == EXIT_UNKNOWN )); then fail "$EXIT_UNKNOWN" MEDIA 'Lokale immutable media-stage kon niet betrouwbaar worden uitgevoerd.'; fi
      fail "$EXIT_BLOCKED" MEDIA 'Lokale immutable media-stage kon niet veilig worden gepubliceerd/gevalideerd.'
    fi
    printf 'OPG_OEM_RESULT|status=READY|phase=STAGE_MEDIA|exit_code=0|%s\n' "$stage_subject"
    ;;
  create-window)
    load_or_create_context true; require_state NONE; require_script "$WINDOW_SCRIPT" create-window
    /bin/bash "$WINDOW_SCRIPT" "$RUN_ID" "$ORACLE_HOME" "$WINDOW_ID"
    ;;
  assess)
    load_or_create_context true; require_state NONE; require_script "$ASSESS_SCRIPT" assess
    run_assess
    ;;
  plan)
    load_or_create_context false; require_state 02_ASSESS_OK; require_script "$CORE_SCRIPT" core
    clean_oracle_env /bin/bash "$CORE_SCRIPT" plan --non-interactive --run-id "$RUN_ID" --config "$CONFIG_FILE"; rc=$?
    if [[ -f "$SUMMARY_SCRIPT" && -r "$SUMMARY_SCRIPT" && ! -L "$SUMMARY_SCRIPT" ]]; then /bin/bash "$SUMMARY_SCRIPT" "${RUN_ROOT}/${RUN_ID}" PLAN || true; fi
    exit "$rc"
    ;;
  stage)
    load_or_create_context false; require_state 03_PLAN_GENERATED; require_script "$STAGE_SCRIPT" stage
    OPG_STAGE_APPROVAL_ROOT="$APPROVAL_ROOT" /bin/bash "$STAGE_SCRIPT" "$RUN_ID"
    ;;
  apply)
    load_apply_plan_context; require_script "$APPLY_SCRIPT" apply
    # Missing mode preserves old deployments, including old task bundles.
    [[ -z "$EXPECTED_RUN_ID" || "$EXPECTED_RUN_ID" == "$RUN_ID" ]] || fail "$EXIT_BLOCKED" BLACKOUT 'Verwachte APPLY-run wijkt af van actieve context.' BLACKOUT_RUN_MISMATCH
    if grep -Eq '^[[:space:]]*OEM_BLACKOUT_MODE[[:space:]]*=' "$CONFIG_FILE"; then
      blackout_mode=$(blackout_call mode) || exit $?
      if [[ "$blackout_mode" == required ]]; then
        [[ "$EXPECTED_RUN_ID" == "$RUN_ID" ]] || fail "$EXIT_BLOCKED" BLACKOUT 'Blackout-required APPLY vereist de vastgepinde --run-id van START.' BLACKOUT_RUN_ID_REQUIRED
        blackout_call guard --run-id "$RUN_ID" --run-root "$RUN_ROOT" --host "$FQDN" --sid "$ORACLE_SID" --home "$ORACLE_HOME" || exit $?
      fi
    fi
    rc=0
    clean_oracle_env /bin/bash "$APPLY_SCRIPT" "$RUN_ID" "${APPROVAL_ROOT}/${RUN_ID}/patch_manifest.json" "${APPROVAL_ROOT}/${RUN_ID}/approval.json" "$CONFIG_FILE" || rc=$?
    (( rc == 0 )) || exit "$rc"
    publish_completion_evidence || exit $?
    automatic_stage_cleanup
    ;;
  publish-completion)
    load_or_create_context false; require_state 12_COMPLETE
    publish_completion_evidence || exit $?
    automatic_stage_cleanup
    ;;
  approval-check)
    load_or_create_context false; require_state 03_PLAN_GENERATED; require_script "$APPROVAL_CHECK_SCRIPT" approval-check
    clean_oracle_env /bin/bash "$APPROVAL_CHECK_SCRIPT" "$RUN_ID" "$ORACLE_SID" "$ORACLE_HOME"
    ;;
  show-context)
    load_or_create_context false
    cat "$CONTEXT_FILE"
    ;;
  new-run)
    archive_context_for_new_run
    ;;
  cleanup-stage)
    cleanup_stage_media "$CLEANUP_RUN_ID" manual
    ;;
esac
