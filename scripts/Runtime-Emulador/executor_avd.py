"""Run a Windows test command against a newly created Android AVD."""
from pathlib import Path
import json
import os
import re
import shutil
import subprocess
import sys
import time

# The Windows embeddable Python distribution can omit the script directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from playbook_avd import disposable_avd, local_path, save_json


def run(argv, **kwargs):
    return subprocess.run([str(arg) for arg in argv], capture_output=True, text=True,
                          encoding="utf-8", errors="replace", **kwargs)


def cmdline_tools(sdk):
    candidates = [
        path for path in (sdk / "cmdline-tools").iterdir()
        if (path / "lib/avdmanager-classpath.jar").is_file()
        and (path.name == "latest" or re.fullmatch(r"\d+(?:\.\d+)*", path.name))
    ]
    if not candidates:
        raise ValueError("No installed avdmanager in this SDK")
    return max(candidates, key=lambda p: (p.name == "latest",
               tuple(map(int, p.name.split("."))) if p.name != "latest" else ()))


def owned_avd(adb, name):
    result = run(adb + ["emu", "avd", "name"], timeout=5)
    return result.returncode == 0 and result.stdout.splitlines()[:1] == [name]


def stop_emulator(process, adb, name):
    try:
        if owned_avd(adb, name):
            run(adb + ["emu", "kill"], timeout=5, check=True)
            process.wait(timeout=15)
    except (OSError, subprocess.SubprocessError):
        pass
    if process.poll() is None:
        taskkill = Path(os.environ["SystemRoot"]) / "System32/taskkill.exe"
        run([taskkill, "/PID", process.pid, "/T", "/F"], timeout=15, check=True)
        process.wait(timeout=10)


def wait_for_android(process, adb, name):
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError("Emulator exited before Android was ready")
        status = run(adb + ["shell", "getprop", "sys.boot_completed"], timeout=15)
        if status.returncode == 0 and status.stdout.strip() == "1":
            pm = run(adb + ["shell", "pm", "path", "android"], timeout=15)
            if pm.returncode == 0 and pm.stdout.startswith("package:"):
                if not owned_avd(adb, name):
                    raise RuntimeError("Connected AVD identity does not match this run")
                hardware = run(adb + ["shell", "getprop", "ro.hardware"], timeout=15, check=True)
                if hardware.stdout.strip() not in ("ranchu", "goldfish"):
                    raise RuntimeError("The connected Android target is not an emulator")
                return
        time.sleep(2)
    raise RuntimeError("Android or Package Manager not ready after 300 seconds")


def prepare_interface(adb):
    user = run(adb + ["shell", "am", "get-current-user"], check=True, timeout=15).stdout.strip()
    if user != "0":
        raise RuntimeError("UI preparation requires Android user 0")
    messaging = "com.google.android.apps.messaging"
    packages = run(adb + ["shell", "pm", "list", "packages", messaging], check=True, timeout=15)
    if "package:" + messaging in packages.stdout.splitlines():
        run(adb + ["shell", "pm", "disable-user", "--user", "0", messaging], timeout=15, check=True)
    resolved = run(adb + ["shell", "cmd", "package", "resolve-activity", "--brief", "-a",
                          "android.intent.action.MAIN", "-c", "android.intent.category.HOME"],
                   timeout=15, check=True)
    if not re.search(r"(?m)^[\w.]+/[\w.$]+$", resolved.stdout):
        raise RuntimeError("Android launcher unavailable")


