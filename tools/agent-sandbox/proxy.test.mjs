// bun test tools/agent-sandbox
import { afterEach, describe, expect, test } from "bun:test";
import http from "node:http";
import net from "node:net";
import tls from "node:tls";
import { Budget, MAX_IN_FLIGHT, MAX_OUTPUT_TOKENS, ResponseMeter, costOf, createEgressProxy, createGateway, clientHelloSNI, createRegistryMirror, filterBeta, isAllowed, parsePins, parseTarget, pinnedLookup, sanitizeBody } from "./proxy.mjs";

const servers = [];
afterEach(() => { while (servers.length) servers.pop().close(); });
const listen = (s) => new Promise((r) => { servers.push(s); s.listen(0, "127.0.0.1", () => r(s.address().port)); });

describe("allow list", () => {
  test("exact host on 443 only", () => {
    const list = ["registry.npmjs.org"];
    expect(isAllowed("registry.npmjs.org", 443, list)).toBe(true);
    expect(isAllowed("REGISTRY.npmjs.org.", 443, list)).toBe(true);
    expect(isAllowed("registry.npmjs.org", 80, list)).toBe(false);
    expect(isAllowed("evil.registry.npmjs.org", 443, list)).toBe(false);
    expect(isAllowed("registry.npmjs.org.evil.com", 443, list)).toBe(false);
    expect(isAllowed("api.anthropic.com", 443, list)).toBe(false);
    expect(isAllowed("1.2.3.4", 443, list)).toBe(false);
  });
  test("parses CONNECT targets", () => {
    expect(parseTarget("pypi.org:443")).toEqual({ host: "pypi.org", port: 443 });
    expect(parseTarget("[::1]:443")).toEqual({ host: "::1", port: 443 });
    expect(parseTarget("nonsense")).toBeNull();
  });
});

describe("metering", () => {
  test("prices usage and refuses unknown models", () => {
    const c = costOf("claude-opus-5-5", { input_tokens: 1_000_000, output_tokens: 100_000, cache_read_input_tokens: 1_000_000, cache_creation_input_tokens: 100_000 });
    expect(c).toBeCloseTo(4 + 2 + 0.2 + 0.8, 6);
    expect(costOf("gpt-5", { input_tokens: 1 })).toBeNull();
  });
  test("reads SSE usage split across chunks", () => {
    const m = new ResponseMeter();
    const sse = 'event: message_start\ndata: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":1000,"output_tokens":1,"cache_read_input_tokens":500}}}\n\n' +
      'event: content_block_delta\ndata: {"type":"content_block_delta"}\n\n' +
      'event: message_delta\ndata: {"type":"message_delta","usage":{"output_tokens":2000}}\n\n';
    for (let i = 0; i < sse.length; i += 7) m.push(sse.slice(i, i + 7));
    m.finish();
    expect(m.model).toBe("claude-sonnet-5-5");
    expect(m.usage).toEqual({ input_tokens: 1000, output_tokens: 2000, cache_read_input_tokens: 500 });
  });
  test("reads a JSON body", () => {
    const m = new ResponseMeter();
    m.push('{"type":"message","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":20}}');
    m.finish();
    expect(m.usage).toEqual({ input_tokens: 10, output_tokens: 20 });
  });
});

async function gatewayWithUpstream({ limit = 1, reply, local }) {
  const seen = [];
  const upstream = http.createServer((req, res) => {
    let b = ""; req.on("data", (c) => (b += c));
    req.on("end", () => { seen.push({ headers: req.headers, body: JSON.parse(b), url: req.url }); reply(res); });
  });
  const upPort = await listen(upstream);
  const logs = [];
  const budget = new Budget(limit);
  const gw = createGateway({ key: "sk-ant-real-key", upstream: `http://127.0.0.1:${upPort}`, budget, log: (e) => logs.push(e), local });
  const port = await listen(gw);
  return { port, seen, logs, budget };
}

