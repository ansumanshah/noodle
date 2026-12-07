#!/usr/bin/env python3
"""Start mlx-serve with Noodle's argv, KV quantization off or 8-bit, and record peak footprint,
decode tok/s, TTFT for an ~8k-token prompt cold and again warm (prefix cache hit).
usage: bench-kv-quant.py <model-id> <off|8> <ram-gib> [out.json]   (one model at a time)"""
import json, os, re, subprocess, sys, tempfile, threading, time, urllib.request
model, kv, gib = sys.argv[1], sys.argv[2], int(sys.argv[3])
out = sys.argv[4] if len(sys.argv) > 4 else None
exe = os.path.expanduser("~/.noodle/models/mlx-serve/26.11.4/mlx-serve")
store = os.path.expanduser("~/.noodle/models/mlx-home")
port, key = 18999, "a1" * 32
home = tempfile.mkdtemp(prefix="kvbench-")  # private HOME: empty cache, the user's own server untouched
for d in ("models", "huggingface"):
    os.symlink(f"{store}/{d}", f"{home}/{d}")
gguf = "/" in model
cmd = [exe, "--model-dir", f"{home}/models", "--model-dir", f"{home}/huggingface", "--serve", "--host", "127.0.0.1",
       "--port", str(port), "--api-key-env", "NOODLE_MODEL_API_KEY", "--api-key-strict", "--prefix-cache-mem", "512MB",
       "--prefix-cache-disk", "2GB", "--llama-cache-entries", "1",
       "--ctx-size", str(32768 if not gguf or gib >= 16 else 16384), "--no-plugins", "--log-file", "off"]
if kv == "8":
    cmd += ["--kv-quant", "8", "--llama-kv-quant", "q8"]
env = {**os.environ, "HOME": home, "NOODLE_MODEL_API_KEY": key}
p = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
peak = [0]; stop = [False]


def sample():
    while not stop[0]:
        r = subprocess.run(["footprint", str(p.pid)], capture_output=True, text=True).stdout
        m = re.search(r"Footprint:\s+([\d.]+)\s+(KB|MB|GB)", r)
        if m:
            peak[0] = max(peak[0], float(m[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[m[2]])
        time.sleep(0.5)


threading.Thread(target=sample, daemon=True).start()


def chat(messages, max_tokens):
    body = json.dumps({"model": model, "messages": messages, "max_tokens": max_tokens, "stream": True,
                       "stream_options": {"include_usage": True}, "temperature": 0}).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{port}/v1/chat/completions", body,
                                 {"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
    t0 = time.time(); first = last = None; n = 0; text = ""; usage = {}
    with urllib.request.urlopen(req, timeout=900) as r:
        for line in r:
            line = line.decode().strip()
            if not line.startswith("data:") or line.endswith("[DONE]"):
                continue
            j = json.loads(line[5:]); usage = j.get("usage") or usage
            for c in j.get("choices", []):
                d = c.get("delta", {}); t = (d.get("content") or "") + (d.get("reasoning_content") or "")
                if t:
                    now = time.time(); first = first or now; last = now; n += 1; text += d.get("content") or ""
    return {"ttft_s": round(first - t0, 3), "decode_tok_s": round((n - 1) / (last - first), 2) if n > 1 else None,
            "chunks": n, "prompt_tokens": usage.get("prompt_tokens"), "text": text[:200]}


try:
    for _ in range(120):
        try:
            urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}/health",
                                   headers={"Authorization": f"Bearer {key}"}), timeout=2)
            break
        except Exception:
            time.sleep(1)
    prompt = "Read these records, then answer in one short sentence.\n" + "\n".join(
        f"Record {i}: the harbour office logged {i * 7 % 97} crates of {['salt', 'tin', 'wool', 'amber', 'rope'][i % 5]} on pier {i % 13}."
        for i in range(520)) + "\nHow many records mention amber?"
    short = [{"role": "user", "content": "What is the capital of France? One word."}]
    res = {"model": model, "kv_quant": kv, "ram_gib_assumed": gib}
    res["sanity"] = chat(short, 600)["text"]  # also loads the model
    msgs = [{"role": "user", "content": prompt}]
    res["cold_8k"] = chat(msgs, 128)
    res["warm_8k"] = chat(msgs, 128)
    time.sleep(1); res["peak_footprint_mb"] = round(peak[0])
    print(json.dumps(res, indent=1))
    if out:
        open(out, "w").write(json.dumps(res, indent=1))
finally:
    stop[0] = True; p.terminate(); p.wait()
