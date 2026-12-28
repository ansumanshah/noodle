// Egress proxy and model gateway for a Noodle agent sandbox.
// Runs in its own container on the default bridge and the run's internal network.
// :3128 CONNECT proxy, exact-host allow list, port 443 only, dialing only the addresses the host pinned.
// :4873 read-only npm registry mirror: GET and HEAD only, to one fixed upstream.
// :8080 model gateway, injects the API key, meters usage, refuses requests past the budget.
// All listen only on the run's internal network address. The guest's egress policy lets this container reach only the
// pinned addresses on their ports, so a compromised proxy cannot reach anything else either.
// The key arrives as the first line of stdin and is never logged, written or put in the environment.
import http from "node:http";
import https from "node:https";
import net from "node:net";
import dns from "node:dns/promises";
import { openai } from "./openai.mjs";

// USD per million tokens, from the Claude API pricing page (2026-12-22).
// Cache writes are priced at 2x input (the 1-hour rate) so the cap errs high.
export const PRICES = {
  "claude-opus-5-6": { input: 4, output: 20, cacheRead: 0.2 },
  "claude-sonnet-5-6": { input: 2, output: 10, cacheRead: 0.1 },
  "claude-opus-5-5": { input: 4, output: 20, cacheRead: 0.2 },
  "claude-sonnet-5-5": { input: 2, output: 10, cacheRead: 0.1 },
  "claude-haiku-5-5": { input: 0.5, output: 2.5, cacheRead: 0.05 }, // long-prompt tier, errs high
  "claude-haiku-4-5": { input: 1, output: 5, cacheRead: 0.1 },
  "claude-fable-5-2": { input: 8, output: 40, cacheRead: 0.2 },
};

/** Gateway clamps max_tokens so one response can overrun the budget by a bounded amount. */
export const MAX_OUTPUT_TOKENS = 32000;

export function priceFor(model) {
  return PRICES[model] ?? null;
}

/** Cost in USD of one usage object for one model, or null for an unpriced model. */
export function costOf(model, usage) {
  const p = priceFor(model);
  if (!p || !usage) return p ? 0 : null;
  const input = usage.input_tokens ?? 0;
  const output = usage.output_tokens ?? 0;
  const cacheRead = usage.cache_read_input_tokens ?? 0;
  const cacheWrite = usage.cache_creation_input_tokens ?? 0;
  return (input * p.input + output * p.output + cacheRead * p.cacheRead + cacheWrite * p.input * 2) / 1e6;
}

/** Exact hostname match on port 443. No wildcards, no literal IPs unless listed. */
export function isAllowed(host, port, allowList) {
  if (Number(port) !== 443) return false;
  const h = String(host).toLowerCase().replace(/\.$/, "");
  return allowList.includes(h);
}

/** Parses a host:port CONNECT target, including bracketed IPv6. */
export function parseTarget(target) {
  const m = /^\[?([^\]]+?)\]?:(\d+)$/.exec(String(target));
  return m ? { host: m[1], port: Number(m[2]) } : null;
}

/** What one event of a Claude stream, or a whole answer, says about usage. The output count arrives last. */
export function readMessagesUsage(e) {
  if (e.type === "message_start") return { model: e.message?.model, usage: e.message?.usage };
  if (e.type === "message_delta") return { usage: e.usage, final: true };
  if (e.type === "message") return { model: e.model, usage: e.usage, final: true };
  return null;
}

