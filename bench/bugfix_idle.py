"""One launchd tick. No model stays resident between runs. Publishing retries independently."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time

import bugfix_batch
import bugfix_run as runner


def pending(folder, worker):
    results = folder / "m4-bugfix.json"
    if not results.is_file():
        return False
    receipt = worker / "publication.json"
    published = json.loads(receipt.read_text()).get("published") if receipt.exists() else None
    return published != hashlib.sha256(results.read_bytes()).hexdigest()


def retire(worker):
    job = worker / "dev.getnoodle.bugfix.plist"
    registered = Path.home() / "Library/LaunchAgents" / job.name
    if registered.is_file() and not registered.is_symlink() and registered.read_bytes() == job.read_bytes():
        registered.unlink()
        subprocess.run(["/bin/launchctl", "bootout", f"gui/{os.getuid()}/dev.getnoodle.bugfix"], check=False)


def tick(worker, folder):
    def record(message, **metrics):
        runner.write(worker / "readiness.json", dict(status=message, checked=int(time.time()), **metrics))

    config = json.loads((worker / "config.json").read_text())
    queue = str(Path.home() / ".local/bin/build-queue")
    vault = Path(config["mount"])
    if not runner.idle():
        return record("waiting for 15 minutes without input")
    if not vault.is_mount():
        return record("waiting for model volume")
    pressure, swap = runner.runtime.memory()
    if pressure != 1:
        return record("waiting for normal memory pressure", pressure=pressure)
    volume = plistlib.loads(subprocess.check_output(["/usr/sbin/diskutil", "info", "-plist", str(vault)], timeout=10))
    if volume["VolumeUUID"] != config["volume"]:
        record("wrong model volume")
        raise RuntimeError("Unexpected benchmark volume")
    if subprocess.run([queue, "--status"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10).returncode:
        return record("waiting for build queue")
    cpu = sum(float(n) for n in runner.runtime.output("/bin/ps", "-A", "-o", "%cpu=").split())
    if cpu > 200:
        return record("waiting for CPU load to fall", cpu_percent=round(cpu, 1))
    python = [sys.executable, "-E", "-s", "-B"]
    batch = [*python, str(worker / "bench/bugfix_batch.py"), str(worker / "paths.json")]
    record("checking model access and memory")
    try:
        check = subprocess.run([*batch, "--check"], capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return record("model preflight timed out before taking a build slot")
    if check.returncode:
        return record("benchmark lock or preflight failed", code=check.returncode)
    if "ready for " not in check.stdout and ("Permission denied" in check.stderr or "Operation not permitted" in check.stderr):
        record("model file access denied")
        if not pending(folder, worker):
            return
    code = 0
    if "ready for " in check.stdout:
        record("starting benchmark")
        code = subprocess.run([queue, "--solo", "--timeout", "2", *batch], check=False).returncode
    status = json.loads((folder / "bugfix-status.json").read_text())
    if pending(folder, worker):
        record("website update pending")
        if not runner.idle() or runner.runtime.memory()[0] != 1:
            return
        env = dict(os.environ, PATH=os.pathsep.join([*config["toolPaths"], os.environ["PATH"]]))
        subprocess.run([queue, "--timeout", "2", *python, str(worker / "bench/bugfix_publish.py")], env=env, check=False)
        if pending(folder, worker):
            return
    if code:
        return record("benchmark interrupted or queue unavailable", code=code)
    record(status["status"], available_mib=runner.runtime.available_mib(), swap_mib=swap)
    if (status["status"] == "complete" and set(status["complete"]) == set(bugfix_batch.FAMILIES)
            and (folder / "m4-bugfix.json").is_file()):
        retire(worker)


if __name__ == "__main__":
    os.umask(0o077)
    tick(Path(__file__).resolve().parents[1], runner.HOME / "benchmarks")
