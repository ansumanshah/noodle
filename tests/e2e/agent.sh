#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: `noodle agent` (ADR 0010) through the real engine, with a scripted fake `claude` and a fake model API
# (tests/e2e/agent-sandbox). Sourced by tests/e2e.sh; do not run directly. Needs the noodle CLI (NOODLE_BIN) and
# pulls node:22-bookworm-slim once.

AG_IMAGE=noodle-agent-e2e:1
AG_KEY=sk-ant-e2e-$$-0123456789abcdefghij   # fake; the gateway sends it only to the fake upstream
ag_cli() { "${NOODLE_BIN:-$ROOT/.build/release/noodle}" "$@"; }
# Skip the sparse VM disk (tens of GB of holes), image blobs and download caches (content-addressed, GBs after a full
# run, never written with run data) and sockets (a read blocks). The run's own state, records and logs are still searched.
ag_home_has_key() {
  /usr/bin/grep -rlF -D skip --exclude=data.img --exclude-dir=blobs --exclude-dir=partial --exclude-dir=cache \
    --exclude-dir=tools --exclude-dir='sc-*' "$AG_KEY" "$NOODLE_HOME" 2>/dev/null
}

ag_image() {
  [ -x "${NOODLE_BIN:-$ROOT/.build/release/noodle}" ] || skip "noodle CLI not built (swift build --product noodle, or set NOODLE_BIN)"
  d image inspect "$AG_IMAGE" >/dev/null 2>&1 && return 0
  local ctx; ctx=$(mktemp -d "$E2E_BASE/ctx.XXXXXX")
  cp "$ROOT"/tools/agent-sandbox/{proxy.mjs,openai.mjs,run-claude.sh,sandbox-note.md} "$ROOT"/tests/e2e/agent-sandbox/* "$ctx/"
  timeout -k 5 600 "$DOCKER" build -q -t "$AG_IMAGE" "$ctx" >/dev/null
}

# Fake model API on the default bridge; sets AG_UP to its address.
ag_upstream() {
  d rm -f e2e-agent-upstream >/dev/null 2>&1
  d run -d --name e2e-agent-upstream -e KEY_SHA256="$(printf %s "$AG_KEY" | shasum -a 256 | cut -d' ' -f1)" \
    --entrypoint node "$AG_IMAGE" /opt/e2e/fake-upstream.mjs >/dev/null
  AG_UP=$(insp e2e-agent-upstream '{{.NetworkSettings.IPAddress}}')
  [ -n "$AG_UP" ] || { echo "no upstream address"; return 1; }
  wait_for 20 d run --rm --entrypoint node "$AG_IMAGE" -e "fetch('http://$AG_UP:8443/x',{method:'POST',body:'{}'}).then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"
}

# A git repo with a committed file, an uncommitted one and an untracked one, in a bind-shareable folder.
ag_repo() {
  AG_REPO=$(mkbind)
  ( cd "$AG_REPO" && git init -q && printf 'one\n' >a.txt && git add a.txt \
    && git -c user.name=t -c user.email=t@example.com commit -qm init && printf 'dirty\n' >>a.txt && printf 'new\n' >untracked.txt )
}

# Everything in the folder, .git included, as one digest.
ag_digest() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256); }

t_agent_run_keeps_the_folder_git_key_and_egress_inside_the_sandbox() {
  ag_image; ag_upstream; ag_repo
  local before; before=$(ag_digest "$AG_REPO")
  local allowed=example.com reachable=0
  curl -s -o /dev/null --max-time 5 "https://$allowed/" && reachable=1
  # The fake agent holds both containers up for 30 s so the checks below can inspect them on a loaded Mac.
  local prompt; prompt=$(printf '{"budget":"0.25","upstream_ip":"%s","allowed":"%s","hold_ms":30000}' "$AG_UP" "$allowed")
  NOODLE_AGENT_IMAGE=$AG_IMAGE NOODLE_AGENT_UPSTREAM=http://$AG_UP:8443 NOODLE_AGENT_KEY_COMMAND="/bin/echo $AG_KEY" PATH="$(dirname "$DOCKER"):$PATH" \
    timeout -k 5 170 "${NOODLE_BIN:-$ROOT/.build/release/noodle}" agent run "$AG_REPO" --task "$prompt" --model claude-haiku-4-5 \
      --budget 0.25 --timeout 2m --allow-host "$allowed" >"$WORK/agent-run.out" 2>&1 &
  local run=$!

  # While both containers run: the key is in no container config, state file or log, and the guest egress policy
  # lets the proxy reach the pinned upstream port but not another port on the same host.
  wait_for 120 sh -c "[ -n \"\$('$DOCKER' ps -q --filter label=dev.getnoodle.agent-run --filter name=-proxy)\" ] && [ \$('$DOCKER' ps -q --filter label=dev.getnoodle.agent-run | wc -l) -eq 2 ]" || { cat "$WORK/agent-run.out"; return 1; }
  local proxy agent; proxy=$(d ps -q --filter label=dev.getnoodle.agent-run --filter name=-proxy)
  agent=$(d ps -q --filter label=dev.getnoodle.agent-run | grep -v "$proxy")
  ! d inspect "$proxy" "$agent" | grep -F "$AG_KEY" || { echo "key in docker inspect"; return 1; }
  if ag_home_has_key; then echo "key under NOODLE_HOME"; return 1; fi
  has "$(insp "$proxy" '{{index .Config.Labels "dev.getnoodle.egress"}}')" "$AG_UP:8443"
  eq "$(d exec "$proxy" node -e "const s=require('net').connect(8443,'$AG_UP');s.on('connect',()=>{console.log('open');process.exit()});s.on('error',e=>{console.log(e.code);process.exit()});setTimeout(()=>{console.log('timeout');process.exit()},3000)")" open
  [ "$(d exec "$proxy" node -e "const s=require('net').connect(8444,'$AG_UP');s.on('connect',()=>{console.log('open');process.exit()});s.on('error',e=>{console.log(e.code);process.exit()});setTimeout(()=>{console.log('timeout');process.exit()},3000)")" != open ] || { echo "proxy reached a port outside its policy"; return 1; }
  # Control: a container without the policy reaches that port.
  eq "$(d run --rm --cap-drop NET_RAW --entrypoint node "$AG_IMAGE" -e "const s=require('net').connect(8444,'$AG_UP');s.on('connect',()=>{console.log('open');process.exit()});s.on('error',e=>{console.log(e.code);process.exit()})")" open

  local rc=0; wait "$run" || rc=$?
  local id; id=$(sed -n 's/^run \([0-9]\{8\}-[0-9]\{6\}-[0-9a-f]\{4\}\): copying.*/\1/p' "$WORK/agent-run.out" | head -1)
  [ -n "$id" ] || { echo "no run id (exit $rc)"; cat "$WORK/agent-run.out"; return 1; }
  local runs=$NOODLE_HOME/agent-runs/$id ev=$NOODLE_HOME/agent-runs/$id/events.ndjson
  [ "$rc" -ne 0 ] || { echo "a budget-stopped run must exit non-zero"; return 1; }

  # The live folder, .git included, is byte-for-byte what it was.
  eq "$(ag_digest "$AG_REPO")" "$before"

  # What the agent saw from inside.
  local c
  for c in argv=ok key-placeholder=ok git-head=EROFS git-hooks=EROFS connect-denied=403 connect-port=403 \
           dns=ESERVFAIL npm-put=405 url-source=400 other-route=404 checks=done; do
    grep -qF "CHECK $c" "$ev" || { echo "missing CHECK $c"; grep -o 'CHECK [^"]*' "$ev"; return 1; }
  done
  # No route off the internal network (the exact error is the kernel's choice; it must not connect).
  # A drop in the output hook shows as EPERM; a missing route as a timeout. Either way, not open.
  for c in vm-gateway proxy-other-port direct-upstream direct-internet direct-mac; do
    if ! grep -qF "CHECK $c=" "$ev" || grep -qF "CHECK $c=open" "$ev"; then echo "$c connected"; return 1; fi
  done
  # "tls" alone means the handshake finished; "tls-ECONNRESET" and the like mean the proxy cut it.
  ! grep -qE 'CHECK connect-wrong-sni=tls([^-]|$)' "$ev" || { echo "a tunnel carried TLS for another name"; return 1; }
  if [ "$reachable" = 1 ]; then grep -qF "CHECK connect-allowed=tls" "$ev" || { echo "allow-listed host not reachable"; grep -o 'CHECK connect[^"]*' "$ev"; return 1; }; fi

  # Spend stops at the budget: $0.10 per call, $0.25 cap, so exactly 3 calls reach the upstream and the run is stopped.
  eq "$(plutil -extract status raw "$runs/meta.json")" budget_exceeded
  local spent; spent=$(plutil -extract gatewaySpentUSD raw "$runs/meta.json")
  awk -v s="$spent" 'BEGIN { exit !(s > 0.29 && s < 0.31) }' || { echo "gateway spend $spent, want 0.30"; return 1; }
  local calls; calls=$(d logs e2e-agent-upstream 2>/dev/null | grep -c '"path":"/v1/messages"' || true)
  eq "$calls" 3
  # The readiness probe in ag_upstream posts /x with no key, so it is left out.
  ! d logs e2e-agent-upstream 2>/dev/null | grep -v '"path":"/x"' | grep -q '"auth":"bad"' || { echo "upstream saw a wrong key"; return 1; }
  ! d logs e2e-agent-upstream 2>/dev/null | grep -q '"port":8444' || { echo "something reached 8444"; return 1; }
  has "$(cat "$runs/meta.json")" '"example.org:443"'
  # The end of the run offers it once, and only a person's own command allows it, for this project alone.
  eq "$(grep -c "noodle agent allow example.org --project" "$WORK/agent-run.out")" 1
  has "$(ag_cli agent allow --project "$AG_REPO")" "no extra sites"
  ag_cli agent allow example.org --project "$AG_REPO" >/dev/null
  eq "$(ag_cli agent allow --project "$AG_REPO")" example.org
  has "$(ag_cli agent allow --project "$WORK")" "no extra sites"
  ag_cli agent allow example.org --project "$AG_REPO" --remove >/dev/null

  # No key in the run record, the event log or the CLI output; no leftovers.
  if ag_home_has_key || grep -lF "$AG_KEY" "$WORK/agent-run.out"; then echo "key written to disk"; return 1; fi
  eq "$(d ps -aq --filter label=dev.getnoodle.agent-run | wc -l | tr -d ' ')" 0
  eq "$(d network ls -q --filter label=dev.getnoodle.agent-run | wc -l | tr -d ' ')" 0
  [ ! -e "$runs/work" ] || { echo "workspace copy left behind"; return 1; }

  # diff shows the edits; apply stages them in the live folder and commits nothing.
  local diff; diff=$(ag_cli agent diff "$id")
  has "$diff" "+hello from the sandbox"
  has "$diff" "+two"
  ! printf '%s' "$diff" | grep -q '^diff --git a/.git/' || { echo "patch touches .git"; return 1; }
  ag_cli agent apply "$id" >/dev/null
  eq "$(cat "$AG_REPO/hello.txt")" "hello from the sandbox"
  eq "$(tail -1 "$AG_REPO/a.txt")" two
  eq "$(git -C "$AG_REPO" rev-list --count HEAD)" 1
  has "$(git -C "$AG_REPO" diff --cached --name-only)" hello.txt
  ag_cli agent undo "$id" >/dev/null
  [ ! -e "$AG_REPO/hello.txt" ] || { echo "undo left hello.txt"; return 1; }
  eq "$(git -C "$AG_REPO" diff --cached --name-only)" ""
  ag_cli agent rm "$id" >/dev/null
  d rm -f e2e-agent-upstream >/dev/null
}