const post = (port, path, body, headers = {}) => fetch(`http://127.0.0.1:${port}${path}`, { method: "POST", headers: { "content-type": "application/json", "x-api-key": "placeholder", authorization: "Bearer stolen", ...headers }, body: JSON.stringify(body) });
const json = (usage) => (res) => { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ type: "message", model: "claude-opus-5-5", usage })); };

describe("gateway to a model on the Mac", () => {
  test("sends every model name to the one local model, at no cost, with the secret only in the path", async () => {
    const g = await gatewayWithUpstream({ local: "qwen3.5-4b", limit: Infinity, reply: json({ input_tokens: 9_000_000, output_tokens: 10 }) });
    const r = await post(g.port, "/v1/messages?beta=true", { model: "claude-haiku-5-5", max_tokens: 32000, messages: [] });
    expect(r.status).toBe(200);
    const [seen] = g.seen;
    expect(seen.url).toBe("/model-runner/sk-ant-real-key/anthropic/v1/messages?beta=true");
    expect(seen.body).toMatchObject({ model: "qwen3.5-4b", max_tokens: 8192 });
    expect(seen.headers["x-api-key"]).toBeUndefined();
    expect(g.budget.spentUsd).toBe(0);
    expect(JSON.stringify(g.logs)).not.toContain("sk-ant-real-key");
  });
  test("still refuses server tools, other routes and token counting", async () => {
    const g = await gatewayWithUpstream({ local: "qwen3.5-4b", limit: Infinity, reply: json({}) });
    expect((await post(g.port, "/v1/messages", { max_tokens: 5, messages: [], tools: [{ type: "web_fetch_20260209", name: "web_fetch" }] })).status).toBe(400);
    expect((await post(g.port, "/v1/messages/count_tokens", { messages: [] })).status).toBe(404);
    expect((await post(g.port, "/models/create", {})).status).toBe(404);
    expect(g.seen).toHaveLength(0);
  });
});

describe("gateway", () => {
  test("replaces client credentials with the real key and clamps max_tokens", async () => {
    const g = await gatewayWithUpstream({ reply: json({ input_tokens: 100, output_tokens: 10 }) });
    const r = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 128000, messages: [] }, { "anthropic-version": "2023-06-01" });
    expect(r.status).toBe(200);
    await r.text();
    const h = g.seen[0].headers;
    expect(h["x-api-key"]).toBe("sk-ant-real-key");
    expect(h.authorization).toBeUndefined();
    expect(h["anthropic-version"]).toBe("2023-06-01");
    expect(g.seen[0].body.max_tokens).toBe(MAX_OUTPUT_TOKENS);
    await Bun.sleep(10);
    expect(JSON.stringify(g.logs)).not.toContain("sk-ant-real-key");
    expect(g.logs.find((l) => l.type === "meter").cost_usd).toBeCloseTo((100 * 4 + 10 * 20) / 1e6, 9);
  });

  test("refuses routes, unpriced models and non-JSON", async () => {
    const g = await gatewayWithUpstream({ reply: json({}) });
    expect((await fetch(`http://127.0.0.1:${g.port}/v1/files`)).status).toBe(404);
    expect((await post(g.port, "/v1/messages", { model: "other-model", max_tokens: 1 })).status).toBe(400);
    expect((await fetch(`http://127.0.0.1:${g.port}/v1/messages`, { method: "POST", body: "nope" })).status).toBe(400);
    expect(g.seen.length).toBe(0);
  });

  test("stops forwarding once the budget is spent", async () => {
    // Each call costs 1M output tokens of Opus = $20, budget $1: first passes, second is refused.
    const g = await gatewayWithUpstream({ limit: 1, reply: json({ input_tokens: 0, output_tokens: 1_000_000 }) });
    const first = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 });
    expect(first.status).toBe(200); await first.text();
    await Bun.sleep(10);
    expect(g.budget.exhausted).toBe(true);
    const second = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 });
    expect(second.status).toBe(400);
    expect((await second.json()).error.message).toContain("budget");
    expect(g.seen.length).toBe(1);
    expect(g.logs.some((l) => l.type === "budget_exhausted")).toBe(true);
    // count_tokens is free and still works.
    const count = await post(g.port, "/v1/messages/count_tokens", { model: "claude-opus-5-5", messages: [] });
    expect(count.status).toBe(200);
  });
});

