"""Offline MRP contracts only. No command execution, activation or state writes.

Schema validity is not approval, inventory evidence or permission to patch.
Python 3.6.8; standard library only.
"""
import datetime
import hashlib
import json
import math
import re

MAX_BYTES = 1024 * 1024
PATCH = r'[0-9]{6,10}'
CYCLE = r'[A-Z][A-Z0-9_-]{2,31}'
HASH = r'[0-9a-f]{64}'
VERSION = r'[0-9]+(?:\.[0-9]+){3,5}'
ZIP = r'[A-Za-z0-9][A-Za-z0-9._-]{0,254}\.zip'
RUN = r'[A-Za-z0-9][A-Za-z0-9._-]{0,79}'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, 'duplicate JSON key: ' + key)
        result[key] = value
    return result


def reject_constant(value):
    raise ValueError('non-finite JSON number: ' + value)


def finite_float(value):
    number = float(value)
    require(math.isfinite(number), 'non-finite JSON number')
    return number


def loads(raw):
    require(isinstance(raw, (str, bytes)), 'JSON input must be text or bytes')
    try:
        encoded = raw.encode('utf-8') if isinstance(raw, str) else raw
        require(len(encoded) <= MAX_BYTES, 'JSON document too large')
        result = json.loads(encoded.decode('utf-8'), object_pairs_hook=strict_object,
                            parse_constant=reject_constant, parse_float=finite_float)
    except (UnicodeError, RecursionError) as exc:
        raise ValueError('invalid JSON encoding or nesting') from exc
    require(isinstance(result, dict), 'JSON root must be an object')
    return result


def fields(value, names):
    require(isinstance(value, dict) and set(value) == set(names.split()),
            'unknown or missing contract fields')


def string(value, pattern):
    require(isinstance(value, str) and re.fullmatch(pattern, value) is not None,
            'invalid string field')


def timestamp(value):
    string(value, r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z')
    return datetime.datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ').replace(
        tzinfo=datetime.timezone.utc)


def number(value, minimum=1):
    require(type(value) is int and value >= minimum, 'invalid integer field')


def patch_ids(value, nonempty=True):
    require(isinstance(value, list) and (bool(value) or not nonempty), 'invalid patch set')
    for item in value:
        string(item, PATCH)
    require(len(value) == len(set(value)), 'duplicate patch IDs')
    return set(value)


def zip_item(item, id_pattern=PATCH):
    fields(item, 'patch_id filename size sha256')
    string(item['patch_id'], id_pattern)
    string(item['filename'], ZIP)
    number(item['size'])
    string(item['sha256'], HASH)


def mrp_metadata(data):
    require(data['patch_mode'] == 'MRP', 'explicit MRP mode required')
    baseline, mrp = data['baseline'], data['mrp']
    fields(baseline, 'db_ru_patch_id ojvm_patch_id')
    for value in baseline.values():
        string(value, PATCH)
    require(len(set(baseline.values())) == 2, 'baseline IDs must differ')
    fields(mrp, 'patch_id version subpatch_ids')
    string(mrp['patch_id'], PATCH)
    string(mrp['version'], r'19\.[0-9]+\.0\.0\.[0-9]{6}')
    ids = patch_ids(mrp['subpatch_ids'])
    require(mrp['patch_id'] not in baseline.values(), 'MRP bundle is a baseline patch')
    require(not ids.intersection(set(baseline.values()) | {mrp['patch_id']}),
            'bundle/baseline IDs cannot be subpatches')
    string(data['opatch_min_version'], VERSION)
    return ids


def evidence_bytes(value):
    fields(value, 'content sha256')
    string(value['sha256'], HASH)
    require(isinstance(value['content'], str), 'evidence content must be UTF-8 text')
    raw = value['content'].encode('utf-8')
    require(0 < len(raw) <= MAX_BYTES, 'invalid evidence size')
    require(hashlib.sha256(raw).hexdigest() == value['sha256'], 'evidence byte hash mismatch')
    return raw


