import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import coding
import daily


REPO = "https://huggingface.co/example/Small-GGUF"
INDEX = {REPO: "small"}


def raw():
    receipt = dict(logicalID="hf.co/example/Small-GGUF:Q4_K_M", filename="small-Q4_K_M.gguf",
                   bytes=4, sha256="sha256:" + "a" * 64, revision="b" * 40)
    report = dict(constrained=False, cache="q8_0", context=4096, server="b13865",
                  model=receipt["logicalID"], first_file_bytes=4, peak_footprint="246 MB",
                  swap_growth_mib=0)
    report.update(coding.benchmark(lambda p, n: ("return 0", dict(seconds=.4, tokens=9,
                                                                  decode_tps=20, finish="stop"))))
    return dict(daily.MACHINE, date="2026-01-01", engine="llama.cpp", receipt=receipt,
                macos="27.3.1", report=report)


class DailyTests(unittest.TestCase):
    def test_idle_requires_all_devices_and_normal_load(self):
        for times, pressure, cpu, expected in [([], 1, "0", False), ([900, 12], 1, "0", False),
                                               ([900], 2, "1", False), ([900], 1, "100 102", False),
                                               ([901, 900], 1, "50 10", True)]:
            devices = "\n".join(f'"HIDIdleTime" = {t * 10**9}' for t in times)
            with (patch.object(coding, "output", side_effect=[devices, cpu]),
                  patch.object(coding, "memory", return_value=(pressure, 0))):
                self.assertEqual(daily.ready(), expected)

    def test_input_terminates_the_child_and_discards_its_measurement(self):
        event, proc = Mock(), Mock()
        event.wait.return_value = False
        proc.poll.return_value = None
        stats = {"swap_start_mib": 0, "swap_growth_mib": 0}
        with patch.object(coding, "memory", return_value=(1, 0)):
            coding.watch(proc, event, stats, lambda: False)
        self.assertEqual(stats["stop"], "user activity")
        proc.terminate.assert_called_once()

    def test_idle_rechecks_only_new_revisions_and_engines(self):
        data = raw()
        row = daily.public_row(data, INDEX)
        key = daily.identity(row)[1:]
        files = (None, data["receipt"], None)
        with (tempfile.TemporaryDirectory() as tmp, patch.object(daily, "ready", return_value=True),
              patch.object(coding, "memory", return_value=(1, 0)),
              patch.object(coding, "available_mib", return_value=8192),
              patch.object(daily, "idle", return_value=False) as idle,
              patch.object(daily, "measure", return_value=data) as measure):
            root = Path(tmp)
            def tick(k=key, f=files, history=(row,), date="2026-01-02"):
                return daily.measure_idle(root, INDEX, {k: f}, history, dict(date=date))
            self.assertEqual(tick(), "no new configuration fits")
            revised = (None, dict(files[1], revision="c" * 40), None)
            self.assertEqual(tick(f=revised, date=row["date"]), "no new configuration fits")
            measure.assert_not_called()
            self.assertEqual(tick(f=revised), "interrupted")
            self.assertEqual(tick(k=(*key[:2], "b13555", *key[3:])), "interrupted")
            self.assertEqual(list(root.iterdir()), [])
            idle.return_value = True
            self.assertTrue(tick(history=(), date=row["date"]).startswith("measured "))
            self.assertEqual(json.loads(next(root.glob("*.json")).read_text()), data)
            measure.side_effect = RuntimeError("bad runtime")
            self.assertTrue(tick(f=revised).startswith("deferred "))
            self.assertEqual(tick(f=revised), "no new configuration fits")

    def test_recheck_preserves_zero_score_without_raw_data(self):
        data = raw()
        data["report"]["private"] = "secret"
        row = daily.public_row(data, INDEX)
        self.assertEqual((row["firstPass"], row["solved"], row["total"]), (0, 0, 6))
        self.assertEqual((row["seconds"], row["decodeTps"], row["peakFootprintMB"]), (4.8, 20, 246))
        self.assertEqual(len(row), 17)
        self.assertNotIn("secret", json.dumps(row))
        self.assertNotIn("return 0", json.dumps(row))
        self.assertIn("/blob/" + "b" * 40, row["sources"][0])

    def test_invalid_hardware_source_and_incomplete_runs_never_export(self):
        for obj, key, val in [(None, "memory", 24 << 30), (None, "chip", "Apple M4 Pro"),
                              ("report", "peak_footprint", None), ("report", "constrained", True),
                              ("report", "first_pass", 6), ("report", "swap_growth_mib", 200),
                              ("report", "server", "/tmp/local"), ("report", "tasks", []),
                              ("receipt", "revision", "main"), ("receipt", "filename", "../Q4_K_M.gguf")]:
            data = raw()
            (data[obj] if obj else data)[key] = val
            with self.subTest(key=key), self.assertRaises(ValueError):
                daily.public_row(data, INDEX)

    def test_replay_detects_forged_answer_and_missing_timing(self):
        for key, val in (("answer", "-(-items // size)"), ("decode_tps", None),
                         ("finish", "error"), ("seconds", float("nan"))):
            data = raw()
            data["report"]["tasks"][0]["attempts"][0][key] = val
            with self.assertRaises(ValueError):
                daily.public_row(data, INDEX)

    def test_data_merge_is_idempotent_and_conflicts_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / daily.DATA
            target.parent.mkdir(parents=True)
            target.write_text("[]")
            row = daily.public_row(raw(), INDEX)
            self.assertEqual(daily.export(root, [row]), 1)
            self.assertEqual(daily.export(root, [row]), 0)
            with self.assertRaises(ValueError):
                daily.export(root, [dict(row, solved=6)])
            self.assertEqual(json.loads(target.read_text()), [row])

    def test_engine_discovery_requires_catalog_source_and_stable_installed_runtime(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            store = root / "models"
            bundle = store / "weights/huggingface/pack"
            bundle.mkdir(parents=True)
            (bundle / "model.gguf").write_bytes(b"GGUF")
            (bundle / "receipt.json").write_text(json.dumps(raw()["receipt"]))
            for version in ("b9999", "b13865", "beta"):
                exe = store / "llama-server" / version / "llama-server"
                exe.parent.mkdir(parents=True)
                exe.touch(mode=0o700)
            self.assertEqual(list(daily.candidates(root, {})), [])
            self.assertEqual(list(dict(daily.candidates(root, INDEX))),
                             [("small", "llama.cpp", "b13865", "q8_0", "Q4_K_M")])

    def test_discovery_excludes_installed_large_and_ambiguous_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "src/data/models.json"
            path.parent.mkdir(parents=True)
            rows = [dict(id=name, sources=["https://huggingface.co/example/" + repo + "-GGUF"],
                         q4_k_m_gb=size, release="2026-12")
                    for name, repo, size in [("new", "pack", 4), ("have", "old", 3), ("large", "big", 9),
                                             ("x", "ambiguous", 2), ("y", "ambiguous", 2)]]
            rows[0]["engine_note"] = "Needs a custom runtime"
            path.write_text(json.dumps(rows))
            self.assertEqual(daily.discover(root, daily.catalog(root), {"have"}),
                             [("2026-12", "new", 4, "https://huggingface.co/example/pack-GGUF",
                               "Needs a custom runtime")])

    def test_isolated_mlx_histogram(self):
        def hist(count):
            return {"histograms": {"decode_time_seconds": {"count": count, "sum": count * .25}}}
        for count in (1, 2, 3):
            with (patch.object(coding, "request", side_effect=[hist(1), hist(count)]),
                  patch.object(coding, "chat", return_value=("return 0", {"tokens": 11}))):
                if count == 2:
                    self.assertEqual(coding.mlx_chat(10000, "test", "fixture", 128)[1]["decode_tps"], 40)
                else:
                    with self.assertRaises(RuntimeError):
                        coding.mlx_chat(10000, "test", "fixture", 128)


if __name__ == "__main__":
    unittest.main()
