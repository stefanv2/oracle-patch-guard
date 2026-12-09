#!/usr/bin/env python3
"""Focused OPG-05 state-publication fault and mutation-boundary tests."""

from pathlib import Path
import os
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
GUARD = (ROOT / "patchGD_guard.sh").read_text()


def function(name):
    match = re.search(r"^" + name + r"\(\) \{\n.*?^\}", GUARD, re.M | re.S)
    if not match:
        raise RuntimeError("function not found: " + name)
    return match.group()


def run(script, functions=()):
    with tempfile.TemporaryDirectory(prefix="opg05-state.") as directory:
        work = Path(directory)
        env = {"PATH": "/usr/bin:/bin", "LANG": "C", "RUN_DIR": directory,
               "RUN_ID": "OPG05", "HOST_NAME": "fixture",
               "TARGET_ORACLE_HOME": str(work / "home"), "EXEC_USER": "tester"}
        (work / "home").mkdir()
        code = "source '" + str(ROOT / "lib/opg_core.sh") + "'\n"
        code += "\n".join(function(name) for name in functions) + "\n"
        code += "set -e\n"
        result = subprocess.run(["bash", "-o", "pipefail", "-c", code + script],
                                env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, universal_newlines=True)
        return result


def expect_failure(name, command, functions=()):
    result = run(command, functions)
    return result.returncode == 0, name, result


def atomic_cases():
    return [
        ("temporary create failure", """
mktemp() { return 1; }
if opg_atomic_write "$RUN_DIR/value" <<<'x'; then exit 1; fi
[[ ! -e "$RUN_DIR/value" ]]
[[ "$OPG_ATOMIC_WRITE_ERROR" == temporary_create ]]
"""),
        ("write or close failure", """
cat() { command cat >/dev/null; return 1; }
if opg_atomic_write "$RUN_DIR/value" <<<'x'; then exit 1; fi
[[ ! -e "$RUN_DIR/value" ]]
[[ "$OPG_ATOMIC_WRITE_ERROR" == write_or_close ]]
"""),
        ("path-specific flush works without coreutils sync", """
sync() { return 1; }
opg_atomic_write "$RUN_DIR/value" <<<'x'
[[ $(cat "$RUN_DIR/value") == x ]]
ln -s "$RUN_DIR/value" "$RUN_DIR/link"
if opg_sync_path "$RUN_DIR/link" 2>/dev/null; then exit 1; fi
if opg_sync_path "$RUN_DIR/missing" 2>/dev/null; then exit 1; fi
"""),
        ("path-aware sync is used and its flush errors are authoritative", """
sync() {
  if [[ "$1" == --help ]]; then printf 'Usage: sync [OPTION] [FILE]...\\n'; return 0; fi
  [[ "$#" == 2 && "$1" == -- ]] || return 2
  printf '%s\\n' "$2" >>"$RUN_DIR/sync.calls"
  return "${MOCK_FLUSH_RC:-0}"
}
opg_atomic_write "$RUN_DIR/value" <<<'x'
grep -Fxq "$RUN_DIR" "$RUN_DIR/sync.calls"
MOCK_FLUSH_RC=7
if opg_atomic_write "$RUN_DIR/rejected" <<<'x'; then exit 1; fi
[[ ! -e "$RUN_DIR/rejected" && "$OPG_ATOMIC_WRITE_ERROR" == flush ]]
"""),
        ("flush failure", """
opg_sync_path() { return 1; }
if opg_atomic_write "$RUN_DIR/value" <<<'x'; then exit 1; fi
[[ ! -e "$RUN_DIR/value" ]]
[[ "$OPG_ATOMIC_WRITE_ERROR" == flush ]]
"""),
        ("rename failure", """
mv() { return 1; }
if opg_atomic_write "$RUN_DIR/value" <<<'x'; then exit 1; fi
[[ ! -e "$RUN_DIR/value" ]]
[[ "$OPG_ATOMIC_WRITE_ERROR" == rename ]]
"""),
        ("directory flush failure after rename", """
sync_calls=0
opg_sync_path() {
  sync_calls=$((sync_calls + 1))
  (( sync_calls < 2 ))
}
if opg_atomic_write "$RUN_DIR/value" <<<'x'; then exit 1; fi
[[ -f "$RUN_DIR/value" ]]
[[ "$OPG_ATOMIC_WRITE_ERROR" == directory_flush ]]
"""),
    ]


