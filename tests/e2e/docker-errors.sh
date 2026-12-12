#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: error paths and exit codes. Sourced by tests/e2e.sh; do not run directly.

t_errors_malformed_mounts_do_not_crash_the_engine() {
  python3 - "$SOCK" "$IMG" <<'PY'
import http.client, json, socket, sys
class Client(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(5)
        self.sock.connect(sys.argv[1])
for host in [{'VolumesFrom': ['']}, {'VolumesFrom': [':']},
             {'Tmpfs': {'/scratch': 'size=9223372036854775807g'}},
             {'Tmpfs': {'/scratch': 'size=-1m'}}]:
    client = Client('localhost')
    client.request('POST', '/containers/create', json.dumps({'Image': sys.argv[2], 'HostConfig': host}),
                   {'Content-Type': 'application/json'})
    response = client.getresponse()
    body = response.read()
    assert response.status == 400, (host, response.status, body)
    client.close()
PY
  d info >/dev/null
}

t_errors_hostile_image_archive_does_not_crash_the_engine() {
  local file="$WORK/hostile-size.tar"
  python3 - "$file" <<'PY'
import sys
header = bytearray(512)
header[0] = ord('x')
header[124:129] = b'-2000'
header[156] = ord('0')
with open(sys.argv[1], 'wb') as output:
    output.write(header)
PY
  fails d load -i "$file"
  d info >/dev/null
}

# --- error paths and exit codes (exit-127-missing, missing-msg, bad-image-name,
# name-conflict, rename-taken, rm-running-refused, network-rm-in-use, network-dup,
# network-rm-builtin, connect-twice, cp-missing, cp-into-missing-dir, bind-mount-missing,
# cap-unknown, filter-invalid, rmi-missing)
t_errors_missing_binary_exits_with_code_127() {
  local out rc=0
  out=$(pg_d run --rm "$IMG" no-such-binary 2>&1) || rc=$?
  eq "$rc" 127
  has "$out" "executable file not found"
}

t_errors_invalid_image_name_is_rejected() {
  local out rc=0
  out=$(pg_d run --rm 'UPPER/case' true 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || { echo "invalid image name accepted"; return 1; }
  has "$out" "invalid"
}

t_errors_duplicate_container_name_and_rename_to_taken_name_fail() {
  local out rc=0
  sleeper e2e-dup1
  sleeper e2e-dup2
  out=$(pg_d run -d --name e2e-dup1 "$IMG" true 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || { echo "duplicate name accepted"; return 1; }
  has "$out" "already in use"
  rc=0
  out=$(pg_d rename e2e-dup2 e2e-dup1 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || { echo "rename onto a taken name accepted"; return 1; }
  has "$out" "already in use"
  eq "$(insp e2e-dup2 '{{.Name}}')" /e2e-dup2
}

t_errors_removing_a_running_container_is_refused() {
  local out rc=0
  sleeper e2e-rmrun
  out=$(pg_d rm e2e-rmrun 2>&1) || rc=$?
  eq "$rc" 1
  has "$out" "running"
  eq "$(insp e2e-rmrun '{{.State.Running}}')" true
}

t_errors_network_in_use_duplicate_and_builtin_removal_fail() {
  pg_d network create e2e-errnet >/dev/null
  sleeper e2e-errnet-c --network e2e-errnet
  exit_is 1 pg_d network rm e2e-errnet
  exit_is 1 pg_d network create e2e-errnet
  exit_is 1 pg_d network rm bridge
  pg_d network ls -q --filter name=e2e-errnet | grep -q .
}

t_errors_connecting_to_the_same_network_twice_fails() {
  pg_d network create e2e-errcon >/dev/null
  sleeper e2e-errcon-c
  pg_d network connect e2e-errcon e2e-errcon-c
  exit_is 1 pg_d network connect e2e-errcon e2e-errcon-c
}

t_errors_cp_with_missing_source_or_destination_folder_fails() {
  local dir; dir=$(mkbind)
  sleeper e2e-errcp
  exit_is 1 pg_d cp e2e-errcp:/no/such/file "$dir/out"
  printf x >"$dir/in"
  exit_is 1 pg_d cp "$dir/in" e2e-errcp:/no/such/dir/in
  [ ! -e "$dir/out" ]
}

t_errors_missing_bind_source_and_unknown_capability_exit_125() {
  local out rc=0
  out=$(pg_d run --rm --mount type=bind,source=/e2e-no-such-dir,target=/x "$IMG" true 2>&1) || rc=$?
  eq "$rc" 125
  has "$out" 'invalid mount config for type "bind": bind source path does not exist: /e2e-no-such-dir'
  rc=0
  out=$(pg_d run --rm --cap-add NOPE "$IMG" true 2>&1) || rc=$?
  eq "$rc" 125
  has "$out" 'unknown capability: "CAP_NOPE"'
  rc=0
  out=$(pg_d run --rm --cap-drop CAP_NOPE "$IMG" true 2>&1) || rc=$?
  eq "$rc" 125
  has "$out" 'unknown capability: "CAP_NOPE"'
  # Docker's accepted capability spellings still pass.
  pg_d run --rm --cap-add net_admin --cap-add CAP_SYS_NICE --cap-drop all "$IMG" true
}

t_errors_bad_ps_filter_and_removing_a_missing_image_fail() {
  exit_is 1 pg_d ps --filter bogus=1
  exit_is 1 pg_d rmi e2e/no-such-tag:gone
}

t_image_names_with_uppercase_or_bad_characters_are_refused() {
  local name before after
  before=$(d images -q | count)
  for name in Alpine 'library/Alpine:3' 'alpine:bad tag' 'alpine:-x' 'a//b' 'alpine:' ' alpine' "$(printf 'a%.0s' $(seq 256))"; do
    fails d pull "$name"
    fails d run --rm "$name" true
    fails d create "$name"
    fails d tag "$IMG" "$name"
  done
  after=$(d images -q | count)
  eq "$after" "$before"
  # The CLI refuses most of these itself, so ask the daemon directly: 400 with Docker's message, and nothing renamed.
  python3 - "$SOCK" "$IMG" <<'PY'
import http.client, json, socket, sys, urllib.parse
class Client(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(10)
        self.sock.connect(sys.argv[1])
def call(method, path, body=None):
    c = Client('localhost')
    c.request(method, path, json.dumps(body) if body is not None else None, {'Content-Type': 'application/json'})
    r = c.getresponse()
    data = r.read().decode()
    c.close()
    return r.status, data
q = urllib.parse.quote
for name, want in [('Alpine', 'repository name (library/Alpine) must be lowercase'), ('alpine:bad tag', 'invalid reference format'),
                   ('a//b', 'invalid reference format'), ('alpine: ', 'invalid reference format'), (' alpine', 'invalid reference format'),
                   ('a' * 256, 'must not be more than 255 characters')]:
    for what, status_body in [
        ('pull', call('POST', '/images/create?fromImage=' + q(name, safe=''))),
        ('create', call('POST', '/containers/create', {'Image': name})),
        ('tag', call('POST', '/images/' + q(sys.argv[2], safe='/:') + '/tag?repo=' + q(name, safe=''))),
    ]:
        status, body = status_body
        assert status == 400, (what, name, status, body)
        message = json.loads(body)['message']
        assert message.startswith('invalid reference format') and want in message, (what, name, message)
PY
}
