#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: Testcontainers-style client flow over the raw Docker API and the docker CLI. Sourced by tests/e2e.sh; do not run directly.
# The last two checks run real Testcontainers suites (tests/testcontainers/) with Ryuk on.

tc_api() { curl -s --max-time 20 --unix-socket "$SOCK" -H 'Content-Type: application/json' "$@"; }
tc_json() { python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))' "$1"; }

t_testcontainers_version_and_info_have_the_expected_shape() {
  local v i
  v=$(tc_api http://localhost/version); i=$(tc_api http://localhost/info)
  for k in Version ApiVersion MinAPIVersion Os Arch KernelVersion; do
    nonempty "$(echo "$v" | tc_json "d.get('$k','')")" "version $k"
  done
  for k in ServerVersion OperatingSystem OSType Architecture KernelVersion Name IndexServerAddress ID; do
    nonempty "$(echo "$i" | tc_json "d.get('$k','')")" "info $k"
  done
}

t_testcontainers_versioned_api_paths_work() {
  local api; api=$(tc_api http://localhost/version | tc_json "d['ApiVersion']")
  local min; min=$(tc_api http://localhost/version | tc_json "d['MinAPIVersion']")
  eq "$(tc_api -o /dev/null -w '%{http_code}' http://localhost/v$api/info)" 200
  eq "$(tc_api -o /dev/null -w '%{http_code}' http://localhost/v$min/info)" 200
  eq "$(tc_api -o /dev/null -w '%{http_code}' http://localhost/v1.44/_ping)" 200
  eq "$(tc_api -o /dev/null -w '%{http_code}' http://localhost/v9.99/info)" 400
}

# Testcontainers creates with only Image (plus labels, ports, healthcheck) and expects the image's own command.
t_testcontainers_create_and_run_flow_works() {
  local ctx img port id body
  ctx=$(mkctx); img=e2e/tc-default:1
  printf 'FROM %s\nCMD ["sleep","600"]\nHEALTHCHECK --interval=1s --retries=3 CMD true\nEXPOSE 8080\n' "$IMG" >"$ctx/Dockerfile"
  d build -q -t "$img" "$ctx" >/dev/null
  body=$(printf '{"Image":"%s","Labels":{"org.testcontainers":"true","org.testcontainers.session-id":"e2e-tc"},"ExposedPorts":{"8080/tcp":{}},"HostConfig":{"PublishAllPorts":true}}' "$img")
  id=$(tc_api -X POST -d "$body" "http://localhost/v1.47/containers/create?name=e2e-tc-main" | tc_json "d['Id']")
  nonempty "$id" "container id"
  tc_api -o /dev/null -X POST "http://localhost/v1.47/containers/$id/start"
  wait_for 30 is_running e2e-tc-main
  wait_for 30 is_healthy e2e-tc-main
  # The fields Testcontainers reads once it is running.
  body=$(tc_api "http://localhost/v1.47/containers/$id/json")
  eq "$(echo "$body" | tc_json "d['Config']['Cmd']")" "['sleep', '600']"
  eq "$(echo "$body" | tc_json "d['State']['Health']['Status']")" healthy
  nonempty "$(echo "$body" | tc_json "d['NetworkSettings']['Ports']['8080/tcp'][0]['HostPort']")" "published host port"
  # The reaper pattern: find and remove everything carrying the session label.
  has "$(d ps -q --filter label=org.testcontainers.session-id=e2e-tc)" "${id:0:12}"
  d rm -f -v $(d ps -aq --filter label=org.testcontainers.session-id=e2e-tc) >/dev/null
  eq "$(d ps -aq --filter label=org.testcontainers.session-id=e2e-tc)" ""
  d rmi "$img" >/dev/null
}

# docker-java (Testcontainers for Java) sends "Cmd":[] for a command it did not set; the image's own command must run.
t_testcontainers_empty_cmd_and_entrypoint_lists_keep_the_image_command() {
  local body; body=$(printf '{"Image":"%s","Cmd":[],"Entrypoint":[]}' "$IMG")   # in a variable: an unquoted {a,b} would brace-expand
  eq "$(tc_api -o /dev/null -w '%{http_code}' -X POST -d "$body" "http://localhost/v1.47/containers/create?name=e2e-tc-empty")" 201
  eq "$(insp e2e-tc-empty '{{json .Config.Cmd}}')" '["/bin/sh"]'
  d rm -f e2e-tc-empty >/dev/null
}

# docker-java starts an exec without `Upgrade` and parses the reply as HTTP: a `transfer-encoding: chunked` header on the
# raw stream made it drop the connection at the first output frame, so Testcontainers' port wait on MongoDB failed at once.
t_testcontainers_exec_start_without_upgrade_streams_raw_frames_without_chunking() {
  d run -d --name e2e-tc-raw "$IMG" sleep 60 >/dev/null
  local out; out=$(python3 -I - "$SOCK" <<'PY'
import json, re, socket, sys
def req(path, body, extra=""):
    s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); b = json.dumps(body).encode()
    s.sendall(f"POST {path} HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: {len(b)}\r\n{extra}\r\n".encode() + b)
    s.settimeout(10); data = b""
    while (d := s.recv(65536)): data += d    # a timeout raises: the reply must end by itself
    return data
eid = re.search(rb'"Id":"(\w+)"', req("/v1.47/containers/e2e-tc-raw/exec", {"AttachStdout": True, "Cmd": ["sh", "-c", "echo hello; sleep 0.3; echo bye"]}, "Connection: close\r\n")).group(1).decode()
r = req(f"/v1.47/exec/{eid}/start", {"Detach": False})
head, _, body = r.partition(b"\r\n\r\n")
print("chunked" if b"chunked" in head.lower() else "plain", body.replace(b"\x00", b"").decode("latin1").replace("\n", " ").replace("\x01", ""))
PY
  )
  d rm -f e2e-tc-raw >/dev/null
  has "$out" "plain"
  has "$out" "hello"
  has "$out" "bye"
}

# A real suite leaves its containers running and exits; Ryuk (reaching the API through the mounted socket) must remove them all.
tc_left() { d ps -aq --filter label=org.testcontainers=true; }
tc_gone() { [ -z "$(tc_left)" ]; }
tc_suite_cleaned() { # log file, expected container count
  grep -o 'TIMING .*' "$1"
  eq "$(grep -c 'TIMING ' "$1" | tr -d ' ')" "${2:-3}"
  wait_for 60 tc_gone || { d ps -a; for r in $(d ps -aq --filter label=org.testcontainers.ryuk=true); do d logs "$r" 2>&1 | tail -n 20; done
    d rm -f -v $(tc_left); return 1; }
}

t_testcontainers_java_postgres_mongodb_localstack() {
  command -v mise >/dev/null || skip "mise missing (provides Gradle and Java)"
  local dir rc=0; dir=$(mkctx)
  cp -R "$ROOT/tests/testcontainers/java/." "$dir/"
  # No build cache: a cached test task replays its result without starting any container.
  mise x java@zulu-21 gradle@9 -- gradle --no-daemon --no-build-cache -p "$dir" test >"$dir/log" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { grep -E 'FAILED|Exception:|Caused by|expected' "$dir/log" | head -20; tail -n 20 "$dir/log"; return 1; }
  tc_suite_cleaned "$dir/log" 3
}

t_testcontainers_python_postgres_mongodb_localstack() {
  command -v uv >/dev/null || skip "uv missing"
  local dir rc=0; dir=$(mkctx)
  # Ryuk removes itself, and its log with it: follow the log from the start, to show why if it leaves containers behind.
  ( for _ in $(seq 600); do r=$(d ps -q --filter label=org.testcontainers.ryuk=true | head -1); [ -n "$r" ] && exec "$DOCKER" logs -f "$r"; sleep 0.2; done ) >"$dir/ryuk" 2>&1 &
  local follower=$!
  uv run --no-project --script "$ROOT/tests/testcontainers/python/suite.py" >"$dir/log" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { tail -n 30 "$dir/log"; cat "$dir/ryuk"; kill "$follower" 2>/dev/null || true; return 1; }
  tc_suite_cleaned "$dir/log" || { echo 'Ryuk said:'; cat "$dir/ryuk"; rc=1; }
  # Usually gone already: the log ends when Ryuk does.
  kill "$follower" 2>/dev/null || true; wait "$follower" 2>/dev/null || true
  return "$rc"
}
