"""Offline regression tests. No model or access to the user's Noodle home required."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import bugfix
import bugfix_run as runner
from bugfix_cases import BUGS

FIXES = (
    "net = max(0, cents - discount)\nreturn net + (net * vat + 50) // 100",
    "if status == 200:\n    saved = 0\nelif status != 206 or start != saved:\n    return -1\n"
    "end = saved + received\nreturn end if end <= total else -1",
    "balance = 0\nfor amount in events:\n    balance = max(0, min(cap, balance + amount))\nreturn balance",
    "run = best = 0\nfor n in samples:\n    if n != -1:\n        run = run + 1 if n >= limit else 0\n"
    "        best = max(best, run)\nreturn best",
    "needed = (resident if resident else weights * 115 // 100) + 500\nreturn max(-1, free - needed)",
    "n = 0\nfor stamp in arrivals:\n    if now - lifetime < stamp <= now:\n        n += 1\nreturn n",
)
METRICS = dict(tokens=1024, seconds=50, decode_tps=20.48, finish="stop")


def fixed(i):
    return "def " + BUGS[i].signature + ":\n    " + FIXES[i].replace("\n", "\n    ")


class BugFixTests(unittest.TestCase):
    def test_each_original_fails_and_fixed_version_passes_all_six(self):
        self.assertEqual(len(BUGS), 6)
        for i, bug in enumerate(BUGS):
            with self.subTest(bug.name):
                self.assertEqual(len(bug.tests), 6)
                self.assertIn("expected", bugfix.check(bug, bug.source))
                self.assertIsNone(bugfix.check(bug, fixed(i)))
                self.assertIsNone(bugfix.check(bug, "<think>notes</think>\n```python\n" + fixed(i) + "\n```"))
                self.assertIsNotNone(bugfix.check(bug, "def " + bug.signature + ":\n    return " + str(bug.tests[0][1])))

    def test_disallowed_output_and_unbounded_work(self):
        for body in ("import os", "return open('test')", "return cents.__class__", "while True: pass",
                     "return 2**1000", "return 0 // 0", "return 'text'", "return (1, 2)", "return True"):
            self.assertIsNotNone(bugfix.check(BUGS[0], f"def {BUGS[0].signature}:\n    {body}"))
        self.assertIsNotNone(bugfix.check(BUGS[2], "def charge(events, cap):\n" +
                                         "".join("    " * i + "for n in events:\n" for i in range(1, 9))
                                         + "    " * 9 + "x = 1\n    return 7"))

    def test_replay_and_retry(self):
        rows = []
        for i, bug in enumerate(BUGS):
            def ask(prompt, limit):
                self.assertEqual(limit, 2048)
                if i == 0 or (i == 1 and "Unit test feedback" not in prompt):
                    return fixed(i), dict(METRICS, finish="length")
                return fixed(i), METRICS

            rows.append(bugfix.measure(bug, ask))
        self.assertEqual(bugfix.summary(rows)["outcomes"], [0, 2, 1, 1, 1, 1])
        self.assertEqual(bugfix.summary(rows)["solved"], 5)
        self.assertEqual(bugfix.summary(rows)["first_pass"], 4)
        with self.assertRaises(ValueError):
            bugfix.summary(rows[:-1])
        with self.assertRaises(ValueError):
            runner.aggregate({}, rows, [dict(stop="pressure")])
        rows[0]["attempts"][0]["error"] = None
        with self.assertRaises(ValueError):
            bugfix.summary(rows)

    def test_admission(self):
        self.assertEqual(runner.capacity(9752076384, False, 13000, 1, 0), 0)
        self.assertEqual(runner.capacity(9752076384, False, 11500, 1, 0), 99)
        for available, pressure, swap in [(13000, 2, 0), (8000, 1, 0), (14000, 1, 2000)]:
            with self.assertRaises(RuntimeError):
                runner.capacity(9752076384, False, available, pressure, swap)

    def test_engine_requests_have_the_same_budget_and_thinking(self):
        answer = {"choices": [{"message": {"content": fixed(0)}, "finish_reason": "stop"}],
                  "usage": {"completion_tokens": 101}, "timings": {"predicted_per_second": 25}}
        before = {"histograms": {"decode_time_seconds": {"count": 1, "sum": 1.0}}}
        after = {"histograms": {"decode_time_seconds": {"count": 2, "sum": 5.0}}}
        for send, replies in [(runner.runtime.chat, [answer]), (runner.runtime.mlx_chat, [before, answer, after])]:
            with patch.object(runner.runtime, "request", side_effect=replies) as request:
                text, metrics = send(1, "fixture", BUGS[0].prompt(), bugfix.LIMIT)
                self.assertEqual(text, fixed(0))
                self.assertEqual(metrics["decode_tps"], 25)
                body, = [call.args[3] for call in request.call_args_list if call.args[2] == "/v1/chat/completions"]
                self.assertEqual(body["max_tokens"], 2048)
                self.assertTrue(body["enable_thinking"])
                self.assertTrue(body["chat_template_kwargs"]["enable_thinking"])
                self.assertEqual((body["temperature"], body["seed"]), (0, 7))

    def test_missing_measurements_and_wrong_hash_do_not_count(self):
        with self.assertRaises(ValueError):
            bugfix.measure(BUGS[0], lambda prompt, limit: (fixed(0), dict(METRICS, tokens=2049)))
        with tempfile.TemporaryDirectory() as folder, contextlib.ExitStack() as stack:
            home = Path(folder)
            root = home / "models/mlx-serve/26.12.6"
            root.mkdir(parents=True)
            binary = root / "mlx-serve"
            binary.touch()
            stack.enter_context(patch.object(runner, "HOME", home))
            stack.enter_context(patch.object(runner, "verify_machine"))
            stack.enter_context(patch.object(runner, "files", return_value=[(binary, 5, "wrong")]))
            stack.enter_context(patch.object(runner.runtime, "memory", return_value=(1, 0)))
            stack.enter_context(patch.object(runner.runtime, "available_mib", return_value=13000))
            server = stack.enter_context(patch.object(runner.runtime, "server"))
            with self.assertRaisesRegex(ValueError, "digest"):
                runner.run("gemma", root)
            server.assert_not_called()
            self.assertFalse((home / "benchmarks").exists())

    def test_private_checkpoint_and_summary(self):
        seen = []

        @contextlib.contextmanager
        def server(binary, model, ctx, cache, session, **kwargs):
            def ask(prompt, limit):
                seen.append(prompt)
                return fixed(len(seen) - 1), METRICS
            yield ask
            session["peak_footprint"] = "1.5 GB"

        with tempfile.TemporaryDirectory() as folder, contextlib.ExitStack() as stack:
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            home = Path(folder)
            root = home / "models/llama-server/b13494"
            root.mkdir(parents=True)
            binary = root / "llama-server"
            binary.touch()
            pins = [(binary, 9752076384, runner.hashlib.sha256(b"").hexdigest())]
            stack.enter_context(patch.object(runner, "HOME", home))
            stack.enter_context(patch.object(runner, "verify_machine"))
            stack.enter_context(patch.object(runner, "files", return_value=pins))
            stack.enter_context(patch.object(runner.runtime, "memory", return_value=(1, 0)))
            stack.enter_context(patch.object(runner.runtime, "available_mib", return_value=13000))
            stack.enter_context(patch.object(runner.runtime, "server", server))
            with patch.object(runner.time, "monotonic", side_effect=[0, 0, 81]):
                runner.run("qwen4", root)
            output = home / "benchmarks/bugfix"
            self.assertFalse(output.exists())
            runner.run("qwen4", root)
            self.assertEqual(len(seen), 6)
            file, = output.glob("*.json")
            data = json.loads(file.read_text())
            self.assertNotIn("answer", file.read_text())
            self.assertEqual(data["report"]["solved"], 6)
            self.assertEqual(data["report"]["max_tokens"], 2048)
            self.assertEqual(data["report"]["suite"], bugfix.SUITE)


if __name__ == "__main__":
    unittest.main()