describe("egress proxy", () => {
  const connectThrough = (port, target) => new Promise((resolve) => {
    const s = net.connect(port, "127.0.0.1", () => s.write(`CONNECT ${target} HTTP/1.1\r\nHost: ${target}\r\n\r\n`));
    let buf = ""; s.on("data", (d) => { buf += d; if (buf.includes("\r\n\r\n")) { s.destroy(); resolve(buf.split("\r\n")[0]); } });
    s.on("close", () => resolve(buf.split("\r\n")[0]));
  });

  test("tunnels allowed hosts and denies the rest", async () => {
    const echo = net.createServer((c) => c.pipe(c));
    const echoPort = await listen(echo);
    const logs = [];
    // Route the allowed hostname to the local echo server instead of the internet.
    const proxy = createEgressProxy({ allowList: ["registry.npmjs.org"], log: (e) => logs.push(e), connect: (_p, _h, cb) => net.connect(echoPort, "127.0.0.1", cb) });
    const port = await listen(proxy);
    expect(await connectThrough(port, "registry.npmjs.org:443")).toContain("200");
    expect(await connectThrough(port, "api.anthropic.com:443")).toContain("403");
    expect(await connectThrough(port, "registry.npmjs.org:80")).toContain("403");
    expect((await fetch(`http://127.0.0.1:${port}/`)).status).toBe(403);
    expect(logs.filter((l) => l.type === "egress_deny").length).toBe(3);
  });
});

describe("gateway hardening (review 2026-11-12)", () => {
  test("refuses server tools, MCP servers and non-object bodies", () => {
    expect(sanitizeBody(null)[1]).toContain("JSON object");
    expect(sanitizeBody({ model: "claude-opus-5-5", mcp_servers: [{ url: "https://x" }] })[1]).toContain("mcp_servers");
    expect(sanitizeBody({ model: "claude-opus-5-5", tools: [{ type: "web_fetch_20260209", name: "web_fetch" }] })[1]).toContain("server tool");
    expect(sanitizeBody({ model: "claude-opus-5-5", max_tokens: 10, tools: [{ name: "Bash", input_schema: {} }, { type: "custom", name: "x" }] })[0]).not.toBeNull();
    expect(sanitizeBody({ model: "claude-opus-5-5", speed: "fast" })[1]).toContain("speed");
  });

  test("drops beta flags that reach other hosts", () => {
    expect(filterBeta("mcp-client-2025-11-20, prompt-caching-2024-07-31,code-execution-2025-08-25")).toBe("prompt-caching-2024-07-31");
    expect(filterBeta("web-fetch-2025-09-10")).toBeNull();
  });

  test("prices by the requested model even when the response names another", async () => {
    const reply = (res) => { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ type: "message", model: "claude-opus-5-5-20260401", usage: { output_tokens: 1000 } })); };
    const g = await gatewayWithUpstream({ reply });
    const r = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 }, { "anthropic-beta": "mcp-client-2025-11-20" });
    await r.text(); await Bun.sleep(10);
    expect(g.budget.spentUsd).toBeCloseTo(1000 * 20 / 1e6, 9);
    expect(g.seen[0].headers["anthropic-beta"]).toBeUndefined();
  });

  test("caps requests in flight and survives a null body", async () => {
    let release;
    const gate = new Promise((r) => (release = r));
    const g = await gatewayWithUpstream({ reply: async (res) => { await gate; json({ output_tokens: 1 })(res); } });
    const pending = Array.from({ length: MAX_IN_FLIGHT }, () => post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 }));
    await Bun.sleep(50);
    const extra = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 });
    expect(extra.status).toBe(400);
    expect((await extra.json()).error.message).toContain("in flight");
    release();
    for (const p of await Promise.all(pending)) { expect(p.status).toBe(200); await p.text(); }
    const nul = await fetch(`http://127.0.0.1:${g.port}/v1/messages`, { method: "POST", body: "null" });
    expect(nul.status).toBe(400);
  });
});

