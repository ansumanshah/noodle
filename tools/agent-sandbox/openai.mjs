// The model gateway's rules for Codex: one route of the OpenAI API, the fields it may use, and what an answer costs.
// proxy.mjs holds everything that is the same for every model provider: the budget, the key, the forwarding and the log.

// USD per million tokens, from OpenAI's API pricing page (2026-12-26), standard tier, 30-minute cache writes.
export const OPENAI_PRICES = {
  "gpt-6.3-astra": { input: 8, output: 40, cacheRead: 0.4, cacheWrite: 10 },
  "gpt-6.2-sol": { input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5 },
  "gpt-6.1-terra": { input: 1, output: 5, cacheRead: 0.05, cacheWrite: 1.25 },
  "gpt-6-luna": { input: 0.1, output: 0.5, cacheRead: 0.01, cacheWrite: 0.125 },
};
/** Above this many input tokens the whole request costs double for input and half as much again for output. */
export const LONG_CONTEXT_TOKENS = 272_000;
/** One answer, reasoning included. Bounds how far a single request can go past the budget. */
export const MAX_OUTPUT_TOKENS = 32_000;

/** What Codex 0.180.0 sends, and nothing that starts background work or brings in a stored prompt or an earlier answer. */
const FIELDS = new Set(["model", "instructions", "input", "tools", "tool_choice", "parallel_tool_calls", "reasoning", "store", "stream",
  "stream_options", "include", "prompt_cache_key", "text", "max_output_tokens", "service_tier", "client_metadata", "temperature", "top_p", "truncation"]);
/** Tools the agent runs in its container. Every other type runs at OpenAI, reaches other hosts or is billed apart. */
const CLIENT_TOOLS = new Set(["function", "custom", "namespace"]);

/** The first thing under `value` that would run or fetch something at OpenAI, or null. */
export function remotePart(value, depth = 0) {
  if (value === null || typeof value !== "object") return null;
  if (depth > 64) return "a request nested this deeply";
  if (Array.isArray(value)) { for (const v of value) { const r = remotePart(v, depth + 1); if (r) return r; } return null; }
  // Codex puts its tools into an item of `input`, so a list of tools counts wherever it is.
  for (const t of Array.isArray(value.tools) ? value.tools : []) if (!CLIENT_TOOLS.has(t?.type)) return `server tool ${String(t?.type)}`;
  if (value.type === "item_reference") return "item_reference";
  // A tool may have a parameter of this name, which is a schema and not an address.
  const image = typeof value.image_url === "string" ? value.image_url : value.image_url?.url;
  if (typeof image === "string" && !image.startsWith("data:")) return "an image address";
  for (const k of ["file_url", "file_id"]) if (typeof value[k] === "string") return k;
  for (const v of Object.values(value)) { const r = remotePart(v, depth + 1); if (r) return r; }
  return null;
}

/** Validates and rewrites a /v1/responses body. Returns [body] or [null, reason]. */
export function sanitizeResponsesBody(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) return [null, "body is not a JSON object"];
  if (typeof body.model !== "string" || !Object.hasOwn(OPENAI_PRICES, body.model)) return [null, `model ${String(body.model)} is not allowed`];
  for (const f of Object.keys(body)) if (!FIELDS.has(f)) return [null, `field ${f.slice(0, 60)} is not allowed`];
  // Codex always streams. Only a stream says what was used in a form the meter surely reads.
  if (body.stream !== true) return [null, "an answer that is not streamed is not allowed"];
  // An item without a type is a reference to one stored at OpenAI.
  if (Array.isArray(body.input) && body.input.some((i) => typeof i?.type !== "string" && typeof i?.role !== "string")) return [null, "an input item without a type is not allowed"];
  const remote = remotePart(body);
  if (remote) return [null, `${remote} is not allowed`];
  delete body.client_metadata; // names this installation
  body.store = false;
  body.service_tier = "default"; // the project's own default can be a dearer one
  const asked = body.max_output_tokens;
  body.max_output_tokens = Number.isInteger(asked) && asked > 0 ? Math.min(asked, MAX_OUTPUT_TOKENS) : MAX_OUTPUT_TOKENS;
  return [body, null];
}

/** OpenAI counts cached and newly cached tokens inside input_tokens. */
export function responsesCost(model, usage) {
  const p = Object.hasOwn(OPENAI_PRICES, model) ? OPENAI_PRICES[model] : null;
  if (!p) return null;
  const input = usage?.input_tokens ?? 0, read = usage?.cached_tokens ?? 0, write = usage?.cache_write_tokens ?? 0;
  const long = input > LONG_CONTEXT_TOKENS;
  const inputCost = Math.max(0, input - read - write) * p.input + read * p.cacheRead + write * p.cacheWrite;
  return (inputCost * (long ? 2 : 1) + (usage?.output_tokens ?? 0) * p.output * (long ? 1.5 : 1)) / 1e6;
}

/** The usage in one event of a stream, or in a whole answer. Only the last event has it. */
export function readResponsesUsage(e) {
  const answer = e.object === "response" ? e : ["response.completed", "response.incomplete", "response.failed"].includes(e.type) ? e.response : null;
  const u = answer?.usage;
  if (!u) return null;
  const usage = { input_tokens: u.input_tokens ?? 0, output_tokens: u.output_tokens ?? 0 };
  const { cached_tokens, cache_write_tokens } = u.input_tokens_details ?? {};
  if (cached_tokens) usage.cached_tokens = cached_tokens;
  if (cache_write_tokens) usage.cache_write_tokens = cache_write_tokens;
  return { usage, final: true };
}

/** About three bytes a token, all of it written to the cache: the dearest way to read it. */
const inputTokens = (bytes) => Math.ceil(bytes / 3);
const worstInput = (bytes) => ({ input_tokens: inputTokens(bytes), cache_write_tokens: inputTokens(bytes) });

export const openai = {
  headers: ["content-type", "user-agent"],
  accepts: (method, url) => method === "POST" && url === "/v1/responses",
  counts: () => false,
  sanitize: (body) => sanitizeResponsesBody(body),
  credentials: (key) => ({ authorization: `Bearer ${key}` }),
  reserve: (model, bytes) => responsesCost(model, worstInput(bytes)) ?? Infinity,
  readUsage: readResponsesUsage,
  cost: responsesCost,
  /** A stream that broke off never said what it used, hidden reasoning included, so it counts as a full answer. The agent
   * cannot break one off: the request to OpenAI goes on when it hangs up. */
  unfinished: (body, bytes) => ({ ...worstInput(bytes), output_tokens: body.max_output_tokens }),
};
