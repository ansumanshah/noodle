#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: small Docker compatibility details. Sourced by tests/e2e.sh; do not run directly.

# `docker save` writes Docker's OCI layout beside manifest.json, keeps the pulled config digest and loads back.
t_compat_save_archive_is_an_oci_layout_that_loads_back() {
  local f=$WORK/compat-save.tar id
  id=$(insp "$IMG" '{{.Id}}')
  d tag "$IMG" e2e/oci:1
  d save -o "$f" e2e/oci:1
  python3 - "$f" "$id" e2e/oci:1 <<'PY'
import hashlib, json, sys, tarfile
path, image_id, tag = sys.argv[1:4]
t = tarfile.open(path)
files = {m.name.removeprefix("./"): m for m in t.getmembers() if m.isfile()}
def read(name): return t.extractfile(files[name]).read()
def blob(desc):
    name = "blobs/sha256/" + desc["digest"].removeprefix("sha256:")
    data = read(name)
    assert "sha256:" + hashlib.sha256(data).hexdigest() == desc["digest"], ("digest", name)
    assert len(data) == desc["size"], ("size", name)
    return data
assert json.loads(read("oci-layout")) == {"imageLayoutVersion": "1.0.0"}
index = json.loads(read("index.json"))
assert index["schemaVersion"] == 2 and len(index["manifests"]) == 1, index
top = index["manifests"][0]
assert top["mediaType"] == "application/vnd.oci.image.manifest.v1+json", top
assert top["annotations"]["io.containerd.image.name"] == "docker.io/" + tag, top
assert top["annotations"]["org.opencontainers.image.ref.name"] == tag.split(":")[1], top
manifest = json.loads(blob(top))
assert manifest["config"]["digest"] == image_id, (manifest["config"], image_id)
config = json.loads(blob(manifest["config"]))
assert len(manifest["layers"]) == len(config["rootfs"]["diff_ids"])
for layer in manifest["layers"]:
    blob(layer)
legacy = json.loads(read("manifest.json"))
assert legacy[0]["RepoTags"] == [tag], legacy
for name in [legacy[0]["Config"]] + legacy[0]["Layers"]:
    assert name in files, ("manifest.json names a missing file", name)
PY
  d rmi e2e/oci:1 >/dev/null
  d load -i "$f" >/dev/null
  eq "$(insp e2e/oci:1 '{{.Id}}')" "$id"
}

# `docker ps`, `network ls` and `events` refuse filter values Docker refuses, and match what Docker matches.
t_compat_list_filters_refuse_bad_values_and_match_docker() {
  fails d ps --filter status=sleeping
  fails d ps --filter exited=abc
  fails d network ls --filter dangling=yes
  fails d network ls --filter type=bogus
  fails d network ls --filter scope=bogus
  fails d volume ls --filter dangling=yes
  fails d images --filter dangling=yes
  fails d ps --filter is-task=yes
  fails d image prune -f --filter dangling=yes
  # Unknown event filter keys are ignored, not refused, so scripts that Docker accepts keep working.
  d events --since 5s --until "$(date +%s)" --filter bogus=1 --format '{{.Type}}' >/dev/null
  local a b now
  d volume create e2e-compat-keep >/dev/null
  d network create e2e-compat-dangling >/dev/null
  d network create e2e-compat-used >/dev/null
  sleeper e2e-compat-on --network e2e-compat-used
  eq "$(d network ls --filter dangling=true --filter name=e2e-compat --format '{{.Name}}')" e2e-compat-dangling
  eq "$(d network ls --filter dangling=TRUE --filter name=e2e-compat --format '{{.Name}}')" e2e-compat-dangling
  a=$(d network ls --filter dangling=false --format '{{.Name}}' | names_of)
  has "$a" "bridge "; has "$a" "e2e-compat-used "; lacks "$a" e2e-compat-dangling
  eq "$(d network ls --filter scope=local --filter name=e2e-compat -q | count)" 2
  eq "$(d network ls --filter scope=swarm -q | count)" 0
  d rm -f e2e-compat-on >/dev/null
  now=$(date +%s)
  b=$(d events --since 120s --until "$now" --filter container=e2e-compat-on --format '{{.Type}}:{{.Action}}' | names_of)
  has "$b" "container:start"; lacks "$b" "network:"
  has "$(d events --since 120s --until "$now" --filter scope=local --filter network=e2e-compat-used --format '{{.Type}}:{{.Action}}')" "network:create"
  eq "$(d events --since 120s --until "$now" --filter scope=swarm --format '{{.Type}}' | count)" 0
  has "$(d events --since 120s --until "$now" --filter image="${IMG%%:*}" --filter container=e2e-compat-on --format '{{.Action}}')" start
}

