"""Replay local coding results before writing Noodle's shared, answer-free benchmark data."""
import datetime
import json
from pathlib import Path
import re

import bugfix
import bugfix_run as runner

DEST = Path(__file__).resolve().parents[1] / "app/Sources/NoodleApp/Resources/m4-bugfix.json"
# Exact file and pack sizes, including the separate Qwen n-gram shard.
SIZES = {
    "qwen4": (9_752_076_384, 21_272_334_624),
    "inkling": (8_486_237_632, 8_486_237_632),
    "gemma": (17_336, 5_179_239_349),
    "gemma-gguf": (4_977_171_584, 4_977_171_584),
}


def verified(folder, file):
    raw = json.loads(file.read_text())
    day = datetime.date.fromisoformat(raw["date"]).isoformat()
    alias = next(k for k in SIZES if runner.PACKS[k] == raw["receipt"]["logicalID"])
    mlx = alias == "gemma"
    first, total = SIZES[alias]
    version = "26.12.6" if mlx else "b13494"
    engine = "mlx-serve" if mlx else "llama.cpp"
    profile = file.stem.removeprefix(f"{day}-{alias}-{version}-")
    if profile not in (("None",) if mlx else ("0", "99", "mapped-cpu")):
        raise ValueError("Unexpected profile")
    settings = dict(model=runner.PACKS[alias], server=version, first_file_bytes=first, context=4096,
                    constrained=False, cache="default" if mlx else "q8_0", thinking=True,
                    cpu_moe=int(profile) if profile.isdigit() else None, temperature=0, seed=7)
    if profile == "mapped-cpu":
        settings["mapped_cpu"] = True
    private = folder / "private" / bugfix.SUITE / f"{alias}-{version}-{profile}.json"
    checkpoint = json.loads(private.read_text())
    if checkpoint["settings"] != settings or any(
        s["cpu_moe"] != settings["cpu_moe"] or s.get("mapped_cpu", False) != settings.get("mapped_cpu", False)
        for s in checkpoint["sessions"]
    ):
        raise ValueError("Inconsistent settings")
    report = runner.aggregate(settings, checkpoint["tasks"], checkpoint["sessions"])
    expected = dict(runner.CHIP, date=day, engine=engine, report=report, packBytes=total,
                    receipt=dict(logicalID=settings["model"], bytes=first))
    if expected != raw:
        raise ValueError("Summary differs from replay")
    return expected


def export(folder, dest):
    records = []
    for file in sorted((folder / "bugfix").glob("20*.json")):
        if re.fullmatch(r"\d{4}-\d{2}-\d{2}-(qwen4|inkling|gemma|gemma-gguf)-(b13494|26\.12\.6)-.+", file.stem):
            records.append(verified(folder, file))
    if not records:
        raise ValueError("No completed runs to export")
    prior = json.loads(dest.read_text()) if dest.exists() else []
    if any(record not in records for record in prior):
        raise ValueError("Refusing to drop previously published results")
    dest.write_text(json.dumps(records, indent=2, allow_nan=False) + "\n")
    print(f"Replayed {len(records)} complete runs")


if __name__ == "__main__":
    runner.verify_machine()
    export(runner.HOME / "benchmarks", DEST)
