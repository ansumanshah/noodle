"""Run a single local GGUF with a small cache. See models-README.md."""
import argparse
import contextlib
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time

from coding_tasks import TASKS, measure
from model_bench import read_key

PACKS = {"lfm": "hf.co/LiquidAI/LFM3-1.7B-GGUF:Q4_K_M",
         "nanbeige": "hf.co/Nanbeige/Nanbeige4.3-3B-GGUF:Q4_K_M"}
PIN = "b13865"


def weights(model, store):
    if model not in PACKS:
        path = Path(model).expanduser().resolve()
        if path.is_file() and path.suffix == ".gguf":
            return path
        raise ValueError("Expected an installed alias or a path to a GGUF file")
    location = store / "location.json"
    root = Path(json.loads(location.read_text())["path"]) if location.exists() else store / "weights"
    for receipt in (root / "huggingface").glob("*/receipt.json"):
        if receipt.is_symlink() or receipt.parent.is_symlink():
            continue
        data = json.loads(receipt.read_text())
        file = receipt.with_name("model.gguf")
        if (data.get("logicalID") == PACKS[model] and not file.is_symlink()
                and file.is_file() and file.stat().st_size == data.get("bytes")):
            return file
    raise ValueError(f"Missing installed weights for {PACKS[model]}")


def output(*args):
    return subprocess.check_output(args, text=True, timeout=5)


def memory():
    pressure, swap = output("/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level",
                            "vm.swapusage").splitlines()
    return int(pressure), float(re.search(r"used\s*=\s*([0-9.]+)M", swap)[1])


def available_mib():
    total = int(output("/usr/sbin/sysctl", "-n", "hw.memsize"))
    stats = output("/usr/bin/vm_stat")
    page = int(re.search(r"page size of (\d+)", stats)[1])
    counts = dict((k, int(v)) for k, v in re.findall(r"^([^:\n]+):\s+(\d+)", stats, re.M))
    used = (max(0, counts["Anonymous pages"] - counts["Pages purgeable"])
            + counts["Pages wired down"] + counts["Pages occupied by compressor"])
    return (total - used * page) // (1 << 20)


def preflight(mib, available, pressure, swap):
    if pressure != 1 or (mib >= 6144 and swap > 1024):
        raise RuntimeError("Memory busy. Large runs need normal pressure and at most 1 GiB swap.")
    if available < mib + 2048:
        raise RuntimeError(f"Need {mib + 2048} MiB available, found {available} MiB. Skipping load.")


def launch_args(binary, model, port, key, ctx, cache):
    return [str(binary), "-m", str(model), "--alias", "coding", "--host", "127.0.0.1",
            "--port", str(port), "--api-key-file", str(key), "-c", str(ctx), "-np", "1",
            "-b", "256", "-ub", "128", "-ngl", "999", "-fa", "on", "--jinja", "--load-mode", "mmap",
            "--cache-type-k", cache, "--cache-type-v", cache, "--cache-ram", "64",
            "-ot", "per_layer_token_embd=CPU", "--no-webui"]


def request(port, key, path, body=None, timeout=90):
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)) as conn:
        headers = {"Content-Type": "application/json"}
        if key:
            headers["Authorization"] = "Bearer " + key
        conn.request("GET" if body is None else "POST", path,
                     body=None if body is None else json.dumps(body), headers=headers)
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Local server returned HTTP {response.status} for {path}")
        return json.loads(response.read(1 << 20))


# Constrain the shape of the repair without supplying any part of its logic.
REPAIR_GRAMMAR = r'''root ::= "return " [a-zA-Z0-9_()+*/%<>=!, -]+ "\n"?'''


def chat(port, key, prompt, limit, grammar=None, model="coding"):
    start = time.monotonic()
    body = {
        "model": model, "messages": [{"role": "user", "content": prompt}],
        "temperature": 0, "seed": 7, "max_tokens": limit,
        "chat_template_kwargs": {"enable_thinking": False}, "enable_thinking": False}
    if grammar:
        body["grammar"] = grammar
    response = request(port, key, "/v1/chat/completions", body)
    choice = response["choices"][0]
    return choice["message"].get("content") or "", {
        "seconds": round(time.monotonic() - start, 3),
        "tokens": (response.get("usage") or {}).get("completion_tokens"),
        "decode_tps": (response.get("timings") or {}).get("predicted_per_second"),
        "finish": choice.get("finish_reason")}


