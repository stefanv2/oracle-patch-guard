#!/usr/bin/env python3
"""Exercise OEM ASSESS through the MEDIA boundary using only synthetic data."""

import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
GUARD = (ROOT / 'project/patchGD_guard.sh').read_text(encoding='utf-8')
BOOTSTRAP = (ROOT / 'oem-tasks/opg_bootstrap_host.sh').read_text(encoding='utf-8')


def shell_function(source, name):
    return re.search(r'^' + name + r'\(\) \{\n.*?^\}', source, re.M | re.S).group()


# Only stat's user/group identity is simulated. Directory types, modes, file
# access, shared flock, command status, and state publication use Linux itself.
STAT_FIXTURE = r'''
stat() {
    local path=${@: -1} identity
    case "$2" in
        %u:%a|%u:%g:%a)
            if [[ "$path" == /tmp ]]; then printf '0:755\n'
            else
                identity=0
                if [[ "$path" == "${BAD_OWNER:-}" ]]; then identity=54321; fi
                if [[ "$2" == '%u:%a' ]]; then printf '%s:%s\n' "$identity" "$(command stat -c '%a' -- "$path")"
                else printf '%s:54321:%s\n' "$identity" "$(command stat -c '%a' -- "$path")"; fi
            fi ;;
        %U) printf 'root\n' ;;
        %G) printf 'oinstall\n' ;;
        %U:%a)
            if [[ "$path" == /tmp ]]; then printf 'root:755\n'
            else printf 'root:%s\n' "$(command stat -c '%a' -- "$path")"; fi ;;
        %U:%G:%a)
            if [[ "$path" == "$MEDIA_STAGE_HELPER" ]]; then printf 'root:root:755\n'
            else printf 'root:oinstall:%s\n' "$(command stat -c '%a' -- "$path")"; fi ;;
        *) command stat "$@" ;;
    esac
}
'''


class MediaReadinessTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='opg-media-readiness-', dir='/tmp')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.release = self.root / 'release'
        self.project = self.release / 'project'
        self.oem = self.release / 'oem-tasks'
        self.project.mkdir(parents=True)
        self.oem.mkdir()
        shutil.copyfile(str(ROOT / 'oem-tasks/opg_assess_task.sh'), str(self.oem / 'opg_assess_task.sh'))
        shutil.copyfile(str(ROOT / 'project/oem_assess.sh'), str(self.project / 'oem_assess.sh'))
        self.home = self.root / 'oracle-home-fixture'
        self.home.mkdir()
        self.helper = self.root / 'legacy-helper-fixture'
        self.helper.write_text('''#!/bin/bash
[[ "$*" == 'verify-active-stage OKT2026' ]] || exit 70
printf 'called\\n' > "$HELPER_TRACE"
if [[ "$HELPER_RC" != 0 ]]; then printf 'fixture helper error\\n' >&2; exit "$HELPER_RC"; fi
printf '%s\\n' "$READY_OUTPUT"
''', encoding='ascii')
        self.helper.chmod(0o555)
        functions = GUARD[GUARD.index('initialize_local_media() {'):GUARD.index('load_run_context() {')]
        early = shell_function(GUARD, 'perform_assessment').split('  RECOVERY_MANIFEST_FILE=', 1)[0]
        prefix = r'''
set -uo pipefail
source "$CORE_SOURCE"
TARGET_INPUT=$4
RUN_ID=$6
RUN_DIR=$RUN_ROOT/$RUN_ID
HOST_NAME=fixture.example
LOCAL_MEDIA_MODE=required
MONTH=OKT2026
OPG_TEST_MODE=0
'''
        summarizers = '\n'.join(shell_function(GUARD, name) for name in (
            'precheck_summary_severity', 'precheck_summary_add', 'write_precheck_summary', 'emit_precheck_result'))
        (self.project / 'patchGD_guard.sh').write_text(
            prefix + STAT_FIXTURE + functions + shell_function(GUARD, 'init_new_run') + '\n' + summarizers + '\n'
            + early + '  printf "MEDIA_ACCEPTED\\n"\n}\nperform_assessment "$ASSESS_MODE"\n', encoding='utf-8')
        self.layout('u01/stage/oracle-patch-guard')

    def layout(self, relative):
        self.stage = self.root / relative
        self.lock = self.stage / '.locks/media-stage.lock'
        self.lock.parent.mkdir(parents=True)
        self.lock.parent.chmod(0o750)
        self.lock.touch(mode=0o640)
        self.stage.chmod(0o750)
        self.pointer = self.stage / 'ready/OKT2026/active_stage'
        self.identity = 'a' * 64
        self.media = self.pointer.parent / self.identity / 'media'
        self.opatch = self.media.with_name('opatch')
        self.media.mkdir(parents=True)
        self.opatch.mkdir()
        self.pointer.write_text(self.identity + '\n', encoding='ascii')
        self.ready = '|'.join(('READY', 'OKT2026', self.identity, str(self.media), str(self.opatch),
                               self.identity, 'b' * 64, 'OPG_TREE_HASH_V2', 'c' * 64, 'd' * 64, 'e' * 64))

    def assess(self, case, precheck=False, **settings):
        self.run = self.root / 'runs' / case
        self.trace = self.root / (case + '.trace')
        env = dict(os.environ, CORE_SOURCE=str(ROOT / 'project/lib/opg_core.sh'),
                   RUN_ROOT=str(self.run.parent), LOCAL_STAGE_ROOT=str(self.stage),
                   MEDIA_STAGE_HELPER=str(self.helper), HELPER_TRACE=str(self.trace), HELPER_RC='0',
                   READY_OUTPUT=self.ready, ASSESS_MODE='precheck' if precheck else 'formal')
        # Allow scenario-specific overrides without changing the product environment.
        env.update(settings)
        patches = ['39915792', '39803650', 'OKT2026', '12.2.0.1.54', 'synthetic.zip']
        if precheck:
            args = [self.project / 'patchGD_guard.sh', 'precheck', '--non-interactive',
                    '--target-oracle-home', self.home, '--run-id', case, *patches]
        else:
            args = [self.oem / 'opg_assess_task.sh', self.home, case, *patches]
        return subprocess.run(['bash', *map(str, args)], env=env, encoding='utf-8', stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=15)

    def assert_blocked(self, result, reason, source_rc=None):
        self.assertEqual(result.returncode, 20, result.stdout + result.stderr)
        self.assertIn('status=BLOCKED|phase=MEDIA|exit_code=20', result.stdout)
        self.assertIn('patch_guard_exit_code=20|oem_exit_code=20', result.stdout)
        self.assertIn(reason, result.stdout)
        self.assertIn('DBA Action', result.stdout)
        self.assertIn(reason, (self.run / 'findings.psv').read_text())
        log = (self.run / 'commands.log').read_text()
        self.assertIn(reason, log)
        if source_rc is not None:
            self.assertIn('source_exit_code={}'.format(source_rc), log)
        state = json.loads((self.run / 'execution_state.json').read_text())
        self.assertEqual((state['state'], state['phase'], state['exit_code']), ('BLOCKED', 'MEDIA', 20))
        self.assertIn('|NONE|BLOCKED|MEDIA||20|', (self.run / 'state_history.log').read_text())

    def test_trusted_legacy_and_managed_stages_with_legacy_ready_contract(self):
        result = self.assess('LEGACY')
        self.assertIn('MEDIA_ACCEPTED', result.stdout, result.stderr)
        self.assertTrue(self.trace.exists())
        self.layout('var/lib/oracle-patch-guard/stage')
        result = self.assess('MANAGED')
        self.assertIn('MEDIA_ACCEPTED', result.stdout, result.stderr)
        self.assertTrue(self.trace.exists())

    def test_unsafe_ancestors_and_preserved_metadata(self):
        ancestor = self.root / 'u01'
        for case, mode, owner in (('UID', 0o755, ancestor), ('GROUP', 0o775, ''), ('WORLD', 0o757, '')):
            with self.subTest(case=case):
                ancestor.chmod(mode)
                before = ancestor.stat()
                result = self.assess(case, BAD_OWNER=str(owner))
                after = ancestor.stat()
                self.assertEqual((before.st_uid, before.st_gid, before.st_mode, before.st_ctime_ns),
                                 (after.st_uid, after.st_gid, after.st_mode, after.st_ctime_ns))
                self.assertFalse(self.trace.exists())
                self.assertFalse((self.run / 'media_stage_verify.err').exists())
                self.assert_blocked(result, 'UNSAFE_STAGE_ANCESTOR', 20)
                self.assertIn(str(ancestor), result.stdout)
                if owner:
                    self.assertIn('54321', result.stdout)
        ancestor.rename(ancestor.with_name('u01-real'))
        ancestor.symlink_to('u01-real')
        result = self.assess('SYMLINK')
        self.assertFalse(self.trace.exists())
        self.assert_blocked(result, 'UNSAFE_STAGE_ANCESTOR', 20)

    def test_missing_unsafe_and_busy_lock(self):
        self.lock.parent.chmod(0o770)
        self.assert_blocked(self.assess('DIR_MODE'), 'MEDIA_LOCK_DIRECTORY_UNSAFE', 20)
        self.lock.parent.chmod(0o750)
        self.lock.chmod(0o660)
        self.assert_blocked(self.assess('FILE_MODE'), 'MEDIA_LOCK_FILE_UNSAFE', 20)
        self.lock.chmod(0o640)
        with self.lock.open() as handle:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.assert_blocked(self.assess('BUSY'), 'MEDIA_LOCK_BUSY', 60)
        self.lock.unlink()
        self.assert_blocked(self.assess('FILE_ABSENT'), 'MEDIA_LOCK_FILE_MISSING', 20)
        self.lock.parent.rmdir()
        self.assert_blocked(self.assess('DIR_ABSENT'), 'MEDIA_LOCK_DIRECTORY_MISSING', 20)

    def test_helper_failure_and_missing_media(self):
        self.assert_blocked(self.assess('HELPER_RC', HELPER_RC='30'), 'MEDIA_HELPER_FAILED', 30)
        self.assertIn('fixture helper error', (self.run / 'media_stage_verify.err').read_text())
        self.pointer.unlink()
        self.assert_blocked(self.assess('NO_STAGE', HELPER_RC='30'), 'MEDIA_STAGE_MISSING', 30)
        self.helper.chmod(0o444)
        self.assert_blocked(self.assess('HELPER_MODE'), 'MEDIA_HELPER_UNTRUSTED', 1)
        self.helper.unlink()
        self.assert_blocked(self.assess('HELPER_ABSENT'), 'MEDIA_HELPER_MISSING', 1)

    def test_ready_format_identity_and_paths(self):
        for name, output, reason in (
                ('FORMAT', self.ready.replace('OPG_TREE_HASH_V2', 'UNKNOWN'), 'MEDIA_READY_INVALID'),
                ('MULTILINE', self.ready + '\nextra', 'MEDIA_READY_INVALID'),
                ('IDENTITY', self.ready.replace('|' + self.identity + '|' + 'b' * 64,
                                               '|' + 'f' * 64 + '|' + 'b' * 64), 'MEDIA_IDENTITY_MISMATCH'),
                ('PATH', self.ready.replace(str(self.media), str(self.media) + '-other'), 'MEDIA_STAGE_PATH_MISMATCH')):
            with self.subTest(name=name):
                self.assert_blocked(self.assess(name, READY_OUTPUT=output), reason, 1)

    def test_precheck_retains_specific_evidence(self):
        result = self.assess('PRECHECK', precheck=True, BAD_OWNER=str(self.root / 'u01'))
        self.assertEqual(result.returncode, 20, result.stdout + result.stderr)
        self.assertIn('UNSAFE_STAGE_ANCESTOR', (self.run / 'findings.psv').read_text())
        self.assertIn('media_readiness', (self.run / 'precheck_summary.psv').read_text())
        self.assertFalse((self.run / 'execution_state.json').exists())

    def test_execution_exit_matches_oem_assess_result(self):
        result = self.assess('STATE_EXIT', HELPER_RC='30')
        self.assertEqual(result.returncode, 20)
        state = json.loads((self.run / 'execution_state.json').read_text())
        self.assertEqual(state['exit_code'], result.returncode)
        self.assertIn('|NONE|BLOCKED|MEDIA||20|', (self.run / 'state_history.log').read_text())

    def test_bootstrap_read_only_stage_preflight(self):
        check = 'validate_stage_ancestors "${STAGE_ANCHOR%/*}"'
        self.assertLess(BOOTSTRAP.index(check), BOOTSTRAP.index('# All preflight validation succeeded.'))
        parent = self.root / 'u01'
        before = parent.stat()
        result = subprocess.run(['bash', '-c', STAT_FIXTURE + shell_function(BOOTSTRAP, 'validate_stage_ancestors') + r'''
fail() { printf '%s\n' "$*"; exit 30; }
ACTIVE_ROOT=$1
BAD_OWNER=$2
validate_stage_ancestors "$2"
''', 'fixture', str(self.root), str(parent)], encoding='utf-8', stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, timeout=10)
        self.assertEqual(result.returncode, 30, result.stdout + result.stderr)
        for token in ('UNSAFE_STAGE_ANCESTOR', str(parent), '54321', '755', 'DBA'):
            self.assertIn(token, result.stdout)
        self.assertEqual(parent.stat().st_ctime_ns, before.st_ctime_ns)


if __name__ == '__main__':
    unittest.main()