def sql_set(data):
    value = data['sql_patch_set']
    fields(value, 'status source evidence_sha256 patch_ids')
    require(value['status'] == 'KNOWN', 'SQL evidence missing or unknown')
    require(value['source'] == 'REVIEWED_METADATA',
            'environment observation cannot classify generic SQL patches')
    string(value['evidence_sha256'], HASH)
    ids = patch_ids(value['patch_ids'], nonempty=False)
    metadata = loads(evidence_bytes(data['patch_metadata']))
    fields(metadata, 'kind mrp_patch_id mrp_version baseline binary_patch_ids '
           'sql_patch_ids review_reference reviewed_by')
    require(metadata['kind'] == 'REVIEWED_PATCH_METADATA', 'reviewed patch metadata required')
    for key in ('review_reference', 'reviewed_by'):
        string(metadata[key], r'[A-Za-z0-9][A-Za-z0-9._:/@ -]{0,255}')
    require(metadata['mrp_patch_id'] == data['mrp']['patch_id'] and
            metadata['mrp_version'] == data['mrp']['version'] and
            metadata['baseline'] == data['baseline'], 'reviewed metadata identity mismatch')
    require(patch_ids(metadata['binary_patch_ids']) == set(data['mrp']['subpatch_ids']),
            'reviewed binary metadata mismatch')
    # SQL identities are independent, not necessarily binary subpatch IDs.
    require(patch_ids(metadata['sql_patch_ids'], nonempty=False) == ids,
            'reviewed SQL metadata mismatch')
    require(value['evidence_sha256'] == data['patch_metadata']['sha256'],
            'SQL classification evidence hash mismatch')


def binary_plan(data):
    plan = data['binary_plan']
    fields(plan, 'inventory already_present to_apply protected_baseline expected_inventory_delta')
    inventory = loads(evidence_bytes(plan['inventory']))
    fields(inventory, 'hostname oracle_home patch_ids')
    require(inventory['hostname'] == data['hostname'] and
            inventory['oracle_home'] == data['target_oracle_home'], 'inventory target mismatch')
    observed = patch_ids(inventory['patch_ids'])
    protected = patch_ids(plan['protected_baseline'])
    require(protected == set(data['baseline'].values()) and protected <= observed,
            'protected baseline absent or mismatched')
    expected = set(data['binary_patch_ids'])
    present = observed & expected
    require(not present or present == expected, 'BLOCKED: partial subpatch presence')
    require(patch_ids(plan['already_present'], nonempty=False) == present,
            'already-present set mismatch')
    pending = expected - observed
    require(patch_ids(plan['to_apply'], nonempty=False) == pending, 'to-apply set mismatch')
    delta = plan['expected_inventory_delta']
    fields(delta, 'added removed')
    require(not patch_ids(delta['removed'], nonempty=False), 'BLOCKED: inventory removal unsupported')
    require(patch_ids(delta['added'], nonempty=False) == pending, 'expected inventory delta mismatch')


def sql_observation(data):
    value = data['sql_observation']
    if value is None:
        return
    fields(value, 'kind hostname oracle_home observed_at evidence')
    require(value['kind'] == 'DATAPATCH_OBSERVATION', 'invalid SQL observation kind')
    require(value['hostname'] == data['hostname'] and
            value['oracle_home'] == data['target_oracle_home'], 'SQL observation target mismatch')
    timestamp(value['observed_at'])
    evidence_bytes(value['evidence'])
    # Deliberately no inference of generic SQL classification from these bytes.


