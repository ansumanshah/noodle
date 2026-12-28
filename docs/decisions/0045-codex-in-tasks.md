# ADR 0045: Codex as a second agent for Tasks

Status: accepted and built (2026-12-26). Builds on [ADR 0010](0010-agent-sandbox.md); everything there that names no agent holds for both.

## What a person sees

- **The model decides the agent.** The Model menu in New Task gets a third section, "OpenAI", next to "Claude" and "On This Mac". An OpenAI model is run by Codex, every other one by Claude Code. There is no separate agent choice, and in Terminal it is `noodle agent run <folder> --task "…" --model gpt-…`.
- **Setup once.** Codex is a download of its own (about 430 MB unpacked), so nobody gets it who does not want it. With an OpenAI model chosen and Codex missing, the sheet says so and its button is "Set Up Codex". What was typed is still there afterwards. In Terminal: `noodle agent build --codex`.
- **Everything after Start is the same page:** the log, the spending so far, the changes, Apply, Undo, blocked sites, Run Again.
- **Without a key nothing starts.** The sheet asks for an OpenAI API key and keeps it in the Keychain, apart from the Anthropic one. In Terminal the key is `OPENAI_API_KEY`, and without it the command says so before it copies anything. Noodle's key command is not used: it may print an Anthropic key, which would then go to OpenAI. A key that starts with `sk-ant-` is refused for the same reason.
- **No ChatGPT login**, as there is none for Claude plans. Nothing is mounted from `~/.codex`, and OpenAI's own sites cannot be added to the allowed sites of such a run.

## What is shared and what is new

Shared unchanged: the copy, both networks, the rules in the guest, the proxy container, the limits, teardown, the run record, the patch, review, apply and undo. No new file format: a record already holds its model, and the model says which agent it was.

| New | Why it cannot be shared |
|---|---|
| Image target `codex` in the same Dockerfile, on the same base, with its own lockfile and tag | Another program. An update of one agent does not rebuild the other |
| `run-codex.sh` and `codex.toml` | Its flags and settings. It gets the same note about the sandbox |
| `openai.mjs`, a second provider for `proxy.mjs` | Other route, header, usage fields and prices. The budget, the reservation, the two-at-once limit and the log are the same code |
| A parser for `codex exec --json` | Other event names, turned into the events the page already shows |

## What the gateway lets through for OpenAI

Seen by running Codex 0.179.0 with an empty home against a server on this Mac:

- One route is enough: `POST /v1/responses`. Codex asked for nothing else and needed no login.
- It puts its tools in an `additional_tools` item **inside `input`**, not in `tools`. A check of `tools` alone would let web search through. So every `tools` list anywhere in the request is checked, and only `function`, `custom` and `namespace` pass: those run in the container.
- Top-level fields are a fixed list, and any other is refused. That keeps out background jobs, stored prompts and earlier responses, which could bring tools the gateway never sees. `store` is forced to false and `service_tier` to `default`, `client_metadata` (an installation id) is dropped.
- Images only as data in the request: OpenAI would fetch an `http` address itself. File ids and file addresses are refused.
- An answer that breaks off is charged as a full one (32,000 output tokens), because OpenAI reports usage only at its end. Above 272,000 input tokens a request costs double; the gateway counts that, and Codex is told to shorten the conversation before.
- A refusal is HTTP 400. Codex does not try again after it, and ends with exit code 1.

Off in `codex.toml`: web search, apps, plugins, image generation, browser and computer use, memories, hooks, sub-agents, the update check and analytics. Its own sandbox is off because the container is the sandbox.

## Left out

- **`--interactive`.** Codex has its own first-run questions and key handling in a terminal. It is refused with a sentence, not half supported.
- **Codex on a model of this Mac.** Claude Code does that already, and Codex starts with about 40,000 characters of instructions, too much for a local context.

## What cannot be checked without a login or money

One real task on OpenAI: that the prices match a bill, that a real answer has the usage fields where the documentation puts them, and how well Codex works in the container. Everything else runs with the real Codex in the real sandbox against a stand-in for OpenAI.
