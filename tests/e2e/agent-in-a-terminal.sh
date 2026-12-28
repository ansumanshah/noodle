#!/usr/bin/env bash
# shellcheck shell=bash
# E2E checks: `noodle agent run --interactive` (ADR 0010) in a real pseudo terminal, with a scripted fake `claude`.
# Sourced by tests/e2e.sh; do not run directly. Uses the ag_ helpers of agent.sh.

# The agent image with a fake `claude` that talks to a person. Like the real one it reads single keys, stops itself on
# Ctrl-Z and leaves on the second Ctrl-C.
ag_tty_image() {
  local ctx; ctx=$(mktemp -d "$E2E_BASE/ctx-tty.XXXXXX")
  cat >"$ctx/claude" <<'NODE'
#!/usr/bin/env node
const fs = require("fs"), e = process.env, a = process.argv;
const seeded = JSON.parse(fs.readFileSync(`${e.HOME}/.claude.json`)).projects["/work"].hasTrustDialogAccepted;
const ok = seeded && process.stdin.isTTY && process.stdout.isTTY && e.DISABLE_LOGIN_COMMAND === "1" && !a.includes("-p") && !a.includes("--max-budget-usd");
const rl = require("readline").createInterface({ input: process.stdin, output: process.stdout, terminal: true, prompt: "" });
let interrupts = 0;
rl.on("SIGINT", () => { if (++interrupts === 2) process.exit(0); console.log("AGAIN to leave"); });
rl.on("SIGTSTP", () => { console.log("SUSPENDED"); process.kill(process.pid, "SIGSTOP"); });
process.on("SIGCONT", () => { process.stdin.setRawMode(true); console.log("RESUMED"); });
rl.on("line", async (line) => {
  if (line === "/exit") process.exit(0);
  fs.writeFileSync("/work/hello.txt", line + "\n");
  const r = await fetch(`${e.ANTHROPIC_BASE_URL}/v1/messages`, { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ model: "claude-haiku-4-5", max_tokens: 10, messages: [{ role: "user", content: line }] }) });
  await r.text();
  console.log(`REPLY ${r.status}`);
});
console.log(ok ? `READY first=${a.at(-1)}` : `WRONG ${a.join(" ")}`);
NODE
  printf 'FROM %s\nUSER root\nCOPY claude /usr/local/bin/claude\nRUN chmod 755 /usr/local/bin/claude\nUSER node\n' "$AG_IMAGE" >"$ctx/Dockerfile"
  timeout -k 5 300 "$DOCKER" build -q -t noodle-agent-e2e-tty:1 "$ctx" >/dev/null
}

# usage: ag_session <timeout> "WAIT=>DO" ...   runs a session on AG_REPO. DO is text to type, or one of CTRL-C, CTRL-Z,
# DETACH, HANGUP (close the terminal), TERM and KILL (signals to noodle). Prints the screen, noodle's exit code and
# whether the terminal's modes are what they were. A small parent plays the shell: it must outlive noodle, or the
# terminal is gone before its modes can be read.
ag_session() {
  NOODLE_AGENT_IMAGE=noodle-agent-e2e-tty:1 NOODLE_AGENT_UPSTREAM=http://$AG_UP:8443 NOODLE_AGENT_KEY_COMMAND="/bin/echo $AG_KEY" \
    PATH="$(dirname "$DOCKER"):$PATH" TERM=xterm-256color python3 -I - "${NOODLE_BIN:-$ROOT/.build/release/noodle}" "$AG_REPO" "$@" <<'PYTHON'
import fcntl, os, pty, select, signal, struct, subprocess, sys, termios, time
noodle, repo, limit = sys.argv[1:4]
steps = [s.split("=>") for s in sys.argv[4:]]
keys = {"CTRL-C": b"\x03", "CTRL-Z": b"\x1a", "DETACH": b"\x1e\x1e\x1e"}
result, report = os.pipe()

def modes():
    m = termios.tcgetattr(0)
    m[3] &= ~getattr(termios, "PENDIN", 0x20000000)   # set by the kernel itself while input waits
    return m

pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 200, 0, 0))
    before = modes()
    child = subprocess.Popen([noodle, "agent", "run", repo, "--interactive", "--task", "first words",
                              "--model", "claude-haiku-4-5", "--timeout", limit])
    signal.signal(signal.SIGINT, lambda *_: None)
    signal.signal(signal.SIGHUP, lambda *_: child.send_signal(signal.SIGHUP))
    os.write(report, b"%d\n" % child.pid)
    code = child.wait()
    try: after = "same" if modes() == before else "changed"
    except termios.error: after = "gone"
    os.write(report, f"EXIT {code}\nMODES {after}\n".encode())
    # The last output is lost once the session leader is gone. After a kill -9 the window stays open, as a real one does:
    # closing it would end the session before its own limit, 50 seconds after the start.
    time.sleep(60 if code == -9 else 0.5)
    os._exit(0)

