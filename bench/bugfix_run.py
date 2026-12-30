"""Run one pinned pack on an M4 Mac mini. Standard library only, Python 3.11+."""
import argparse
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import time

import bugfix
import bugfix_runtime as runtime

PACKS = {
    "qwen4": "hf.co/unsloth/Qwen4-35B-A3B-GGUF:UD-IQ1_S",
    "inkling": "hf.co/unsloth/Inkling-2-Mini-GGUF:UD-IQ2_XXS",
    "gemma": "gemma4-e4b",
    "glimmer": "hf.co/bartowski/Muse-Glimmer-1.5-30B-GGUF:IQ2_XXS",
    "gemma12": "gemma4-12b",
}
HOME = Path(os.environ.get("NOODLE_HOME", Path.home() / ".noodle"))
CHIP = dict(hardware="Mac16,10", chip="Apple M4", memory=16 << 30)


def verify_machine():
    model, chip, size = runtime.output("/usr/sbin/sysctl", "-n", "hw.model", "machdep.cpu.brand_string",
                                       "hw.memsize").splitlines()
    if dict(hardware=model, chip=chip, memory=int(size)) != CHIP:
        raise RuntimeError("Requires a 16 GB M4 Mac mini")


def files(alias, root):
    folder = Path(__file__).resolve().parents[1] / "Sources/NoodleCLI/Commands/Models"
    name = "ModelCatalog.swift" if alias.startswith("gemma") else "ModelCatalog+Large.swift"
    entry = (folder / name).read_text().split(f'"{PACKS[alias]}": Entry(', 1)[1].split("], license:", 1)[0]
    pins = re.findall(r'File\(name: "([^"]+)", bytes: ([\d_]+),\s*sha256: "sha256:([a-f0-9]{64})"', entry)
    if not pins or len(pins) != entry.count("File(name:"):
        raise ValueError("Missing catalog pins")
    result = []
    for relative, size, digest in pins:
        path = root / Path(relative).name
        if path.is_symlink() or not path.is_file() or path.stat().st_size != int(size):
            raise ValueError(f"Check weights for {alias}: {path.name}")
        result.append((path, int(size), digest))
    if alias.startswith("gemma") and set(root.iterdir()) != {p for p, _, _ in result}:
        raise ValueError("Expected an exact MLX pack")
    return result


def idle():
    values = re.findall(r'"HIDIdleTime"\s*=\s*(\d+)', runtime.output("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-r", "-d", "1"))
    return bool(values) and min(map(int, values)) >= 900 * 10**9


def capacity(size, mlx, available, level, swap):
    required = (size + 1048575) // 1048576 + 2048
    if level != 1 or available < required or (size >= 6 << 30 and swap > 1024):
        raise RuntimeError(f"Deferred: need {required} MiB, have {available} MiB, pressure {level}, swap {swap:.0f} MiB")
    if mlx:
        return None
    return 0 if available * (1 << 20) >= size + (3 << 30) and size + (1 << 30) <= (16 << 30) // 3 * 2 else 99


