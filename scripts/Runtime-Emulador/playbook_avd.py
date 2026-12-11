"""Manage disposable AVD directories and the receipts authorizing their deletion."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import json
import msvcrt
import os
import re
import shutil
import stat
import subprocess
import uuid


KIND = "playbook-avd/v1"
PROCESS_QUERY = """$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
ConvertTo-Json -InputObject @(Get-CimInstance Win32_Process |
    Select-Object Name,CommandLine) -Compress
"""


def local_path(path):
    path = path.absolute()
    if path.resolve() != path:
        raise ValueError(f"Path is redirected: {path}")
    for item in (path, *path.parents):
        try:
            attrs = item.lstat().st_file_attributes
        except FileNotFoundError:
            continue
        if attrs & (stat.FILE_ATTRIBUTE_REPARSE_POINT | stat.FILE_ATTRIBUTE_OFFLINE):
            raise ValueError(f"Path is redirected or offline: {item}")
    return path


def receipts(evidence, required):
    result = {}
    for name, nonempty in required.items():
        relative = Path(name)
        if relative.anchor or not relative.parts or ".." in relative.parts or ":" in name:
            raise ValueError(f"Evidence must be relative to its run: {name}")
        file = local_path(evidence / relative)
        if evidence not in file.parents or not file.is_file():
            raise ValueError(f"Evidence is unavailable: {name}")
        with file.open("rb") as reader:
            before = os.fstat(reader.fileno())
            if nonempty and before.st_size == 0:
                raise ValueError(f"Evidence is empty: {name}")
            digest = hashlib.file_digest(reader, "sha256").hexdigest()
            after = os.fstat(reader.fileno())
            if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
                raise ValueError(f"Evidence changed while being read: {name}")
        result[name] = digest
    return result


def save_json(path, record):
    temp = path.with_name(f"{path.name}.{uuid.uuid4().hex}.tmp")
    with temp.open("x", encoding="utf-8") as handle:
        json.dump(record, handle, indent=2)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(temp, path)


def process_active(run_id):
    powershell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    observed = subprocess.run(
        [str(powershell), "-NoProfile", "-NonInteractive", "-Command", PROCESS_QUERY],
        check=True, capture_output=True, encoding="utf-8", timeout=20,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    for process in json.loads(observed.stdout):
        command = process.get("CommandLine") or ""
        name = process["Name"].lower()
        if run_id in command.lower() or (
            not command and (name == "emulator.exe" or name.startswith("qemu-"))
        ):
            return True
    return False


def cleanup(root, run_id, record):
    result = {"run": run_id, "status": "pending"}
    try:
        if not re.fullmatch(r"[0-9a-f]{32}", run_id) or (
            record.get("kind"), record.get("run")
        ) != (KIND, run_id):
            raise ValueError("Unrecognized ownership receipt")
        files = record.get("files") or {}
        if not {"session-result.json", "emulator.log"} <= files.keys():
            raise ValueError("Evidence was not confirmed")
        evidence = local_path(Path(record["evidence"]))
        if evidence == root or root in evidence.parents:
            raise ValueError("Evidence is inside the disposable root")
        if receipts(evidence, dict.fromkeys(files, False)) != files:
            raise ValueError("Evidence no longer matches the receipt")

        home = local_path(root / run_id)
        before = shutil.disk_usage(root).free
        if home.exists():
            if process_active(run_id):
                raise ValueError("An emulator process is still active")
            # local_path has verified the exact owned directory and its ancestors.
            shutil.rmtree(home)
        return dict(result, status="removed", freeBeforeCleanupBytes=before,
                    freeAfterCleanupBytes=shutil.disk_usage(root).free)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, subprocess.SubprocessError) as error:
        return dict(result, reason=str(error))


def forget_marker(marker):
    try:
        marker.unlink(missing_ok=True)
    except OSError:
        # Recovery can recheck a completed deletion on the next run.
        pass


def recover(root):
    reports = []
    for marker in root.glob("*.json"):
        if not re.fullmatch(r"[0-9a-f]{32}", marker.stem):
            continue
        try:
            with local_path(marker).open("r+b") as lease:
                msvcrt.locking(lease.fileno(), msvcrt.LK_NBLCK, 1)
                record = json.loads(lease.read(256 * 1024))
                report = cleanup(root, marker.stem, record)
            reports.append(report)
            if report["status"] == "removed":
                forget_marker(marker)
        except (OSError, ValueError):
            # An active or unreadable marker grants no permission to delete.
            continue
    return reports


def write_marker(lease, record):
    lease.seek(0)
    lease.write(json.dumps(record).encode("ascii"))
    lease.truncate()
    lease.flush()
    os.fsync(lease.fileno())
    lease.seek(0)


@contextmanager
def disposable_avd(base, evidence, prefix):
    root = local_path(base / "avds")
    evidence = local_path(evidence)
    if evidence == root or root in evidence.parents:
        raise ValueError("Evidence must be outside the disposable root")
    root.mkdir(parents=True, exist_ok=True)
    recovered = recover(root)
    run_id = uuid.uuid4().hex
    home = root / run_id
    marker = root / f"{run_id}.json"
    record = {"kind": KIND, "run": run_id, "evidence": str(evidence), "files": {}}
    report = {"run": run_id, "status": "pending"}
    name = f"{prefix}-{run_id}"
    try:
        with marker.open("x+b") as lease:
            msvcrt.locking(lease.fileno(), msvcrt.LK_NBLCK, 1)
            write_marker(lease, record)
            try:
                home.mkdir()
            except OSError:
                report = dict(report, status="unclaimed")
                raise

            def approve(required):
                approved = dict(record, files=receipts(evidence, required))
                save_json(evidence / "evidencias-verificadas.json",
                          {"run": run_id, "sha256": approved["files"]})
                write_marker(lease, approved)
                record.update(approved)

            try:
                yield name, home, approve
            finally:
                report = cleanup(root, run_id, record)
    finally:
        if report["status"] in ("removed", "unclaimed"):
            forget_marker(marker)
        save_json(evidence / "avd-cleanup.json", dict(report, avd=name, recovered=recovered))
