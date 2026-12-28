#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: exec. Sourced by tests/e2e.sh; do not run directly.

# ===================================================================== checks: exec
t_exec_runs_a_command_in_a_running_container() { sleeper e2e-ex; eq "$(d exec e2e-ex echo hi)" hi; }
t_exec_returns_fast_output_intact() {
  sleeper e2e-fast-exec
  d exec e2e-fast-exec sh -c 'mkdir -p /data; printf final-exec-canary >/data/marker'
  local i
  printf final-exec-canary >"$WORK/expected-exec"
  for i in $(seq 1 100); do
    d exec e2e-fast-exec cat /data/marker >"$WORK/actual-exec"
    cmp "$WORK/expected-exec" "$WORK/actual-exec" || { echo "output mismatch on exec $i"; return 1; }
  done
}
# The daemon keeps spare exec streams whose guest child was forked earlier; each change here must reach the next exec.
t_exec_sees_containers_changed_since_the_last_exec() {
  sleeper e2e-spare
  eq "$(d exec e2e-spare echo one)" one
  sleeper e2e-spare2
  eq "$(d exec e2e-spare2 echo new)" new
  d restart -t 0 e2e-spare >/dev/null
  eq "$(d exec e2e-spare echo restarted)" restarted
  d pause e2e-spare >/dev/null
  fails d exec e2e-spare true
  d unpause e2e-spare >/dev/null
  d kill e2e-spare >/dev/null
  fails d exec e2e-spare true
  eq "$(d exec e2e-spare2 echo still)" still
}
t_exec_passes_back_the_exit_code() { sleeper e2e-ec; exit_is 5 d exec e2e-ec sh -c 'exit 5'; }
t_exec_honors_environment_workdir_and_user() {
  sleeper e2e-ew
  eq "$(d exec -e X=1 -w /usr -u 1000 e2e-ew sh -c 'echo $X $(pwd) $(id -u)')" "1 /usr 1000"
}
t_exec_passes_stdin_to_the_command() { sleeper e2e-ei; eq "$(echo fed | d exec -i e2e-ei cat)" fed; }
t_exec_passes_large_stdin_intact() {
  sleeper e2e-eil
  local n
  n=$(head -c 10485760 /dev/zero | timeout 120 "$DOCKER" exec -i e2e-eil cat | wc -c | tr -d ' ')
  eq "$n" 10485760
}
t_exec_with_a_terminal_works() {
  sleeper e2e-et
  has "$(with_tty "$DOCKER" exec -t e2e-et sh -c 'test -t 0 && echo istty' | tr -d '\r')" istty
}
t_exec_detached_runs_in_the_background() {
  sleeper e2e-ed
  d exec -d e2e-ed sh -c 'sleep 1; echo done > /tmp/ed'
  wait_for 10 sh -c "'$DOCKER' exec e2e-ed test -f /tmp/ed"
}
t_exec_in_a_stopped_container_fails() {
  d run --name e2e-es "$IMG" true
  fails d exec e2e-es true
}
t_exec_privileged_gets_extra_capabilities() {
  # Privileged exec works in a container that runs in the privileged VM ...
  sleeper e2e-ep --privileged
  exit_is 0 d exec --privileged e2e-ep mount -t tmpfs none /mnt
  eq "$(d exec --privileged e2e-ep sh -c 'awk "/CapEff/{print \$2}" /proc/self/status')" "$(d exec e2e-ep sh -c 'awk "/CapBnd/{print \$2}" /proc/self/status')"
  # ... and is refused, with the reason, for an ordinary container: a running process cannot change VMs.
  sleeper e2e-epo
  local msg; msg=$(d exec --privileged e2e-epo true 2>&1) && { echo "expected refusal"; return 1; }
  has "$msg" "privileged VM"
  fails d exec e2e-epo mount -t tmpfs none /mnt
}


