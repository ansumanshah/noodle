// bun test tools/agent-sandbox
import { afterEach, describe, expect, test } from "bun:test";
import http from "node:http";
import { MAX_OUTPUT_TOKENS, openai, remotePart, responsesCost, sanitizeResponsesBody } from "./openai.mjs";
import { Budget, ResponseMeter, createGateway } from "./proxy.mjs";

const servers = [];
afterEach(() => { while (servers.length) servers.pop().close(); });
const listen = (s) => new Promise((r) => { servers.push(s); s.listen(0, "127.0.0.1", () => r(s.address().port)); });

/** The shape Codex 0.179.0 sends: its tools are an item of the input. */
const request = (more = {}, tools = [{ type: "namespace", name: "functions", tools: [{ type: "custom", name: "exec" }, { type: "function", name: "wait", parameters: { type: "object", properties: { file_id: { type: "string" }, tools: { type: "array" } } } }] }]) => ({
  model: "gpt-6.2-sol", stream: true, store: true, tool_choice: "auto", parallel_tool_calls: false, reasoning: { effort: "low", context: "all_turns" },
  include: ["reasoning.encrypted_content"], prompt_cache_key: "k", text: { verbosity: "low" }, client_metadata: { "x-codex-installation-id": "secret-id" },
  input: [{ type: "additional_tools", role: "developer", tools }, { type: "message", role: "user", content: [{ type: "input_text", text: "Fix it" }] }], ...more,
});
const answer = (usage, type = "response.completed") => `event: response.created\ndata: {"type":"response.created","response":{"usage":null}}\n\nevent: ${type}\ndata: ${JSON.stringify({ type, response: { object: "response", usage } })}\n\n`;

async function gateway(reply, limit = 1) {
  const seen = [], logs = [];
  const upstream = await listen(http.createServer((req, res) => {
    let b = ""; req.on("data", (c) => (b += c)); req.on("end", () => { seen.push({ url: req.url, headers: req.headers, body: JSON.parse(b) }); reply(res); });
  }));
  const budget = new Budget(limit);
  const port = await listen(createGateway({ key: "sk-real-key", upstream: `http://127.0.0.1:${upstream}`, budget, log: (e) => logs.push(e), provider: openai }));
  const post = (body, path = "/v1/responses") => fetch(`http://127.0.0.1:${port}${path}`, { method: "POST", body: JSON.stringify(body),
    headers: { "content-type": "application/json", authorization: "Bearer placeholder", "x-api-key": "other", "openai-organization": "org-other", "x-codex-turn-metadata": "secret-id", "anthropic-beta": "x" } });
  return { post, seen, logs, budget };
}
const stream = (text) => (res) => { res.writeHead(200, { "content-type": "text/event-stream", "openai-organization": "org-real" }); res.end(text); };

describe("Codex gateway", () => {
  test("forwards the one route with the real key, without what names this Mac, and meters it", async () => {
    const g = await gateway(stream(answer({ input_tokens: 10_000, input_tokens_details: { cached_tokens: 4_000, cache_write_tokens: 5_000 }, output_tokens: 1_000 })));
    const r = await g.post(request());
    expect(r.status).toBe(200);
    expect(r.headers.get("openai-organization")).toBeNull();
    await r.text();
    const [{ url, headers, body }] = g.seen;
    expect(url).toBe("/v1/responses");
    expect(headers.authorization).toBe("Bearer sk-real-key");
    for (const h of ["x-api-key", "openai-organization", "x-codex-turn-metadata", "anthropic-beta"]) expect(headers[h]).toBeUndefined();
    expect(JSON.stringify(body)).not.toContain("secret-id");
    expect(body).toMatchObject({ store: false, service_tier: "default", max_output_tokens: MAX_OUTPUT_TOKENS });
    await Bun.sleep(10);
    const cost = (1_000 * 2 + 4_000 * 0.1 + 5_000 * 2.5 + 1_000 * 10) / 1e6;
    expect(g.logs.find((l) => l.type === "meter").cost_usd).toBeCloseTo(cost, 9);
    expect(g.budget.spentUsd).toBeCloseTo(cost, 9);
    expect(JSON.stringify(g.logs)).not.toContain("sk-real-key");
  });

  test("other routes never reach OpenAI", async () => {
    const g = await gateway(stream(""));
    for (const path of ["/v1/responses/compact", "/v1/responses?x=1", "/v1/files", "/v1/chat/completions", "/v1/messages", "/v1/models"]) expect((await g.post(request(), path)).status).toBe(404);
    expect(g.seen).toHaveLength(0);
  });

  test("an answer that breaks off counts as a full one", async () => {
    const g = await gateway((res) => { res.writeHead(200, { "content-type": "text/event-stream" }); res.write('data: {"type":"response.created","response":{}}\n\n'); setTimeout(() => res.destroy(), 5); }, 100);
    await g.post(request()).then((r) => r.text()).catch(() => {});
    await Bun.sleep(30);
    expect(g.budget.spentUsd).toBeGreaterThan(MAX_OUTPUT_TOKENS * 10 / 1e6);
    expect(g.budget.spentUsd).toBeLessThan(MAX_OUTPUT_TOKENS * 10 / 1e6 + 0.01);
  });

  test("a request made to break the gateway is refused, and the next one works", async () => {
    const g = await gateway(stream(answer({ input_tokens: 1, output_tokens: 1 })));
    expect((await g.post(request({ model: { toString: 1, valueOf: 1 } }))).status).toBe(400);
    expect((await g.post(request())).status).toBe(200);
  });

  test("nothing more goes out once the budget is spent", async () => {
    const g = await gateway(stream(answer({ input_tokens: 0, output_tokens: 20_000 })), 0.2);
    await (await g.post(request())).text();
    await Bun.sleep(10);
    const second = await g.post(request());
    expect(second.status).toBe(400);
    expect((await second.json()).error.message).toContain("budget");
    expect(g.seen).toHaveLength(1);
  });
});

