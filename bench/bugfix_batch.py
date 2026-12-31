"""Resume one unfinished M4 coding benchmark during an idle window."""
import argparse
import contextlib
import fcntl
import io
import json
import os
import sys
from pathlib import Path
import time

import bugfix_export
import bugfix_run as runner

FAMILIES = ("frog", "dory", "gemma", "inkling", "qwen4")


def completed(folder):
    if not any(file for alias in bugfix_export.SIZES for file in (folder / "bugfix").glob(f"20*-{alias}-*.json")):
        return set()
    dest = folder / "m4-bugfix.json"
    bugfix_export.export(folder, dest)
    models = {row["report"]["model"] for row in json.loads(dest.read_text())}
    return {key.split("-")[0] for key in bugfix_export.SIZES if runner.PACKS[key] in models}


def choose(paths, done, previous=None):
    order = list(FAMILIES)
    if previous in order:
        offset = order.index(previous) + 1
        order = order[offset:] + order[:offset]
    for family in order:
        if family in done:
            continue
        for mapped in (False, True):
            alias = "gemma-gguf" if family == "gemma" and mapped else family
            if not paths.get(alias) or not Path(paths[alias]).is_dir():
                continue
            root = Path(paths[alias])
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    runner.run(alias, root, check=True, mapped_cpu=mapped)
            except (RuntimeError, OSError, ValueError) as error:
                if not str(error).startswith("Deferred:"):
                    print(f"{alias} unavailable: {error}", file=sys.stderr)
                continue
            return alias, root, mapped
    return None


def tick(folder, paths, check):
    status = folder / "bugfix-status.json"
    last = json.loads(status.read_text()).get("last") if status.exists() else None
    done = completed(folder)

    def state(message):
        runner.write(status, dict(status=message, complete=sorted(done), last=last, checked=int(time.time())))
        print(message)

    if len(done) == len(FAMILIES):
        return state("complete")
    if not runner.idle():
        return state("waiting for 15 minutes without input")
    selected = choose(paths, done, last)
    if not selected:
        return state("waiting for weights or memory")
    alias, root, mapped = selected
    if check:
        return state("ready for " + alias)
    last = alias.split("-")[0]
    state("running " + alias)
    try:
        runner.run(alias, root, idle_only=True, mapped_cpu=mapped)
    except RuntimeError as error:
        if str(error).startswith(("Deferred:", "Stopped for")):
            return state(str(error))
        raise
    done = completed(folder)
    state("complete" if len(done) == len(FAMILIES) else "waiting for next window")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("config", type=Path, help="Private JSON object mapping aliases to Vault pack folders")
    parser.add_argument("--check", action="store_true", help="Only check status and readiness")
    args = parser.parse_args()
    os.umask(0o077)
    runner.verify_machine()
    folder = runner.HOME / "benchmarks"
    (folder / "m4").mkdir(parents=True, exist_ok=True)
    with (folder / "m4/.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        tick(folder, json.loads(args.config.read_text()), args.check)