def watch(proc, done, stats, idle=None):
    while not done.wait(0.5) and proc.poll() is None:
        try:
            level, swap = memory()
            stats["swap_growth_mib"] = max(stats["swap_growth_mib"], round(swap - stats["swap_start_mib"], 2))
            if idle and not idle():
                stats["stop"] = "user activity"
            elif level == 1 and stats["swap_growth_mib"] <= 192:
                continue
            else:
                stats["stop"] = f"memory pressure {level}, swap growth {stats['swap_growth_mib']} MiB"
        except Exception:
            stats["stop"] = "memory monitor unavailable"
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
        return


def mlx_args(binary, model, port, tmp, ctx):
    folder = Path(tmp) / "models" / "coding"
    folder.mkdir(parents=True)
    (folder / "model.gguf").symlink_to(model.resolve())
    return [str(binary), "--model-dir", str(folder.parent), "--serve", "--host", "127.0.0.1",
            "--port", str(port), "--api-key-env", "NOODLE_MODEL_API_KEY", "--api-key-strict",
            "--ctx-size", str(ctx), "--max-concurrent", "1", "--prefix-cache-mem", "64MB",
            "--llama-cache-entries", "1", "--no-plugins", "--log-file", "off", "--metrics"]


def mlx_chat(port, key, prompt, limit):
    def histogram():
        return request(port, key, "/metrics.json")["histograms"]["decode_time_seconds"]

    before = histogram()
    answer, detail = chat(port, key, prompt, limit)
    after = histogram()
    elapsed = after["sum"] - before["sum"]
    if after["count"] != before["count"] + 1 or elapsed <= 0 or not detail["tokens"]:
        raise RuntimeError("Missing per-request mlx-serve decode measurement")
    detail["decode_tps"] = (detail["tokens"] - 1) / elapsed
    return answer, detail


@contextlib.contextmanager
def server(binary, model, ctx, cache, stats, *, mlx=False, idle=None):
    size = model.stat().st_size
    if not binary.is_file():
        raise ValueError(f"Missing llama-server {PIN}. Specify --server.")
    with model.open("rb") as stream:
        if stream.read(4) != b"GGUF":
            raise ValueError("Invalid GGUF header")
    pressure, swap = memory()
    available = available_mib()
    preflight((size + 1048575) >> 20, available, pressure, swap)
    stats.update(available_start_mib=available, first_file_bytes=size, swap_start_mib=swap, swap_growth_mib=0)
    with tempfile.TemporaryDirectory(prefix="coding-") as tmp:
        file = Path(tmp) / "key"
        key = secrets.token_hex(32)
        file.write_text(key)
        file.chmod(0o600)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        start = time.monotonic()
        done = threading.Event()
        env = {"HOME": tmp, "TMPDIR": tmp, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
        if mlx:
            if cache != "f16":
                raise ValueError("mlx-serve GGUF uses the default f16 cache")
            env["NOODLE_MODEL_API_KEY"] = key
            args = mlx_args(binary, model, port, tmp, ctx)
        else:
            args = launch_args(binary, model, port, file, ctx, cache)
        with (Path(tmp) / "server.log").open("w") as log:
            proc = subprocess.Popen(args,
                                    env=env, cwd=tmp, stdout=log, stderr=log, stdin=subprocess.DEVNULL)
            guard = threading.Thread(target=watch, args=(proc, done, stats, idle), daemon=True)
            guard.start()
            try:
                while time.monotonic() - start < 90:
                    if proc.poll() is not None:
                        raise RuntimeError(f"llama-server exited with status {proc.returncode} before ready")
                    try:
                        if mlx:
                            models = request(port, key, "/v1/models", timeout=1)
                            if any(item["id"] == "coding" for item in models["data"]):
                                break
                        elif request(port, key, "/health", timeout=1).get("status") == "ok":
                            break
                    except (OSError, RuntimeError, http.client.HTTPException):
                        pass
                    time.sleep(0.15)
                else:
                    raise RuntimeError("Model startup timed out")
                stats["load_seconds"] = round(time.monotonic() - start, 2)
                if mlx:
                    # mlx-serve loads the GGUF on the first request.
                    chat(port, key, "Say hello.", 8)
                    yield lambda prompt, limit: mlx_chat(port, key, prompt, limit)
                else:
                    yield lambda prompt, limit, grammar=None: chat(port, key, prompt, limit, grammar)
                report = output("/usr/bin/footprint", "-p", str(proc.pid))
                peak = re.search(r"phys_footprint_peak:\s*([^\n]+)", report)
                stats["peak_footprint"] = peak[1].strip() if peak else None
            finally:
                done.set()
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=4)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                proc.wait()
                guard.join(timeout=6)
                if "stop" in stats:
                    raise RuntimeError("Stopped for " + stats["stop"])


