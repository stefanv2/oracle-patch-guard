#!/usr/bin/env python3
"""Pure contract tests. All documents are synthetic; no Oracle commands."""
import copy
import ast
import hashlib
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


def contracts():
    spec = importlib.util.spec_from_file_location(
        'opg_manifest_contracts', str(ROOT / 'oem-tasks/opg_manifest_contracts.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def legacy_artifact():
    patch = {'patch_id': '12345678', 'filename': 'p12345678.zip',
             'size': 10, 'sha256': 'a' * 64}
    ojvm = dict(patch, patch_id='87654321', filename='p87654321.zip')
    opatch = {'version': '12.2.0.1.52', 'filename': 'opatch.zip',
              'size': 20, 'sha256': 'b' * 64}
    return {'schema_version': 1, 'patch_cycle': 'NOV2026',
            'created_at': '2026-11-18T12:00:00Z', 'tree_hash_format': 'OPG_TREE_HASH_V2',
            'artifacts': {'db_ru': patch, 'ojvm': ojvm, 'opatch': opatch}}


def evidence(content):
    return {'content': content, 'sha256': hashlib.sha256(content.encode('utf-8')).hexdigest()}


def bind_metadata(data):
    metadata = {'kind': 'REVIEWED_PATCH_METADATA', 'mrp_patch_id': data['mrp']['patch_id'],
                'mrp_version': data['mrp']['version'], 'baseline': data['baseline'],
                'binary_patch_ids': data['mrp']['subpatch_ids'],
                'sql_patch_ids': data['sql_patch_set']['patch_ids'],
                'review_reference': 'SYNTHETIC-REVIEW', 'reviewed_by': 'test-reviewer'}
    data['patch_metadata'] = evidence(json.dumps(metadata, sort_keys=True))
    data['sql_patch_set']['evidence_sha256'] = data['patch_metadata']['sha256']
    return data


def mrp_artifact():
    return bind_metadata( {'schema_version': 2, 'patch_mode': 'MRP', 'patch_cycle': 'NOV2026',
            'created_at': '2026-11-18T12:00:00Z', 'tree_hash_format': 'OPG_TREE_HASH_V2',
            'baseline': {'db_ru_patch_id': '39915792', 'ojvm_patch_id': '39803650'},
            'mrp': {'patch_id': '40196156', 'version': '19.33.0.0.261117',
                    'subpatch_ids': ['33566299', '40096495', '40127726', '40130806', '40180925']},
            'opatch_min_version': '12.2.0.1.52',
            'artifacts': {'mrp': {'patch_id': '40196156',
                                'filename': 'p40196156_1933000DBRU_Linux-x86-64.zip',
                                'size': 10, 'sha256': 'a' * 64}},
            'sql_patch_set': {'status': 'KNOWN', 'source': 'REVIEWED_METADATA',
                              'evidence_sha256': 'b' * 64, 'patch_ids': []}})


def run_manifest(artifact=None):
    artifact = artifact or mrp_artifact()
    data = {key: copy.deepcopy(artifact[key]) for key in
            ('patch_mode', 'baseline', 'mrp', 'opatch_min_version', 'sql_patch_set', 'patch_metadata')}
    data.update(schema_version=3, run_id='SYNTHETIC-MRP', hostname='db.example.com',
                target_oracle_home='/synthetic/oracle/home', month=artifact['patch_cycle'],
                created_at='2026-11-18T12:00:00Z', created_epoch=1795003200,
                binary_patch_ids=list(artifact['mrp']['subpatch_ids']),
                database_count=1, database_state_file='database_state_before.csv',
                registry_components_file='registry_components_before.psv',
                assessed_opatch_version='12.2.0.1.54', tree_hash_format='OPG_TREE_HASH_V2')
    for field in ('artifact_manifest_sha256', 'artifact_signing_key_sha256',
                  'oratab_sha256', 'recovery_manifest_sha256', 'maintenance_window_manifest_sha256',
                  'approval_public_key_sha256', 'registry_components_before_sha256',
                  'database_state_before_sha256', 'mrp_tree_sha256'):
        data[field] = 'c' * 64
    baseline = sorted(artifact['baseline'].values())
    data['binary_plan'] = {'inventory': evidence(json.dumps({
        'hostname': data['hostname'], 'oracle_home': data['target_oracle_home'],
        'patch_ids': baseline + ['11223344']})),
        'already_present': [], 'to_apply': list(data['binary_patch_ids']),
        'protected_baseline': baseline,
        'expected_inventory_delta': {'added': list(data['binary_patch_ids']), 'removed': []}}
    data['sql_observation'] = None
    return data


def context_manifest():
    artifact = mrp_artifact()
    return {'schema_version': 2, 'patch_mode': 'MRP', 'run_id': 'SYNTHETIC-MRP',
            'short_hostname': 'db', 'fqdn': 'db.example.com', 'oracle_sid': 'DB1',
            'oracle_home': '/synthetic/oracle/home', 'patch_cycle': 'NOV2026',
            'baseline': artifact['baseline'], 'mrp': artifact['mrp'],
            'opatch_min_version': artifact['opatch_min_version'],
            'artifact_manifest_sha256': 'c' * 64, 'config_path': '/synthetic/config.conf',
            'window_id': 'SYNTHETIC-WINDOW', 'created_at': '2026-11-18T12:00:00Z'}


class StrictJSONTests(unittest.TestCase):
    def setUp(self):
        self.c = contracts()

    def test_valid_utf8_object(self):
        self.assertEqual(self.c.loads(b'{"name":"test"}'), {'name': 'test'})

    def test_duplicates_at_every_depth(self):
        for text in ['{"x":1,"x":2}', '{"x":{"a":1,"a":2}}',
                     '{"x":[{"a":1,"a":2}]}']:
            with self.subTest(text=text), self.assertRaises(ValueError):
                self.c.loads(text)

    def test_invalid_json(self):
        for text in [b'\xff', '[]', 'null', 'true', '{"x":NaN}',
                     '{"x":Infinity}', '{"x":-Infinity}', '{"x":1e999}',
                     '{"x":1} trailing']:
            with self.subTest(text=text), self.assertRaises(ValueError):
                self.c.loads(text)

    def test_bounded_document(self):
        with self.assertRaises(ValueError):
            self.c.loads('{"x":"' + 'a' * (1024 * 1024) + '"}')


class LegacyArtifactTests(unittest.TestCase):
    def setUp(self):
        self.c = contracts()
        self.data = legacy_artifact()

    def test_legacy_contract_preserved(self):
        original = copy.deepcopy(self.data)
        self.assertEqual(self.c.validate_artifact(self.data), original)
        self.assertEqual(self.data, original)

    def test_legacy_id_range_preserved(self):
        self.data['artifacts']['db_ru']['patch_id'] = '123456789012'
        self.c.validate_artifact(self.data)

    def test_unknown_missing_and_wrong_typed_fields(self):
        for key, value in [('extra', 1), ('schema_version', True),
                           ('schema_version', '1'), ('schema_version', 99),
                           ('created_at', '2026-02-30T12:00:00Z'),
                           ('tree_hash_format', 'OPG_TREE_HASH_V1')]:
            data = copy.deepcopy(self.data)
            data[key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.c.validate_artifact(data)
        for key in self.data:
            data = copy.deepcopy(self.data)
            del data[key]
            with self.subTest(missing=key), self.assertRaises(ValueError):
                self.c.validate_artifact(data)

    def test_invalid_zip_metadata(self):
        for key, value in [('size', True), ('size', 0), ('size', '10'),
                           ('filename', '../patch.zip'), ('sha256', 'A' * 64),
                           ('patch_id', 12345678), ('unknown', 'value')]:
            data = copy.deepcopy(self.data)
            data['artifacts']['db_ru'][key] = value
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                self.c.validate_artifact(data)


class MRPTests(unittest.TestCase):
    def setUp(self):
        self.c = contracts()

    def test_valid_new_contracts(self):
        for validator, factory in [(self.c.validate_artifact, mrp_artifact),
                                   (self.c.validate_run, run_manifest),
                                   (self.c.validate_context, context_manifest)]:
            original = factory()
            self.assertEqual(validator(copy.deepcopy(original)), original)

    def test_every_required_field_and_unknown_fields(self):
        for validator, factory in [(self.c.validate_artifact, mrp_artifact),
                                   (self.c.validate_run, run_manifest),
                                   (self.c.validate_context, context_manifest)]:
            for key in factory():
                value = factory()
                del value[key]
                with self.subTest(contract=factory.__name__, missing=key), self.assertRaises(ValueError):
                    validator(value)
            value = factory()
            value['force'] = True
            with self.assertRaises(ValueError):
                validator(value)

    def test_id_boundaries_and_duplicates(self):
        for patch_id in ['12345', '12345678901', 12345678, True]:
            value = mrp_artifact()
            value['mrp']['subpatch_ids'][0] = patch_id
            with self.subTest(patch_id=patch_id), self.assertRaises(ValueError):
                self.c.validate_artifact(value)
        for ids in [[], ['123456', '123456'], ['40196156'], ['39915792'], ['39803650']]:
            value = mrp_artifact()
            value['mrp']['subpatch_ids'] = ids
            with self.subTest(ids=ids), self.assertRaises(ValueError):
                self.c.validate_artifact(value)
        for patch_id in ['123456', '1234567890']:
            value = mrp_artifact()
            value['mrp']['subpatch_ids'][0] = patch_id
            bind_metadata(value)
            self.c.validate_artifact(value)

    def test_sql_missing_unknown_and_observed_empty(self):
        for sql in [None, {}, {'status': 'UNKNOWN'},
                    {'status': 'KNOWN', 'source': 'OBSERVED_DATAPATCH', 'patch_ids': []}]:
            value = mrp_artifact()
            value['sql_patch_set'] = sql
            with self.subTest(sql=sql), self.assertRaises(ValueError):
                self.c.validate_artifact(value)
        value = mrp_artifact()
        self.c.validate_artifact(value)
        value['sql_patch_set']['source'] = 'OBSERVED_DATAPATCH'
        with self.assertRaises(ValueError):
            self.c.validate_artifact(value)
        value['sql_patch_set']['source'] = 'REVIEWED_METADATA'
        value['sql_patch_set']['patch_ids'] = ['99887766']
        bind_metadata(value)
        self.c.validate_artifact(value)
        value['sql_patch_set']['patch_ids'] = ['12345678']
        with self.assertRaises(ValueError):
            self.c.validate_artifact(value)

    def test_binary_sql_sets_are_not_interchangeable(self):
        value = run_manifest()
        self.assertNotEqual(value['binary_patch_ids'], value['sql_patch_set']['patch_ids'])
        value['binary_patch_ids'] = []
        with self.assertRaises(ValueError):
            self.c.validate_run(value)

    def test_opatch_minimum_no_upgrade(self):
        value = run_manifest()
        for version in ['12.2.0.1.52', '12.2.0.1.54']:
            value['assessed_opatch_version'] = version
            self.c.validate_run(value)
        value['assessed_opatch_version'] = '12.2.0.1.51'
        with self.assertRaises(ValueError):
            self.c.validate_run(value)

    def test_cross_contract_binding_uses_original_artifact_bytes(self):
        raw = json.dumps(mrp_artifact()).encode('utf-8')
        run, context = run_manifest(), context_manifest()
        digest = hashlib.sha256(raw).hexdigest()
        run['artifact_manifest_sha256'] = context['artifact_manifest_sha256'] = digest
        self.c.validate_binding(raw, run, context)
        # Semantically equal JSON is not byte-identical signed evidence.
        with self.assertRaises(ValueError):
            self.c.validate_binding(raw + b'\n', run, context)
        context['baseline']['ojvm_patch_id'] = '12345678'
        with self.assertRaises(ValueError):
            self.c.validate_binding(raw, run, context)


class ReportTests(unittest.TestCase):
    def setUp(self):
        self.c = contracts()
        self.report = (ROOT / 'project/tests/fixtures/mrp_duplicate_report.txt').read_text()
        self.expected = mrp_artifact()['mrp']['subpatch_ids']

    def parse(self, report=None, code=0, inventory=None):
        return self.c.parse_opatch_report(self.report if report is None else report,
                                         code, self.expected,
                                         self.expected if inventory is None else inventory)

    def test_known_duplicates_are_not_installation_evidence(self):
        result = self.parse()
        self.assertEqual(result['status'], 'DUPLICATES_CONFIRMED')
        self.assertEqual(result['duplicate_patch_ids'], sorted(self.expected))
        self.assertIs(result['installation_proven'], False)

    def test_unknown_warning_and_nonzero_fail_closed(self):
        for report in [self.report + '\nUnexpected warning: skipped checks\n',
                       self.report.replace('33566299', '12345678'), '',
                       self.report.replace('40180925', '33566299')]:
            self.assertEqual(self.parse(report)['status'], 'UNKNOWN')
        self.assertEqual(self.parse(code=1)['status'], 'BLOCKED')

    def test_partial_inventory_is_blocked(self):
        self.assertEqual(self.parse(inventory=self.expected[:2])['status'], 'BLOCKED')

    def test_missing_ambiguous_or_inconsistent_inventory(self):
        for inventory in [None, self.expected + [self.expected[0]], []]:
            result = self.c.parse_opatch_report(self.report, 0, self.expected, inventory)
            self.assertEqual(result['status'], 'UNKNOWN')


class SignerGateTests(unittest.TestCase):
    def load_function(self, path, name, embedded=False):
        source = path.read_text(encoding='utf-8')
        if embedded:
            source = source.split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
        tree = ast.parse(source)
        function = next((node for node in tree.body
                         if isinstance(node, ast.FunctionDef) and node.name == name), None)
        self.assertIsNotNone(function, name + ' must exist')
        namespace = {'json': json, 'ValueError': ValueError, 'InvalidRun': ValueError}
        # Compile only the pure gate, never signer operational code.
        module = ast.Module(body=[function], type_ignores=[])
        exec(compile(module, '<pure signer gate>', 'exec'), namespace)
        return namespace[name]

    def test_pending_gate_keeps_legacy_and_blocks_mrp_or_unknown(self):
        gate = self.load_function(ROOT / 'signer/opg_list_pending.sh',
                                  'require_legacy_run_contract', embedded=True)
        for version in (1, 2):
            gate({'schema_version': version})
        for value in [{}, {'schema_version': 3}, {'schema_version': True},
                      {'schema_version': '2'}, {'schema_version': 99},
                      {'schema_version': 2, 'patch_mode': 'MRP'},
                      {'schema_version': 2, 'mrp': {}},
                      {'schema_version': 1, 'sql_patch_set': {}},
                      {'schema_version': 2, 'binary_patch_ids': []}]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                gate(value)
        for field in ('patch_metadata', 'binary_plan', 'sql_observation'):
            with self.subTest(field=field), self.assertRaises(ValueError):
                gate({'schema_version': 2, field: None})

    def test_prepare_gate_rejects_duplicate_keys_and_new_contract(self):
        gate = self.load_function(ROOT / 'signer/opg_prepare_cycle.py', 'legacy_manifest_json')
        self.assertEqual(gate(json.dumps(legacy_artifact())), legacy_artifact())
        for text in [json.dumps(mrp_artifact()), '{"schema_version":1,"schema_version":1}',
                     json.dumps(legacy_artifact()).replace('"schema_version": 1', '"schema_version": true'),
                     json.dumps(legacy_artifact()).replace('"size": 10', '"size": NaN'),
                     json.dumps(legacy_artifact()).replace('"size": 10', '"size": 1e999')]:
            with self.subTest(text=text), self.assertRaises(ValueError):
                gate(text)


def second_mrp():
    data = mrp_artifact()
    data['patch_cycle'] = 'SYNTH2027'
    data['baseline'] = {'db_ru_patch_id': '51000001', 'ojvm_patch_id': '51000002'}
    data['mrp'] = {'patch_id': '52000000', 'version': '19.34.0.0.270119',
                   'subpatch_ids': ['52000001', '52000002', '52000003']}
    data['artifacts']['mrp'].update(patch_id='52000000', filename='p52000000_synthetic.zip')
    data['sql_patch_set']['patch_ids'] = ['53000001', '53000002']
    return bind_metadata(data)


class ReviewRegressionTests(unittest.TestCase):
    def setUp(self):
        self.c = contracts()

    def test_second_mrp_independent_sql_identifiers(self):
        data = second_mrp()
        self.assertFalse(set(data['mrp']['subpatch_ids']) & set(data['sql_patch_set']['patch_ids']))
        self.c.validate_artifact(data)
        run = run_manifest(data)
        self.c.validate_run(run)
        context = context_manifest()
        for field in ('baseline', 'mrp', 'opatch_min_version', 'patch_cycle'):
            context[field] = copy.deepcopy(data[field])
        raw = json.dumps(data).encode('utf-8')
        digest = hashlib.sha256(raw).hexdigest()
        run['artifact_manifest_sha256'] = context['artifact_manifest_sha256'] = digest
        self.c.validate_binding(raw, run, context)
        changed = copy.deepcopy(data)
        changed['sql_patch_set']['patch_ids'] = ['54000001']
        with self.assertRaises(ValueError):
            self.c.validate_artifact(changed)

    def test_evidence_hash_binds_actual_bytes(self):
        data = mrp_artifact()
        self.c.validate_artifact(data)
        data['patch_metadata']['content'] += ' '
        with self.assertRaises(ValueError):
            self.c.validate_artifact(data)
        data = mrp_artifact()
        data['patch_metadata']['sha256'] = '0' * 64
        with self.assertRaises(ValueError):
            self.c.validate_artifact(data)
        data = mrp_artifact()
        metadata = json.loads(data['patch_metadata']['content'])
        metadata['binary_patch_ids'] = ['66778899']
        data['patch_metadata'] = evidence(json.dumps(metadata))
        data['sql_patch_set']['evidence_sha256'] = data['patch_metadata']['sha256']
        with self.assertRaises(ValueError):
            self.c.validate_artifact(data)

    def test_observation_does_not_classify_generic_mrp(self):
        data = mrp_artifact()
        data['sql_patch_set']['source'] = 'OBSERVED_DATAPATCH'
        with self.assertRaises(ValueError):
            self.c.validate_artifact(data)
        run = run_manifest()
        run['sql_observation'] = {'kind': 'DATAPATCH_OBSERVATION',
            'hostname': run['hostname'], 'oracle_home': run['target_oracle_home'],
            'observed_at': '2026-11-18T11:00:00Z',
            'evidence': evidence('SYNTHETIC: No interim patches need to be applied\n')}
        self.c.validate_run(run)
        tampered = copy.deepcopy(run)
        tampered['sql_observation']['evidence']['content'] += ' changed'
        with self.assertRaises(ValueError):
            self.c.validate_run(tampered)
        run['sql_observation']['oracle_home'] = '/another/home'
        with self.assertRaises(ValueError):
            self.c.validate_run(run)

    def test_none_or_all_present_binary_plan(self):
        run = run_manifest(second_mrp())
        self.c.validate_run(run)
        plan = run['binary_plan']
        inventory = json.loads(plan['inventory']['content'])
        inventory['patch_ids'] += run['binary_patch_ids']
        plan['inventory'] = evidence(json.dumps(inventory))
        plan['already_present'] = list(run['binary_patch_ids'])
        plan['to_apply'] = []
        plan['expected_inventory_delta']['added'] = []
        self.c.validate_run(run)

    def test_partial_presence_and_removals_blocked(self):
        run = run_manifest()
        plan = run['binary_plan']
        inventory = json.loads(plan['inventory']['content'])
        inventory['patch_ids'].append(run['binary_patch_ids'][0])
        plan['inventory'] = evidence(json.dumps(inventory))
        plan['already_present'] = run['binary_patch_ids'][:1]
        plan['to_apply'] = run['binary_patch_ids'][1:]
        plan['expected_inventory_delta']['added'] = plan['to_apply']
        with self.assertRaisesRegex(ValueError, 'partial'):
            self.c.validate_run(run)
        run = run_manifest()
        run['binary_plan']['expected_inventory_delta']['removed'] = ['11223344']
        with self.assertRaisesRegex(ValueError, 'remov'):
            self.c.validate_run(run)

    def test_inventory_hash_baseline_and_plan_tampering(self):
        for field in ('inventory', 'already_present', 'to_apply', 'protected_baseline',
                      'expected_inventory_delta'):
            run = run_manifest()
            if field == 'inventory':
                run['binary_plan'][field]['content'] += ' '
            elif field == 'expected_inventory_delta':
                run['binary_plan'][field]['added'] = []
            else:
                run['binary_plan'][field] = ['66778899']
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.c.validate_run(run)
        run = run_manifest()
        inventory = json.loads(run['binary_plan']['inventory']['content'])
        inventory['patch_ids'].remove(run['baseline']['ojvm_patch_id'])
        run['binary_plan']['inventory'] = evidence(json.dumps(inventory))
        with self.assertRaises(ValueError):
            self.c.validate_run(run)

    def test_second_mrp_report_is_synthetic_and_reusable(self):
        # Synthetic variant of the anonymized practice fixture: three different
        # binary IDs; independent SQL IDs must never enter the binary report set.
        report = (ROOT / 'project/tests/fixtures/mrp_duplicate_report.txt').read_text()
        first = mrp_artifact()['mrp']['subpatch_ids']
        second = second_mrp()
        expected = second['mrp']['subpatch_ids']
        report = report.replace(' '.join(first), ' '.join(expected))
        report = report.replace('12.2.0.1.54', '12.2.0.1.55').replace('2026', '2027')
        report = report.replace('/synthetic/oracle/home', '/synthetic/second/home')
        report = report.replace('opatch-synthetic.log', 'other-report.log')
        inventory = expected + list(second['baseline'].values())
        result = self.c.parse_opatch_report(report, 0, expected, inventory)
        self.assertEqual(result['status'], 'DUPLICATES_CONFIRMED')
        self.assertFalse(result['installation_proven'])
        ambiguous = report.replace(expected[0], second['sql_patch_set']['patch_ids'][0])
        self.assertEqual(self.c.parse_opatch_report(ambiguous, 0, expected, inventory)['status'], 'UNKNOWN')

    def test_full_report_header_without_shell_exitcode(self):
        report = (ROOT / 'project/tests/fixtures/mrp_duplicate_report.txt').read_text()
        report = report[report.index('Verifying environment'):].replace('EXITCODE=0', '')
        header = ('Oracle Interim Patch Installer version 12.2.0.1.54\n'
                  'Copyright (c) 2026, Oracle Corporation.  All rights reserved.\n\n'
                  'Oracle Home       : /synthetic/oracle/home\n'
                  'Central Inventory : /synthetic/oraInventory\n'
                  '   from           : /synthetic/oracle/home/oraInst.loc\n'
                  'OPatch version    : 12.2.0.1.54\n'
                  'OUI version       : 12.2.0.7.0\n'
                  'Log file location : /synthetic/oracle/home/cfgtoollogs/opatch/opatch-synthetic.log\n\n')
        expected = mrp_artifact()['mrp']['subpatch_ids']
        for text in (report, header + report):
            result = self.c.parse_opatch_report(text, 0, expected, expected)
            self.assertEqual(result['status'], 'DUPLICATES_CONFIRMED')
            self.assertFalse(result['installation_proven'])
            self.assertEqual(self.c.parse_opatch_report(text, 1, expected, expected)['status'], 'BLOCKED')
        for text in (header + 'WARNING: unknown\n' + report,
                     header + header + report,
                     header.replace('OPatch version    : 12.2.0.1.54', 'OPatch version    : 12.2.0.1.52') + report):
            self.assertEqual(self.c.parse_opatch_report(text, 0, expected, expected)['status'], 'UNKNOWN')


class SchemaTests(unittest.TestCase):
    contracts = [('artifact_manifest_v2.schema.json', mrp_artifact),
                 ('run_manifest_v3.schema.json', run_manifest),
                 ('oem_context_v2.schema.json', context_manifest)]

    def test_schema_required_fields_match_contract_examples(self):
        for filename, factory in self.contracts:
            schema = json.loads((ROOT / filename).read_text())
            self.assertEqual(set(schema['required']), set(factory()), filename)
            self.assertEqual(set(schema['properties']), set(factory()), filename)
            self.assertIs(schema['additionalProperties'], False)

    def test_json_schema_validation_when_available(self):
        try:
            import jsonschema
        except ImportError:
            self.skipTest('optional JSON Schema cross-check: jsonschema unavailable')
        for filename, factory in self.contracts:
            schema = json.loads((ROOT / filename).read_text())
            jsonschema.Draft202012Validator.check_schema(schema)
            validator = jsonschema.Draft202012Validator(schema, format_checker=jsonschema.FormatChecker())
            validator.validate(factory())
            for key in factory():
                value = factory()
                del value[key]
                self.assertTrue(list(validator.iter_errors(value)), (filename, key))


if __name__ == '__main__':
    unittest.main()