def mutation_state_failure(name, injection, reason, disk_state):
    command = """
CURRENT_STATE=05_DATABASES_STOPPED; CURRENT_PHASE=STOP_DATABASES
opg_write_state 05_DATABASES_STOPPED STOP_DATABASES
PATCH_ROOT="$RUN_DIR/patches"; MONTH=M; DB_PATCH=111; OJVM_PATCH=222
__INJECTION__
require_binary_home_ready() { :; }
opg_run_critical() { printf '%s\n' "$1" >>"$RUN_DIR/mutations"; : >"$2"; }
opg_run_capture() { printf '%s\n' "$1" >>"$RUN_DIR/commands"; printf '111\n222\n' >"$2"; }
if apply_binary_patches 2>"$RUN_DIR/error"; then exit 1; fi
grep -qx apply_db_ru "$RUN_DIR/mutations"
! grep -q apply_ojvm "$RUN_DIR/mutations"
[[ "$CURRENT_STATE:$CURRENT_PHASE" == 05_DATABASES_STOPPED:STOP_DATABASES ]]
[[ "$(opg_get_json_string "$RUN_DIR/execution_state.json" state)" == __DISK_STATE__ ]]
grep -q '|05_DATABASES_STOPPED|06_DB_BINARY_APPLIED|DB_BINARY|' "$RUN_DIR/state_history.log"
grep -q 'STATE_PUBLICATION_FAILED|reason=__REASON__' "$RUN_DIR/error"
"""
    command = command.replace("__INJECTION__", injection)
    command = command.replace("__REASON__", reason)
    command = command.replace("__DISK_STATE__", disk_state)
    return expect_failure(name, command, ("apply_binary_patches",))


def report_directory_flush_failure(name, command, functions):
    inject = r'''
opg_sync_path() {
  if [[ "$1" != "$RUN_DIR" ]]; then return 0; fi
  if [[ -f "$report" ]] && grep -Eq "$ready_pattern" "$report"; then
    printf 'READY visible after rename\n' >>"$RUN_DIR/flush-failures"
  fi
  return 1
}
'''
    check = r'''
grep -Fxq 'READY visible after rename' "$RUN_DIR/flush-failures"
[[ ! -e "$report" ]]
grep -Fq "ASSESSMENT_EVIDENCE_WITHDRAWAL_UNCONFIRMED|path=$report" "$RUN_DIR/commands.log"
'''
    return expect_failure(name, inject + command + check, ("write_assessment_evidence",) + functions)


