#!/usr/bin/env python3
"""Synthetic MRP staging tests; mocks never establish POSIX deployment safety."""
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import stat
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock
import zipfile
from run_mrp_contract_tests import mrp_artifact, second_mrp

ROOT = Path(__file__).resolve().parents[2]

def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

C = load('contracts', ROOT / 'oem-tasks/opg_manifest_contracts.py')
if os.name == 'nt':
    with mock.patch.dict(sys.modules, {'fcntl': types.ModuleType('fcntl')}):
        M = load('media', ROOT / 'oem-tasks/opg_media_stage_root.py')
else:
    M = load('media', ROOT / 'oem-tasks/opg_media_stage_root.py')

class ZipTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='opg-mrp-staging-synthetic-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        # Windows cannot exercise POSIX stable inode/ctime checks. Substitute
        # only those I/O primitives; content/contract/binding logic stays real.
        if os.name == 'nt':
            for name, replacement in (
                    ('sha256_file', lambda p: (hashlib.sha256(p.read_bytes()).hexdigest(), p.stat().st_size)),
                    ('read_stable_bytes', lambda path, maximum: path.read_bytes())):
                patcher = mock.patch.object(M, name, replacement)
                patcher.start()
                self.addCleanup(patcher.stop)
        self.data = second_mrp()
        self.path = self.base / 'synthetic.zip'

    def make(self, names=None):
        names = names or [self.data['mrp']['patch_id'] + '/' + p + '/payload.txt'
                          for p in self.data['mrp']['subpatch_ids']]
        with zipfile.ZipFile(str(self.path), 'w') as z:
            for name in names:
                z.writestr(name, b'SYNTHETIC ONLY')

    def check(self):
        return C.validate_mrp_zip(self.path, self.data)

    def test_two_independent_mrps(self):
        for data in (mrp_artifact(), second_mrp()):
            self.data = data
            self.make()
            entries = self.check()
            self.assertEqual(len(entries), len(data['mrp']['subpatch_ids']))

    def test_reject_unsafe_paths(self):
        bundle = self.data['mrp']['patch_id']
        for suffix in ('/../bad', '//bad', '/./bad', '/bad\\evil', '/C:evil'):
            with self.subTest(suffix=suffix):
                self.make([bundle + suffix])
                with self.assertRaises(ValueError): self.check()

    def test_reject_missing_or_extra_subpatch(self):
        self.make([self.data['mrp']['patch_id'] + '/123456/payload'])
        with self.assertRaises(ValueError): self.check()

    def test_reject_duplicate_and_file_directory_collision(self):
        bundle = self.data['mrp']['patch_id']
        for names in ([bundle + '/file', bundle + '/file/'],
                      [bundle + '/file', bundle + '/file/child']):
            self.make(names)
            with self.assertRaises(ValueError): self.check()

    def test_reject_symlink(self):
        with zipfile.ZipFile(str(self.path), 'w') as z:
            item = zipfile.ZipInfo(self.data['mrp']['patch_id'] + '/link')
            item.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(item, 'elsewhere')
        with self.assertRaises(ValueError): self.check()

    def test_tree_binding_rejects_tamper_and_extra_file(self):
        self.make()
        entries = self.check()
        destination = self.base / 'extracted'
        destination.mkdir()
        with zipfile.ZipFile(str(self.path)) as z:
            z.extractall(str(destination))  # generated safe fixture only
        bundle = destination / self.data['mrp']['patch_id']
        M.verify_mrp_tree(bundle, entries)
        payload = next(bundle.rglob('payload.txt'))
        payload.write_bytes(b'TAMPER')
        with self.assertRaises(SystemExit): M.verify_mrp_tree(bundle, entries)

    def test_tree_binding_rejects_extra_directory(self):
        self.make()
        entries = self.check()
        destination = self.base / 'extracted'
        with zipfile.ZipFile(str(self.path)) as z: z.extractall(str(destination))
        bundle = destination / self.data['mrp']['patch_id']
        (bundle / 'unexpected').mkdir()
        with self.assertRaises(SystemExit): M.verify_mrp_tree(bundle, entries)

    def test_strict_action_arguments(self):
        for args in (['stage-mrp-artifact', '../escape', 'a'*64],
                     ['verify-mrp-stage', 'MRP_TEST', 'A'*64],
                     ['stage-mrp-artifact', 'MRP_TEST', 'a'*64, 'extra']):
            with self.subTest(args=args), mock.patch.object(sys, 'argv', ['helper'] + args):
                with self.assertRaises(SystemExit) as cm: M.main()
                self.assertEqual(cm.exception.code, 70)

    def test_valid_actions_use_shared_dispatch(self):
        for action in ('stage-mrp-artifact', 'verify-mrp-stage'):
            with mock.patch.object(M, 'mrp_action') as dispatch:
                with mock.patch.object(sys, 'argv', ['helper', action, 'MRP_TEST', 'a'*64]): M.main()
                dispatch.assert_called_once_with(action, 'MRP_TEST', 'a'*64)

    def test_wrong_manifest_hash_rejected_before_signature(self):
        source = self.base / 'candidate'
        source.mkdir()
        (source / 'artifact_manifest.json').write_text(json.dumps(self.data), encoding='utf-8')
        (source / 'artifact_manifest.sig').write_bytes(b'SYNTHETIC')
        with mock.patch.object(M, 'verify_signature_bytes') as signature:
            with self.assertRaises(SystemExit): M.read_mrp_manifest(source, 'MRP_TEST', '0'*64, self.base/'key')
            signature.assert_not_called()

    def synthetic_stage(self):
        self.make()
        item = self.data['artifacts']['mrp']
        item.update(size=self.path.stat().st_size, sha256=hashlib.sha256(self.path.read_bytes()).hexdigest())
        raw = json.dumps(self.data).encode('utf-8')
        identity = hashlib.sha256(raw).hexdigest()
        stage = self.base/'stage'
        (stage/'transport').mkdir(parents=True)
        shutil.copyfile(str(self.path), str(stage/'transport'/item['filename']))
        with zipfile.ZipFile(str(self.path)) as z: z.extractall(str(stage/'media'))
        (stage/'artifact_manifest.json').write_bytes(raw)
        (stage/'artifact_manifest.sig').write_bytes(b'SYNTHETIC MOCK SIGNATURE')
        record = M.mrp_stage_record(self.data, identity, 'b'*64, 'c'*64)
        (stage/'stage_manifest.json').write_bytes((json.dumps(record, sort_keys=True)+'\n').encode('utf-8'))
        return stage, identity, record

    def test_reverification_binds_all_content(self):
        stage, identity, record = self.synthetic_stage()
        with mock.patch.object(M, 'mrp_permissions'), \
             mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
             mock.patch.object(M, 'tree_hash_v2', return_value='c'*64):
            self.assertEqual(M.verify_mrp_stage(stage, self.data['patch_cycle'], identity, self.base/'key', 0), record)
            (stage/'media'/'EXTRA').mkdir()
            with self.assertRaises(SystemExit):
                M.verify_mrp_stage(stage, self.data['patch_cycle'], identity, self.base/'key', 0)

    def test_reverification_rejects_changed_stage_binding(self):
        stage, identity, record = self.synthetic_stage()
        record['artifact_signing_key_sha256'] = 'f'*64
        (stage/'stage_manifest.json').write_text(json.dumps(record), encoding='utf-8')
        with mock.patch.object(M, 'mrp_permissions'), \
             mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
             mock.patch.object(M, 'tree_hash_v2', return_value='c'*64):
            with self.assertRaises(SystemExit):
                M.verify_mrp_stage(stage, self.data['patch_cycle'], identity, self.base/'key', 0)

    def test_stage_boolean_cannot_be_replaced_by_integer(self):
        stage, identity, record = self.synthetic_stage()
        record['operational'] = 0
        (stage/'stage_manifest.json').write_bytes((json.dumps(record, sort_keys=True)+'\n').encode('utf-8'))
        with mock.patch.object(M, 'mrp_permissions'), \
             mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
             mock.patch.object(M, 'tree_hash_v2', return_value='c'*64):
            with self.assertRaises(SystemExit):
                M.verify_mrp_stage(stage, self.data['patch_cycle'], identity, self.base/'key', 0)

    def test_reverification_rejects_changed_zip(self):
        stage, identity, record = self.synthetic_stage()
        (stage/'transport'/self.data['artifacts']['mrp']['filename']).write_bytes(b'TAMPER')
        with mock.patch.object(M, 'mrp_permissions'), \
             mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)):
            with self.assertRaises(SystemExit):
                M.verify_mrp_stage(stage, self.data['patch_cycle'], identity, self.base/'key', 0)

    def test_signature_failure_precedes_contract_acceptance(self):
        stage, identity, record = self.synthetic_stage()
        key = self.base/'public.pem'
        key.write_bytes(b'SYNTHETIC KEY')
        with mock.patch.object(M, 'validate_public_key'), \
             mock.patch.object(M, 'verify_signature_bytes', side_effect=SystemExit(20)), \
             mock.patch.object(M, 'load_contracts') as loader:
            with self.assertRaises(SystemExit): M.read_mrp_manifest(stage, self.data['patch_cycle'], identity, key)
            loader.assert_not_called()

    def test_extended_acl_is_rejected(self):
        with mock.patch.object(M.os, 'getxattr', return_value=b'ACL', create=True):
            with self.assertRaises(SystemExit) as cm: M.mrp_no_acl(self.base)
            self.assertEqual(cm.exception.code, 20)

    def test_unreadable_acl_is_unknown(self):
        import errno
        with mock.patch.object(M.os, 'getxattr', side_effect=OSError(errno.EIO, 'synthetic I/O'), create=True):
            with self.assertRaises(SystemExit) as cm: M.mrp_no_acl(self.base)
            self.assertEqual(cm.exception.code, 30)

    def test_insufficient_space_prevents_copy(self):
        source = self.base/'mrp-candidates'/self.data['patch_cycle']/('a'*64)
        source.mkdir(parents=True)
        with mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
             mock.patch.object(M, 'mrp_directory'), \
             mock.patch.object(M.shutil, 'disk_usage', return_value=types.SimpleNamespace(free=0)), \
             mock.patch.object(M, 'copy_once_and_hash') as copy_zip:
            with self.assertRaises(SystemExit):
                M.stage_mrp_candidate(self.base, self.base, self.data['patch_cycle'], 'a'*64,
                                      self.base/'key', 0, self.base/'absent')
            copy_zip.assert_not_called()

    def test_extraction_resources_fail_before_extract(self):
        self.make()
        item = self.data['artifacts']['mrp']
        item.update(size=self.path.stat().st_size, sha256=hashlib.sha256(self.path.read_bytes()).hexdigest())
        source = self.base/'mrp-candidates'/self.data['patch_cycle']/('a'*64)
        source.mkdir(parents=True)
        shutil.copyfile(str(self.path), str(source/item['filename']))
        (self.base/'incoming').mkdir()
        def copy_zip(source, target, expected_size):
            shutil.copyfile(str(source), str(target))
            return item['sha256'], item['size']
        for free, inodes in ((0, 10000), (10**12, 0)):
            with self.subTest(free=free, inodes=inodes), \
                 mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
                 mock.patch.object(M, 'mrp_directory'), \
                 mock.patch.object(M, 'copy_once_and_hash', side_effect=copy_zip), \
                 mock.patch.object(M.shutil, 'disk_usage', side_effect=[types.SimpleNamespace(free=10**12), types.SimpleNamespace(free=free)]), \
                 mock.patch.object(M.os, 'statvfs', return_value=types.SimpleNamespace(f_favail=inodes), create=True), \
                 mock.patch.object(M, 'safe_extract') as extract:
                with self.assertRaises(SystemExit):
                    M.stage_mrp_candidate(self.base, self.base, self.data['patch_cycle'], 'a'*64,
                                          self.base/'key', 0, self.base/'absent')
                extract.assert_not_called()
                self.assertTrue(list((self.base/'incoming').iterdir()))

    def test_transport_bound_rejects_oversized_source_before_writing(self):
        self.path.write_bytes(b'oversized')
        target = self.base / 'copy.zip'
        with self.assertRaises(SystemExit) as error:
            M.copy_once_and_hash(self.path, target, expected_size=1)
        self.assertEqual(error.exception.code, 20)
        self.assertFalse(target.exists())

    def test_transport_bound_rejects_growth_before_extra_write(self):
        self.path.write_bytes(b'initial')
        target = self.base / 'copy.zip'
        with mock.patch.object(M.os, 'read', side_effect=[b'initial', b'extra']):
            with self.assertRaises(SystemExit) as error:
                M.copy_once_and_hash(self.path, target, expected_size=len(b'initial'))
        self.assertEqual(error.exception.code, 20)
        self.assertEqual(target.read_bytes(), b'initial')

    def test_publication_verifies_once_and_reuse_verifies_again(self):
        self.make()
        item = self.data['artifacts']['mrp']
        item.update(size=self.path.stat().st_size, sha256=hashlib.sha256(self.path.read_bytes()).hexdigest())
        cycle, identity, key = self.data['patch_cycle'], 'a'*64, self.base/'key'
        source = self.base/'mrp-candidates'/cycle/identity
        source.mkdir(parents=True)
        (self.base/'incoming').mkdir()
        final = self.base/'published'
        record = M.mrp_stage_record(self.data, identity, 'b'*64, 'c'*64)

        def copy_transport(source_zip, target, **kwargs):
            shutil.copyfile(str(self.path), str(target))
            return item['sha256'], item['size']

        def verify(stage, *args):
            self.assertTrue(stage.is_dir())
            return record

        with mock.patch.object(M, 'read_mrp_manifest', return_value=(self.data, b'', b'', 'b'*64)), \
             mock.patch.object(M, 'mrp_directory'), \
             mock.patch.object(M, 'copy_once_and_hash', side_effect=copy_transport) as copy_zip, \
             mock.patch.object(M.shutil, 'disk_usage', return_value=types.SimpleNamespace(free=10**12)), \
             mock.patch.object(M.os, 'statvfs', return_value=types.SimpleNamespace(f_favail=10000), create=True), \
             mock.patch.object(M, 'safe_extract'), \
             mock.patch.object(M, 'verify_mrp_tree'), \
             mock.patch.object(M, 'tree_hash_v2', return_value='c'*64), \
             mock.patch.object(M, 'mrp_permissions'), \
             mock.patch.object(M, 'verify_mrp_stage', side_effect=verify) as verify_stage:
            self.assertEqual(M.stage_mrp_candidate(self.base, self.base, cycle, identity, key, 0, final), record)
            self.assertTrue(final.is_dir())
            self.assertEqual(verify_stage.call_count, 1)
            verified_path = verify_stage.call_args[0][0]
            self.assertEqual(verified_path.parent, self.base/'incoming')
            self.assertEqual(copy_zip.call_args[1], {'expected_size': item['size']})
            self.assertEqual(M.stage_mrp_candidate(self.base, self.base, cycle, identity, key, 0, final), record)
            self.assertEqual(verify_stage.call_count, 2)
            self.assertEqual(verify_stage.call_args[0][0], final)

    def test_both_actions_share_existing_lock(self):
        from contextlib import contextmanager
        events = []
        @contextmanager
        def lock(local, gid, exclusive, wait=False):
            events.append((exclusive, wait))
            yield
        with mock.patch.object(M.os, 'geteuid', return_value=0, create=True), \
             mock.patch.object(M, 'roots', return_value=(self.base, self.base, self.base, self.base/'key', 0)), \
             mock.patch.object(M, 'media_lock', side_effect=lock), \
             mock.patch.object(M, 'mrp_directory'), \
             mock.patch.object(M, 'stage_mrp_candidate', return_value={}), \
             mock.patch.object(M, 'verify_mrp_stage', return_value={}):
            M.mrp_action('stage-mrp-artifact', 'MRP_TEST', 'a'*64)
            M.mrp_action('verify-mrp-stage', 'MRP_TEST', 'a'*64)
        self.assertEqual(events, [(True, False), (False, False)])

    @unittest.skipUnless(os.name == 'posix', 'Linux POSIX ownership/ACL/lock integration required')
    def test_shared_lock_contention(self):
        import fcntl
        self.assertIs(M.fcntl, fcntl)
        # Full helper integration additionally exercises the existing lock safety checks.
        with (self.base / 'lock').open('w') as a, (self.base / 'lock').open('r') as b:
            fcntl.flock(a, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.assertRaises(BlockingIOError): fcntl.flock(b, fcntl.LOCK_SH | fcntl.LOCK_NB)


@unittest.skipUnless(os.name == 'posix', 'Linux helper integration; no Windows POSIX emulation')
class LinuxIntegration(unittest.TestCase):
    def setUp(self):
        if os.geteuid() == 0: self.skipTest('non-root isolated test only')
        self.temp = tempfile.TemporaryDirectory(prefix='opg-media-stage-tests.', dir='/tmp')
        self.base = Path(self.temp.name)
        # Candidate files are deliberately read-only: test fixture cleanup only.
        def cleanup():
            for base, dirs, files in os.walk(str(self.base)):
                os.chmod(base, 0o700)
                for name in files:
                    path = Path(base)/name
                    if not path.is_symlink(): os.chmod(str(path), 0o600)
            self.temp.cleanup()
        self.addCleanup(cleanup)
        self.env = dict(os.environ, OPG_MEDIA_TEST_MODE='1', OPG_MEDIA_TEST_ROOT=str(self.base))
        self.local = self.base/'u01/stage/oracle-patch-guard'
        self.local.mkdir(parents=True)
        (self.base/'u01/stage').chmod(0o755)
        self.local.chmod(0o750)
        (self.local/'.locks').mkdir(mode=0o750)
        lock = self.local/'.locks/media-stage.lock'
        lock.touch(mode=0o640)
        self.runtime = self.base/'installed'
        self.runtime.mkdir(mode=0o755)
        for name in ('opg_media_stage_root.py', 'opg_media_stage_root.sh', 'opg_manifest_contracts.py'):
            shutil.copyfile(str(ROOT/'oem-tasks'/name), str(self.runtime/name))
            (self.runtime/name).chmod(0o755)
        self.helper = self.runtime/'opg_media_stage_root.sh'
        self.private = self.base/'synthetic-test-key.pem'
        subprocess.run(['/usr/bin/openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048',
                        '-out', str(self.private)], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        subprocess.run(['/usr/bin/openssl', 'pkey', '-in', str(self.private), '-pubout', '-out',
                        str(self.base/'public.pem')], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.data = second_mrp()
        archive = self.base/self.data['artifacts']['mrp']['filename']
        with zipfile.ZipFile(str(archive), 'w') as z:
            for patch in self.data['mrp']['subpatch_ids']:
                z.writestr(self.data['mrp']['patch_id']+'/'+patch+'/synthetic.txt', 'NOT ORACLE MEDIA')
        item = self.data['artifacts']['mrp']
        item.update(size=archive.stat().st_size, sha256=hashlib.sha256(archive.read_bytes()).hexdigest())
        raw = json.dumps(self.data, sort_keys=True).encode('utf-8')
        self.identity = hashlib.sha256(raw).hexdigest()
        self.cycle = self.data['patch_cycle']
        self.source = self.base/'central/mrp-candidates'/self.cycle/self.identity
        self.source.mkdir(parents=True)
        shutil.copyfile(str(archive), str(self.source/archive.name))
        (self.source/'artifact_manifest.json').write_bytes(raw)
        subprocess.run(['/usr/bin/openssl', 'dgst', '-sha256', '-sign', str(self.private), '-out',
                        str(self.source/'artifact_manifest.sig'), str(self.source/'artifact_manifest.json')], check=True)
        self.final = self.local/'mrp-staged'/self.cycle/self.identity

    def command(self, action='stage-mrp-artifact', extra=None):
        return subprocess.run([str(self.helper), action, self.cycle, self.identity] + (extra or []),
                              env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              preexec_fn=lambda: os.umask(0o077))

    def stage(self):
        result = self.command()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.startswith(b'MRP_MEDIA_STAGED|'))
        return result

    def test_signed_stage_idempotent_and_inactive(self):
        first = self.stage()
        self.assertEqual(self.stage().stdout, first.stdout)
        self.assertEqual(self.command('verify-mrp-stage').stdout, first.stdout)
        self.assertFalse((self.local/'ready').exists())
        self.assertFalse(list(self.base.rglob('active_stage')))
        self.assertFalse(list(self.base.rglob('current_run.json')))
        for base, dirs, files in os.walk(str(self.final)):
            info = os.stat(base)
            self.assertEqual(stat.S_IMODE(info.st_mode), 0o750)
            self.assertEqual((info.st_uid, info.st_gid), (os.getuid(), os.getgid()))
            for name in files:
                self.assertEqual(stat.S_IMODE(os.stat(os.path.join(base, name)).st_mode), 0o440)

    def test_signature_tamper_retains_no_published_stage(self):
        (self.source/'artifact_manifest.sig').write_bytes(b'INVALID SYNTHETIC SIGNATURE')
        self.assertEqual(self.command().returncode, 20)
        self.assertFalse(self.final.exists())

    def test_zip_tamper_retains_incoming(self):
        path = self.source/self.data['artifacts']['mrp']['filename']
        raw = path.read_bytes()
        path.write_bytes(bytes([raw[0] ^ 1]) + raw[1:])
        self.assertEqual(self.command().returncode, 20)
        self.assertFalse(self.final.exists())
        self.assertTrue(list((self.local/'incoming').iterdir()))

    def test_modified_tree_rejected(self):
        self.stage()
        path = next((self.final/'media').rglob('synthetic.txt'))
        path.chmod(0o640); path.write_bytes(b'TAMPER'); path.chmod(0o440)
        self.assertEqual(self.command('verify-mrp-stage').returncode, 20)

    def test_lock_conflict_blocks_publication(self):
        import fcntl
        with (self.local/'.locks/media-stage.lock').open('r') as lock:
            fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
            self.assertEqual(self.command().returncode, 20)
        self.assertFalse(self.final.exists())

    def test_module_permissions_and_injection(self):
        module = self.runtime/'opg_manifest_contracts.py'
        module.chmod(0o775)
        self.assertNotEqual(self.command().returncode, 0)
        module.chmod(0o755)
        (self.base/'opg_manifest_contracts.py').write_text('raise RuntimeError("IMPOSTOR")')
        self.env['PYTHONPATH'] = str(self.base)
        self.stage()

    def test_extra_arguments_rejected_by_launcher(self):
        self.assertNotEqual(self.command(extra=['ignored']).returncode, 0)
        self.assertFalse(self.final.exists())

if __name__ == '__main__': unittest.main()
