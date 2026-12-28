// Fake Anthropic Messages API for the agent e2e. Each POST /v1/messages costs exactly $0.10 on claude-haiku-4-5
// (20,000 output tokens at $5 per million). Logs one line per request: whether the gateway sent the expected key
// (compared by SHA-256, so the key itself is never in this container's config) and the path.
// POST /v1/responses is OpenAI's side for the real Codex: two steps that change files, then a closing message. Each
// costs $0.01 on gpt-6-luna (20,000 output tokens at $0.50 per million).
import http from "node:http";
import crypto from "node:crypto";

const want = process.env.KEY_SHA256 ?? "";
const patch = "*** Begin Patch\n*** Add File: made-by-codex.txt\n+hello from codex\n*** End Patch\n";
const steps = [
  `const r = await tools.exec_command({ cmd: "echo two >> a.txt; echo user-$(id -u); env | grep OPENAI; touch .git/x || echo git-closed-$((40+2)); curl -sf -o /dev/null https://example.org/ || echo no-way-out-$((40+2))" }); text(r.output);`,
  `text(await tools.apply_patch(${JSON.stringify(patch)}));`,
];
let step = 0;
const responses = (res) => {
  const script = steps[step++];
  const item = script ? { type: "custom_tool_call", id: `ctc_${step}`, call_id: `call_${step}`, namespace: "functions", name: "exec", input: script }
    : { type: "message", id: "msg_1", role: "assistant", content: [{ type: "output_text", text: "Added a file and a line.", annotations: [] }] };
  const usage = { input_tokens: 0, input_tokens_details: { cached_tokens: 0 }, output_tokens: 20000, output_tokens_details: { reasoning_tokens: 0 }, total_tokens: 20000 };
  const events = [["response.created", { response: { id: `resp_${step}`, status: "in_progress" } }], ["response.output_item.added", { output_index: 0, item }],
    ["response.output_item.done", { output_index: 0, item }], ["response.completed", { response: { id: `resp_${step}`, object: "response", status: "completed", output: [item], usage } }]];
  res.writeHead(200, { "content-type": "text/event-stream" });
  res.end(events.map(([type, more]) => `event: ${type}\ndata: ${JSON.stringify({ type, ...more })}\n\n`).join(""));
};
const handler = (port) => (req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const got = crypto.createHash("sha256").update(String(req.headers["x-api-key"] ?? String(req.headers.authorization ?? "").replace("Bearer ", ""))).digest("hex");
    process.stdout.write(JSON.stringify({ port, method: req.method, path: req.url, auth: got === want ? "ok" : "bad", authorization: req.headers.authorization ? "set" : null }) + "\n");
    if (req.url === "/v1/responses") return responses(res);
    const reply = JSON.stringify({ id: "msg_e2e", type: "message", role: "assistant", model: "claude-haiku-4-5", content: [{ type: "text", text: "ok" }],
      stop_reason: "end_turn", usage: { input_tokens: 0, output_tokens: 20000 } });
    res.writeHead(200, { "content-type": "application/json", "anthropic-organization-id": "org-e2e" });
    res.end(reply);
  });
};
// 8443 is the gateway's upstream (pinned); 8444 is never pinned, so the proxy container must not reach it.
http.createServer(handler(8443)).listen(8443, "0.0.0.0");
http.createServer(handler(8444)).listen(8444, "0.0.0.0");