def validate_artifact(data):
    require(isinstance(data, dict), 'artifact must be an object')
    version = data.get('schema_version')
    require(type(version) is int and version in (1, 2), 'unsupported artifact version')
    common = 'schema_version patch_cycle created_at tree_hash_format artifacts'
    fields(data, common if version == 1 else common +
           ' patch_mode baseline mrp opatch_min_version sql_patch_set patch_metadata')
    timestamp(data['created_at'])
    require(data['tree_hash_format'] == 'OPG_TREE_HASH_V2', 'unsupported tree hash format')
    if version == 1:
        # Preserve the legacy signer/builder domain, including 12-digit IDs.
        string(data['patch_cycle'], r'[A-Z0-9][A-Z0-9_-]{0,63}')
        artifacts = data['artifacts']
        fields(artifacts, 'db_ru ojvm opatch')
        for role in ('db_ru', 'ojvm'):
            zip_item(artifacts[role], r'[0-9]{6,12}')
        opatch = artifacts['opatch']
        fields(opatch, 'version filename size sha256')
        string(opatch['version'], VERSION)
        string(opatch['filename'], ZIP)
        number(opatch['size'])
        string(opatch['sha256'], HASH)
    else:
        string(data['patch_cycle'], CYCLE)
        ids = mrp_metadata(data)
        fields(data['artifacts'], 'mrp')
        zip_item(data['artifacts']['mrp'])
        require(data['artifacts']['mrp']['patch_id'] == data['mrp']['patch_id'],
                'MRP artifact identity mismatch')
        sql_set(data)
    return data


RUN_HASHES = ('artifact_manifest_sha256 artifact_signing_key_sha256 oratab_sha256 '
              'recovery_manifest_sha256 maintenance_window_manifest_sha256 '
              'approval_public_key_sha256 registry_components_before_sha256 '
              'database_state_before_sha256 mrp_tree_sha256')
RUN_FIELDS = ('schema_version patch_mode baseline mrp opatch_min_version sql_patch_set '
              'run_id hostname target_oracle_home month created_at created_epoch binary_patch_ids '
              'database_count database_state_file registry_components_file '
              'assessed_opatch_version tree_hash_format patch_metadata binary_plan sql_observation ' + RUN_HASHES)
CONTEXT_FIELDS = ('schema_version patch_mode run_id short_hostname fqdn oracle_sid oracle_home '
                  'patch_cycle baseline mrp opatch_min_version artifact_manifest_sha256 '
                  'config_path window_id created_at')


def absolute_path(value):
    string(value, r'/[A-Za-z0-9_./-]+')
    require('..' not in value.split('/'), 'parent traversal in path')


def validate_run(data):
    # Legacy run parsing is deliberately left to the unchanged runtime.
    fields(data, RUN_FIELDS)
    require(type(data['schema_version']) is int and data['schema_version'] == 3,
            'unsupported run contract version')
    ids = mrp_metadata(data)
    require(patch_ids(data['binary_patch_ids']) == ids, 'binary set differs from MRP subpatches')
    sql_set(data)
    binary_plan(data)
    sql_observation(data)
    string(data['run_id'], RUN)
    string(data['hostname'], r'[A-Za-z0-9][A-Za-z0-9.-]{0,252}')
    absolute_path(data['target_oracle_home'])
    string(data['month'], CYCLE)
    instant = timestamp(data['created_at'])
    number(data['created_epoch'], 0)
    require(int(instant.timestamp()) == data['created_epoch'], 'created timestamp mismatch')
    number(data['database_count'])
    require(data['database_state_file'] == 'database_state_before.csv', 'invalid baseline file')
    require(data['registry_components_file'] == 'registry_components_before.psv', 'invalid registry file')
    require(data['tree_hash_format'] == 'OPG_TREE_HASH_V2', 'unsupported tree hash format')
    for key in RUN_HASHES.split():
        string(data[key], HASH)
    string(data['assessed_opatch_version'], VERSION)
    actual = tuple(int(part) for part in data['assessed_opatch_version'].split('.'))
    minimum = tuple(int(part) for part in data['opatch_min_version'].split('.'))
    width = max(len(actual), len(minimum))
    require(actual + (0,) * (width - len(actual)) >= minimum + (0,) * (width - len(minimum)),
            'OPatch below minimum; automatic upgrade unsupported')
    return data


def validate_context(data):
    fields(data, CONTEXT_FIELDS)
    require(type(data['schema_version']) is int and data['schema_version'] == 2,
            'unsupported context contract version')
    mrp_metadata(data)
    for key in ('run_id', 'window_id'):
        string(data[key], RUN)
    string(data['short_hostname'], r'[A-Za-z0-9][A-Za-z0-9.-]{0,62}')
    string(data['fqdn'], r'[A-Za-z0-9][A-Za-z0-9.-]{0,252}')
    string(data['oracle_sid'], r'[A-Za-z0-9_#$]+')
    for key in ('oracle_home', 'config_path'):
        absolute_path(data[key])
    string(data['patch_cycle'], CYCLE)
    string(data['artifact_manifest_sha256'], HASH)
    timestamp(data['created_at'])
    return data


