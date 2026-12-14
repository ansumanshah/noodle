// Fake Anthropic Messages API for the agent e2e. Each POST /v1/messages costs exactly $0.10 on claude-haiku-4-5
// (20,000 output tokens at $5 per million). Logs one line per request: whether the gateway sent the expected key
// (compared by SHA-256, so the key itself is never in this container's config) and the path.
import http from "node:http";
import crypto from "node:crypto";

const want = process.env.KEY_SHA256 ?? "";
const handler = (port) => (req, res) => {
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const got = crypto.createHash("sha256").update(String(req.headers["x-api-key"] ?? "")).digest("hex");
    process.stdout.write(JSON.stringify({ port, method: req.method, path: req.url, auth: got === want ? "ok" : "bad", authorization: req.headers.authorization ?? null }) + "\n");
    const reply = JSON.stringify({ id: "msg_e2e", type: "message", role: "assistant", model: "claude-haiku-4-5", content: [{ type: "text", text: "ok" }],
      stop_reason: "end_turn", usage: { input_tokens: 0, output_tokens: 20000 } });
    res.writeHead(200, { "content-type": "application/json", "anthropic-organization-id": "org-e2e" });
    res.end(reply);
  });
};
// 8443 is the gateway's upstream (pinned); 8444 is never pinned, so the proxy container must not reach it.
http.createServer(handler(8443)).listen(8443, "0.0.0.0");
http.createServer(handler(8444)).listen(8444, "0.0.0.0");
