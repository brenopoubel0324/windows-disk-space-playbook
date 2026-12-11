"""Exercise the evidence gate without starting an SDK, app or emulator."""
from pathlib import Path
from types import SimpleNamespace
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

RUNTIME = Path(__file__).resolve().parents[1] / "scripts/Runtime-Emulador"
if os.name == "nt":
    sys.path.insert(0, str(RUNTIME))
    import playbook_avd as avd
    import executor_avd


@unittest.skipUnless(os.name == "nt", "Windows disposable AVD")
class DisposableAvdTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.evidence = self.base / "evidence"
        self.evidence.mkdir()
        self.root = self.base / "avds"
        (self.evidence / "session-result.json").write_text('{"exitCode":17}', encoding="utf-8")
        (self.evidence / "emulator.log").touch()
        self.required = {"session-result.json": True, "emulator.log": False, "report.json": True}

    def status(self):
        return json.loads((self.evidence / "avd-cleanup.json").read_text())["status"]

    def test_failure_after_verified_reports_still_removes_only_owned_avd(self):
        other = self.base / "persistent.avd"
        other.mkdir()
        (self.evidence / "report.json").write_text('{"preserve":true}', encoding="utf-8")
        with patch.object(avd, "process_active", return_value=False):
            with avd.disposable_avd(self.base, self.evidence, "test") as (_, home, approve):
                (home / "userdata.img").write_bytes(b"recreatable")
                approve(self.required)
                self.assertEqual(avd.recover(self.root), [])
        self.assertFalse(home.exists())
        self.assertTrue(other.is_dir())
        self.assertEqual(self.status(), "removed")
        self.assertTrue((self.evidence / "report.json").is_file())

    def test_missing_report_retains_disk_and_recovery_cannot_delete_without_receipt(self):
        with patch.object(avd, "process_active", return_value=False):
            with avd.disposable_avd(self.base, self.evidence, "test") as (_, home, approve):
                (home / "userdata.img").touch()
                with self.assertRaisesRegex(ValueError, "unavailable"):
                    approve(self.required)
            self.assertEqual(avd.recover(self.root)[0]["status"], "pending")
        self.assertTrue(home.exists())
        self.assertEqual(self.status(), "pending")

    def test_changed_report_keeps_disk_even_when_all_expected_paths_exist(self):
        report = self.evidence / "report.json"
        report.write_text("before", encoding="utf-8")
        with patch.object(avd, "process_active", return_value=False):
            with avd.disposable_avd(self.base, self.evidence, "test") as (_, home, approve):
                approve(self.required)
                report.write_text("after", encoding="utf-8")
            self.assertEqual(avd.recover(self.root)[0]["status"], "pending")
        self.assertTrue(home.exists())

    def test_alien_process_or_invalid_evidence_path_is_not_treated_as_cleanup_success(self):
        (self.evidence / "report.json").write_text("test", encoding="utf-8")
        with patch.object(avd, "process_active", return_value=True):
            with avd.disposable_avd(self.base, self.evidence, "test") as (_, home, approve):
                with self.assertRaisesRegex(ValueError, "relative"):
                    approve(dict(self.required, **{"../private.json": True}))
                approve(self.required)
        self.assertTrue(home.exists())
        self.assertEqual(self.status(), "pending")

    def test_recovery_can_complete_after_forced_exit_with_a_confirmed_receipt(self):
        (self.evidence / "report.json").write_text("test", encoding="utf-8")
        command = """
from pathlib import Path
import os, sys
sys.path.insert(0, sys.argv[1])
from playbook_avd import disposable_avd
with disposable_avd(Path(sys.argv[2]), Path(sys.argv[3]), "test") as (_, home, approve):
    (home / "userdata.img").touch()
    approve({"session-result.json": True, "emulator.log": False, "report.json": True})
    os._exit(17)
"""
        result = subprocess.run([sys.executable, "-B", "-c", command, str(RUNTIME),
                                 str(self.base), str(self.evidence)], timeout=15)
        self.assertEqual(result.returncode, 17)
        with patch.object(avd, "process_active", return_value=False):
            self.assertEqual(avd.recover(self.root)[0]["status"], "removed")
        self.assertEqual(list(self.root.iterdir()), [])

    def test_disk_drop_blocks_before_adb_or_sdk_start(self):
        job = {"sdk": str(self.base), "requiredBytes": 38 * 1024 ** 3}
        with patch.object(executor_avd.shutil, "disk_usage", return_value=SimpleNamespace(free=8 * 1024 ** 3)):
            with patch.object(executor_avd, "run") as launcher:
                with self.assertRaisesRegex(RuntimeError, "dropped below"):
                    executor_avd.run_test(job, self.evidence, "run", self.base)
        launcher.assert_not_called()


if __name__ == "__main__":
    unittest.main()
