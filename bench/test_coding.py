import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import coding
from coding_tasks import TASKS, measure


class CodingTests(unittest.TestCase):
    def test_each_fixture_distinguishes_a_repair(self):
        good = ["(items + size - 1) // size", "max(0, min(b,d) - max(a,c))",
                "max(cents-discount, 0) * (100+tax) // 100", "(end-start+180)%360-180",
                "(status == 429 or 500 <= status < 600) and (safe or not sent)",
                "(1 if n >= 0 else -1) * ((abs(n) + d//2)//d)"]
        for task, answer in zip(TASKS, good, strict=True):
            with self.subTest(task=task.name):
                self.assertIsNotNone(task.check(task.broken))
                self.assertIsNone(task.check(f"```python\nreturn {answer}\n```"))

    def test_untrusted_output_is_data(self):
        for answer in ["__import__('os')", "1 if True else open('file')", "items.__class__",
                       "1 << 999999", "9**999999", "min(items, key=str)", "x=1", "1/2",
                       "items // 0", "[]", "1" * 600, "min(size)", "False"]:
            with self.subTest(answer=answer[:30]):
                self.assertIsNotNone(TASKS[0].check(answer))

    def test_feedback_is_bounded(self):
        ask = Mock(side_effect=[("items // size", {}), ("-(-items // size)", {})])
        row = measure(TASKS[0], ask)
        self.assertTrue(row["passed"])
        self.assertEqual(ask.call_count, 2)
        self.assertIn("Input (1, 5)", ask.call_args.args[0])
        self.assertNotIn("(11, 5)", ask.call_args.args[0])
        bad = Mock(return_value=("", {}))
        self.assertFalse(measure(TASKS[1], bad)["passed"])
        self.assertEqual(bad.call_count, 2)

    def test_small_single_slot_launch(self):
        args = coding.launch_args("server", "test.gguf", 13001, "file", 4096, "q8_0")
        for flag, expected in [("--host", "127.0.0.1"), ("-np", "1"), ("-c", "4096"),
                               ("--cache-type-k", "q8_0"), ("--cache-type-v", "q8_0"),
                               ("--api-key-file", "file")]:
            self.assertEqual(args[args.index(flag) + 1], expected)

    def test_grammar_is_only_applied_when_requested(self):
        response = {"choices": [{"message": {"content": "return 0"}, "finish_reason": "stop"}],
                    "usage": {"completion_tokens": 3}}
        with patch.object(coding, "request", return_value=response) as post:
            coding.chat(13001, "fixture", "Free form", 128)
            self.assertNotIn("grammar", post.call_args.args[-1])
            coding.chat(13001, "fixture", "Repair", 128, coding.REPAIR_GRAMMAR)
            body = post.call_args.args[-1]
            self.assertEqual(body["grammar"], coding.REPAIR_GRAMMAR)
            self.assertFalse(body["chat_template_kwargs"]["enable_thinking"])

    def test_existing_engine_uses_real_name_and_never_launches_a_server(self):
        response = {"choices": [{"message": {"content": "return 0"}}]}
        with (patch.object(coding.sys, "argv", ["coding.py", "local-engine", "--port", "8000"]),
              patch.object(coding.sys, "stdout", new_callable=io.StringIO) as stdout,
              patch.object(coding, "server") as launch,
              patch.object(coding, "request", return_value=response) as request):
            coding.main()
            launch.assert_not_called()
            port, key, path, body = request.call_args.args
            self.assertEqual((port, key, path), (8000, None, "/v1/chat/completions"))
            self.assertEqual(body["model"], "local-engine")
            self.assertNotIn("grammar", body)
            report = json.loads(stdout.getvalue())
            self.assertIsNone(report["median_decode_tps"])
            self.assertFalse(report["constrained"])
            self.assertEqual(report["total"], 6)

    def test_existing_engine_rejects_invalid_port_and_private_prompts(self):
        for flags in [["--port", "0"], ["--port", "8000", "--ask"], ["--key-file", "unused"]]:
            with (patch.object(coding.sys, "argv", ["coding.py", "model"] + flags),
                  patch.object(coding.sys, "stderr", io.StringIO()), self.assertRaises(SystemExit)):
                coding.main()

    def test_admission_refuses_large_model_or_pressure(self):
        coding.preflight(1024, 4096, 1, 2048)
        for args in [(1024, 4096, 2, 0), (2049, 4096, 1, 0), (7000, 13000, 1, 1025)]:
            with self.assertRaises(RuntimeError):
                coding.preflight(*args)

    def test_pressure_stops_just_the_child(self):
        for reading in [(2, 0), (1, 194)]:
            proc, event = Mock(), Mock()
            proc.poll.return_value = None
            event.wait.return_value = False
            stats = dict(swap_start_mib=1, swap_growth_mib=0)
            with patch.object(coding, "memory", return_value=reading):
                coding.watch(proc, event, stats)
            proc.terminate.assert_called_once()
            self.assertIn("stop", stats)

    def test_failure_cleans_up_child_and_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            model = Path(tmp) / "model.gguf"
            model.write_bytes(b"GGUF")
            proc = Mock()
            proc.poll.return_value = None
            with (patch.object(coding, "memory", return_value=(1, 0)),
                  patch.object(coding, "available_mib", return_value=8192),
                  patch.object(coding, "request", return_value={"status": "ok"}),
                  patch.object(coding.socket, "socket") as sock,
                  patch.object(coding.subprocess, "Popen", return_value=proc) as spawn):
                sock.return_value.__enter__.return_value.getsockname.return_value = ("127.0.0.1", 13001)
                with self.assertRaisesRegex(RuntimeError, "client failure"):
                    with coding.server(model, model, 4096, "q8_0", {}):
                        args = spawn.call_args.args[0]
                        key = Path(args[args.index("--api-key-file") + 1])
                        self.assertEqual(key.stat().st_mode & 0o777, 0o600)
                        self.assertNotIn(key.read_text(), args)
                        raise RuntimeError("client failure")
                proc.terminate.assert_called_once()
                self.assertFalse(key.exists())

    def test_report_counts_all_attempts_and_latency(self):
        answers = iter(["0", "-(-items // size)"] + ["0"] * 10)

        def ask(prompt, limit):
            return next(answers), {"seconds": 0.25, "tokens": 10, "decode_tps": 20}

        report = coding.benchmark(ask)
        self.assertEqual((report["first_pass"], report["solved"], report["total"]), (0, 1, 6))
        self.assertEqual(report["seconds"], 3.0)
        self.assertEqual(report["median_decode_tps"], 20)

    def test_lookup_honors_external_location_and_size(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bundle = root / "external/huggingface/pack"
            bundle.mkdir(parents=True)
            (root / "location.json").write_text(json.dumps({"path": str(root / "external")}))
            (bundle / "receipt.json").write_text(json.dumps({"logicalID": coding.PACKS["lfm"], "bytes": 4}))
            model = bundle / "model.gguf"
            model.write_bytes(b"GGUF")
            self.assertEqual(coding.weights("lfm", root), model)
            model.write_bytes(b"G")
            with self.assertRaises(ValueError):
                coding.weights("lfm", root)


if __name__ == "__main__":
    unittest.main()