# The real Codex in its own image, against a stand-in for OpenAI: no login, no real key, nothing paid.
t_agent_codex_works_in_the_sandbox_with_a_key_it_never_sees() {
  ag_image; ag_repo
  NOODLE_AGENT_CONTEXT=$ROOT/tools/agent-sandbox PATH="$(dirname "$DOCKER"):$PATH" ag_cli agent build --codex >"$WORK/codex-build.out" 2>&1 || { tail -5 "$WORK/codex-build.out"; return 1; }
  local before; before=$(ag_digest "$AG_REPO")
  local out=$WORK/codex-run.out
  # Without its own key nothing starts, and the key command, which is for Anthropic's, is not asked.
  if NOODLE_AGENT_KEY_COMMAND="/bin/echo $AG_KEY" ag_cli agent run "$AG_REPO" --task x --model gpt-6-luna >"$out" 2>&1; then echo "ran without a key"; return 1; fi
  has "$(cat "$out")" OPENAI_API_KEY
  local key=sk-e2e-$$-0123456789abcdefghij; local AG_KEY=$key; ag_upstream
  NOODLE_AGENT_UPSTREAM=http://$AG_UP:8443 OPENAI_API_KEY=$key PATH="$(dirname "$DOCKER"):$PATH" \
    timeout -k 5 170 "${NOODLE_BIN:-$ROOT/.build/release/noodle}" agent run "$AG_REPO" --task "-- Add a line" --model gpt-6-luna \
      --budget 0.50 --timeout 2m >"$out" 2>&1 || { cat "$out"; return 1; }
  local id; id=$(sed -n 's/^run \([0-9]\{8\}-[0-9]\{6\}-[0-9a-f]\{4\}\): copying.*/\1/p' "$out" | head -1)
  local runs=$NOODLE_HOME/agent-runs/$id; local ev=$runs/events.ndjson
  eq "$(ag_digest "$AG_REPO")" "$before"
  eq "$(plutil -extract status raw "$runs/meta.json")" succeeded
  eq "$(plutil -extract summary raw "$runs/meta.json")" "Added a file and a line."
  local spent; spent=$(plutil -extract gatewaySpentUSD raw "$runs/meta.json")
  awk -v s="$spent" 'BEGIN { exit !(s > 0.029 && s < 0.031) }' || { echo "gateway spend $spent, want 0.03"; return 1; }
  # The log also holds the script itself, so what is looked for is put together only when it runs.
  # What Codex saw from inside: another user, a placeholder for the key, a read-only .git and no way out.
  has "$(cat "$ev")" OPENAI_API_KEY=noodle-gateway-placeholder; has "$(cat "$ev")" git-closed-42; has "$(cat "$ev")" no-way-out-42; has "$(cat "$ev")" user-1000
  ! d logs e2e-agent-upstream 2>/dev/null | grep -v '"path":"/x"' | grep -q '"auth":"bad"' || { echo "upstream saw a wrong key"; return 1; }
  if ag_home_has_key || grep -lF "$key" "$out"; then echo "key written to disk"; return 1; fi
  eq "$(d ps -aq --filter label=dev.getnoodle.agent-run | wc -l | tr -d ' ')" 0
  ag_cli agent apply "$id" >/dev/null
  eq "$(cat "$AG_REPO/made-by-codex.txt")" "hello from codex"
  eq "$(tail -1 "$AG_REPO/a.txt")" two
  ag_cli agent undo "$id" >/dev/null
  [ ! -e "$AG_REPO/made-by-codex.txt" ] || { echo "undo left a file"; return 1; }
  ag_cli agent rm "$id" >/dev/null
  d rm -f e2e-agent-upstream >/dev/null
}

