#!/usr/bin/python3 -I
"""Offline DBA tool: build and sign a Pilot07 cycle artifact manifest."""

import argparse
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import stat
import types
import zipfile
from pathlib import Path


def regular_zip(value):
    raw = Path(value)
    if raw.is_symlink():
        raise argparse.ArgumentTypeError("artifact-symlinks zijn niet toegestaan")
    path = raw.resolve(strict=True)
    if not path.is_file() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,254}\.zip", path.name):
        raise argparse.ArgumentTypeError("artifact moet een reguliere ZIP met veilige bestandsnaam zijn")
    return path


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            h.update(block)
    return {"filename": path.name, "size": path.stat().st_size, "sha256": h.hexdigest()}


def load_contracts():
    """Load only the adjacent installed source, never CWD/PYTHONPATH or pyc.

    POSIX deployments require root/current-user ownership throughout the chain.
    A root-owned sticky ancestor is allowed for isolated test installations.
    Windows offline validation does not establish POSIX deployment permissions.
    """
    source = Path(__file__).absolute().parent / 'opg_manifest_contracts.py'
    for path in [source] + list(source.parents):
        info = path.lstat()
        if stat.S_ISLNK(info.st_mode):
            raise ValueError('contract module path contains symlink')
        if path != source and not stat.S_ISDIR(info.st_mode):
            raise ValueError('contract module ancestor is not a directory')
        if os.name == 'posix':
            sticky = path != source and info.st_uid == 0 and info.st_mode & stat.S_ISVTX
            if info.st_uid not in (0, os.geteuid()) or (info.st_mode & 0o022 and not sticky):
                raise ValueError('untrusted contract module owner/mode')
    before = source.lstat()
    if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1 or before.st_size > 1024 * 1024:
        raise ValueError('unsafe contract module')
    fd = os.open(str(source), os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0))
    with os.fdopen(fd, 'rb') as stream:
        opened = os.fstat(stream.fileno())
        code = stream.read(1024 * 1024 + 1)
        after = os.fstat(stream.fileno())
    attrs = ('st_dev', 'st_ino', 'st_size', 'st_mtime_ns', 'st_mode', 'st_uid')
    if os.name == 'posix':
        attrs += ('st_ctime_ns',)
    if any(getattr(before, key) != getattr(opened, key) or
           getattr(opened, key) != getattr(after, key) for key in attrs):
        raise ValueError('contract module changed while reading')
    module = types.ModuleType('opg_manifest_contracts')
    exec(compile(code, str(source), 'exec'), module.__dict__)
    return module