def validate_binding(artifact_bytes, run, context):
    """Validate identity bindings without rewriting signed bytes or granting approval."""
    require(isinstance(artifact_bytes, bytes), 'original artifact bytes required')
    artifact = validate_artifact(loads(artifact_bytes))
    require(artifact['schema_version'] == 2, 'MRP artifact v2 required')
    validate_run(run)
    validate_context(context)
    digest = hashlib.sha256(artifact_bytes).hexdigest()
    require(run['artifact_manifest_sha256'] == context['artifact_manifest_sha256'] == digest,
            'artifact byte hash mismatch')
    for key in ('patch_mode', 'baseline', 'mrp', 'opatch_min_version'):
        require(artifact[key] == run[key] == context[key], 'contract identity mismatch: ' + key)
    require(artifact['sql_patch_set'] == run['sql_patch_set'] and
            artifact['patch_metadata'] == run['patch_metadata'], 'SQL evidence mismatch')
    require(artifact['patch_cycle'] == run['month'] == context['patch_cycle'], 'cycle mismatch')
    require(run['run_id'] == context['run_id'], 'run identity mismatch')
    require(run['target_oracle_home'] == context['oracle_home'], 'Oracle Home mismatch')
    require(run['hostname'] in (context['short_hostname'], context['fqdn']), 'hostname mismatch')
    return True


def parse_opatch_report(report, exit_code, expected_subpatch_ids, inventory_patch_ids):
    """Recognize only the evidenced all-duplicates report, never installation.

    Inventory IDs must come from a separately trusted complete inventory parse.
    None represents absent/ambiguous evidence. Partial presence is unsupported.
    Unrecognized report formats remain UNKNOWN (including zero-exit warnings).
    """
    result = {'status': 'UNKNOWN', 'duplicate_patch_ids': [], 'installation_proven': False}
    if type(exit_code) is not int:
        return result
    if exit_code != 0:
        result['status'] = 'BLOCKED'
        return result
    try:
        expected = patch_ids(expected_subpatch_ids)
        inventory = patch_ids(inventory_patch_ids, nonempty=False)
        present = expected.intersection(inventory)
        if present and present != expected:
            result['status'] = 'BLOCKED'
            return result
        require(present == expected, 'duplicate report inconsistent with inventory')
        require(isinstance(report, str) and len(report.encode('utf-8')) <= MAX_BYTES,
                'invalid report')
        lines = [line.strip() for line in report.splitlines() if line.strip()]
        # Shell exit markers are optional legacy input, never the exit authority.
        if lines and lines[-1].startswith('EXITCODE='):
            require(lines.pop() == 'EXITCODE=' + str(exit_code), 'inconsistent shell exit marker')
        header_home = None
        header_log = None
        if lines and lines[0].startswith('Oracle Interim Patch Installer version '):
            require(len(lines) >= 16, 'incomplete OPatch header')
            installer = lines[0][len('Oracle Interim Patch Installer version '):]
            string(installer, VERSION)
            string(lines[1], r'Copyright \(c\) [0-9]{4}(?:, [0-9]{4})?, Oracle Corporation\.  All rights reserved\.')
            patterns = [r'Oracle Home\s*:\s*(/[^\x00-\x20]+)',
                        r'Central Inventory\s*:\s*(/[^\x00-\x20]+)',
                        r'from\s*:\s*(/[^\x00-\x20]+)',
                        r'OPatch version\s*:\s*(' + VERSION + ')',
                        r'OUI version\s*:\s*(' + VERSION + ')',
                        r'Log file location\s*:\s*(/[^\x00-\x20]+)']
            values = []
            for line, pattern in zip(lines[2:8], patterns):
                match = re.fullmatch(pattern, line)
                require(match is not None, 'unknown OPatch header content')
                values.append(match.group(1))
            require(values[3] == installer, 'inconsistent OPatch versions')
            header_home, header_log = values[0], values[5]
            require(values[2] == header_home + '/oraInst.loc', 'inconsistent inventory locator')
            lines = lines[8:]
        require(len(lines) == 8, 'unknown report content')
        require(lines[0] == 'Verifying environment and performing prerequisite checks...' and
                lines[1] == 'The following patch(es) are duplicate patches with patches installed in the Oracle Home.' and
                lines[3] == 'You have already installed same patch(es) with same UPI(s) or same version(s).' and
                lines[4] == 'These patch(es) will be skipped.' and
                lines[5] == 'OPatch Session completed with warnings.' and
                lines[7] == 'OPatch completed with warnings.',
                'unknown report warning')
        string(lines[6], r'Log file location: /[^\x00-\x20]+')
        if header_log is not None:
            require(lines[6][len('Log file location: '):] == header_log, 'inconsistent log location')
        string(lines[2], r'\[\s*[0-9]+(?:\s+[0-9]+)*\s*\]')
        duplicates = patch_ids(lines[2][1:-1].split())
        require(duplicates == expected, 'duplicate set mismatch')
        result.update(status='DUPLICATES_CONFIRMED', duplicate_patch_ids=sorted(duplicates))
    except (ValueError, TypeError, UnicodeError):
        pass
    return result


