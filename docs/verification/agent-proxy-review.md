# Agent sandbox proxy: security review

This review covers the initial Claude Code integration. For the current task runtimes, including Codex, see the [architecture overview](../architecture/overview.md#0045-codex-in-tasks).

Scope: `tools/agent-sandbox/proxy.mjs` as the boundary of [ADR 0010](../architecture/overview.md#0010-disposable-coding-tasks), plus the sandbox wiring around it (`Sources/NoodleAgent`). The attacker is a hostile repository that prompt-injects the agent. The agent can send any bytes to the proxy's ports. Its goals: send repository contents to a server it controls, steal the API key, spend past the budget, or reach the Mac or other containers.

Method: one adversarial read by a separate reviewer of the committed proxy, then a second read of the full wiring by the implementer. Each finding is fixed in this change and has a test, unless the table says otherwise. Proxy unit tests are in `tools/agent-sandbox/proxy.test.mjs` (`bun test tools/agent-sandbox`). Engine-level checks are in `tests/e2e/agent.sh`.

## Findings

| # | Finding | Severity | Fix | Test |
|---|---|---|---|---|
| 1 | Anthropic fetches content given by URL. An `image` or `document` block whose `source` is `{type: "url"}`, also nested in `tool_result`, makes Anthropic's servers GET any URL, carrying whatever the agent encodes in it. `count_tokens` accepts the same body and is free. A `file` source reaches the Files API. | High: exfiltration | `sanitizeBody` walks `system` and `messages` and refuses any `source` that is not `base64`, `text` or `content`, on both routes | `refuses content Anthropic would fetch from elsewhere`; e2e `url-source=400` |
| 2 | Shared CDN addresses. A CONNECT to an allowed host such as `pypi.org` (Fastly) could carry a TLS session whose server name is another customer of the same CDN. | High: exfiltration | The proxy answers the CONNECT, reads the ClientHello and dials only when its server name equals the requested host | `dials only pinned addresses, and only for a ClientHello naming the host`; e2e `connect-wrong-sni` |
| 3 | `proxy.golang.org` and `sum.golang.org` fetch modules from any origin a request names, so a plain GET delivers data to the attacker's server. No account is needed. | High: exfiltration | Removed from the default list (see the registry decision in ADR 0010) | `agentPlanIsolatesNetworkAndMountsOnlyTheCopy` |
| 4 | npm (`registry.npmjs.org`) and `crates.io` accept publishes and logins on the same host name. A token planted in the repository lets the agent publish the code. | High: exfiltration | npm goes through a read-only mirror on `:4873` (GET and HEAD only, one fixed upstream). `crates.io` is off the default list; `index.crates.io` and `static.crates.io` are enough for builds | `the npm mirror is read-only and pinned to one upstream`; e2e `npm-put=405` |
| 5 | A client reset after a refused CONNECT raised an unhandled socket error and killed the proxy. Model calls already in flight were then billed but never metered. | High: unmetered spend | Error handlers on every client socket and `clientError` | `a client reset after a refused CONNECT does not crash the proxy` |
| 6 | An upstream reset mid-stream left the client's response open forever and, with no `message_delta`, metered only the first output token. | Medium: under-metering, hang | On upstream close the client response is destroyed. A stream without its final count is charged an upper bound from the bytes streamed (one token per two bytes), capped at `max_tokens`. The agent cannot trigger this by hanging up: the upstream call continues and is metered | `charges an estimate when the upstream stream ends without its final count` |
| 7 | `max_tokens` was clamped only when it was a number, so `"999999"` or a float skipped the clamp. | Low | Must be a positive integer, then clamped to 32,000 | `needs a numeric max_tokens except for count_tokens` |
| 8 | The `context-1m` beta raises one request's input to about 1M tokens, so the overrun past the budget could reach about $16 on Opus. | Medium: overspend | `context-1m` is dropped from `anthropic-beta`. With 200K-token input and 32K output the overrun stays within two worst-case requests (see ADR 0010) | `drops beta flags that reach other hosts` covers the filter |
| 9 | Two hung upstream calls could hold both in-flight slots for good. | Low: the agent's own run | 15-minute upstream timeout | none (timer) |
| 10 | Upstream response headers leaked `anthropic-organization-id`. | Info | Header dropped | none |
| 11 | Everything above relied on the proxy process alone. A bug in `proxy.mjs` or Node would give the proxy container, which sits on the default bridge, unrestricted egress. | High: defence in depth | Per-container egress policy in the guest (below) | e2e checks |

## Egress enforced in the guest

Each container in a run carries the `dev.getnoodle.egress` label. The guest agent installs an nftables table in that container's own network namespace before the workload starts. Its output chain drops by default and accepts loopback, replies, and the listed rules:

- Agent container: the proxy's address on ports 3128, 8080 and 4873. Everything else, including the VM's address on the internal bridge (the Mac loopback relay, DNS over TCP) and other containers, is dropped. It has no default route either.
- Proxy container: the IPv4 addresses Noodle resolved on the Mac for each allowed host, the npm registry and the model API, on port 443 (the model upstream on its own port). The proxy dials those pinned addresses and never resolves a name itself, so DNS cannot be used to steer it elsewhere.

Containers in a run drop all capabilities, so they cannot change the table. The engine refuses the label together with `--privileged` or `NET_ADMIN`. A failed install fails the container's start.

## Checked and fine

- Route matching is anchored, and only `req.url` of a matched route is forwarded. The upstream host is fixed, so the key cannot be sent anywhere else. Client `x-api-key` and `authorization` are dropped.
- The body is parsed and re-serialised, so duplicate keys and parser differences do not reach the upstream.
- Server tools are refused by `type`, and MCP, code execution, web, computer use, skills, files, fast mode and advisor betas are dropped.
- Plain HTTP and upgrades on `:3128` are refused. CONNECT needs port 443 and an exact host match.
- Pricing uses the requested, validated model, never the model string in the response. Unpriced models are refused.
- Meter lines come only from the proxy's own stream. The host ignores proxy-shaped lines from the agent.
- The key arrives on stdin, stays in the gateway closure and is never logged. The e2e run greps `docker inspect` of both containers, `~/.noodle` (state, logs, run records) and the CLI output for it.
- DNS: a container only on an internal network gets SERVFAIL for outside names (e2e `dns=ESERVFAIL`), so DNS is not an exfiltration channel.

## Open

- Body buffering: a 32 MiB body is held several times during parsing, which can exceed the proxy's 128 MiB limit. The out-of-memory kill fails closed, but the in-flight request is then unmetered. Bounded by the two-request overrun.
- Classic domain fronting inside one allowed name (inner `Host` differing from the TLS name) is left to the CDN, which rejects it for the hosts on the default list. Hosts added with `--allow-host` carry that risk.
- Data the agent sends to Anthropic in prompts is inherent to a hosted model.
- Codex and other agents are not supported: each needs its own gateway routes, prices and body rules.

## Lead review fixes

- NET_RAW: a raw socket skips the output hook, so the engine drops NET_RAW from any container with an egress policy and refuses `--cap-add NET_RAW`.
- Upstream override: plain http only to a private or loopback IPv4 address, and its default port is 80.
- Host git runs (diff, apply) get the scrubbed environment, so `.gitattributes` filters never see the key.
- Before the agent starts, the proxy tries a port outside its policy. If it does not get EPERM or a timeout, the run stops: the engine is not enforcing the policy.