def run_test(job, evidence, name, home):
    sdk = local_path(Path(job["sdk"]))
    if shutil.disk_usage(home).free < job["requiredBytes"]:
        raise RuntimeError("Free space dropped below the reserved margin before AVD creation")
    image = sdk.joinpath(*job["image"].split(";"))
    properties = (image / "source.properties").read_text(encoding="utf-8")
    revision = re.findall(r"(?m)^Pkg\.Revision[^\S\n]*=[^\S\n]*(\S+)", properties)
    if revision != [job["imageRevision"]]:
        raise RuntimeError("The installed image changed after preflight")
    emulator = sdk / "emulator/emulator.exe"
    adb_binary = str(sdk / "platform-tools/adb.exe")
    serial = f"emulator-{job['port']}"
    adb = [adb_binary, "-s", serial]
    availability = run([adb_binary, "devices"], timeout=15, check=True)
    if any(line.split()[:1] == [serial] for line in availability.stdout.splitlines()):
        raise RuntimeError(f"{serial} already exists")
    tools = cmdline_tools(sdk)
    artifacts = local_path(evidence / "artefatos")
    artifacts.mkdir()
    env = dict(os.environ, ANDROID_HOME=str(sdk), ANDROID_SDK_ROOT=str(sdk),
               JAVA_HOME=job["javaHome"], ANDROID_AVD_HOME=str(home),
               ANDROID_SERIAL=serial, ANDROID_LAB_ADB=adb_binary, ANDROID_LAB_AVD=name,
               ANDROID_LAB_EVIDENCE=str(artifacts), APPSCOPE_LAB_EMULATOR_IMAGE=job["image"])
    java = Path(job["javaHome"]) / "bin/java.exe"
    create = [java, f"-Dcom.android.sdkmanager.toolsdir={tools}", "-classpath",
              tools / "lib/avdmanager-classpath.jar", "com.android.sdklib.tool.AvdManagerCli",
              "create", "avd", "--name", name, "--package", job["image"],
              "--device", job["device"], "--path", home / f"{name}.avd"]
    created = run(create, timeout=60, input="no\n", env=env)
    (evidence / "avd-create.txt").write_text(created.stdout + created.stderr, encoding="utf-8")
    created.check_returncode()
    config = (home / f"{name}.avd/config.ini").read_text(encoding="utf-8")
    image_paths = re.findall(r"(?m)^image\.sysdir\.1[^\S\n]*=[^\S\n]*(.+)$", config)
    if len(image_paths) != 1 or (sdk / image_paths[0].strip()).resolve() != image.resolve():
        raise RuntimeError("The new AVD is not bound to the requested SDK image")

    stop_error = None
    with (evidence / "emulator.log").open("wb") as log:
        process = subprocess.Popen(
            [str(emulator), "-avd", name, "-port", str(job["port"]), "-no-window",
             "-no-audio", "-no-snapshot", "-no-boot-anim", "-accel", "on",
             "-gpu", job["gpu"], "-memory", str(job["memoryMiB"]), "-cores", "2"],
            env=env, stdout=log, stderr=subprocess.STDOUT, creationflags=subprocess.CREATE_NO_WINDOW,
        )
        try:
            wait_for_android(process, adb, name)
            if job["prepareInterface"]:
                prepare_interface(adb)
            save_json(evidence / "emulator-environment.json", {
                "avd": name, "serial": serial, "image": job["image"],
                "imageRevision": job["imageRevision"],
                "api": run(adb + ["shell", "getprop", "ro.build.version.sdk"],
                           timeout=15, check=True).stdout.strip(),
            })
            with (evidence / "teste.stdout.log").open("wb") as stdout, (
                evidence / "teste.stderr.log"
            ).open("wb") as stderr:
                try:
                    exit_code = subprocess.run(job["command"], env=env, stdout=stdout,
                                               stderr=stderr, check=False).returncode
                except OSError as error:
                    stderr.write(str(error).encode("utf-8"))
                    exit_code = 1
        finally:
            try:
                stop_emulator(process, adb, name)
            except (OSError, subprocess.SubprocessError) as error:
                stop_error = str(error)
                print(f"AVD shutdown needs verification: {stop_error}", file=sys.stderr)
    return exit_code, stop_error


def test_evidence(job, evidence, result):
    """Common requirements never become optional. Verify partial outputs too."""
    required = {"teste.stdout.log": False, "teste.stderr.log": False}
    if result["phase"] != "test":
        raise ValueError("Test started but its outcome is unknown")
    failed = result["exitCode"] != 0
    names = list(job["requiredEvidence"])
    names.extend(job.get("failureEvidence" if failed else "successEvidence", []))
    for name in names:
        relative = Path(name)
        if relative.anchor or not relative.parts or ".." in relative.parts or ":" in name:
            raise ValueError("Invalid artifact path")
        required["artefatos/" + relative.as_posix()] = True
    # Do not follow directory links or skip unreadable directories.
    stack = [local_path(evidence / "artefatos")]
    while stack:
        for entry in stack.pop().iterdir():
            path = local_path(entry)
            if path.is_dir():
                stack.append(path)
            elif path.is_file():
                required.setdefault(path.relative_to(evidence).as_posix(), False)
            else:
                raise ValueError("Unexpected artifact type")
    if failed and not names and job.get("successEvidence"):
        if not any(local_path(evidence / name).stat().st_size for name in required):
            raise ValueError("Failed test without diagnostic output")
    return required


def main():
    job = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8-sig"))
    evidence = local_path(Path(job["evidence"]))
    if not re.fullmatch(r"(?:Atlas|Talos|WatchReserve-Companion|Android36|Android37)",
                        job["profile"], flags=re.IGNORECASE):
        raise ValueError("Unknown AVD profile")
    if not 5554 <= job["port"] <= 5682 or job["port"] % 2:
        raise ValueError("Use an even Android emulator port")
    if job["requiredBytes"] < (job["marginBytes"] + 8 * 1024 ** 3) or job["marginBytes"] <= 0:
        raise ValueError("Reserve the Windows margin plus at least 8 GiB for a fresh AVD")
    # Preserve a readable log even when SDK setup fails before starting the VM.
    (evidence / "emulator.log").touch(exist_ok=False)

    prefix = "ssd-" + job["profile"].lower()
    with disposable_avd(Path(job["avdBase"]), evidence, prefix) as (name, home, approve):
        result = {"status": "blocked", "phase": "emulator-setup", "exitCode": 1}
        required = {"session-result.json": True, "emulator.log": False}
        try:
            code, stop_error = run_test(job, evidence, name, home)
            result.update(status="passed" if code == 0 else "failed", phase="test", exitCode=code)
            if stop_error:
                result["shutdownIssue"] = stop_error
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            result["reason"] = str(error)
        if (evidence / "avd-create.txt").exists():
            required["avd-create.txt"] = False
        if (evidence / "emulator-environment.json").exists():
            required["emulator-environment.json"] = True
        if (evidence / "pre-voo.json").exists():
            required["pre-voo.json"] = True
        save_json(evidence / "session-result.json", result)
        try:
            if (evidence / "teste.stdout.log").exists() or result["phase"] == "test":
                required.update(test_evidence(job, evidence, result))
            approve(required)
        except (OSError, ValueError) as error:
            save_json(evidence / "preservacao-pendente.json", {"reason": str(error)})
        return result["exitCode"]


if __name__ == "__main__":
    sys.exit(main())