# Drive a docker command through a real pty: send typed lines, collect everything the terminal printed.
# usage: pty_session LINES DOCKER_ARGS...   prints the terminal output, then "EXIT <status>"
pty_session() {
  local lines=$1; shift
  TERM=xterm-256color python3 -I - "$lines" "$DOCKER" "$@" <<'PYTHON'
import fcntl, os, pty, select, struct, sys, termios, time
lines, argv = sys.argv[1], sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    os.execv(argv[0], argv)
buf = b""
sent = False
deadline = time.time() + 90
status = None
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 0.5)
    if r:
        try:
            data = os.read(fd, 4096)
        except OSError:
            data = b""
        if not data:
            break
        buf += data
    # the shell has printed a prompt: type the whole script, as a person would
    if not sent and (b"# " in buf or b"$ " in buf):
        for line in lines.split("|"):
            os.write(fd, line.encode() + b"\r")
            time.sleep(0.2)
        sent = True
try:
    _, status = os.waitpid(pid, 0)
except ChildProcessError:
    pass
sys.stdout.write(buf.decode(errors="replace").replace("\r", ""))
print("EXIT", os.waitstatus_to_exitcode(status) if status is not None else "none")
PYTHON
}
t_exec_terminal_typed_input_returns_output_with_the_right_term() {
  local out
  out=$(pty_session 'echo MARK$((20+22))|echo T=$TERM|stty size|tty|exit 3' run --rm -it -e TERM "$IMG" sh)
  has "$out" "MARK42"
  has "$out" "T=xterm-256color"
  has "$out" "24 80"
  has "$out" "/dev/pts/"
  has "$out" "EXIT 3"
  # the same through exec into a running container, and a failing typed command reports its status
  sleeper e2e-tty
  out=$(pty_session 'echo X$((5*5))|echo T=$TERM|false|echo S=$?|exit 4' exec -it -e TERM e2e-tty sh)
  has "$out" "X25"
  has "$out" "T=xterm-256color"
  has "$out" "S=1"
  has "$out" "EXIT 4"
}
# The exec worker closes the other containers' logs; a low descriptor freed that way must not end up under the terminal.
t_exec_terminal_works_beside_other_running_containers() {
  local i
  for i in 1 2 3 4 5 6; do sleeper "e2e-ttyn$i"; done
  for i in 1 2 3 4 5 6; do eq "$(d exec -t "e2e-ttyn$i" echo "t$i" | tr -d '\r')" "t$i"; done
}
t_exec_many_parallel_commands_keep_their_own_exit_codes() {
  sleeper e2e-px
  local i
  for i in $(seq 1 50); do
    ( rc=0; out=$(d exec e2e-px sh -c "echo out$i; exit $i") || rc=$?; echo "$rc $out" >"$WORK/px$i" ) &
  done
  wait
  for i in $(seq 1 50); do eq "$(cat "$WORK/px$i")" "$i out$i"; done
}