t_agent_egress_label_limits_a_container_to_its_rules() {
  ag_image; ag_upstream
  local probe="for (const p of [8443, 8444]) { const s=require('net').connect(p,'$AG_UP'); s.on('connect',()=>{console.log(p+':open');s.destroy()}); s.on('error',e=>console.log(p+':'+e.code)); setTimeout(()=>{s.destroy()},2500) }"
  local got; got=$(d run --rm --label "dev.getnoodle.egress=$AG_UP:8443" --cap-drop NET_RAW --entrypoint node "$AG_IMAGE" -e "$probe" | sed -n '/:open/p' | sort | tr '\n' ' ')
  eq "$got" "8443:open "
  # A whole subnet, any port.
  got=$(d run --rm --label "dev.getnoodle.egress=${AG_UP%.*}.0/24" --cap-drop NET_RAW --entrypoint node "$AG_IMAGE" -e "$probe" | sed -n '/:open/p' | sort | tr '\n' ' ')
  eq "$got" "8443:open 8444:open "
  # Empty: loopback only.
  got=$(d run --rm --label "dev.getnoodle.egress=" --cap-drop NET_RAW --entrypoint node "$AG_IMAGE" -e "$probe" | sed -n '/:open/p' | sort | tr '\n' ' ')
  eq "$got" ""
  # It must not be removable from inside, and must be well formed.
  ! d run --rm --label "dev.getnoodle.egress=$AG_UP:8443" --cap-add NET_ADMIN "$IMG" true 2>/dev/null || { echo "NET_ADMIN accepted"; return 1; }
  ! d run --rm --label "dev.getnoodle.egress=$AG_UP:8443" --cap-add NET_RAW "$IMG" true 2>/dev/null || { echo "NET_RAW accepted"; return 1; }
  # Raw sockets bypass the output hook, so the engine drops NET_RAW whenever a policy is set.
  eq "$(d run --rm --label "dev.getnoodle.egress=$AG_UP:8443" "$IMG" sh -c 'grep CapBnd /proc/self/status')" "$(d run --rm --cap-drop NET_RAW "$IMG" sh -c 'grep CapBnd /proc/self/status')"
  ! d run --rm --label "dev.getnoodle.egress=example.com:443" "$IMG" true 2>/dev/null || { echo "a name accepted"; return 1; }
  d rm -f e2e-agent-upstream >/dev/null
}
