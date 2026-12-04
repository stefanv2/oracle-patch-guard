#!/usr/bin/env python3
"""Report visible clients of one Oracle Home without asserting it is clear."""

import json
import os
from os import readlink
import pwd
import subprocess
import sys


PROC_ROOT = "/proc"
CLIENTS = (b"sqlplus", b"rman", b"adrci", b"sqlldr", b"expdp", b"impdp")
SERVERS = (b"oracle", b"tnslsnr")


def in_home(path, home):
    return path.startswith(home + b"/")


def report_hit(pid, uid, command, home, path):
    user = "UNKNOWN"
    if uid is not None:
        try:
            user = pwd.getpwuid(uid).pw_name
        except (KeyError, OSError):
            user = str(uid)
    print("ACTIVE_HOME_FILE|pid={}|user={}|process={}|home={}|file={}".format(
        pid, json.dumps(user), json.dumps(os.fsdecode(command)),
        json.dumps(os.fsdecode(home)), json.dumps(os.fsdecode(path))), flush=True)


def parse_lsof(output, home):
    hits = set()
    records = output.split(b"\0\n")
    if records.pop():
        raise ValueError("onvolledige lsof-records")
    pid = None
    for record in records:
        fields = record.split(b"\0")
        values = {field[:1]: field[1:] for field in fields}
        if len(fields) != len(values):
            raise ValueError("dubbel lsof-veld")
        if fields[0].startswith(b"p") and values[b"p"].isdigit() and values.keys() <= {b"p", b"c", b"u"}:
            pid = int(values[b"p"])
            uid = values.get(b"u", b"")
            if uid and not uid.isdigit():
                raise ValueError("ongeldige lsof-UID")
            uid = int(uid) if uid else None
            command = values.get(b"c") or b"UNKNOWN"
        elif (pid is not None and fields[0] in (b"ftxt", b"fmem", b"fDEL")
              and values.keys() <= {b"f", b"t", b"n"} and values.get(b"t") and values.get(b"n")):
            path = values[b"n"]
            if in_home(path, home):
                hits.add((pid, uid, command, fields[0], path))
        else:
            raise ValueError("onherkenbare lsof-record")
    return hits


def report_visible_executables(home, server_paths):
    server_pids = set()
    reported = set()
    denied = 0
    for pid in os.listdir(PROC_ROOT):
        if not os.fsencode(pid).isdigit():
            continue
        directory = os.path.join(PROC_ROOT, pid)
        try:
            path = os.fsencode(readlink(os.path.join(directory, "exe")))
        except (FileNotFoundError, ProcessLookupError):
            continue
        except OSError:
            denied += 1
            continue
        if path in server_paths:
            server_pids.add(int(pid))
        command = os.path.basename(path)
        if command in CLIENTS and path == home + b"/bin/" + command:
            try:
                uid = os.stat(directory).st_uid
            except OSError:
                uid = None
            report_hit(int(pid), uid, command, home, path)
            reported.add(int(pid))
    if denied:
        print("PROC_VISIBILITY_LIMITED|uninspected_pids={}".format(denied), flush=True)
    return server_pids, reported, bool(denied)


def main(home):
    home = os.fsencode(home)
    server_paths = {home + b"/bin/" + name for name in SERVERS}
    try:
        server_pids, reported, limited = report_visible_executables(home, server_paths)
    except OSError as error:
        print("PROC_VISIBILITY_LIMITED|errno={}".format(error.errno))
        server_pids, reported, limited = set(), set(), True
    try:
        result = subprocess.run(
            ["lsof", "-nP", "-a", "-d", "txt,mem,DEL", "-F0pcuftn"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        print("LSOF_RESULT|exit_code={}".format(result.returncode))
        if result.stderr:
            print("LSOF_DIAGNOSTIC|message={}".format(json.dumps(os.fsdecode(result.stderr))))
            limited = True
        if not ((result.returncode == 0 and result.stdout) or
                (result.returncode == 1 and not result.stdout)):
            print("LSOF_VISIBILITY_LIMITED|reason=unexpected_result")
            limited = True
        hits = parse_lsof(result.stdout, home)
    except (OSError, ValueError) as error:
        print("LSOF_VISIBILITY_LIMITED|reason={}".format(json.dumps(str(error))))
        return 1

    server_pids.update(pid for pid, _, _, fd, path in hits if fd == b"ftxt" and path in server_paths)
    for pid, uid, command, _, path in sorted(hits, key=lambda hit: (hit[0], hit[4])):
        if pid not in server_pids and pid not in reported:
            report_hit(pid, uid, command, home, path)
            reported.add(pid)
    return int(limited)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
