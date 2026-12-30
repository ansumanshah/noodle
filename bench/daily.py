"""Run the M4 coding suite privately and export only verified public measurements."""
import argparse
import datetime
import fcntl
import hashlib
import http.client
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

import coding

HOME = Path(os.environ.get("NOODLE_HOME", Path.home() / ".noodle"))
MACHINE = {"hardware": "Mac16,10", "memory": 16 << 30, "chip": "Apple M4"}
ENGINES = {"llama.cpp": ("llama-server", r"b[0-9]{4,6}", "ggml-org/llama.cpp/releases/tag/"),
           "mlx-serve": ("mlx-serve", r"[0-9]{2}\.[0-9]{1,2}\.[0-9]{1,3}", "ddalcu/mlx-serve/releases/tag/v")}
DATA = "src/data/noodle-m4.json"


def machine():
    model, size, chip = coding.output("/usr/sbin/sysctl", "-n", "hw.model", "hw.memsize",
                                      "machdep.cpu.brand_string").splitlines()
    actual = dict(hardware=model, memory=int(size), chip=chip)
    if actual != MACHINE:
        raise ValueError("This series requires a 16 GiB M4 Mac mini")
    return dict(actual, macos=coding.output("/usr/bin/sw_vers", "-productVersion").strip())


def catalog(site):
    index = {}
    for model in json.loads((site / "src/data/models.json").read_text()):
        for url in model["sources"]:
            if re.fullmatch(r"https://huggingface.co/[\w.-]+/[\w.-]+", url):
                index.setdefault(url, set()).add(model["id"])
    return {url: next(iter(ids)) for url, ids in index.items() if len(ids) == 1}


def discover(site, index, installed):
    """Suggest current catalog packs. A listing does not grant permission to run code."""
    models = {m["id"]: m for m in json.loads((site / "src/data/models.json").read_text())}
    choices = []
    for url, model in index.items():
        info = models[model]
        size = info.get("q4_k_m_gb")
        if model in installed or not url.lower().endswith("-gguf") or not size or not 0 < size <= 6:
            continue
        choices.append((info.get("release") or "", model, size, url, info.get("engine_note") or ""))
    return sorted(choices, reverse=True)


def identify(receipt, index):
    repo, quant = receipt["logicalID"].removeprefix("hf.co/").rsplit(":", 1)
    base = "https://huggingface.co/" + repo
    rev, name = receipt["revision"], receipt["filename"]
    if (base not in index or not re.fullmatch(r"[a-zA-Z0-9._-]+", index[base])
            or not re.fullmatch(r"[0-9a-f]{40}", rev)
            or not re.fullmatch(r"sha256:[0-9a-f]{64}", receipt["sha256"])
            or not re.fullmatch(r"[A-Za-z0-9_.-]+\.gguf", name)
            or not re.fullmatch(r"[A-Za-z0-9_]{2,20}", quant)
            or quant.lower() not in name.lower() or "shards" in receipt or "projector" in receipt):
        raise ValueError("Unsupported or unverified model receipt")
    return index[base], quant, f"{base}/blob/{rev}/{name}"


def candidates(home, index):
    store = home / "models"
    loc = store / "location.json"
    root = Path(json.loads(loc.read_text())["path"]) if loc.exists() else store / "weights"
    for receipt in sorted((root / "huggingface").glob("*/receipt.json")):
        path = receipt.with_name("model.gguf")
        if any(p.is_symlink() for p in (receipt.parent, receipt, path)) or not path.is_file():
            continue
        try:
            r = json.loads(receipt.read_text())
            model, quant, _ = identify(r, index)
        except (KeyError, ValueError, TypeError):
            continue
        if path.stat().st_size != r["bytes"] or r["bytes"] > 8 << 30:
            continue
        for engine, (folder, pattern, _) in ENGINES.items():
            versions = [d for d in (store / folder).glob("*") if re.fullmatch(pattern, d.name)
                        and not d.is_symlink() and not (d / folder).is_symlink()
                        and (d / folder).is_file() and os.access(d / folder, os.X_OK)]
            if versions:
                latest = max(versions, key=lambda d: tuple(map(int, re.findall(r"\d+", d.name))))
                yield (model, engine, latest.name, "f16" if engine == "mlx-serve" else "q8_0", quant), (
                    path, r, latest / folder)


def footprint(value):
    match = re.fullmatch(r"([0-9]+(?:\.[0-9]+)?)\s*(MB|GB|KB)", value or "")
    if not match or float(match[1]) <= 0:
        raise ValueError("Missing macOS process peak")
    return round(float(match[1]) * {"GB": 1024, "MB": 1, "KB": 1 / 1024}[match[2]], 2)


