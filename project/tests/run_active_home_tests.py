#!/usr/bin/env python3
"""Exercise lsof interpretation and PRECHECK without Oracle processes."""

import contextlib
import errno
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


sys.dont_write_bytecode = True
PROJECT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("active_home", PROJECT / "lib/opg_active_home.py")
active_home = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(active_home)
HOME = b"/opt/oracle/dbhome_1"
PROCESS = b"p421\0cpython3\0u1001\0\n"


def mapping(path, fd=b"mem"):
    return b"f" + fd + b"\0tREG\0n" + path + b"\0\n"


class InspectionTests(unittest.TestCase):
    def inspect(self, rc=1, stdout=b"", stderr=b"", executables=(), denied=(), missing_lsof=False):
        result = subprocess.CompletedProcess([], rc, stdout, stderr)
        with tempfile.TemporaryDirectory(prefix="opg-active-proc.") as tmp:
            root = Path(tmp)
            for pid, path in executables:
                directory = root / str(pid)
                directory.mkdir()
                if path is not None:
                    (directory / "exe").symlink_to(os.fsdecode(path))
            readlink = os.readlink

            def read_executable(path):
                if Path(path).parent.name in denied:
                    raise PermissionError(errno.EACCES, "fixture: forbidden")
                return readlink(path)

            with patch.object(active_home, "PROC_ROOT", tmp), \
                    patch.object(active_home, "readlink", side_effect=read_executable), \
                    patch.object(active_home.subprocess, "run", return_value=result,
                                 side_effect=FileNotFoundError("lsof") if missing_lsof else None), \
                    patch.object(active_home.pwd, "getpwuid", return_value=SimpleNamespace(pw_name="oracle")), \
                    contextlib.redirect_stdout(io.StringIO()) as evidence:
                status = active_home.main(os.fsdecode(HOME))
        return status, evidence.getvalue()

    def test_external_executable_with_target_mappings(self):
        data = PROCESS + mapping(b"/usr/bin/python3", b"txt")
        data += mapping(HOME + b"/lib/libclntsh.so.19.1") + mapping(HOME + b"/lib/libsqlplus.so")
        status, evidence = self.inspect(0, data)
        self.assertEqual(status, 0)
        self.assertEqual(evidence.count("ACTIVE_HOME_FILE|pid=421"), 1)
        self.assertIn('user="oracle"|process="python3"|home="/opt/oracle/dbhome_1"', evidence)
        self.assertIn("libclntsh.so.19.1", evidence)

    def test_lsof_hit_is_kept_with_limited_visibility(self):
        status, evidence = self.inspect(
            0, PROCESS + mapping(HOME + b"/lib/library.so (deleted)", b"DEL"),
            stderr=b"lsof: permission denied", executables=[(1, None), (421, None)], denied=("1", "421"))
        self.assertEqual(status, 1)
        self.assertIn("ACTIVE_HOME_FILE|pid=421", evidence)
        self.assertIn("PROC_VISIBILITY_LIMITED|uninspected_pids=2", evidence)
        self.assertIn("LSOF_DIAGNOSTIC", evidence)

    def test_direct_sqlplus_is_seen_without_lsof_and_deduplicated_with_lsof(self):
        direct = [(421, HOME + b"/bin/sqlplus")]
        for missing_lsof in (False, True):
            with self.subTest(missing_lsof=missing_lsof):
                status, evidence = self.inspect(0, PROCESS + mapping(HOME + b"/lib/client.so"),
                                                executables=direct, missing_lsof=missing_lsof)
                self.assertEqual(status, int(missing_lsof))
                self.assertEqual(evidence.count("ACTIVE_HOME_FILE|pid=421"), 1)
                self.assertIn('process="sqlplus"', evidence)

    def test_database_listener_and_other_home_are_excluded(self):
        data = PROCESS + mapping(HOME + b"/bin/oracle", b"txt") + mapping(HOME + b"/lib/server.so")
        data += PROCESS.replace(b"421", b"422") + mapping(HOME + b"/lib/listener.so")
        data += PROCESS.replace(b"421", b"423") + mapping(HOME + b"0/bin/sqlplus", b"txt")
        status, evidence = self.inspect(0, data, executables=[(422, HOME + b"/bin/tnslsnr")])
        self.assertEqual(status, 0)
        self.assertNotIn("ACTIVE_HOME_FILE", evidence)

    def test_disappeared_process_and_empty_lsof_do_not_assert_clear(self):
        status, evidence = self.inspect(executables=[(421, None)])
        self.assertEqual(status, 0)
        self.assertNotIn("ACTIVE_HOME_FILE", evidence)
        self.assertNotIn("CLEAR", evidence)

    def test_invalid_results_are_limited(self):
        cases = [
            (0, b""), (0, b"unrecognizable"), (0, PROCESS + b"fmem\0tREG\0"),
            (1, PROCESS), (2, b""), (124, b""),
        ]
        for rc, data in cases:
            with self.subTest(rc=rc, data=data):
                status, evidence = self.inspect(rc, data)
                self.assertEqual(status, 1)
                self.assertIn("LSOF_VISIBILITY_LIMITED", evidence)


    @unittest.skipUnless(shutil.which("lsof"), "lsof ontbreekt voor live fixture")
    def test_live_external_mapping(self):
        with tempfile.TemporaryDirectory(prefix="opg-active-file.") as tmp:
            path = Path(tmp) / "other-library.so"
            path.write_bytes(b"test mapping")
            code = "import mmap,sys; f=open(sys.argv[1],'rb'); "
            code += "m=mmap.mmap(f.fileno(),0,access=mmap.ACCESS_READ); f.close(); "
            code += "print('ready',flush=True); sys.stdin.read()"
            with subprocess.Popen([sys.executable, "-c", code, str(path)],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
                try:
                    self.assertEqual(process.stdout.readline(), b"ready\n")
                    evidence = io.StringIO()
                    with contextlib.redirect_stdout(evidence):
                        status = active_home.main(tmp)
                    self.assertIn(status, (0, 1), evidence.getvalue())
                    self.assertIn("pid={}".format(process.pid), evidence.getvalue())
                    self.assertIn(str(path), evidence.getvalue())
                finally:
                    process.stdin.close()


class NativePrerequisiteTests(unittest.TestCase):
    def test_acc_opatch_verdicts(self):
        passed = 'Prereq "checkActiveFilesAndExecutables" for patch 39915792 passed.\n'
        failed = 'Prereq "checkActiveFilesAndExecutables" for patch 39915792 failed.\n'
        incomplete = 'Prereq "checkActiveFilesAndExecutables" for patch 39915792 passed'
        cases = (
            ("passed", passed, "39915792", 0),
            ("failed", failed, "39915792", 20),
            ("different patch passed", passed, "39803650", 30),
            ("different patch failed", failed, "39803650", 30),
            ("contradictory", passed + failed, "39915792", 30),
            ("incomplete", incomplete, "39915792", 30),
            ("incomplete after pass", passed + incomplete, "39915792", 30),
            ("other patch after pass", passed + failed.replace("39915792", "39803650"), "39915792", 30),
        )
        source = (PROJECT / "patchGD_guard.sh").read_text(encoding="utf-8")
        definition = source.split("\nactive_files_prereq_result() {", 1)[1].split("\n}", 1)[0]
        script = "active_files_prereq_result() {" + definition + '\n}\nactive_files_prereq_result "$@"'
        with tempfile.TemporaryDirectory(prefix="opg-native-prereq.") as tmp:
            output = Path(tmp) / "prereq.log"
            for label, contents, patch_id, expected in cases:
                with self.subTest(label=label):
                    output.write_bytes(contents.encode("ascii"))
                    result = subprocess.run(["bash", "-c", script, "_", str(output), patch_id])
                    self.assertEqual(result.returncode, expected)


class ListenerShutdownTests(unittest.TestCase):
    def test_listener_identity_must_be_confirmed_before_binary_checks(self):
        source = (PROJECT / "patchGD_guard.sh").read_text(encoding="utf-8")
        definitions = []
        for name in ("listener_shutdown_status", "wait_for_listener_stopped", "verify_manifest_databases_stopped",
                     "record_binary_readiness", "require_binary_home_ready", "active_files_prereq_result"):
            header = "\n" + name + "() {"
            definitions.append(header + source.split(header, 1)[1].split("\n}", 1)[0] + "\n}\n")
        script = "".join(definitions).replace('"/proc/$pid/', '"$RUN_DIR/proc/$pid/') + r'''
set -u
unset OPG_TEST_MODE
TARGET_ORACLE_HOME=/fixture/dbhome RUN_DIR=$1 SCENARIO=$2 PATCH_ROOT=/fixture/media MONTH=OKT2026
LISTENER_STOP_TIMEOUT_SECONDS=0 EXIT_BLOCKED=20 EXIT_UNKNOWN=30
opg_manifest_sids() { echo TESTDB; }
manifest_listeners() { echo LISTENER; }
opg_log() { printf '%s\n' "$*"; }
opg_mark_failure() { :; }
check_binary_readiness_tools() { :; }
pgrep() {
    [[ "$*" == '-x tnslsnr' ]] || return 1
    case "$SCENARIO" in
        absent) return 1 ;;
        pgrep_failed) return 2 ;;
        *) echo 321 ;;
    esac
}
readlink() {
    case "$SCENARIO" in
        denied|other_name) printf 'Permission denied\n' >&2; return 1 ;;
        other_home) echo /fixture/otherhome/bin/tnslsnr ;;
        *) echo "$TARGET_ORACLE_HOME/bin/tnslsnr" ;;
    esac
}
report_home_clients() { echo CLIENT_CHECK_CALLED; }
opg_run_capture() {
    echo OPATCH_PREREQ_CALLED
    printf 'Prereq "checkActiveFilesAndExecutables" for patch 39915792 passed.\n' >"$2"
}
wait_for_listener_stopped LISTENER
printf 'wait_rc=%s\n' "$?"
verify_manifest_databases_stopped
printf 'shutdown_rc=%s\n' "$?"
require_binary_home_ready before_db 39915792
printf 'binary_gate_rc=%s\n' "$?"
'''
        cases = (
            ("denied", 30, "UNKNOWN"), ("cmdline_missing", 30, "UNKNOWN"),
            ("pgrep_failed", 30, "UNKNOWN"), ("running", 20, "TIMEOUT"),
            ("absent", 0, "STOPPED"), ("other_home", 0, "STOPPED"), ("other_name", 0, "STOPPED"),
        )
        for scenario, shutdown_rc, status in cases:
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory(prefix="opg-listener-stop.") as tmp:
                process = Path(tmp) / "proc/321"
                process.mkdir(parents=True)
                if scenario != "cmdline_missing":
                    name = b"LISTENER_OTHER" if scenario == "other_name" else b"LISTENER"
                    (process / "cmdline").write_bytes(b"/fixture/dbhome/bin/tnslsnr\0" + name + b"\0")
                result = subprocess.run(["bash", "-c", script, "_", tmp, scenario], check=True,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
                evidence = result.stdout
                self.assertIn("status=" + status, evidence)
                self.assertIn("shutdown_rc={}\n".format(shutdown_rc), evidence)
                if shutdown_rc:
                    self.assertIn("wait_rc=1\n", evidence)
                    self.assertIn("binary_gate_rc=1\n", evidence)
                    self.assertNotIn("status=STOPPED", evidence)
                    self.assertNotIn("CLIENT_CHECK_CALLED", evidence)
                    self.assertNotIn("OPATCH_PREREQ_CALLED", evidence)
                else:
                    self.assertIn("wait_rc=0\n", evidence)
                    self.assertIn("binary_gate_rc=0\n", evidence)
                    self.assertIn("OPATCH_PREREQ_CALLED", evidence)


class PrecheckTests(unittest.TestCase):
    def find_processes(self, sid):
        source = (PROJECT / "patchGD_guard.sh").read_text()
        function = source.split("\ndetect_home_processes() {", 1)[1].split("\n}", 1)[0]
        script = r'''
set -u
TARGET_ORACLE_HOME=$1
RUN_DIR=$2
unset OPG_TEST_MODE
opg_add_finding() { printf '%s|%s\n' "$1" "$2"; }
opg_manifest_sids() { printf 'TESTDB\n'; }
''' + "detect_home_processes() {" + function + "\n}\ndetect_home_processes\n"
        with tempfile.TemporaryDirectory(prefix="opg-precheck-proc.") as tmp:
            home = Path(tmp) / "dbhome"
            run = Path(tmp) / "run"
            (home / "bin").mkdir(parents=True)
            run.mkdir()
            processes = [("oracle", "ora_pmon_" + sid), ("tnslsnr", "tnslsnr")]
            with contextlib.ExitStack() as stack:
                for binary, name in processes:
                    executable = home / "bin" / binary
                    shutil.copy2(shutil.which("sleep"), executable)
                    process = stack.enter_context(subprocess.Popen([name, "15"], executable=str(executable)))
                    stack.callback(process.terminate)
                output = subprocess.check_output(["bash", "-c", script, "_", str(home), str(run)])
                evidence = (run / "home_processes.txt").read_text()
                self.assertIn("/bin/oracle|ora_pmon_" + sid, evidence)
                self.assertIn("/bin/tnslsnr|tnslsnr", evidence)
                return output

    def test_database_and_listener_are_expected(self):
        output = self.find_processes("TESTDB")
        self.assertNotIn(b"HOME_CLIENT_ACTIVE", output)
        self.assertNotIn(b"BLOCKED", output)

    def test_unexpected_database_is_still_blocked(self):
        self.assertIn(b"BLOCKED|UNEXPECTED_DATABASE", self.find_processes("UNEXPECTED"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