def build_mrp(args, parser):
    if not args.mrp_contract or not args.mrp_zip:
        parser.error('MRP requires --mrp-contract and --mrp-zip')
    if any((args.db_patch_id, args.db_zip, args.ojvm_patch_id, args.ojvm_zip,
            args.opatch_version, args.opatch_zip)):
        parser.error('MRP cannot be combined with RU/OJVM/OPatch artifact options')
    contracts = load_contracts()
    if args.mrp_contract.is_symlink() or not args.mrp_contract.is_file():
        raise ValueError('unsafe MRP contract file')
    with args.mrp_contract.open('rb') as stream:
        data = contracts.loads(stream.read(contracts.MAX_BYTES + 1))
    contracts.validate_artifact(data)
    if data['schema_version'] != 2 or data['patch_cycle'] != args.cycle:
        raise ValueError('MRP version/cycle mismatch')
    item = digest(args.mrp_zip)
    item['patch_id'] = data['mrp']['patch_id']
    if item != data['artifacts']['mrp']:
        raise ValueError('MRP media differs from reviewed contract')
    # Inspect only; never extract or invoke OPatch. Metadata remains reviewed
    # input, not something inferred from an empty datapatch queue or ZIP names.
    with zipfile.ZipFile(str(args.mrp_zip)) as archive:
        seen, found = set(), set()
        bundle = data['mrp']['patch_id']
        for entry in archive.infolist():
            name = entry.filename
            parts = name.rstrip('/').split('/')
            mode = entry.external_attr >> 16
            if (name in seen or name.startswith('/') or '\\' in name or
                    any(part in ('', '.', '..') for part in parts) or
                    parts[0] != bundle or entry.flag_bits & 1 or
                    stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR)):
                raise ValueError('unsafe or unexpected MRP ZIP entry')
            seen.add(name)
            if len(parts) > 1 and re.fullmatch(r'[0-9]+', parts[1]):
                found.add(parts[1])
        if found != set(data['mrp']['subpatch_ids']):
            raise ValueError('MRP ZIP subpatch set differs from contract')
        if archive.testzip() is not None:
            raise ValueError('corrupt MRP ZIP')
    if digest(args.mrp_zip) != {key: item[key] for key in ('filename', 'size', 'sha256')}:
        raise ValueError('MRP media changed during validation')
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cycle", required=True)
    parser.add_argument("--db-patch-id")
    parser.add_argument("--db-zip", type=regular_zip)
    parser.add_argument("--ojvm-patch-id")
    parser.add_argument("--ojvm-zip", type=regular_zip)
    parser.add_argument("--opatch-version")
    parser.add_argument("--opatch-zip", type=regular_zip)
    parser.add_argument("--private-key", type=Path)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--mrp-contract", type=Path,
                        help="reviewed offline artifact v2; does not activate MRP")
    parser.add_argument("--mrp-zip", type=regular_zip)
    parser.add_argument("--validate-only", action="store_true",
                        help="validate MRP metadata/media without signing or writing")
    args = parser.parse_args()
    mrp = bool(args.mrp_contract or args.mrp_zip or args.validate_only)
    if mrp:
        try:
            data = build_mrp(args, parser)
        except (ValueError, OSError, zipfile.BadZipFile) as exc:
            raise SystemExit(str(exc))
        if args.validate_only:
            print('ARTIFACT_CONTRACT|status=VALID|operational=false')
            return
    else:
        if not all((args.db_patch_id, args.db_zip, args.ojvm_patch_id, args.ojvm_zip,
                    args.opatch_version, args.opatch_zip)):
            parser.error('RU/OJVM requires all legacy patch and OPatch options')
        if not re.fullmatch(r"[0-9]{6,12}", args.db_patch_id) or not re.fullmatch(r"[0-9]{6,12}", args.ojvm_patch_id): raise SystemExit("ongeldig patch-ID")
        if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){3,5}", args.opatch_version): raise SystemExit("ongeldige OPatch-versie")
        db = digest(args.db_zip); db["patch_id"] = args.db_patch_id
        ojvm = digest(args.ojvm_zip); ojvm["patch_id"] = args.ojvm_patch_id
        opatch = digest(args.opatch_zip); opatch["version"] = args.opatch_version
        data = {
            "schema_version": 1,
            "patch_cycle": args.cycle,
            "created_at": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
            "tree_hash_format": "OPG_TREE_HASH_V2",
            "artifacts": {"db_ru": db, "ojvm": ojvm, "opatch": opatch},
        }
    if not args.private_key or not args.output_dir:
        parser.error('signing requires --private-key and --output-dir')
    if not re.fullmatch(r"[A-Z0-9][A-Z0-9_-]{0,63}", args.cycle): raise SystemExit("ongeldige cycle")
    if args.private_key.is_symlink(): raise SystemExit("private-key-symlink is geweigerd")
    key = args.private_key.resolve(strict=True)
    if not key.is_file(): raise SystemExit("private key ontbreekt of is onveilig")
    if mrp:
        raw_output = args.output_dir.absolute()
        if any(path.is_symlink() for path in [raw_output] + list(raw_output.parents)):
            raise SystemExit('MRP outputdirectory bevat een symlink')
    output = args.output_dir.resolve()
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    if output.is_symlink(): raise SystemExit("outputdirectory is een symlink")
    manifest = output / "artifact_manifest.json"
    signature = output / "artifact_manifest.sig"
    if (manifest.exists() or signature.exists() or
            (mrp and (os.path.lexists(str(manifest)) or os.path.lexists(str(signature))))):
        raise SystemExit("output bestaat al; overschrijven is geweigerd")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(manifest, flags, 0o440)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(data, handle, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
        handle.write("\n")
    result = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", str(key),
                             "-out", str(signature), str(manifest)], check=False)
    if result.returncode != 0:
        if not mrp:
            manifest.unlink()
        raise SystemExit("ondertekening is mislukt")
    os.chmod(signature, 0o440)
    print(f"ARTIFACT_MANIFEST|path={manifest}|sha256={digest(manifest)['sha256']}|signature={signature}")


if __name__ == "__main__":
    main()
