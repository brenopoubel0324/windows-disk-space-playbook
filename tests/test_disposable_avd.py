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

    def run_synthetic(self, code, artifacts, **rules):
        job = dict(evidence=str(self.evidence), profile="Talos", avdBase=str(self.base),
                   port=5584, requiredBytes=38 * 1024**3, marginBytes=30 * 1024**3,
                   requiredEvidence=[])
        job.update(rules)
        source = self.evidence / "comando.json"
        source.write_text(json.dumps(job), encoding="utf-8")
        (self.evidence / "emulator.log").unlink()

        def child(job, evidence, name, home):
            (home / "userdata.img").touch()
            (evidence / "teste.stdout.log").touch()
            (evidence / "teste.stderr.log").write_text("failure" if code else "")
            directory = evidence / "artefatos"
            directory.mkdir()
            for item in artifacts:
                (directory / item).write_text("preserve")
            return code, None

        with patch.object(avd, "process_active", return_value=False), \
                patch.object(executor_avd, "run_test", side_effect=child), \
                patch.object(sys, "argv", ["executor_avd", str(source)]):
            self.assertEqual(executor_avd.main(), code)

    def test_early_failure_preserves_partial_outputs_without_success_screenshots(self):
        self.run_synthetic(17, ["partial.apk", "log.txt"], successEvidence=["end.png"])
        self.assertEqual(self.status(), "removed")
        proof = json.loads((self.evidence / "evidencias-verificadas.json").read_text())
        for name in ["artefatos/partial.apk", "artefatos/log.txt", "teste.stderr.log"]:
            self.assertIn(name, proof["sha256"])
            self.assertTrue((self.evidence / name).is_file())

    def test_missing_failure_evidence_preserves_avd(self):
        self.run_synthetic(1, [], successEvidence=["end.png"], failureEvidence=["crash.log"])
        self.assertEqual(self.status(), "pending")

    def test_missing_common_report_still_blocks_failure_cleanup(self):
        self.run_synthetic(1, ["crash.log"], failureEvidence=["crash.log"],
                           requiredEvidence=["report.json"])
        self.assertEqual(self.status(), "pending")

    def test_early_failure_needs_diagnostics(self):
        directory = self.evidence / "artefatos"
        directory.mkdir()
        for name in ["teste.stdout.log", "teste.stderr.log"]:
            (self.evidence / name).touch()
        with self.assertRaisesRegex(ValueError, "diagnostic"):
            executor_avd.test_evidence({"requiredEvidence": [], "successEvidence": ["end.png"]},
                                       self.evidence, {"phase": "test", "exitCode": 1})

    def test_success_requires_its_own_evidence(self):
        self.run_synthetic(0, [], successEvidence=["end.png"])
        self.assertEqual(self.status(), "pending")

    def test_success_does_not_require_failure_evidence(self):
        self.run_synthetic(0, ["end.png"], successEvidence=["end.png"], failureEvidence=["crash.log"])
        self.assertEqual(self.status(), "removed")

    def test_disk_drop_blocks_before_adb_or_sdk_start(self):
        job = {"sdk": str(self.base), "requiredBytes": 38 * 1024 ** 3}
        with patch.object(executor_avd.shutil, "disk_usage", return_value=SimpleNamespace(free=8 * 1024 ** 3)):
            with patch.object(executor_avd, "run") as launcher:
                with self.assertRaisesRegex(RuntimeError, "dropped below"):
                    executor_avd.run_test(job, self.evidence, "run", self.base)
        launcher.assert_not_called()


if __name__ == "__main__":
    unittest.main()
