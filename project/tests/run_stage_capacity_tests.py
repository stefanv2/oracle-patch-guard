#!/usr/bin/env python3
"""Exercise immutable stage capacity with synthetic mount and I/O samples."""

import contextlib
import importlib.util
import io
import os
from pathlib import Path
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


SOURCE = Path(__file__).resolve().parents[2] / "oem-tasks/opg_media_stage_root.py"
SPEC = importlib.util.spec_from_file_location("stage", str(SOURCE))
STAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STAGE)


def space(mib):
    return SimpleNamespace(f_bavail=mib * 256, f_frsize=4096, f_favail=4096, f_files=8192)


class StageCapacityTests(unittest.TestCase):
    def assert_rejection(self, code, message, check):
        output = io.StringIO()
        with contextlib.redirect_stderr(output), self.assertRaises(SystemExit) as failure:
            check()
        self.assertEqual(failure.exception.code, code)
        self.assertIn(message, output.getvalue())
        self.assertIn("DBA Action:", output.getvalue())
        return output.getvalue()

    def test_writer_filesystems_use_one_reserve(self):
        stage_dev, other_dev = os.makedev(8, 1), os.makedev(8, 2)
        stage, runs, approvals, context = map(Path, ("/stage", "/logs", "/approvals", "/context"))
        devices = {runs: other_dev, approvals: other_dev, context: stage_dev, Path("/tmp"): other_dev}

        def stat_path(location):
            return SimpleNamespace(st_dev=devices[location], st_mode=stat.S_IFDIR)

        with patch.object(STAGE, "lifecycle_roots", return_value=(runs, approvals, context)), \
             patch.object(STAGE, "stage_reserve_setting", return_value=None) as setting, \
             patch.object(Path, "stat", autospec=True, side_effect=stat_path):
            check = lambda: STAGE.stage_reserve(stage, stage_dev, "PRECHECK")
            self.assertEqual(check(), 2048 * STAGE.MIB)
            setting.return_value = 1024
            self.assertEqual(check(), 1024 * STAGE.MIB)
            for location in (runs, approvals, Path("/tmp")):
                devices[location] = stage_dev
            self.assert_rejection(20, "shared=RUN_ROOT,APPROVAL_ROOT,CONTEXT_ROOT,/tmp", check)
            setting.return_value = None
            self.assert_rejection(20, "explicit IMMUTABLE_STAGE_RESERVE_MIB", check)
            setting.return_value = 3072
            self.assertEqual(check(), 3072 * STAGE.MIB)

    def test_unknown_writer_mount_blocks_capacity(self):
        stage, runs, approvals, context = map(Path, ("/stage", "/logs", "/approvals", "/context"))
        with patch.object(STAGE, "lifecycle_roots", return_value=(runs, approvals, context)), \
             patch.object(STAGE, "stage_reserve_setting", return_value=4096), \
             patch.object(Path, "stat", side_effect=PermissionError):
            self.assert_rejection(30, "writer=RUN_ROOT writer_path=/logs",
                                  lambda: STAGE.stage_reserve(stage, os.makedev(8, 1), "PRECHECK"))

    def test_config_uses_explicit_positive_decimal(self):
        key = "IMMUTABLE_STAGE_RESERVE_MIB"
        with patch.dict(os.environ, {}, clear=True), patch.object(Path, "read_text") as config:
            config.return_value = "# {}=2048\n".format(key)
            self.assertIsNone(STAGE.stage_reserve_setting())
            config.return_value = "{}=1\n".format(key)
            self.assertEqual(STAGE.stage_reserve_setting(), 1)
            for value in ("", "0", "-1", '"2048"', "2.5", "$(echo 2048)", "1\n" + key + "=2"):
                with self.subTest(value=value):
                    config.return_value = "{}={}\n".format(key, value)
                    with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                        STAGE.stage_reserve_setting()
                    self.assertEqual(error.exception.code, 20)

    def test_unreliable_measurement_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            stage = Path(directory)
            device = stage.stat().st_dev
            with patch.dict(os.environ, {}, clear=True), patch.object(STAGE.os, "statvfs") as statvfs:
                check = lambda: STAGE.require_stage_capacity(stage, device, "ASSESS", "reserve", STAGE.MIB)
                statvfs.side_effect = OSError
                self.assert_rejection(30, "phase=ASSESS", check)
                statvfs.side_effect = None
                for field in ("f_frsize", "f_files", "f_bavail", "f_favail"):
                    statvfs.return_value = space(5223)
                    setattr(statvfs.return_value, field, -1)
                    self.assert_rejection(30, "check=reserve", check)

    def test_existing_incoming_usage_counts_once(self):
        with tempfile.TemporaryDirectory() as directory:
            incoming = Path(directory)
            abandoned = incoming / "abandoned"
            abandoned.mkdir()
            (abandoned / "evidence").write_text("preserved\n")
            device = incoming.stat().st_dev
            with patch.dict(os.environ, {}, clear=True), patch.object(STAGE.os, "statvfs") as statvfs:
                # Samples already include abandoned files and other live allocations.
                statvfs.return_value = space(2098)
                projected = lambda: STAGE.require_stage_capacity(incoming, device, "STAGE_MEDIA",
                                                                 "projected-reserve", 2098 * STAGE.MIB)
                self.assertIn("shortfall_bytes=0", projected())
                statvfs.return_value = space(2097)
                self.assert_rejection(20, "shortfall_bytes=1048576", projected)
            self.assertEqual((abandoned / "evidence").read_text(), "preserved\n")

    def test_capacity_loss_after_pointer_allocation_preserves_active_stage(self):
        with tempfile.TemporaryDirectory() as directory:
            ready = Path(directory)
            device = ready.stat().st_dev
            marker = ready / "active_stage"
            marker.write_text("previous\n")
            with patch.dict(os.environ, {}, clear=True), \
                 patch.object(STAGE.os, "statvfs", side_effect=[space(2048), space(2047)]), \
                 patch.object(STAGE, "verify_published") as verify:
                self.assert_rejection(20, "shortfall_bytes=1048576", lambda: STAGE.publish_stage_pointer(
                    ready, "JUL2026", "0" * 64, os.getgid(), ready, device, 2048 * STAGE.MIB))
            self.assertEqual(marker.read_text(), "previous\n")
            verify.assert_not_called()

    def test_capacity_loss_during_final_verification_suppresses_ready(self):
        with tempfile.TemporaryDirectory() as directory:
            ready = Path(directory)
            device = ready.stat().st_dev
            output = io.StringIO()
            with patch.dict(os.environ, {}, clear=True), contextlib.redirect_stdout(output), \
                 patch.object(STAGE.os, "statvfs", side_effect=[space(2049), space(2048), space(2047)]), \
                 patch.object(STAGE, "verify_published", return_value="READY|fixture"):
                self.assert_rejection(20, "shortfall_bytes=1048576", lambda: STAGE.publish_stage_pointer(
                    ready, "JUL2026", "0" * 64, os.getgid(), ready, device, 2048 * STAGE.MIB))
            self.assertEqual(output.getvalue(), "")


if __name__ == "__main__":
    unittest.main(verbosity=2)