# `noodle debug`: the container's own shell, or a debug shell beside a container that has none.
shell_cli() { timeout -k 5 90 "${NOODLE_CLI:-$ROOT/.build/release/noodle}" debug "$@"; }
shell_helpers() { d ps -aq --filter "label=dev.getnoodle.debug-shell=$(d inspect -f '{{.Id}}' "$1")"; }
noshell_image() { # an image of one static-like program, run as another user, with no shell
  local c; c=$(mkctx)
  printf 'FROM %s AS b\nFROM scratch\nCOPY --from=b /bin/busybox /busybox\nCOPY --from=b /lib /lib\nCOPY note /etc/note\nUSER 1000\nENTRYPOINT ["/busybox"]\n' "$IMG" >"$c/Dockerfile"
  echo from-the-image >"$c/note"
  d build -q -t e2e/noshell:1 "$c" >/dev/null
}
t_debug_shell_shows_processes_ports_and_files_of_a_container_without_a_shell() {
  noshell_image
  d run -d --name e2e-dbg --read-only --cap-drop ALL --security-opt no-new-privileges e2e/noshell:1 nc -lk -p 8080 -e /busybox echo served >/dev/null
  local before out; before=$(insp e2e-dbg '{{.State.StartedAt}} {{.State.Pid}}')
  out=$(printf 'ps\ncat /proc/1/root/etc/note\nnc -w 3 127.0.0.1 8080 </dev/null\ntouch /proc/1/root/x\nexit 7\n' | shell_cli e2e-dbg 2>&1) && return 1 || eq "$?" 7
  has "$out" "Debug shell for e2e-dbg"
  has "$out" "e2e-dbg is read-only"
  has "$out" "/busybox nc -lk -p 8080"
  has "$out" "from-the-image"
  has "$out" "served"
  has "$out" "Read-only file system"
  eq "$(shell_helpers e2e-dbg)" ""
  eq "$(insp e2e-dbg '{{.State.StartedAt}} {{.State.Pid}}')" "$before"
}
t_debug_shell_can_install_tools_and_ends_when_the_container_stops() {
  noshell_image
  d run -d --name e2e-dbg-stop e2e/noshell:1 sleep 600 >/dev/null
  has "$(echo 'apk add --no-cache strace >/dev/null && strace -V' | shell_cli e2e-dbg-stop 2>&1)" "strace -- version"
  ( sleep 30 | shell_cli e2e-dbg-stop >/dev/null 2>&1 ) & local waiting=$!
  wait_for 20 eval 'test -n "$(shell_helpers e2e-dbg-stop)"'
  d stop -t 1 e2e-dbg-stop >/dev/null
  wait_for 20 eval 'test -z "$(shell_helpers e2e-dbg-stop)"'
  wait "$waiting" || true
}
t_debug_shell_joins_a_privileged_container() {
  noshell_image
  d run -d --privileged --name e2e-dbg-priv e2e/noshell:1 sleep 600 >/dev/null
  local out; out=$(echo 'cat /proc/1/root/etc/note' | shell_cli e2e-dbg-priv 2>&1)
  has "$out" "from-the-image"
  has "$out" "real change to e2e-dbg-priv"
}
t_debug_shell_is_removed_when_its_terminal_closes() {
  noshell_image
  d run -d --name e2e-dbg-hup e2e/noshell:1 sleep 600 >/dev/null
  python3 -I - "${NOODLE_CLI:-$ROOT/.build/release/noodle}" debug e2e-dbg-hup <<'PYTHON'
import os, pty, select, sys, time
pid, fd = pty.fork()
if pid == 0: os.execv(sys.argv[1], sys.argv[1:])
seen, end = b"", time.time() + 60
while b"# " not in seen and time.time() < end:
    if select.select([fd], [], [], 0.5)[0]: seen += os.read(fd, 4096)
assert b"# " in seen, seen
os.close(fd)
os.waitpid(pid, 0)
PYTHON
  eq "$(shell_helpers e2e-dbg-hup)" ""
  eq "$(insp e2e-dbg-hup '{{.State.Running}}')" true
}
t_noodle_debug_uses_the_containers_own_shell_and_says_why_it_cannot_open() {
  sleeper e2e-own
  eq "$(echo 'cat /etc/hostname; exit' | shell_cli e2e-own)" "$(insp e2e-own '{{.Config.Hostname}}')"
  eq "$(shell_helpers e2e-own)" ""
  d stop -t 1 e2e-own >/dev/null
  has "$(shell_cli e2e-own 2>&1 </dev/null || true)" "not running"
  has "$(shell_cli e2e-nobody 2>&1 </dev/null || true)" "no such container"
}
# An egress policy lives in the container's network, so nobody joins it: not a debug shell, and not a plain `docker run`.
t_a_container_with_an_egress_policy_cannot_be_joined() {
  noshell_image
  d run -d --name e2e-dbg-box --label dev.getnoodle.egress=10.0.0.2:443 e2e/noshell:1 sleep 600 >/dev/null
  has "$(shell_cli e2e-dbg-box 2>&1 </dev/null || true)" "egress policy"
  local how
  for how in --pid --network; do
    has "$(d run --rm "$how" container:e2e-dbg-box "$IMG" true 2>&1 || true)" "egress policy"
  done
}