def main():
    checks = []
    for name, command in atomic_cases():
        checks.append(expect_failure(name, command))

    checks.append(expect_failure("PRECHECK never reports READY when evidence publication fails", r'''
ASSESSMENT_STATUS=READY; ASSESSMENT_EXIT=0; MONTH=JUL2026
: >"$RUN_DIR/findings.psv"; : >"$RUN_DIR/precheck_summary.psv"
opg_manifest_sids() { printf 'TESTDB\n'; }
opg_atomic_write() { cat >/dev/null; return 1; }
emit_precheck_result >"$RUN_DIR/out"
grep -Fq '|status=UNKNOWN|exit_code=30' "$RUN_DIR/out"
[[ "$ASSESSMENT_EXIT" -eq 30 && ! -e "$RUN_DIR/precheck_result.psv" ]]
''', ("write_assessment_evidence", "emit_precheck_result")))
    checks.append(report_directory_flush_failure("PRECHECK withdraws READY after directory flush failure", r'''
report="$RUN_DIR/precheck_result.psv"
ready_pattern='\|status=READY\|exit_code=0$'
ASSESSMENT_STATUS=READY; ASSESSMENT_EXIT=0; MONTH=JUL2026
printf 'READY|FIXTURE|Evidence retained.\n' >"$RUN_DIR/findings.psv"
: >"$RUN_DIR/precheck_summary.psv"
opg_manifest_sids() { printf 'TESTDB\n'; }
emit_precheck_result >"$RUN_DIR/out"
grep -Fq '|status=UNKNOWN|exit_code=30' "$RUN_DIR/out"
grep -Fxq 'READY|FIXTURE|Evidence retained.' "$RUN_DIR/findings.psv"
[[ "$ASSESSMENT_STATUS:$ASSESSMENT_EXIT" == UNKNOWN:30 ]]
''', ("emit_precheck_result",)))
    checks.append(report_directory_flush_failure("PREAPPLY withdraws READY after directory flush failure", r'''
report="$RUN_DIR/preapply_assessment.json"
ready_pattern='"status": "READY"'
printf 'READY|FIXTURE|Evidence retained.|fixture.log\n' >"$RUN_DIR/preapply_findings.psv"
if write_preapply_report READY "$EXIT_OK"; then exit 1; fi
grep -Fxq 'READY|FIXTURE|Evidence retained.|fixture.log' "$RUN_DIR/preapply_findings.psv"
''', ("write_preapply_report",)))
    checks.append(expect_failure("assessment SQL file failure stops before later files are written", r'''
opg_atomic_write() { printf '%s\n' "$1" >>"$RUN_DIR/calls"; cat >/dev/null; return 1; }
if write_sql_files; then exit 1; fi
[[ $(cat "$RUN_DIR/calls") == "$RUN_DIR/inventory.sql" ]]
''', ("write_sql_files",)))

    checks.append(expect_failure("history failure preserves authoritative and memory state", """
CURRENT_STATE=OLD; CURRENT_PHASE=OLD_PHASE
opg_write_state OLD OLD_PHASE
rm -f "$RUN_DIR/state_history.log"
mkdir "$RUN_DIR/state_history.log"
if opg_write_state NEXT NEXT_PHASE 2>"$RUN_DIR/error"; then exit 1; fi
[[ "$CURRENT_STATE:$CURRENT_PHASE" == OLD:OLD_PHASE ]]
[[ "$(opg_get_json_string "$RUN_DIR/execution_state.json" state)" == OLD ]]
grep -q 'STATE_PUBLICATION_FAILED.*history' "$RUN_DIR/error"
"""))

    checks.append(expect_failure("positive state transition", """
CURRENT_STATE=OLD; CURRENT_PHASE=OLD_PHASE
opg_write_state NEXT NEXT_PHASE
[[ "$CURRENT_STATE:$CURRENT_PHASE" == NEXT:NEXT_PHASE ]]
[[ "$(opg_get_json_string "$RUN_DIR/execution_state.json" state)" == NEXT ]]
grep -q '|OLD|NEXT|NEXT_PHASE|' "$RUN_DIR/state_history.log"
"""))

    checks.append(expect_failure("non-writable run path preserves memory state", """
CURRENT_STATE=OLD; CURRENT_PHASE=OLD_PHASE; RUN_DIR="/proc/opg-state-test-$$"
if opg_write_state NEXT NEXT_PHASE 2>"/tmp/opg05-state-$$"; then exit 1; fi
rc=0
[[ "$CURRENT_STATE:$CURRENT_PHASE" == OLD:OLD_PHASE ]] || rc=1
grep -q 'STATE_PUBLICATION_FAILED' "/tmp/opg05-state-$$" || rc=1
rm -f "/tmp/opg05-state-$$"
exit "$rc"
"""))

    checks.append(expect_failure("failure reporting without writable run path", """
RUN_DIR="/proc/opg-state-test-$$"
if opg_mark_failure MANUAL_INTERVENTION_REQUIRED STATE_WRITE boom 1 2>"/tmp/opg05-error-$$"; then mark_rc=0; else mark_rc=$?; fi
rc=0
[[ $mark_rc -ne 0 ]] || rc=1
grep -q 'STATE_PUBLICATION_FAILED' "/tmp/opg05-error-$$" || rc=1
grep -q 'manual_intervention_required=true' "/tmp/opg05-error-$$" || rc=1
rm -f "/tmp/opg05-error-$$"
exit "$rc"
"""))

    checks.append(expect_failure("state failure before first mutation", """
touch "$RUN_DIR/manifest" "$RUN_DIR/token"
APPROVED_MANIFEST="$RUN_DIR/manifest"; APPROVAL_TOKEN="$RUN_DIR/token"
REQUEST_OS_UPDATE=false; REQUEST_REBOOT=false; DRY_RUN=false; LOCAL_MEDIA_MODE=disabled
load_run_context() { CURRENT_STATE=03_PLAN_GENERATED; CURRENT_PHASE=PLAN; }
initialize_local_media() { :; }; opg_verify_manifest_hash() { :; }
opg_sha256() { printf same; }; verify_approval() { :; }; confirm_interactive_apply() { :; }
opg_acquire_lock() { :; }; opg_release_lock() { :; }; perform_preapply_recheck() { :; }
opg_prepare_database_baseline_snapshot() { :; }
perform_opatch_upgrade() { printf 'OPATCH\n' >>"$RUN_DIR/mutations"; }
stop_databases() { printf 'STOP\n' >>"$RUN_DIR/mutations"; }
apply_binary_patches() { printf 'DBPATCH\n' >>"$RUN_DIR/mutations"; }
start_original_databases() { printf 'START\n' >>"$RUN_DIR/mutations"; }
run_datapatch_all() { printf 'DATAPATCH\n' >>"$RUN_DIR/mutations"; }
run_utlrp_all() { printf 'UTLRP\n' >>"$RUN_DIR/mutations"; }; validate_all() { :; }
mkdir "$RUN_DIR/state_history.log"
if perform_apply >"$RUN_DIR/result" 2>"$RUN_DIR/error"; then rc=0; else rc=$?; fi
[[ $rc -eq 50 && ! -e "$RUN_DIR/mutations" ]]
grep -q 'STATE_PUBLICATION_FAILED' "$RUN_DIR/error"
""", ("perform_apply",)))

    checks.append(mutation_state_failure(
        "history flush failure stops next patch mutation",
        "opg_sync_path() { return 1; }", "history_flush", "05_DATABASES_STOPPED"))
    checks.append(expect_failure("binary readiness block cannot publish state", """
CURRENT_STATE=05_DATABASES_STOPPED; CURRENT_PHASE=STOP_DATABASES
TARGET_ORACLE_HOME="$RUN_DIR/dbhome"
opg_write_state 05_DATABASES_STOPPED STOP_DATABASES
opg_sync_path() { return 1; }
if record_binary_readiness BLOCKED opatch 111 0 "$RUN_DIR/prereq.log" prerequisite_failed before_db 2>"$RUN_DIR/error"; then
  exit 1
fi
[[ "$OPG_STATE_WRITE_FAILED" == true && "$CURRENT_STATE:$CURRENT_PHASE" == 05_DATABASES_STOPPED:STOP_DATABASES ]]
grep -q 'STATE_PUBLICATION_FAILED' "$RUN_DIR/error"
""", ("record_binary_readiness",)))
    checks.append(expect_failure("unconfirmed shutdown stops before client diagnostics and OPatch", """
CURRENT_STATE=05_DATABASES_STOPPED; CURRENT_PHASE=STOP_DATABASES
opg_write_state 05_DATABASES_STOPPED STOP_DATABASES
check_binary_readiness_tools() { :; }
verify_manifest_databases_stopped() { return "$EXIT_UNKNOWN"; }
report_home_clients() { touch "$RUN_DIR/client-check"; }
opg_run_capture() { touch "$RUN_DIR/opatch"; }
if require_binary_home_ready before_db 111 222 >"$RUN_DIR/result"; then exit 1; fi
[[ ! -e "$RUN_DIR/client-check" && ! -e "$RUN_DIR/opatch" ]]
grep -q 'BLOCKED|check=shutdown|reason=shutdown_unconfirmed' "$RUN_DIR/result"
""", ("record_binary_readiness", "require_binary_home_ready")))
    checks.append(expect_failure("retry cannot launch patch if checkpoint consumption fails", """
CURRENT_STATE=PARTIAL; CURRENT_PHASE=PRE_BINARY_CHECK
TARGET_ORACLE_HOME="$RUN_DIR/dbhome"; PATCH_ROOT="$RUN_DIR/media"; MONTH=M
DB_PATCH=111; OJVM_PATCH=222; APPROVED_MANIFEST="$RUN_DIR/approved"; APPROVAL_TOKEN="$RUN_DIR/token"
retry_stage=before_db; retry_inventory_hash=inventory
require_binary_home_ready() { :; }
require_ojvm_perl_after_shutdown() { :; }
retry_inventory() { :; }; retry_window_valid() { :; }
opg_verify_manifest_hash() { :; }; verify_approval() { :; }
opg_sha256() { printf inventory; }; verify_manifest_databases_stopped() { :; }
opg_run_critical() { touch "$RUN_DIR/mutation"; }
opg_sync_path() { return 1; }
if apply_binary_patches; then exit 1; fi
[[ "$OPG_STATE_WRITE_FAILED" == true && ! -e "$RUN_DIR/mutation" ]]
grep -q '|PARTIAL|RETRY_BINARY_STARTED|DB_BINARY|' "$RUN_DIR/state_history.log"
""", ("begin_apply_retry", "apply_binary_patches")))
    checks.append(expect_failure("immutable retry checks capacity before consuming its checkpoint", """
LOCAL_MEDIA_MODE=required
APPROVED_MANIFEST="$RUN_DIR/approved"; APPROVAL_TOKEN="$RUN_DIR/token"
retry_stage=before_db; retry_inventory_hash=inventory
opg_verify_manifest_hash() { :; }; retry_inventory() { :; }; retry_window_valid() { :; }
opg_sha256() { printf inventory; }; verify_approval() { :; }
verify_manifest_databases_stopped() { :; }; require_ojvm_perl_after_shutdown() { :; }
opg_write_state() { printf '%s\\n' "$*" >"$RUN_DIR/state"; }
check_immutable_stage_capacity() {
  [[ "$1" == RETRY ]] || return 99
  STAGE_CAPACITY_DETAIL="phase=RETRY filesystem=8:1 check=reserve"
  return "$capacity_rc"
}
for capacity_rc in "$EXIT_BLOCKED" "$EXIT_UNKNOWN"; do
  rc=0; begin_apply_retry DB_BINARY >"$RUN_DIR/result" 2>&1 || rc=$?
  [[ "$rc" == "$EXIT_BLOCKED" && ! -e "$RUN_DIR/state" ]]
  grep -q 'phase=RETRY' "$RUN_DIR/result"
done
capacity_rc=0; begin_apply_retry DB_BINARY
grep -Fxq 'RETRY_BINARY_STARTED DB_BINARY' "$RUN_DIR/state"
""", ("begin_apply_retry",)))
    checks.append(mutation_state_failure(
        "state write failure after successful history stops next mutation",
        "cat() { command cat >/dev/null; return 1; }",
        "authoritative_state_write_or_close", "05_DATABASES_STOPPED"))
    checks.append(mutation_state_failure(
        "state rename failure after successful history stops next mutation",
        "mv() { return 1; }", "authoritative_state_rename", "05_DATABASES_STOPPED"))
    checks.append(mutation_state_failure(
        "directory flush failure after rename stops next mutation",
        """sync_calls=0
opg_sync_path() {
  sync_calls=$((sync_calls + 1))
  (( sync_calls < 3 )) || return 1
  return 0
}""", "authoritative_state_directory_flush", "06_DB_BINARY_APPLIED"))

    checks.append(expect_failure("state failure after completed mutation", """
touch "$RUN_DIR/manifest" "$RUN_DIR/token"
APPROVED_MANIFEST="$RUN_DIR/manifest"; APPROVAL_TOKEN="$RUN_DIR/token"
REQUEST_OS_UPDATE=false; REQUEST_REBOOT=false; DRY_RUN=false; LOCAL_MEDIA_MODE=disabled
load_run_context() { CURRENT_STATE=03_PLAN_GENERATED; CURRENT_PHASE=PLAN; }
initialize_local_media() { :; }; opg_verify_manifest_hash() { :; }
opg_sha256() { printf same; }; verify_approval() { :; }; confirm_interactive_apply() { :; }
opg_acquire_lock() { :; }; opg_release_lock() { :; }; perform_preapply_recheck() { :; }
opg_prepare_database_baseline_snapshot() { :; }
perform_opatch_upgrade() { :; }; stop_databases() { :; }
apply_binary_patches() {
  printf 'DBPATCH\n' >>"$RUN_DIR/mutations"
  rm -f "$RUN_DIR/state_history.log"; mkdir "$RUN_DIR/state_history.log"
  opg_write_state 06_DB_BINARY_APPLIED DB_BINARY
}
start_original_databases() { printf 'START\n' >>"$RUN_DIR/mutations"; }
run_datapatch_all() { printf 'DATAPATCH\n' >>"$RUN_DIR/mutations"; }
run_utlrp_all() { printf 'UTLRP\n' >>"$RUN_DIR/mutations"; }; validate_all() { :; }
if perform_apply >"$RUN_DIR/result" 2>"$RUN_DIR/error"; then rc=0; else rc=$?; fi
[[ $rc -eq 50 ]]
grep -qx DBPATCH "$RUN_DIR/mutations"
! grep -q START "$RUN_DIR/mutations"
grep -q 'MANUAL_INTERVENTION_REQUIRED' "$RUN_DIR/result"
grep -q 'STATE_PUBLICATION_FAILED' "$RUN_DIR/error"
""", ("perform_apply",)))

    passed = 0
    for ok, name, result in checks:
        if ok:
            passed += 1
            print("ok - " + name)
        else:
            print("not ok - " + name)
            if result.stderr:
                print(result.stderr.strip())
    print("State write results: {0} passed, {1} failed".format(passed, len(checks) - passed))
    return int(passed != len(checks))


if __name__ == "__main__":
    raise SystemExit(main())