def verify_report(report):
    rows = report["tasks"]
    if (report.get("constrained") is not False or report["context"] != 4096
            or report["cache"] not in ("q8_0", "f16") or "stop" in report
            or not 0 <= report["swap_growth_mib"] <= 192
            or len(rows) != len(coding.TASKS)):
        raise ValueError("Incomplete run or wrong benchmark settings")
    attempts = []
    for task, row in zip(coding.TASKS, rows, strict=True):
        if row["task"] != task.name or not 1 <= len(row["attempts"]) <= 2:
            raise ValueError("Unexpected coding task or retry count")
        for a in row["attempts"]:
            if (a["finish"] not in ("stop", "length") or not 1 <= a["tokens"] <= 128
                    or not math.isfinite(a["seconds"]) or a["seconds"] <= 0
                    or (a["tokens"] >= 8 and (not a["decode_tps"] or not 0 < a["decode_tps"] < 10000))):
                raise ValueError("Missing measurement")
            attempts.append(a)
    stream = iter(attempts)

    def replay(prompt, limit):
        a = next(stream, None)
        if not a:
            raise ValueError("Missing feedback attempt")
        return a["answer"], {k: a[k] for k in ("seconds", "tokens", "decode_tps", "finish")}

    scored = coding.benchmark(replay)
    if not scored["median_decode_tps"] or any(report[k] != v for k, v in scored.items()):
        raise ValueError("Inconsistent summary")


def public_row(raw, index):
    day, engine, receipt, report = raw["date"], raw["engine"], raw["receipt"], raw["report"]
    model, quant, url = identify(receipt, index)
    version = report["server"]
    if (any(raw[key] != val for key, val in MACHINE.items()) or engine not in ENGINES
            or not re.fullmatch(ENGINES[engine][1], version)
            or not re.fullmatch(r"\d{2}\.\d{1,2}(?:\.\d{1,2})?", raw["macos"])
            or report["model"] != receipt["logicalID"] or report["first_file_bytes"] != receipt["bytes"]
            or not 0 < receipt["bytes"] <= 8 << 30 or (engine == "mlx-serve" and report["cache"] != "f16")
            or datetime.date.fromisoformat(day) > datetime.date.today()):
        raise ValueError("Wrong hardware, date, runtime or weights")
    verify_report(report)
    return dict(date=day, model=model, engine=engine, version=version, macos=raw["macos"],
                quant=quant, cache=report["cache"], context=4096, weightBytes=receipt["bytes"],
                decodeTps=report["median_decode_tps"], peakFootprintMB=footprint(report["peak_footprint"]),
                swapGrowthMiB=report["swap_growth_mib"], firstPass=report["first_pass"],
                solved=report["solved"], total=report["total"], seconds=report["seconds"],
                sources=[url, "https://github.com/" + ENGINES[engine][2] + version])


def identity(row):
    return tuple(row[k] for k in ("date", "model", "engine", "version", "cache", "quant"))


def write_json(path, data):
    text = json.dumps(data, indent=2, allow_nan=False) + "\n"
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as out:
        out.write(text)
    Path(out.name).replace(path)


def export(site, records):
    target = site / DATA
    if target.is_symlink() or not target.resolve().is_relative_to(site.resolve()):
        raise ValueError("Invalid site data path")
    old = json.loads(target.read_text())
    by_key = {identity(row): row for row in old}
    if len(by_key) != len(old):
        raise ValueError("Duplicate public records")
    for row in records:
        if by_key.setdefault(identity(row), row) != row:
            raise ValueError("Conflicting record, preserving published data")
    if len(by_key) > len(old):
        write_json(target, sorted(by_key.values(), key=identity))
    return len(by_key) - len(old)


def measure(config, files, metadata, *, idle=None):
    model, engine, version, cache, quant = config
    path, receipt, binary = files
    coding.preflight((receipt["bytes"] + 1048575) >> 20, coding.available_mib(), *coding.memory())
    with path.open("rb") as src:
        if "sha256:" + hashlib.file_digest(src, "sha256").hexdigest() != receipt["sha256"]:
            raise ValueError("Weights failed verification")
    if idle and not idle():
        raise RuntimeError("Stopped for user activity")
    stats = dict(model=receipt["logicalID"], server=version, context=4096, cache=cache, constrained=False)
    with coding.server(binary, path, 4096, cache, stats, mlx=engine == "mlx-serve", idle=idle) as ask:
        stats.update(coding.benchmark(ask))
    return dict(metadata, receipt=receipt, report=stats, engine=engine)


def idle():
    devices = coding.output("/usr/sbin/ioreg", "-c", "IOHIDSystem", "-r", "-d", "1")
    times = re.findall(r'"HIDIdleTime"\s*=\s*(\d+)', devices)
    return bool(times) and min(map(int, times)) >= 900 * 10**9


