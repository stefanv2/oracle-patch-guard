#!/usr/bin/env python3
"""Offline builder tests with synthetic payloads and disposable test keys."""
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

from run_mrp_contract_tests import mrp_artifact, second_mrp

ROOT = Path(__file__).resolve().parents[2]
BUILDER = ROOT / 'oem-tasks/opg_build_artifact_manifest.py'
MODULE = ROOT / 'oem-tasks/opg_manifest_contracts.py'


class BuilderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='opg-mrp-synthetic-')
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.install = self.base / 'installed'
        self.install.mkdir(mode=0o700)
        self.builder = self.install / BUILDER.name
        shutil.copyfile(str(BUILDER), str(self.builder))
        if MODULE.exists():
            shutil.copyfile(str(MODULE), str(self.install / MODULE.name))
        self.data = mrp_artifact()
        self.zip = self.base / self.data['artifacts']['mrp']['filename']
        with zipfile.ZipFile(str(self.zip), 'w') as archive:
            for patch in self.data['mrp']['subpatch_ids']:
                archive.writestr(self.data['mrp']['patch_id'] + '/' + patch + '/synthetic.txt',
                                 'SYNTHETIC TEST PAYLOAD, NOT ORACLE MEDIA')
        item = self.data['artifacts']['mrp']
        item['size'] = self.zip.stat().st_size
        item['sha256'] = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        self.contract = self.base / 'contract.json'
        self.save()

    def save(self):
        self.contract.write_text(json.dumps(self.data), encoding='utf-8')

    def command(self, extra=None, validate=True):
        argv = [sys.executable, '-B', '-I', str(self.builder), '--cycle', self.data['patch_cycle'],
                '--mrp-contract', str(self.contract), '--mrp-zip', str(self.zip)]
        if validate:
            argv.append('--validate-only')
        return subprocess.run(argv + (extra or []), cwd=str(self.base),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def test_standalone_isolated_validation(self):
        # CWD/PYTHONPATH impostors must not be imported, even under -I.
        (self.base / MODULE.name).write_text('raise RuntimeError("IMPOSTOR")')
        result = self.command()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(b'operational=false', result.stdout)
        self.assertFalse((self.base / 'artifact_manifest.json').exists())

    def test_second_synthetic_mrp_and_evidence_tamper(self):
        self.data = second_mrp()
        self.zip = self.base / self.data['artifacts']['mrp']['filename']
        with zipfile.ZipFile(str(self.zip), 'w') as archive:
            for patch in self.data['mrp']['subpatch_ids']:
                archive.writestr(self.data['mrp']['patch_id'] + '/' + patch + '/synthetic.txt',
                                 'SECOND SYNTHETIC MRP - NOT ORACLE MEDIA')
        item = self.data['artifacts']['mrp']
        item['size'] = self.zip.stat().st_size
        item['sha256'] = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        self.save()
        result = self.command()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.data['patch_metadata']['content'] += ' '
        self.save()
        result = self.command()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b'evidence byte hash mismatch', result.stderr)

    def test_shared_zip_validator_rejects_unpopulated_subpatch(self):
        # Directory names alone are not usable staged patch media.
        with zipfile.ZipFile(str(self.zip), 'w') as archive:
            for patch in self.data['mrp']['subpatch_ids']:
                archive.writestr(self.data['mrp']['patch_id'] + '/' + patch + '/', b'')
        item = self.data['artifacts']['mrp']
        item['size'] = self.zip.stat().st_size
        item['sha256'] = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        self.save()
        self.assertNotEqual(self.command().returncode, 0)

    def test_missing_companion_fails_without_fallback(self):
        self.assertEqual(self.command().returncode, 0)
        (self.install / MODULE.name).unlink()
        shutil.copyfile(str(MODULE), str(self.base / MODULE.name))
        self.assertNotEqual(self.command().returncode, 0)

    @unittest.skipUnless(os.name == 'posix', 'POSIX ownership/modes require Linux')
    def test_writable_companion_or_directory_rejected(self):
        module = self.install / MODULE.name
        module.chmod(0o666)
        self.assertNotEqual(self.command().returncode, 0)
        module.chmod(0o644)
        self.install.chmod(0o777)
        self.assertNotEqual(self.command().returncode, 0)
        self.install.chmod(0o700)

    @unittest.skipUnless(os.name == 'posix', 'POSIX symlink fixture requires Linux')
    def test_symlink_companion_rejected(self):
        module = self.install / MODULE.name
        module.unlink()
        module.symlink_to(MODULE)
        self.assertNotEqual(self.command().returncode, 0)

    def test_media_hash_size_and_identity_bound(self):
        self.assertEqual(self.command().returncode, 0)
        for key, value in [('sha256', '0' * 64), ('size', 1), ('filename', 'other.zip')]:
            saved = copy.deepcopy(self.data)
            self.data['artifacts']['mrp'][key] = value
            self.save()
            self.assertNotEqual(self.command().returncode, 0, key)
            self.data = saved
        self.save()
        self.assertNotEqual(self.command(['--db-patch-id', '12345678']).returncode, 0)

    def test_invalid_contract_no_output(self):
        self.assertEqual(self.command().returncode, 0)
        del self.data['sql_patch_set']
        self.save()
        out = self.base / 'output'
        result = self.command(['--output-dir', str(out)])
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(out.exists())

    def test_legacy_cli_and_output_without_companion(self):
        # This is a serialization/CLI test, not a cryptographic signature test.
        # The Linux integration test above/below uses actual disposable RSA keys.
        spec = importlib.util.spec_from_file_location('builder', str(self.builder))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        (self.install / MODULE.name).unlink()
        key = self.base / 'synthetic-key-placeholder'
        key.write_text('SYNTHETIC MOCK ONLY - NOT A KEY')
        output = self.base / 'legacy'
        args = [str(self.builder), '--cycle', 'NOV2026', '--db-patch-id', '123456789012',
                '--db-zip', str(self.zip), '--ojvm-patch-id', '87654321',
                '--ojvm-zip', str(self.zip), '--opatch-version', '12.2.0.1.52',
                '--opatch-zip', str(self.zip), '--private-key', str(key), '--output-dir', str(output)]
        def sign(argv, **kwargs):
            Path(argv[argv.index('-out') + 1]).write_bytes(b'SYNTHETIC MOCK SIGNATURE')
            return subprocess.CompletedProcess(argv, 0)
        with mock.patch.object(module.sys, 'argv', args), mock.patch.object(module.subprocess, 'run', sign), \
                mock.patch('builtins.print') as printed:
            module.main()
        self.assertTrue(printed.call_args[0][0].startswith('ARTIFACT_MANIFEST|path='))
        data = json.loads((output / 'artifact_manifest.json').read_text())
        self.assertEqual(set(data), {'schema_version', 'patch_cycle', 'created_at',
                                     'tree_hash_format', 'artifacts'})
        self.assertEqual(data['schema_version'], 1)
        self.assertEqual(set(data['artifacts']), {'db_ru', 'ojvm', 'opatch'})
        self.assertEqual(data['artifacts']['db_ru']['patch_id'], '123456789012')

    def test_failed_mrp_signing_preserves_partial_evidence(self):
        spec = importlib.util.spec_from_file_location('builder', str(self.builder))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        key = self.base / 'synthetic-key-placeholder'
        key.write_text('SYNTHETIC MOCK ONLY - NOT A KEY')
        output = self.base / 'failed-signing'
        args = [str(self.builder), '--cycle', 'NOV2026', '--mrp-contract', str(self.contract),
                '--mrp-zip', str(self.zip), '--private-key', str(key), '--output-dir', str(output)]
        def fail_sign(argv, **kwargs):
            Path(argv[argv.index('-out') + 1]).write_bytes(b'SYNTHETIC PARTIAL SIGNATURE')
            return subprocess.CompletedProcess(argv, 1)
        with mock.patch.object(module.sys, 'argv', args), \
                mock.patch.object(module.subprocess, 'run', fail_sign), self.assertRaises(SystemExit):
            module.main()
        self.assertTrue((output / 'artifact_manifest.json').is_file())
        self.assertEqual((output / 'artifact_manifest.sig').read_bytes(), b'SYNTHETIC PARTIAL SIGNATURE')

    @unittest.skipUnless(os.name == 'posix', 'POSIX symlink fixture requires Linux')
    def test_mrp_output_symlinks_refused_before_signing(self):
        key = self.base / 'synthetic-key-placeholder'
        key.write_text('SYNTHETIC MOCK ONLY - NOT A KEY')
        real = self.base / 'real-output'
        real.mkdir()
        link = self.base / 'linked-output'
        link.symlink_to(real, target_is_directory=True)
        for output in (link, real):
            if output == real:
                (real / 'artifact_manifest.sig').symlink_to(self.base / 'missing-target')
            result = self.command(['--private-key', str(key), '--output-dir', str(output)], validate=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((real / 'artifact_manifest.json').exists())
            self.assertFalse((self.base / 'missing-target').exists())

    def test_unsafe_or_wrong_bundle_zip_rejected_even_with_matching_hash(self):
        valid = self.command()
        self.assertEqual(valid.returncode, 0, valid.stderr)
        for name in ['../escape', '40196156/99999999/file', '/absolute/file']:
            with zipfile.ZipFile(str(self.zip), 'w') as archive:
                archive.writestr(name, 'synthetic')
            self.data['artifacts']['mrp']['size'] = self.zip.stat().st_size
            self.data['artifacts']['mrp']['sha256'] = hashlib.sha256(self.zip.read_bytes()).hexdigest()
            self.save()
            result = self.command()
            self.assertNotEqual(result.returncode, 0, (name, result.stdout, result.stderr))

    @unittest.skipUnless(os.name == 'posix' and Path('/usr/bin/openssl').is_file(),
                         'real signatures require Linux /usr/bin/openssl')
    def test_sign_verify_tamper_and_no_overwrite(self):
        key, public = self.base / 'synthetic-private.pem', self.base / 'synthetic-public.pem'
        for args in [['genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:2048', '-out', str(key)],
                     ['pkey', '-in', str(key), '-pubout', '-out', str(public)]]:
            subprocess.run(['/usr/bin/openssl'] + args, check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        key.chmod(0o600)
        out = self.base / 'output'
        args = ['--private-key', str(key), '--output-dir', str(out)]
        result = self.command(args, validate=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest, sig = out / 'artifact_manifest.json', out / 'artifact_manifest.sig'
        verify = ['/usr/bin/openssl', 'dgst', '-sha256', '-verify', str(public),
                  '-signature', str(sig), str(manifest)]
        self.assertEqual(subprocess.run(verify, stdout=subprocess.PIPE).returncode, 0)
        before = manifest.read_bytes()
        self.assertNotEqual(self.command(args, validate=False).returncode, 0)
        self.assertEqual(manifest.read_bytes(), before)
        manifest.chmod(0o600)
        value = json.loads(before.decode('utf-8'))
        value['sql_patch_set']['evidence_sha256'] = '0' * 64
        manifest.write_text(json.dumps(value))
        self.assertNotEqual(subprocess.run(verify, stdout=subprocess.PIPE,
                                          stderr=subprocess.PIPE).returncode, 0)


if __name__ == '__main__':
    unittest.main()