def write(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        json.dump(obj, f, indent=2, allow_nan=False)
    Path(f.name).replace(path)


def aggregate(stats, rows, sessions):
    if not sessions or any("stop" in s or not 0 <= s["swap_growth_mib"] <= 192 for s in sessions):
        raise ValueError("Unsafe or incomplete measurement")
    peaks = []
    for session in sessions:
        match = re.fullmatch(r"([\d.]+) (GB|MB)", session["peak_footprint"] or "")
        if not match or not 0 < float(match[1]) < 100000:
            raise ValueError("Missing memory reading")
        peaks.append(float(match[1]) * (1024 if match[2] == "GB" else 1))
    return dict(stats, **bugfix.summary(rows), peak_footprint=f"{max(peaks):.2f} MB",
                swap_growth_mib=max(s["swap_growth_mib"] for s in sessions))


def run(alias, root, *, check=False, idle_only=False):
    verify_machine()
    pins = files(alias, root)
    mlx = alias.startswith("gemma")
    first, size, _ = pins[0]
    total = sum(n for _, n, _ in pins)
    resident = total if mlx else size
    version = "26.12.6" if mlx else "b13494"
    engine = "mlx-serve" if mlx else "llama.cpp"
    exe = "mlx-serve" if mlx else "llama-server"
    binary = HOME / "models" / exe / version / exe
    if not binary.is_file():
        raise RuntimeError(f"Missing {engine} {version}")
    capacity(resident, mlx, runtime.available_mib(), *runtime.memory())
    if check:
        print(alias, "ready for verification and inference")
        return
    if idle_only and not idle():
        raise RuntimeError("Deferred: Mac in use")
    next_check = time.monotonic() + 0.5
    for path, _, digest in pins:
        with path.open("rb") as f:
            sha = hashlib.sha256()
            while block := f.read(8 << 20):
                sha.update(block)
                if idle_only and time.monotonic() >= next_check:
                    if not idle() or runtime.memory()[0] != 1:
                        raise RuntimeError("Deferred: Mac in use or memory busy")
                    next_check = time.monotonic() + 0.5
            if sha.hexdigest() != digest:
                raise ValueError(f"Catalog digest mismatch for {path.name}")
    pressure, swap = runtime.memory()
    layers = capacity(resident, mlx, runtime.available_mib(), pressure, swap)
    stats = dict(model=PACKS[alias], server=version, first_file_bytes=size, context=4096, constrained=False,
                 cache="default" if mlx else "q8_0", thinking=True, cpu_moe=layers, temperature=0, seed=7)
    folder = HOME / "benchmarks"
    private = folder / "private" / bugfix.SUITE / f"{alias}-{version}-{layers}.json"
    rows, sessions = [], []
    if private.exists():
        prior = json.loads(private.read_text())
        if prior["settings"] == stats:
            rows, sessions = prior["tasks"], prior["sessions"]
    if len(rows) < len(bugfix.BUGS):
        if idle_only and not idle():
            raise RuntimeError("Deferred: Mac in use")
        session = dict(cpu_moe=layers, swap_start_mib=swap, swap_growth_mib=0)
        start = time.monotonic()
        with runtime.server(binary, root if mlx else first, 4096, stats["cache"], session,
                            mlx=mlx, idle=idle if idle_only else None) as ask:
            for bug in bugfix.BUGS[len(rows):]:
                rows.append(bugfix.measure(bug, ask))
                if time.monotonic() - start > 80:
                    break
        sessions.append(session)
        write(private, dict(settings=stats, tasks=rows, sessions=sessions))
    if len(rows) < len(bugfix.BUGS):
        print(alias, len(rows), "of", len(bugfix.BUGS), "complete, rerun to resume")
        return
    report = aggregate(stats, rows, sessions)
    day = datetime.date.fromtimestamp(private.stat().st_mtime).isoformat()
    record = dict(CHIP, date=day, engine=engine, report=report, packBytes=total,
                  receipt=dict(logicalID=PACKS[alias], bytes=size))
    write(folder / "bugfix" / f"{day}-{alias}-{version}-{layers}.json", record)
    print(alias, report["solved"], "solved,", report["first_pass"], "first try")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("alias", choices=PACKS)
    parser.add_argument("weights", type=Path, help="Folder containing the exact catalog files")
    parser.add_argument("--idle-only", action="store_true")
    parser.add_argument("--check", action="store_true", help="Check files, machine, engine and memory without inference")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        if args.check:
            run(args.alias, args.weights, check=True)
        else:
            folder = HOME / "benchmarks/m4"
            folder.mkdir(parents=True, exist_ok=True)
            with (folder / ".lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                run(args.alias, args.weights, idle_only=args.idle_only)
    except (RuntimeError, OSError, ValueError) as error:
        raise SystemExit(str(error)) from error