def validate_mrp_zip(path, data):
    """Return every canonical ZIP entry and its verified bytes digest.

    No extraction or commands. The caller must bind the ZIP bytes to the signed
    artifact. Identical grammar is used by the offline builder and staging.
    """
    import stat
    import zipfile
    bundle = data['mrp']['patch_id']
    expected = set(data['mrp']['subpatch_ids'])
    entries, found, populated = {}, set(), set()
    with zipfile.ZipFile(str(path)) as archive:
        for item in archive.infolist():
            name = item.filename
            parts = name.rstrip('/').split('/')
            mode = item.external_attr >> 16
            kind = stat.S_IFMT(mode)
            directory = name.endswith('/')
            require(name and not name.startswith('/') and '\\' not in name and
                    ':' not in name and not any(ord(c) < 32 or ord(c) == 127 for c in name) and
                    all(p not in ('', '.', '..') for p in parts) and
                    parts[0] == bundle and not item.flag_bits & 1 and
                    kind in (0, stat.S_IFREG, stat.S_IFDIR), 'unsafe or unexpected MRP ZIP entry')
            require(not name.endswith('//') and
                    (kind != stat.S_IFDIR or directory) and
                    (kind != stat.S_IFREG or not directory), 'inconsistent ZIP entry type')
            canonical = '/'.join(parts)
            require(canonical not in entries, 'duplicate ZIP entry')
            if len(parts) == 1:
                require(directory, 'bundle must be directory')
            elif re.fullmatch(r'[0-9]+', parts[1]):
                require(parts[1] in expected, 'unexpected MRP subpatch')
                found.add(parts[1])
                require(len(parts) > 2 or directory, 'subpatch must be directory')
                if len(parts) > 2 and not directory: populated.add(parts[1])
            # Non-numeric companion entries inside the bundle are retained and
            # hashed, but never used as patch metadata or SQL classification.
            h = hashlib.sha256()
            size = 0
            if not directory:
                with archive.open(item) as stream:
                    for block in iter(lambda: stream.read(1024 * 1024), b''):
                        h.update(block)
                        size += len(block)
                require(size == item.file_size, 'ZIP entry size mismatch')
            else:
                require(item.file_size == 0, 'directory ZIP entry has payload')
            entries[canonical] = {'directory': directory, 'size': size,
                                  'sha256': h.hexdigest(), 'executable': bool(mode & 0o111)}
        for name in entries:
            parts = name.split('/')
            for end in range(1, len(parts)):
                parent = '/'.join(parts[:end])
                require(parent not in entries or entries[parent]['directory'], 'ZIP file/directory collision')
        require(found == expected and populated == expected, 'MRP ZIP subpatch set differs from contract')
    return entries