def benchmark(ask):
    rows = [measure(task, ask) for task in TASKS]
    attempts = [a for row in rows for a in row["attempts"]]
    rates = [a["decode_tps"] for a in attempts if a["decode_tps"] and (a["tokens"] or 0) >= 8]
    return dict(first_pass=sum(row["attempts"][0]["error"] is None for row in rows),
                solved=sum(row["passed"] for row in rows), total=len(rows),
                seconds=round(sum(a["seconds"] for a in attempts), 3),
                median_decode_tps=round(statistics.median(rates), 2) if rates else None, tasks=rows)


def main():
    store = Path(os.environ.get("NOODLE_HOME", Path.home() / ".noodle")) / "models"
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", help="lfm, nanbeige, a trusted GGUF or a served model ID with --port")
    parser.add_argument("--server", type=Path)
    parser.add_argument("--context", type=int, choices=(4096, 8192))
    parser.add_argument("--cache", choices=("q8_0", "f16"))
    parser.add_argument("--port", type=int, help="Benchmark an existing chat server on 127.0.0.1")
    parser.add_argument("--key-file", type=Path, help="Private API key file for --port")
    parser.add_argument("--ask", action="store_true", help="Read a coding request from standard input")
    parser.add_argument("--unconstrained", action="store_true", help="Let the benchmark model pick its output format")
    args = parser.parse_args()
    if args.port is not None:
        if not 1 <= args.port <= 65535 or args.ask or args.server or args.context or args.cache:
            parser.error("--port needs a local port 1-65535 and only runs the benchmark with server settings")
        key = read_key(args.key_file)
        stats = dict(model=args.model, port=args.port, constrained=False)
        stats.update(benchmark(lambda prompt, limit: chat(args.port, key, prompt, limit, model=args.model)))
        print(json.dumps(stats, indent=2))
        return
    if args.key_file:
        parser.error("--key-file requires --port")
    args.server = args.server or store / "llama-server" / PIN / "llama-server"
    args.context = args.context or 4096
    args.cache = args.cache or "q8_0"
    if args.ask and args.unconstrained:
        parser.error("--ask always uses free-form output")
    prompt = sys.stdin.read(32769).strip() if args.ask else None
    if args.ask and (not prompt or len(prompt) > 32000):
        parser.error("Provide a nonempty coding prompt under 32,000 characters")
    model = weights(args.model, store)
    stats = dict(model=PACKS.get(args.model, model.name), server=args.server.parent.name,
                 context=args.context, cache=args.cache)
    with server(args.server.resolve(), model, args.context, args.cache, stats) as ask:
        if args.ask:
            answer, details = ask("Answer this coding request directly. Prefer a minimal fix and include "
                                  "one regression test when relevant.\n" + prompt, 768)
            if not answer.strip():
                raise RuntimeError("Model returned no visible answer")
            print(answer)
            stats.update(details)
        else:
            stats["constrained"] = not args.unconstrained
            grammar = None if args.unconstrained else REPAIR_GRAMMAR
            stats.update(benchmark(lambda prompt, limit: ask(prompt, limit, grammar)))
    print(json.dumps(stats, indent=2), file=sys.stderr if args.ask else sys.stdout)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, http.client.HTTPException, subprocess.SubprocessError) as exc:
        sys.exit(str(exc))