# `--platform linux` names only the OS: the engine picks its own CPU, as Docker does.
t_compat_pull_platform_without_architecture_uses_the_engine_cpu() {
  d pull -q --platform linux "$IMG" >/dev/null
  eq "$(d image inspect -f '{{.Os}}/{{.Architecture}}' "$IMG")" linux/arm64
  eq "$(d run --rm --platform linux "$IMG" uname -m)" aarch64
}

# `docker info` never wakes the VM and reports the configured memory and CPUs while it sleeps.
t_compat_info_reports_configured_memory_while_the_vm_sleeps() {
  local api="curl -sf --max-time 30 --unix-socket $SOCK" awake asleep want others c
  # Containers other checks left running keep the VM awake: stop them for this check, start them again after.
  others=$(d ps -q)
  [ -z "$others" ] || d stop -t 0 $others >/dev/null
  [ -z "$others" ] || trap "d start $(echo $others) >/dev/null 2>&1 || true" EXIT
  # A finished build leaves BuildKit up for five minutes. An explicit sleep ends it instead of waiting that out.
  c=$(mkctx); printf 'FROM %s\nRUN true\n' "$IMG" >"$c/Dockerfile"
  d build -q "$c" >/dev/null
  d run --rm "$IMG" true
  awake=$(d info --format '{{.MemTotal}} {{.NCPU}}')
  want=$($api http://localhost/noodle/vm/status | python3 -c 'import json,sys; s=json.load(sys.stdin); print(s["memoryMiB"] << 20, s["cpus"])')
  eq "$awake" "$want"
  vm_asleep() { $api http://localhost/noodle/vm/status | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["vmRunning"])'; }
  # The engine sleeps only an idle VM, and the `run --rm` above may still be finishing: ask again until it sleeps.
  sleep_vm() { $api -X POST http://localhost/noodle/vm/sleep >/dev/null; vm_asleep; }
  wait_for 30 sleep_vm
  asleep=$(d info --format '{{.MemTotal}} {{.NCPU}}')
  eq "$asleep" "$want"
  vm_asleep || { echo "docker info woke the VM"; return 1; }
}

# A TTY exec whose client closes its input ends the stream; the process finishes as it would, not with SIGHUP (129).
t_compat_tty_exec_whose_client_closes_stdin_ends_cleanly() {
  sleeper e2e-compat-tty
  python3 - "$SOCK" <<'PY'
import http.client, json, socket, sys, time
sock = sys.argv[1]
def api(method, path, body=None):
    s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect(sock)
    c = http.client.HTTPConnection("localhost"); c.sock = s
    c.request(method, path, json.dumps(body) if body is not None else None, {"Content-Type": "application/json"})
    r = c.getresponse(); data = r.read(); c.close()
    assert r.status < 300, (path, r.status, data)
    return json.loads(data) if data else None
eid = api("POST", "/containers/e2e-compat-tty/exec", {"Tty": True, "AttachStdin": True, "AttachStdout": True, "AttachStderr": True,
     "Cmd": ["sh", "-c", "read l; echo got:$l; sleep 1; echo end > /tmp/end"]})["Id"]
s = socket.socket(socket.AF_UNIX); s.settimeout(30); s.connect(sock)
body = json.dumps({"Detach": False, "Tty": True}).encode()
s.sendall(b"POST /exec/%s/start HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nConnection: Upgrade\r\nUpgrade: tcp\r\nContent-Length: %d\r\n\r\n" % (eid.encode(), len(body)) + body)
head = b""
while b"\r\n\r\n" not in head: head += s.recv(1)
assert b" 101 " in head.split(b"\r\n")[0] or b" 200 " in head.split(b"\r\n")[0], head
s.sendall(b"hi\n")
out = b""
deadline = time.time() + 5
while b"got:hi" not in out and time.time() < deadline: out += s.recv(4096)
s.shutdown(socket.SHUT_WR)
while True:
    chunk = s.recv(4096)
    if not chunk: break
    out += chunk
assert b"got:hi" in out, out
assert b"angup" not in out, out
for _ in range(100):
    info = api("GET", "/exec/%s/json" % eid)
    if not info["Running"]: break
    time.sleep(0.1)
assert not info["Running"] and info["ExitCode"] == 0, info
PY
  eq "$(d exec e2e-compat-tty cat /tmp/end)" end
}

# Docker refuses a malformed name before it creates anything, and a bad user or empty command before anything runs.
t_compat_malformed_names_unknown_users_and_missing_commands_are_refused() {
  local name out rc before
  before=$(d ps -aq | count)
  # Through the API: the docker CLI checks names itself, so only a raw request proves the engine refuses them.
  local api="curl -s -o /dev/null -w %{http_code} --unix-socket $SOCK -X POST -H Content-Type:application/json"
  for name in my..app 'my.-app' 'my__-app' '-app' 'app-' 'my/.app'; do
    eq "$($api -G --data-urlencode "fromImage=$name" --data-urlencode tag=latest http://localhost/images/create)" 400
    eq "$($api -G --data-urlencode "repo=$name" --data-urlencode tag=1 "http://localhost/images/$IMG/tag")" 400
    eq "$($api -d "{\"Image\":\"$name\"}" http://localhost/containers/create)" 400
  done
  eq "$(d ps -aq | count)" "$before"
  # The docker CLI maps a start error to 125 unless it reads "not found" (127) or "permission denied" (126); an exec
  # that cannot start reports the engine's own 126.
  rc=0; out=$(pg_d run --rm --user e2e-nobody "$IMG" true 2>&1) || rc=$?
  eq "$rc" 125; has "$out" "unable to find user e2e-nobody"
  sleeper e2e-compat-user
  rc=0; out=$(pg_d exec -u e2e-nobody e2e-compat-user true 2>&1) || rc=$?
  eq "$rc" 126; has "$out" "unable to find user e2e-nobody"
  d export e2e-compat-user | d import - e2e/nocmd:1 >/dev/null
  rc=0; out=$(pg_d run --rm e2e/nocmd:1 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || { echo "run without a command succeeded"; return 1; }
  has "$out" "No command specified"
  rc=0; out=$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -X POST -H 'Content-Type: application/json' \
    -d '{"Cmd":[]}' http://localhost/containers/e2e-compat-user/exec) || rc=$?
  eq "$rc $out" "0 400"
}

# `prune --filter label=...` removes only images and volumes that carry the label.
t_compat_prune_with_a_label_filter_removes_only_labelled_objects() {
  d run --name e2e-compat-pr "$IMG" true >/dev/null
  d commit -c 'LABEL e2e.compat.prune=yes' e2e-compat-pr e2e/prune-yes:1 >/dev/null
  d commit -c 'LABEL e2e.compat.prune=no' e2e-compat-pr e2e/prune-no:1 >/dev/null
  d rm e2e-compat-pr >/dev/null
  # A filter prune cannot read is refused, never dropped: dropped, it would widen the prune to every unused image.
  fails d image prune -af --filter lable=e2e.compat.prune=yes
  fails d image prune -af --filter until=soon
  fails d container prune -f --filter until=soon
  d image inspect e2e/prune-yes:1 >/dev/null
  # A Go compound duration parses; the label keeps the base image out of an -a prune.
  d image prune -af --filter until=1h30m --filter label=e2e.compat.prune=yes >/dev/null
  d image inspect e2e/prune-yes:1 >/dev/null
  d image prune -af --filter label=e2e.compat.prune=yes >/dev/null
  fails d image inspect e2e/prune-yes:1
  d image inspect e2e/prune-no:1 >/dev/null
  d image inspect "$IMG" >/dev/null
  d image prune -af --filter label=e2e.compat.none >/dev/null
  d image inspect e2e/prune-no:1 >/dev/null
  d image inspect "$IMG" >/dev/null
  d volume create --label e2e.compat.prune=yes e2e-compat-pv1 >/dev/null
  d volume create --label e2e.compat.prune=no e2e-compat-pv2 >/dev/null
  d volume create e2e-compat-pv3 >/dev/null
  d volume prune -af --filter label=e2e.compat.prune=yes >/dev/null
  fails d volume inspect e2e-compat-pv1
  d volume inspect e2e-compat-pv2 >/dev/null
  d volume inspect e2e-compat-pv3 >/dev/null
}

# Landlock is in the guest kernel and an ordinary container can sandbox itself with it.
t_compat_container_can_restrict_itself_with_landlock() {
  local zig=${ZIG:-$ROOT/scripts/zig.sh} c; c=$(mkctx)
  [ -x "$zig" ] || skip "zig not found (set ZIG) to build tests/probe/landlock.zig"
  "$zig" build-exe -target aarch64-linux-none -O ReleaseSmall -fsingle-threaded -fno-error-tracing \
    -femit-bin="$c/landlock" "$ROOT/tests/probe/landlock.zig" >"$c/zig.log" 2>&1 || { cat "$c/zig.log"; return 1; }
  tar -C "$c" -cf "$c/landlock.tar" landlock
  d import -c 'ENTRYPOINT ["/landlock"]' "$c/landlock.tar" e2e/landlock:1 >/dev/null
  local out; out=$(d run --rm e2e/landlock:1)   # /etc/hostname is the engine's bind mount, present in every container
  case $out in "abi="[1-9]*) ;; *) echo "no Landlock ABI: $out"; return 1 ;; esac
  has "$out" "read=errno 13"
}