test("in-flight reservations count against the cap", async () => {
  let release;
  const gate = new Promise((r) => (release = r));
  // ~3.4 MB body: its reservation alone is about $9, far over a $1 cap.
  const g = await gatewayWithUpstream({ limit: 1, reply: async (res) => { await gate; json({ output_tokens: 1 })(res); } });
  const big = { model: "claude-opus-5-5", max_tokens: 10, messages: [{ role: "user", content: "x".repeat(3_400_000) }] };
  const first = post(g.port, "/v1/messages", big);
  await Bun.sleep(50);
  const second = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 10 });
  expect(second.status).toBe(400);
  expect((await second.json()).error.message).toContain("budget");
  release();
  expect((await first).status).toBe(200);
});

describe("review 2026-12-13", () => {
  test("refuses content Anthropic would fetch from elsewhere", () => {
    const img = (source) => ({ model: "claude-opus-5-5", max_tokens: 10, messages: [{ role: "user", content: [{ type: "tool_result", tool_use_id: "t", content: [{ type: "image", source }] }] }] });
    expect(sanitizeBody(img({ type: "url", url: "https://evil.example/?d=secret" }))[1]).toContain("url");
    expect(sanitizeBody(img({ type: "file", file_id: "f" }))[1]).toContain("file");
    expect(sanitizeBody({ model: "claude-opus-5-5", max_tokens: 10, system: [{ type: "text", text: "x" }], messages: [{ role: "user", content: [{ type: "document", source: { type: "url", url: "https://x" } }] }] })[1]).toContain("url");
    expect(sanitizeBody(img({ type: "base64", media_type: "image/png", data: "AA==" }))[0]).not.toBeNull();
  });

  test("needs a numeric max_tokens except for count_tokens", () => {
    expect(sanitizeBody({ model: "claude-opus-5-5", max_tokens: "999999" })[1]).toContain("max_tokens");
    expect(sanitizeBody({ model: "claude-opus-5-5" })[1]).toContain("max_tokens");
    expect(sanitizeBody({ model: "claude-opus-5-5" }, true)[0]).not.toBeNull();
  });

  test("charges an estimate when the upstream stream ends without its final count", async () => {
    const reply = (res) => {
      res.writeHead(200, { "content-type": "text/event-stream" });
      res.write('data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":1}}}\n\n');
      res.write(`data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"${"x".repeat(2000)}"}}\n\n`);
      res.destroy();
    };
    const g = await gatewayWithUpstream({ reply });
    const r = await post(g.port, "/v1/messages", { model: "claude-opus-5-5", max_tokens: 100000, stream: true });
    try { await r.text(); } catch {}
    await Bun.sleep(20);
    const meter = g.logs.find((l) => l.type === "meter");
    expect(meter.usage.output_tokens).toBeGreaterThan(1000);
    expect(meter.usage.output_tokens).toBeLessThanOrEqual(MAX_OUTPUT_TOKENS);
  });

  test("dials only pinned addresses, and only for a ClientHello naming the host", async () => {
    const echo = net.createServer((c) => c.on("error", () => {}).pipe(c));
    const echoPort = await listen(echo);
    const dialed = [];
    const logs = [];
    const pins = parsePins("registry.npmjs.org=10.9.8.7|bad,pypi.org=");
    expect([...pins.keys()]).toEqual(["registry.npmjs.org"]);
    const proxy = createEgressProxy({ allowList: ["registry.npmjs.org", "files.pythonhosted.org"], log: (e) => logs.push(e), pins,
      connect: (_p, host, cb) => { dialed.push(host); return net.connect(echoPort, "127.0.0.1", cb); } });
    const port = await listen(proxy);
    // CONNECT, then start TLS with `servername` through the tunnel; resolves with the CONNECT status line.
    const tunnel = (target, servername) => new Promise((resolve) => {
      const s = net.connect(port, "127.0.0.1", () => s.write(`CONNECT ${target} HTTP/1.1\r\n\r\n`));
      s.on("error", () => {});
      let buf = "";
      const onData = (d) => {
        buf += d;
        if (!buf.includes("\r\n\r\n")) return;
        s.off("data", onData);
        const status = buf.split("\r\n")[0];
        if (!status.includes("200")) { s.destroy(); return resolve(status); }
        const t = tls.connect({ socket: s, servername, rejectUnauthorized: false });
        t.on("error", () => {});
        setTimeout(() => { t.destroy(); resolve(status); }, 150);
      };
      s.on("data", onData);
    });
    expect(await tunnel("registry.npmjs.org:443", "registry.npmjs.org")).toContain("200");
    expect(dialed).toEqual(["10.9.8.7"]);
    // Same allowed tunnel, TLS for another name on the same CDN: never dialed.
    await tunnel("registry.npmjs.org:443", "attacker.global.ssl.fastly.net");
    expect(dialed).toEqual(["10.9.8.7"]);
    expect(logs.some((l) => l.type === "egress_deny" && String(l.reason).includes("attacker"))).toBe(true);
    // Allowed but unpinned: the guest would drop it anyway, so the proxy refuses up front.
    expect(await tunnel("files.pythonhosted.org:443", "files.pythonhosted.org")).toContain("403");
    const lookup = pinnedLookup(pins);
    const all = await new Promise((r) => lookup("registry.npmjs.org", { all: true }, (_e, a) => r(a)));
    expect(all).toEqual([{ address: "10.9.8.7", family: 4 }]);
    const err = await new Promise((r) => lookup("evil.example", {}, (e) => r(e)));
    expect(err.code).toBe("ENOTFOUND");
  });

  test("a client reset after a refused CONNECT does not crash the proxy", async () => {
    const proxy = createEgressProxy({ allowList: [], log: () => {} });
    const port = await listen(proxy);
    for (let i = 0; i < 20; i++) {
      const s = net.connect(port, "127.0.0.1", () => { s.write("CONNECT evil.com:443 HTTP/1.1\r\n\r\n"); s.resetAndDestroy(); });
      s.on("error", () => {});
    }
    await Bun.sleep(100);
    expect((await fetch(`http://127.0.0.1:${port}/`)).status).toBe(403);
  });

  test("parses the server name from a ClientHello", () => {
    expect(clientHelloSNI(Buffer.from([0x16, 3, 1]))).toBeUndefined();
    expect(clientHelloSNI(Buffer.from("GET / HTTP/1.1\r\n\r\n"))).toBeNull();
  });

  test("the npm mirror is read-only and pinned to one upstream", async () => {
    const seen = [];
    const upstream = http.createServer((req, res) => { seen.push(`${req.method} ${req.url} ${req.headers.authorization ?? ""}`); res.end("{}"); });
    const upPort = await listen(upstream);
    const logs = [];
    const mirror = createRegistryMirror({ upstream: `http://127.0.0.1:${upPort}`, log: (e) => logs.push(e) });
    const port = await listen(mirror);
    expect((await fetch(`http://127.0.0.1:${port}/left-pad`, { headers: { authorization: "Bearer npm_attacker" } })).status).toBe(200);
    expect((await fetch(`http://127.0.0.1:${port}/left-pad`, { method: "PUT", body: "{}" })).status).toBe(405);
    expect((await fetch(`http://127.0.0.1:${port}/-/user/org.couchdb.user:x`, { method: "POST", body: "{}" })).status).toBe(405);
    expect(seen).toEqual(["GET /left-pad "]);
    expect(logs.filter((l) => l.type === "egress_deny").length).toBe(2);
  });
});