os.close(report)
target, out, seen, told, end = int(os.read(result, 32)), b"", 0, b"", time.time() + 150
while time.time() < end:
    ready = select.select([result] + ([fd] if fd is not None else []), [], [], 0.5)[0]
    if fd in ready:
        try: out += os.read(fd, 4096)
        except OSError: os.close(fd); fd = None
    if result in ready:
        data = os.read(result, 200)
        if not data: break
        told += data
    while fd is not None and steps and (at := out.find(steps[0][0].encode(), seen)) >= 0:
        wait, do = steps.pop(0)
        seen = at + len(wait)
        if do == "HANGUP": os.close(fd); fd = None
        elif do in ("TERM", "KILL"): os.kill(target, getattr(signal, "SIG" + do))
        else: os.write(fd, keys.get(do) or do.encode() + b"\r")
if not told:
    os.kill(target, signal.SIGKILL)
    told = b"EXIT never"
print(out.decode(errors="replace").replace("\r", ""))
print(told.decode())
PYTHON
}

# usage: ag_ended <status> <output>   the run has this status, the folder is untouched and nothing is left running.
ag_ended() {
  AG_ID=$(printf '%s\n' "$2" | sed -n 's/^run \([0-9a-f-]*\): copying.*/\1/p' | head -1)
  [ -n "$AG_ID" ] || { echo "no run id: $2"; return 1; }
  eq "$(plutil -extract status raw "$NOODLE_HOME/agent-runs/$AG_ID/meta.json")" "$1" || { echo "$2"; return 1; }
  has "$(ag_cli agent diff "$AG_ID")" "+typed in a terminal"
  eq "$(ag_digest "$AG_REPO")" "$AG_BEFORE"
  eq "$(d ps -aq --filter label=dev.getnoodle.agent-run | wc -l | tr -d ' ')" 0
  eq "$(d network ls -q --filter label=dev.getnoodle.agent-run | wc -l | tr -d ' ')" 0
  [ ! -e "$NOODLE_HOME/agent-runs/$AG_ID/work" ] || { echo "workspace copy left behind"; return 1; }
}

ag_tty_setup() { ag_image; ag_tty_image; ag_upstream; ag_repo; AG_BEFORE=$(ag_digest "$AG_REPO"); }
AG_FIRST="READY first=first words=>typed in a terminal"

t_agent_interactive_session_returns_a_patch_and_leaves_nothing_behind() {
  ag_tty_setup
  local out
  out=$(ag_cli agent run "$AG_REPO" --interactive 2>&1) && { echo "ran without a terminal"; return 1; }
  has "$out" "needs a terminal"
  out=$(ag_session 2m "$AG_FIRST" "REPLY 200=>/exit")
  ag_ended succeeded "$out"
  has "$out" "EXIT 0"
  has "$out" "MODES same"
  has "$out" "1 files changed, gateway spend \$0.1"
  lacks "$out" "(run total"
  if ag_home_has_key; then echo "key written to disk"; return 1; fi
  ag_cli agent apply "$AG_ID" >/dev/null
  eq "$(cat "$AG_REPO/hello.txt")" "typed in a terminal"
  d rm -f e2e-agent-upstream >/dev/null
}

t_agent_interactive_session_handles_ctrl_c_and_ctrl_z() {
  ag_tty_setup
  local out
  out=$(ag_session 2m "$AG_FIRST" "REPLY 200=>CTRL-Z" "RESUMED=>typed in a terminal again" "REPLY 200=>CTRL-C" "AGAIN to leave=>CTRL-C")
  ag_ended succeeded "$out"
  has "$out" "EXIT 0"
  has "$out" "MODES same"
  has "$(ag_cli agent diff "$AG_ID")" "+typed in a terminal again"
  d rm -f e2e-agent-upstream >/dev/null
}

t_agent_interactive_session_gives_the_terminal_back_when_it_is_cut_off() {
  ag_tty_setup
  local out how reset; reset=$(printf '\033[?1049l')
  for how in TERM DETACH HANGUP; do
    out=$(ag_session 2m "$AG_FIRST" "REPLY 200=>$how")
    ag_ended cancelled "$out" || { echo "after $how"; return 1; }
    lacks "$out" "EXIT 0"
    [ "$how" = HANGUP ] && continue   # no terminal left to give back
    has "$out" "MODES same"
    has "$out" "$reset"
  done
  d rm -f e2e-agent-upstream >/dev/null
}

t_agent_interactive_session_ends_at_its_time_limit() {
  ag_tty_setup
  local out; out=$(ag_session 20s "$AG_FIRST")
  ag_ended timed_out "$out"
  has "$out" "its time limit was reached"
  has "$out" "MODES same"
  lacks "$out" "EXIT 0"
  d rm -f e2e-agent-upstream >/dev/null
}

# The host's time limit is gone with noodle; the one in the container, 30 seconds later, is not.
t_agent_interactive_session_ends_by_itself_after_noodle_is_killed() {
  ag_tty_setup
  local out name; out=$(ag_session 20s "$AG_FIRST" "REPLY 200=>KILL")
  has "$out" "EXIT -9"
  name=noodle-agent-$(printf '%s\n' "$out" | sed -n 's/^run \([0-9a-f-]*\): copying.*/\1/p' | head -1)
  eq "$(d inspect -f '{{.State.Running}} {{.State.ExitCode}}' "$name")" "false 124"
  out=$(ag_session 2m "$AG_FIRST" "REPLY 200=>/exit")   # the next run removes what is left
  ag_ended succeeded "$out"
  d rm -f e2e-agent-upstream >/dev/null
}
