"""Local, single-slot runtime for the unit-tested coding benchmark on Apple silicon."""
import contextlib
import http.client
import json
from pathlib import Path
import re
import secrets
import socket
import subprocess
import tempfile
import threading
import time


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


def launch_args(binary, model, port, key, ctx, cache, *, mapped_cpu=False):
    placement = (["--device", "none", "-ngl", "0", "--no-repack", "--no-warmup", "--lazy-mode", "on",
                  "--no-kv-offload", "--no-op-offload", "-t", "4", "-b", "64", "-ub", "32"]
                 if mapped_cpu else ["-ngl", "999", "-b", "256", "-ub", "128", "-ot", "per_layer_token_embd=CPU"])
    if Path(binary).parent.name == "dory-c7a20095":
        placement += ["--no-context-shift", "--reasoning", "on", "--override-kv",
                      "dory2.num_loops=int:2,dory2.recurrent_kv_cache_mode=str:per_loop"]
    return [str(binary), "-m", str(model), "--alias", "coding", "--host", "127.0.0.1",
            "--port", str(port), "--api-key-file", str(key), "-c", str(ctx), "-np", "1",
            *placement, "-fa", "on", "--jinja", "--load-mode", "mmap",
            "--cache-type-k", cache, "--cache-type-v", cache, "--cache-ram", "64",
            "--no-webui"]


def request(port, key, path, body=None, timeout=360):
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


def chat(port, key, prompt, limit, *, timeout=360):
    start = time.monotonic()
    body = {
        "model": "coding", "messages": [{"role": "user", "content": prompt}],
        "temperature": 0, "seed": 7, "max_tokens": limit,
        "chat_template_kwargs": {"enable_thinking": True}, "enable_thinking": True}
    response = request(port, key, "/v1/chat/completions", body, timeout=timeout)
    choice = response["choices"][0]
    return choice["message"].get("content") or "", {
        "seconds": round(time.monotonic() - start, 3),
        "tokens": (response.get("usage") or {}).get("completion_tokens"),
        "decode_tps": (response.get("timings") or {}).get("predicted_per_second"),
        "finish": choice.get("finish_reason")}


def watch(proc, done, stats, idle=None):
    started = time.monotonic()
    while not done.wait(0.5) and proc.poll() is None:
        try:
            level, swap = memory()
            stats["swap_growth_mib"] = max(stats["swap_growth_mib"], round(swap - stats["swap_start_mib"], 2))
            if idle and not idle():
                stats["stop"] = "user activity"
            elif stats.get("mapped_cpu") and available_mib() < 2048:
                stats["stop"] = "less than 2 GiB available"
            elif time.monotonic() - started >= 810:
                stats["stop"] = "session deadline"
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
    folder.parent.mkdir()
    folder.symlink_to(model.resolve(), target_is_directory=True)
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
            env["NOODLE_MODEL_API_KEY"] = key
            args = mlx_args(binary, model, port, tmp, ctx)
        else:
            mapped = stats.get("mapped_cpu", False)
            args = launch_args(binary, model, port, file, ctx, cache, mapped_cpu=mapped)
            if not mapped:
                args += ["--n-cpu-moe", str(stats["cpu_moe"])]
        with (Path(tmp) / "server.log").open("w") as log:
            proc = subprocess.Popen(args,
                                    env=env, cwd=tmp, stdout=log, stderr=log, stdin=subprocess.DEVNULL)
            guard = threading.Thread(target=watch, args=(proc, done, stats, idle), daemon=True)
            guard.start()
            try:
                while time.monotonic() - start < 90:
                    if proc.poll() is not None:
                        raise RuntimeError(f"Server exited with status {proc.returncode} before ready")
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
                chat(port, key, "Say hello.", 8)
                stats["load_seconds"] = round(time.monotonic() - start, 2)
                if mlx:
                    yield lambda prompt, limit: mlx_chat(port, key, prompt, limit)
                else:
                    # A CPU request may take most of the 810 s monitored session.
                    yield lambda prompt, limit: chat(port, key, prompt, limit, timeout=815 if mapped else 360)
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