/** Usage tracker for one response. Feed raw body chunks; reads SSE or JSON. `read` knows the provider's events. */
export class ResponseMeter {
  constructor(read = readMessagesUsage) {
    this.read = read;
    this.buffer = "";
    this.usage = {};
    this.model = null;
    /** True once the final output count arrived (message_delta, or a whole JSON message). */
    this.final = false;
    this.bytes = 0;
  }
  push(chunk) {
    this.bytes += chunk.length;
    this.buffer += chunk;
    let idx;
    while ((idx = this.buffer.indexOf("\n")) >= 0) {
      const line = this.buffer.slice(0, idx).trim();
      this.buffer = this.buffer.slice(idx + 1);
      if (line.startsWith("data:")) this.#event(line.slice(5).trim());
    }
  }
  finish() {
    const rest = this.buffer.trim();
    this.buffer = "";
    if (rest.startsWith("{")) this.#event(rest);
    else if (rest.startsWith("data:")) this.#event(rest.slice(5).trim());
  }
  #event(data) {
    let e;
    try { e = JSON.parse(data); } catch { return; }
    const found = e && typeof e === "object" ? this.read(e) : null;
    if (!found) return;
    this.model = found.model ?? this.model;
    for (const [k, v] of Object.entries(found.usage ?? {})) if (USAGE_FIELDS.has(k) && typeof v === "number") this.usage[k] = v;
    if (found.final) this.final = true;
  }
}
const USAGE_FIELDS = new Set(["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "cached_tokens", "cache_write_tokens"]);

/** Shared spend state for one run. */
export class Budget {
  constructor(limitUsd) {
    this.limitUsd = limitUsd;
    this.spentUsd = 0;
  }
  get exhausted() { return this.spentUsd >= this.limitUsd; }
  add(usd) { this.spentUsd += usd; }
}

const FORWARD_PATHS = [
  ["POST", /^\/v1\/messages(\?beta=true)?$/],
  ["POST", /^\/v1\/messages\/count_tokens(\?beta=true)?$/],
];
const FORWARD_HEADERS = ["anthropic-version", "content-type", "user-agent", "x-stainless-retry-count"];
/** Body fields that let a request reach other hosts or bill outside the meter. */
const BLOCKED_FIELDS = ["mcp_servers", "container", "service_tier", "speed", "inference_geo"];
/** Beta features that do the same. Everything else Claude Code sends is passed through. */
const BLOCKED_BETA = /(mcp|code-execution|web-|computer|skills|files-api|fast-mode|advisor|context-1m)/i;
/** Upstream calls that take longer are aborted, so two hung requests cannot hold both in-flight slots for good. */
export const UPSTREAM_TIMEOUT_MS = 15 * 60 * 1000;
export const MAX_BODY_BYTES = 32 * 1024 * 1024;
/** Requests in flight at once. Bounds overrun when they all finish after the cap. */
export const MAX_IN_FLIGHT = 2;

/**
 * A content source Anthropic would fetch or resolve itself (`url`, or a Files API `file`) reaches hosts outside the
 * allow list, carrying whatever the agent puts in the URL. Returns the offending type or null.
 */
export function remoteSource(value, depth = 0) {
  if (depth > 64 || value === null || typeof value !== "object") return null;
  if (Array.isArray(value)) { for (const v of value) { const r = remoteSource(v, depth + 1); if (r) return r; } return null; }
  const src = value.source;
  if (src && typeof src === "object" && !Array.isArray(src) && src.type !== "base64" && src.type !== "text" && src.type !== "content") return String(src.type);
  for (const v of Object.values(value)) { const r = remoteSource(v, depth + 1); if (r) return r; }
  return null;
}

/** One response of a model on the Mac. Its whole context is about 32,000 tokens, so an answer may not claim all of it. */
export const MAX_LOCAL_OUTPUT_TOKENS = 8192;

/**
 * Validates and rewrites a /v1/messages body. Returns [body] or [null, reason].
 * With `local`, every request goes to that model on the Mac, whatever name it asked for, and costs nothing.
 * Client tools (no `type`, or `custom`) pass; server tools (web search, web fetch, code execution,
 * MCP toolsets, computer use) would reach other hosts through Anthropic, so they are refused.
 */
export function sanitizeBody(body, counting, local) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return [null, "body is not a JSON object"];
  if (local) body.model = local;
  if (!local && (typeof body.model !== "string" || !priceFor(body.model))) return [null, `model ${String(body.model)} is not allowed`];
  for (const f of BLOCKED_FIELDS) if (f in body) return [null, `field ${f} is not allowed`];
  for (const t of Array.isArray(body.tools) ? body.tools : []) {
    if (t && typeof t === "object" && t.type !== undefined && t.type !== "custom") return [null, `server tool ${String(t.type)} is not allowed`];
  }
  const remote = remoteSource([body.system, body.messages]);
  if (remote) return [null, `content source ${remote} is not allowed`];
  if (!counting) {
    // Metering charges max_tokens when a stream ends without its final count, so it must be a real number.
    if (!Number.isInteger(body.max_tokens) || body.max_tokens < 1) return [null, "max_tokens must be a positive integer"];
    body.max_tokens = Math.min(body.max_tokens, local ? MAX_LOCAL_OUTPUT_TOKENS : MAX_OUTPUT_TOKENS);
  }
  return [body, null];
}

export function filterBeta(header) {
  if (!header) return null;
  const kept = String(header).split(",").map((s) => s.trim()).filter((v) => v && !BLOCKED_BETA.test(v));
  return kept.length ? kept.join(",") : null;
}

/** Worst case for the input side of a request, used to reserve budget before forwarding. */
export function reserveFor(model, bodyBytes) {
  const p = priceFor(model);
  // About 3 bytes per token, priced as a cache write (2x input), the most expensive way to read it.
  return p ? (bodyBytes / 3) * p.input * 2 / 1e6 : Infinity;
}

/** The gateway's rules for Claude Code. `local` is a model on the Mac behind the same API. */
export function anthropic(local) {
  return {
    headers: FORWARD_HEADERS,
    // The Mac's model server counts no tokens; Claude Code then estimates.
    accepts: (method, url) => FORWARD_PATHS.some(([m, re]) => m === method && re.test(url)) && !(local && url.includes("count_tokens")),
    counts: (url) => url.startsWith("/v1/messages/count_tokens"),
    sanitize: (body, counting) => sanitizeBody(body, counting, local),
    credentials: (key) => (local ? {} : { "x-api-key": key }),
    reserve: (model, bytes) => (local ? 0 : reserveFor(model, bytes)),
    readUsage: readMessagesUsage,
    cost: costOf,
    // At least one token per two bytes, event framing included, capped at max_tokens. The input count came first.
    unfinished: (body, _sent, usage, received) => ({ output_tokens: Math.max(usage.output_tokens ?? 0, Math.min(body.max_tokens, Math.ceil(received / 2))) }),
  };
}

function refuse(res, status, message) {
  const body = JSON.stringify({ type: "error", error: { type: "invalid_request_error", message } });
  res.writeHead(status, { "content-type": "application/json", "content-length": Buffer.byteLength(body) });
  res.end(body);
}

/**
 * Model gateway. `key` is held in this closure only. `provider` has the rules of the API it forwards to.
 * `upstream` is a URL (https://api.anthropic.com in production, a local server in tests).
 * With `local`, a model on the Mac, `upstream` is Noodle's Model Runner and `key` the secret part of its path.
 */
export function createGateway({ key, upstream, budget, log, pins, local, provider = anthropic(local) }) {
  const base = new URL(upstream);
  const lookup = pinnedLookup(pins);
  const client = base.protocol === "https:" ? https : http;
  let inFlight = 0;
  let reserved = 0;
  return http.createServer((req, res) => {
    if (!provider.accepts(req.method, req.url)) { log({ type: "gateway_deny", method: req.method, path: req.url.split("?")[0] }); return refuse(res, 404, "Noodle sandbox gateway: route not allowed"); }
    const chunks = [];
    let size = 0;
    req.on("data", (c) => { size += c.length; if (size > MAX_BODY_BYTES) { req.destroy(); return; } chunks.push(c); });
    req.on("end", () => {
      let parsed;
      try { parsed = JSON.parse(Buffer.concat(chunks).toString("utf8")); } catch { return refuse(res, 400, "Noodle sandbox gateway: body is not JSON"); }
      const counting = provider.counts(req.url);
      let body = null, reason = "the request cannot be read";
      try { [body, reason] = provider.sanitize(parsed, counting); } catch { /* such as a model that is an object with its own toString */ }
      if (!body) { log({ type: "gateway_deny", reason }); return refuse(res, 400, `Noodle sandbox gateway: ${reason}`); }
      const model = body.model; // validated and priced; the response's model string is never used for pricing
      const out = Buffer.from(JSON.stringify(body));
      const hold = counting ? 0 : provider.reserve(model, out.length);
      if (!counting) {
        // Refuse once spend plus what is already in flight reaches the cap. The new request's own
        // reservation is not counted, so the first call always goes out; MAX_IN_FLIGHT bounds the overrun.
        if (budget.spentUsd + reserved >= budget.limitUsd) {
          log({ type: "budget_exhausted", spent_usd: round(budget.spentUsd), reserved_usd: round(reserved), limit_usd: budget.limitUsd });
          return refuse(res, 400, `Noodle sandbox budget of $${budget.limitUsd} reached`);
        }
        if (inFlight >= MAX_IN_FLIGHT) { log({ type: "gateway_deny", reason: "too many requests in flight" }); return refuse(res, 400, "Noodle sandbox gateway: too many requests in flight"); }
        inFlight += 1; reserved += hold;
      }
      let settled = false;
      const meter = new ResponseMeter(provider.readUsage);
      let status = 0;
      const settle = () => {
        if (settled || counting) return;
        settled = true;
        inFlight -= 1; reserved -= hold;
        meter.finish();
        // An upstream stream cut before its last event never reported its output. Charge an upper bound. The agent cannot
        // cause this by hanging up: the upstream request keeps running and is metered when it ends.
        if (status === 200 && !meter.final) Object.assign(meter.usage, provider.unfinished(body, out.length, meter.usage, meter.bytes));
        const cost = provider.cost(model, meter.usage) ?? 0;
        budget.add(cost);
        log({ type: "meter", model, status, usage: meter.usage, cost_usd: round(cost), spent_usd: round(budget.spentUsd), limit_usd: budget.limitUsd });
      };
      const headers = { ...provider.credentials(key), "accept-encoding": "identity", "content-length": out.length, host: base.host };
      for (const h of provider.headers) if (req.headers[h]) headers[h] = req.headers[h];
      const beta = provider === openai ? null : filterBeta(req.headers["anthropic-beta"]);
      if (beta) headers["anthropic-beta"] = beta;
      const up = client.request({ protocol: base.protocol, hostname: base.hostname, port: base.port || undefined, method: "POST", path: local ? `/model-runner/${key}/anthropic${req.url}` : req.url, headers, lookup }, (ur) => {
        status = ur.statusCode ?? 502;
        const h = { ...ur.headers };
        for (const name of ["anthropic-organization-id", "openai-organization", "openai-project", "set-cookie"]) delete h[name];
        delete h["content-length"];
        res.writeHead(status, h);
        ur.setEncoding("utf8");
        ur.on("data", (c) => { if (!counting) meter.push(c); res.write(c); });
        ur.on("end", () => { res.end(); settle(); });
        ur.on("error", () => {}); // an upstream reset must not crash the proxy; "close" below handles it
        // Also charge what streamed before an upstream error, and end the client's response instead of leaving it hanging.
        ur.on("close", () => { settle(); if (!res.writableEnded) res.destroy(); });
      });
      up.on("error", (e) => { log({ type: "gateway_error", message: e.message }); settle(); if (!res.headersSent) refuse(res, 502, "Noodle sandbox gateway: upstream unreachable"); else res.destroy(); });
      up.setTimeout(UPSTREAM_TIMEOUT_MS, () => up.destroy(new Error("upstream timed out")));
      up.end(out);
    });
  });
}

/**
 * Parses `host=ip|ip,host=ip` (NOODLE_PINS): the IPv4 addresses the host resolved for each allowed name. The guest
 * lets this container reach only these, so the proxy dials them instead of resolving names itself.
 */
export function parsePins(text) {
  const pins = new Map();
  for (const part of String(text ?? "").split(",")) {
    const [host, ips] = part.split("=");
    if (!host || !ips) continue;
    const list = ips.split("|").filter((ip) => net.isIPv4(ip));
    if (list.length) pins.set(host.trim().toLowerCase(), list);
  }
  return pins;
}

/** A dns.lookup replacement answering only from `pins`; undefined (normal DNS) when there are no pins. */
export function pinnedLookup(pins) {
  if (!pins) return undefined;
  return (hostname, options, cb) => {
    if (typeof options === "function") { cb = options; options = {}; }
    const ips = pins.get(String(hostname).toLowerCase());
    if (!ips) return cb(Object.assign(new Error(`no pinned address for ${hostname}`), { code: "ENOTFOUND" }));
    if (options?.all) return cb(null, ips.map((address) => ({ address, family: 4 })));
    cb(null, ips[Math.floor(Math.random() * ips.length)], 4);
  };
}

/** CONNECT-only forward proxy with an exact-host allow list. With `pins`, dials only pinned addresses. */
export function createEgressProxy({ allowList, log, connect = net.connect, pins }) {
  const server = http.createServer((req, res) => {
    log({ type: "egress_deny", method: req.method, target: String(req.url).slice(0, 200), reason: "plain HTTP" });
    res.writeHead(403); res.end("Noodle sandbox: only HTTPS CONNECT to allowed hosts\n");
  });
  server.on("clientError", (_e, socket) => socket.destroy());
  server.on("connect", (req, socket, head) => {
    socket.on("error", () => {}); // a client reset after a refusal must not crash the proxy
    const t = parseTarget(req.url);
    if (!t || !isAllowed(t.host, t.port, allowList)) {
      log({ type: "egress_deny", target: String(req.url).slice(0, 200) });
      socket.end("HTTP/1.1 403 Forbidden\r\n\r\n");
      return;
    }
    let dial = t.host;
    if (pins) {
      const ips = pins.get(t.host.toLowerCase().replace(/\.$/, ""));
      if (!ips) { log({ type: "egress_deny", target: String(req.url).slice(0, 200), reason: "no pinned address" }); socket.end("HTTP/1.1 403 Forbidden\r\n\r\n"); return; }
      dial = ips[Math.floor(Math.random() * ips.length)];
    }
    // Read the TLS ClientHello before dialing: its SNI must name the allowed host. Otherwise a tunnel to a shared CDN
    // address (pypi.org is on Fastly) could carry a TLS session for another customer of that CDN.
    socket.write("HTTP/1.1 200 Connection Established\r\n\r\n");
    let buf = head?.length ? Buffer.from(head) : Buffer.alloc(0);
    const timer = setTimeout(() => socket.destroy(), 10_000);
    const deny = (reason) => { clearTimeout(timer); log({ type: "egress_deny", target: String(req.url).slice(0, 200), reason }); socket.destroy(); };
    const onData = (chunk) => {
      buf = Buffer.concat([buf, chunk]);
      const sni = clientHelloSNI(buf);
      if (sni === undefined) { if (buf.length > 16 * 1024 + 5) deny("no TLS ClientHello"); return; }
      socket.off("data", onData);
      socket.pause();
      if (sni === null || sni.toLowerCase().replace(/\.$/, "") !== t.host.toLowerCase().replace(/\.$/, "")) return deny(`TLS server name ${String(sni).slice(0, 100)}`);
      clearTimeout(timer);
      const up = connect(t.port, dial, () => {
        up.write(buf);
        up.pipe(socket); socket.pipe(up);
        socket.resume();
      });
      up.on("error", () => socket.destroy());
      socket.on("close", () => up.destroy());
      log({ type: "egress_allow", host: t.host });
    };
    socket.on("data", onData);
    socket.on("close", () => clearTimeout(timer));
    if (buf.length) onData(Buffer.alloc(0));
  });
  return server;
}

/**
 * The server name in a TLS ClientHello: a string, null when the record is not a ClientHello or names no host,
 * undefined while more bytes are needed. The ClientHello must fit in the first record.
 */
export function clientHelloSNI(b) {
  if (b.length < 5) return undefined;
  if (b[0] !== 0x16) return null;
  const recLen = b.readUInt16BE(3);
  if (b.length < 5 + recLen) return undefined;
  const r = b.subarray(5, 5 + recLen);
  if (r.length < 4 || r[0] !== 0x01) return null;
  if (4 + r.readUIntBE(1, 3) > r.length) return null; // spans records
  let o = 4 + 2 + 32;
  const need = (n) => o + n <= r.length;
  if (!need(1)) return null; o += 1 + r[o];
  if (!need(2)) return null; o += 2 + r.readUInt16BE(o);
  if (!need(1)) return null; o += 1 + r[o];
  if (!need(2)) return null;
  const end = o + 2 + r.readUInt16BE(o); o += 2;
  if (end > r.length) return null;
  while (o + 4 <= end) {
    const type = r.readUInt16BE(o), len = r.readUInt16BE(o + 2);
    o += 4;
    if (o + len > end) return null;
    if (type === 0 && len >= 5 && r[o + 2] === 0) {
      const n = r.readUInt16BE(o + 3);
      return o + 5 + n <= o + len ? r.subarray(o + 5, o + 5 + n).toString("latin1") : null;
    }
    o += len;
  }
  return null;
}

/**
 * Read-only npm registry: GET and HEAD of a path go to the one fixed `upstream` over HTTPS. npm can publish, create
 * users and tokens through the same host, so a CONNECT tunnel to it would carry writes with an attacker's token.
 * npm rewrites registry.npmjs.org tarball URLs to the configured registry (replace-registry-host).
 */
export function createRegistryMirror({ upstream, log, pins }) {
  const base = new URL(upstream);
  const client = base.protocol === "https:" ? https : http;
  const lookup = pinnedLookup(pins);
  const keep = ["accept", "accept-encoding", "user-agent", "if-none-match", "if-modified-since", "npm-command", "range"];
  return http.createServer((req, res) => {
    if ((req.method !== "GET" && req.method !== "HEAD") || !String(req.url).startsWith("/") || String(req.url).startsWith("//")) {
      log({ type: "egress_deny", target: `registry ${req.method} ${String(req.url).split("?")[0].slice(0, 200)}`, reason: "read-only registry" });
      res.writeHead(405, { "content-type": "text/plain" });
      return res.end("Noodle sandbox: the package registry is read-only\n");
    }
    const headers = { host: base.host };
    for (const h of keep) if (req.headers[h]) headers[h] = req.headers[h];
    const up = client.request({ protocol: base.protocol, hostname: base.hostname, port: base.port || undefined, method: req.method, path: req.url, headers, lookup }, (ur) => {
      res.writeHead(ur.statusCode ?? 502, ur.headers);
      ur.on("error", () => res.destroy());
      ur.pipe(res);
    });
    up.on("error", () => { if (!res.headersSent) { res.writeHead(502); res.end(); } else res.destroy(); });
    req.resume();
    up.end();
  });
}

function round(n) { return Math.round(n * 1e6) / 1e6; }

async function readKey() {
  let data = "";
  for await (const chunk of process.stdin) {
    data += chunk;
    const nl = data.indexOf("\n");
    if (nl >= 0) { data = data.slice(0, nl); break; }
  }
  const key = data.trim();
  if (!key) throw new Error("no API key on stdin");
  return key;
}

async function main() {
  const log = (e) => process.stdout.write(JSON.stringify({ src: "proxy", ...e }) + "\n");
  const allowList = (process.env.NOODLE_ALLOW_HOSTS ?? "").split(",").map((s) => s.trim().toLowerCase()).filter(Boolean);
  const local = process.env.NOODLE_LOCAL_MODEL || null;
  const budget = new Budget(local ? Infinity : Number(process.env.NOODLE_BUDGET_USD ?? "1"));
  const upstream = process.env.NOODLE_UPSTREAM ?? "https://api.anthropic.com";
  const npm = process.env.NOODLE_NPM_UPSTREAM ?? "";
  const pins = process.env.NOODLE_PINS === undefined ? undefined : parsePins(process.env.NOODLE_PINS);
  let key = await readKey();
  // Listen only on the run's internal network: the alias "proxy" resolves there and nowhere else,
  // so containers on the default bridge cannot spend the key or use the allow list.
  const host = process.env.NOODLE_LISTEN_HOST ?? (await dns.lookup("proxy", { family: 4 })).address;
  createGateway({ key, upstream, budget, log, pins, local, provider: process.env.NOODLE_PROVIDER === "openai" ? openai : anthropic(local) }).listen(8080, host);
  key = null; // only the gateway closure keeps it
  createEgressProxy({ allowList, log, pins }).listen(3128, host);
  if (npm) createRegistryMirror({ upstream: npm, log, pins }).listen(4873, host);
  log({ type: "ready", allow_hosts: npm ? [...allowList, "npm (read-only)"] : allowList, limit_usd: budget.limitUsd });
  process.on("SIGTERM", () => process.exit(0));
}

// Tests import this module; the container starts it with NOODLE_PROXY_MAIN=1.
if (process.env.NOODLE_PROXY_MAIN === "1") {
  main().catch((e) => { process.stdout.write(JSON.stringify({ src: "proxy", type: "fatal", message: e.message }) + "\n"); process.exit(1); });
}