def ready():
    if not idle() or coding.memory()[0] != 1:
        return False
    usage = coding.output("/bin/ps", "-A", "-o", "%cpu=").split()
    return bool(usage) and sum(map(float, usage)) <= 200


def measure_idle(archive, index, choices, history, meta):
    """One local measurement. The caller holds the same lock as manual runs and export."""
    done = {(identity(row)[1:], row["sources"][0]) for row in history}
    today = {identity(row)[1:] for row in history if row["date"] == meta["date"]}
    cooldown = archive / "cooldowns.json"
    failures = json.loads(cooldown.read_text()) if cooldown.is_file() else {}
    for key in sorted(choices, key=lambda k: (choices[k][1]["bytes"], k)):
        files = choices[key]
        receipt = files[1]
        source = identify(receipt, index)[2]
        tag = "|".join((*key, receipt["sha256"]))
        if key in today or (key, source) in done or failures.get(tag, 0) > time.time():
            continue
        if not ready():
            return "waiting for an idle Mac"
        try:
            coding.preflight((receipt["bytes"] + 1048575) >> 20, coding.available_mib(), *coding.memory())
        except RuntimeError:
            continue
        try:
            raw = measure(key, files, meta, idle=idle)
            if not idle():
                return "interrupted"
            row = public_row(raw, index)
        except (OSError, RuntimeError, ValueError, TypeError, KeyError, subprocess.SubprocessError,
                http.client.HTTPException) as exc:
            if "Stopped for" in str(exc) or not idle() or coding.memory()[0] != 1:
                return "interrupted"
            failures[tag] = time.time() + 7 * 86400
            write_json(cooldown, failures)
            return "deferred " + " ".join(key) + " " + type(exc).__name__
        write_json(archive / ("-".join(identity(row)) + ".json"), raw)
        return "measured " + " ".join(key)
    return "no new configuration fits"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("list", "discover", "run", "idle", "export"))
    parser.add_argument("site", type=Path)
    parser.add_argument("--limit", type=int, choices=range(1, 7))
    parser.add_argument("--model")
    parser.add_argument("--engine", choices=ENGINES)
    args = parser.parse_args()
    if args.action == "idle":
        if args.limit or args.model or args.engine:
            parser.error("idle selects one configuration automatically")
        if not ready():
            print("waiting for an idle Mac")
            return
    index = catalog(args.site)
    archive = HOME / "benchmarks/m4"
    archive.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock = (archive / ".lock").open("a")
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    day = datetime.date.today().isoformat()
    pattern = "????-??-??-*.json" if args.action in ("export", "idle") else day + "-*.json"
    records = [public_row(json.loads(p.read_text()), index) for p in sorted(archive.glob(pattern))]
    if args.action == "export":
        print(f"Added {export(args.site, records)} verified rows")
        return
    if args.action == "run":
        meta = dict(machine(), date=day)
    history = args.site / DATA
    rows = (json.loads(history.read_text()) if history.is_file() else []) + records
    if args.action == "idle":
        meta = dict(machine(), date=day)
        print(measure_idle(archive, index, dict(candidates(HOME, index)), rows, meta))
        return
    latest = {}
    for r in rows:
        key = identity(r)[1:]
        latest[key] = max(r["date"], latest.get(key, ""))
    choices = dict(candidates(HOME, index))
    if args.action == "discover":
        for release, model, size, url, note in discover(args.site, index, {key[0] for key in choices}):
            print(json.dumps(dict(release=release, model=model, catalogQ4GiB=size,
                                  sourceToVerify=url, engineNote=note)))
        return
    if not choices:
        raise ValueError("No installed engine and verified catalog model pair")
    completed = 0
    for key in sorted(choices, key=lambda k: (latest.get(k, ""), choices[k][1]["bytes"], k)):
        if (args.model and key[0] != args.model) or (args.engine and key[1] != args.engine):
            continue
        if args.action == "list":
            print(*key, latest.get(key, "new"))
            continue
        if latest.get(key) == day:
            continue
        try:
            raw = measure(key, choices[key], meta)
            row = public_row(raw, index)
            write_json(archive / ("-".join(identity(row)) + ".json"), raw)
            print(json.dumps(row), flush=True)
            completed += 1
            if completed >= (args.limit or 3):
                break
        except (KeyError, TypeError, ValueError, OSError, RuntimeError, http.client.HTTPException,
                subprocess.SubprocessError) as exc:
            print("Skipped", *key, str(exc), file=sys.stderr, flush=True)
            if coding.memory()[0] != 1 or "Stopped for" in str(exc):
                break
    if args.action == "run" and not completed and not records:
        raise SystemExit("No complete measurements today. Leave the site unchanged.")


if __name__ == "__main__":
    main()