describe("what Codex may ask for", () => {
  const reason = (body) => sanitizeResponsesBody(body)[1];
  test("its own request passes", () => expect(reason(request())).toBeNull());
  test("a tool that runs at OpenAI is refused wherever it is", () => {
    for (const type of ["web_search", "file_search", "code_interpreter", "image_generation", "mcp", "computer", "shell", "tool_search", undefined]) {
      expect(reason(request({}, [{ type }]))).toContain("server tool");
      expect(reason(request({}, [{ type: "namespace", name: "n", tools: [{ type }] }]))).toContain("server tool");
      expect(reason({ ...request(), tools: [{ type }] })).toContain("server tool");
    }
    expect(reason(request({}, [null]))).toContain("server tool");
  });
  test("fields that bring in work or text the gateway never sees are refused", () => {
    for (const f of ["background", "previous_response_id", "conversation", "prompt", "prompt_cache_options", "something_new"]) expect(reason(request({ [f]: "x" }))).toContain(f);
  });
  test("nothing OpenAI would have to fetch", () => {
    const content = (c) => request({ input: [{ type: "message", role: "user", content: [c] }] });
    expect(reason(content({ type: "input_image", image_url: "https://example.com/?secret" }))).toContain("image address");
    expect(reason(content({ type: "input_image", image_url: "data:image/png;base64,AA" }))).toBeNull();
    expect(reason(content({ type: "input_file", file_url: "https://example.com" }))).toContain("file_url");
    expect(reason(content({ type: "input_file", file_id: "file-1" }))).toContain("file_id");
    expect(reason(request({ input: [{ type: "item_reference", id: "rs_1" }] }))).toContain("item_reference");
    expect(reason(content({ type: "input_image", image_url: { url: "https://example.com" } }))).toContain("image address");
    for (const item of [{ id: "rs_1" }, { id: "rs_1", type: null }, null]) expect(reason(request({ input: [item] }))).toContain("without a type");
    let deep = { type: "web_search" }; for (let i = 0; i < 80; i++) deep = [deep];
    expect(remotePart(deep)).not.toBeNull();
  });
  test("only a streamed answer, which the meter can read", () => {
    for (const stream of [false, undefined, "true"]) expect(reason(request({ stream }))).toContain("streamed");
  });
  test("only the models with a price", () => {
    for (const model of ["gpt-5", "claude-opus-5-6", "constructor", undefined]) expect(reason(request({ model }))).toContain("model");
  });
});

test("a request above 272,000 tokens costs double, and half as much again for its output", () => {
  expect(responsesCost("gpt-6.2-sol", { input_tokens: 300_000, output_tokens: 1_000 })).toBeCloseTo((300_000 * 4 + 1_000 * 15) / 1e6, 9);
  expect(responsesCost("gpt-5", { input_tokens: 1 })).toBeNull();
});

test("a failed or cut-short answer is still paid for", () => {
  for (const type of ["response.incomplete", "response.failed"]) {
    const m = new ResponseMeter(openai.readUsage);
    m.push(answer({ input_tokens: 5, output_tokens: 7 }, type)); m.finish();
    expect(m.final).toBe(true);
    expect(m.usage).toEqual({ input_tokens: 5, output_tokens: 7 });
  }
});
