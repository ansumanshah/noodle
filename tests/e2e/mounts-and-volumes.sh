#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: mounts-and-volumes. Sourced by tests/e2e.sh; do not run directly.

# ===================================================================== checks: mounts and volumes
t_bind_mount_writable_folder_is_shared_both_ways() {
  local b; b=$(mkbind); echo from-host >"$b/h.txt"
  d run --rm -v "$b:/m" "$IMG" sh -c 'cat /m/h.txt > /m/copy.txt; echo from-guest > /m/g.txt'
  eq "$(cat "$b/copy.txt")" from-host
  eq "$(cat "$b/g.txt")" from-guest
}
t_bind_mount_read_only_folder_refuses_writes() {
  local b; b=$(mkbind); echo x >"$b/f"
  fails d run --rm -v "$b:/m:ro" "$IMG" touch /m/new
  fails d run --rm --mount "type=bind,src=$b,dst=/m,readonly" "$IMG" touch /m/new
  eq "$(d run --rm --mount "type=bind,src=$b,dst=/m,readonly" "$IMG" cat /m/f)" x
}
t_bind_mount_single_file_works() {
  local b; b=$(mkbind); echo single >"$b/one.txt"
  local cli=${NOODLE_CLI:-$ROOT/.build/release/noodle}
  [ -x "$cli" ] || skip "noodle CLI not found (set NOODLE_CLI)"
  fails d run --rm -v "$b/one.txt:/etc/one.txt:ro" "$IMG" cat /etc/one.txt
  local why; why=$(d run --rm -v "$b/one.txt:/etc/one.txt:ro" "$IMG" cat /etc/one.txt 2>&1 || true)
  has "$why" "noodle share add"                                       # the refusal names the exact command
  has "$why" "everything next to"                                     # and says why a whole folder is exposed
  has "$("$cli" share add "$b")" "sibling files"
  eq "$(d run --rm -v "$b/one.txt:/etc/one.txt:ro" "$IMG" cat /etc/one.txt)" single
  fails d run --rm -v "$b/one.txt:/etc/one.txt:ro" "$IMG" sh -c 'echo denied > /etc/one.txt'
  d run --rm -v "$b/one.txt:/etc/one.txt" "$IMG" sh -c 'echo changed > /etc/one.txt'
  eq "$(cat "$b/one.txt")" changed
  "$cli" share remove "$b" >/dev/null
  fails d run --rm -v "$b/one.txt:/etc/one.txt:ro" "$IMG" cat /etc/one.txt
}
t_bind_mount_path_with_spaces_works() {
  local b; b=$(mkbind); mkdir "$b/with space"; echo spaced >"$b/with space/f"
  eq "$(d run --rm -v "$b/with space:/m" "$IMG" cat /m/f)" spaced
}
t_bind_mount_creates_a_missing_host_folder() {
  local b; b=$(mkbind)
  d run --rm -v "$b/new:/m" "$IMG" true
  [ -d "$b/new" ]
}
t_bind_mount_32_mb_file_keeps_its_contents() {
  local b h g; b=$(mkbind)
  d run --rm -v "$b:/m" "$IMG" sh -c 'dd if=/dev/urandom of=/m/big bs=1M count=32 2>/dev/null; sync'
  h=$(shasum -a 256 "$b/big" | awk '{print $1}')
  g=$(d run --rm -v "$b:/m" "$IMG" sha256sum /m/big | awk '{print $1}')
  eq "$g" "$h"
}
t_bind_mount_host_file_changes_are_visible_live() {
  local b; b=$(mkbind)
  sleeper e2e-live -v "$b:/m"
  echo later >"$b/late.txt"
  eq "$(d exec e2e-live cat /m/late.txt)" later
}
# Mac-side edits must reach inotify watchers inside the container (editors, hot reload). busybox inotifyd
# prints one line per event into /tmp/ev. Event kinds differ from the Mac's (the guest reports attribute changes),
# so these check that something fires for the right file, never the exact flag.
bounded() { # seconds command...: fail instead of hanging the whole suite
  local limit=$1 pid watcher status; shift
  "$@" & pid=$!
  ( sleep "$limit"; kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 & watcher=$!
  status=0; wait "$pid" || status=$?
  kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null || true
  return "$status"
}
ino_start() { # container bind-dir [watched-path-in-container]
  d run -d --name "$1" -v "$2:/m" "$IMG" sh -c ": > /tmp/ev; inotifyd - ${3:-/m} > /tmp/ev & sleep 600" >/dev/null
  sleep 1
}
ino_events() { d exec "$1" cat /tmp/ev 2>/dev/null; }
ino_clear() { d exec "$1" sh -c ': > /tmp/ev'; }
ino_seen() { case $(ino_events "$1") in *"$2"*) return 0 ;; esac; return 1; }
t_bind_mount_inotify_fires_on_an_in_place_host_edit() {
  local b; b=$(mkbind); echo v1 >"$b/app.js"
  ino_start e2e-ino1 "$b"
  d exec e2e-ino1 sh -c 'echo guest > /m/control.txt'                 # control: guest-side change fires
  wait_for 5 ino_seen e2e-ino1 control.txt
  ino_clear e2e-ino1
  echo v2 >"$b/app.js"
  wait_for 5 ino_seen e2e-ino1 app.js
  eq "$(d exec e2e-ino1 cat /m/app.js)" v2
}
t_bind_mount_inotify_fires_on_an_atomic_rename_host_edit() {
  local b; b=$(mkbind); echo v1 >"$b/app.js"
  ino_start e2e-ino2 "$b"
  ino_clear e2e-ino2
  echo v2 >"$b/.app.js.tmp"; mv "$b/.app.js.tmp" "$b/app.js"          # how editors save
  wait_for 5 ino_seen e2e-ino2 app.js
  eq "$(d exec e2e-ino2 cat /m/app.js)" v2
}
t_bind_mount_inotify_fires_for_folders_under_tmp() {                          # /tmp is a symlink to /private/tmp
  local b; b=$(mktemp -d /tmp/noodle-e2e-watch.XXXXXX); chmod 777 "$b"; echo v1 >"$b/app.js"
  # shellcheck disable=SC2064  # b is a local that is gone when the EXIT trap runs
  trap "rm -rf '$b'" EXIT
  ino_start e2e-ino8 "$b"
  ino_clear e2e-ino8
  echo v2 >"$b/app.js"
  wait_for 5 ino_seen e2e-ino8 app.js
  d rm -f e2e-ino8 >/dev/null
}
t_bind_mount_rapid_atomic_saves_settle_on_the_last_version() {
  local b i; b=$(mkbind); echo v0 >"$b/app.js"
  ino_start e2e-ino7 "$b"
  ino_clear e2e-ino7
  for i in 1 2 3 4 5 6 7 8 9 10; do
    echo "v$i" >"$b/.app.js.tmp"; mv "$b/.app.js.tmp" "$b/app.js"; sleep 0.03
  done
  wait_for 5 ino_seen e2e-ino7 app.js
  sleep 0.3                                                           # under the 1 s guest entry timeout
  eq "$(d exec e2e-ino7 cat /m/app.js)" v10
}
t_bind_mount_non_root_atomic_save_keeps_the_folder_writable() {
  local b; b=$(mkbind)
  d run -d --name e2e-save1 --user 1001 -v "$b:/m" "$IMG" sh -c 'mkdir /m/d && echo v1 > /m/d/f; sleep 600' >/dev/null
  wait_for 5 d exec e2e-save1 cat /m/d/f
  echo v2 >"$b/d/.f.tmp"; mv "$b/d/.f.tmp" "$b/d/f"
  sleep 0.3                                                           # under the 1 s guest entry timeout
  eq "$(d exec e2e-save1 cat /m/d/f)" v2
  d exec e2e-save1 sh -c 'echo new > /m/d/created'
  d rm -f e2e-save1 >/dev/null
}
t_bind_mount_inotify_fires_when_a_folder_is_swapped() {
  local b; b=$(mkbind); mkdir "$b/swapdir" "$b/next"; echo v1 >"$b/swapdir/f"; echo v2 >"$b/next/f"
  ino_start e2e-ino9 "$b"
  eq "$(d exec e2e-ino9 cat /m/swapdir/f)" v1
  ino_clear e2e-ino9
  mv "$b/swapdir" "$b/old"; mv "$b/next" "$b/swapdir"
  wait_for 5 ino_seen e2e-ino9 swapdir
  wait_for 5 sh -c "[ \"\$('$DOCKER' exec e2e-ino9 cat /m/swapdir/f)\" = v2 ]"
  d rm -f e2e-ino9 >/dev/null
}
t_bind_mount_host_file_burst_settles() {
  local b i n; b=$(mkbind); mkdir "$b/burst"
  ino_start e2e-ino10 "$b" /m/burst
  for ((i = 0; i < 2000; i++)); do echo x >"$b/burst/f$i"; done
  wait_for 10 ino_seen e2e-ino10 f
  sleep 3
  n=$(ino_events e2e-ino10 | wc -l | tr -d ' ')
  sleep 2
  eq "$(ino_events e2e-ino10 | wc -l | tr -d ' ')" "$n"                 # nothing keeps firing
  # Each poke is one attribute event (e), and the stale-file probe before it adds an open (r) and a close (0), see
  # guest/src/fspoke.zig. A file is poked once, or twice when the first poke lands while the Mac still writes it.
  # More attribute events than that, or opens without a poke, mean something loops or reads the files.
  local e r; e=$(ino_events e2e-ino10 | grep -c '^e' || true); r=$(ino_events e2e-ino10 | grep -c '^r' || true)
  [ "$e" -le 4000 ] && [ "$r" -le "$e" ] || { echo "too many events for 2000 files: $n"; ino_events e2e-ino10 | awk '{print $1}' | sort | uniq -c; return 1; }
  eq "$(d exec e2e-ino10 sh -c 'ls /m/burst | wc -l' | tr -d ' ')" 2000
  d rm -f e2e-ino10 >/dev/null
}
# Deleting a folder that was shared must not hang or break later bind mounts in the same VM.
t_bind_mount_deleting_a_shared_folder_does_not_break_later_binds() {
  local a b c; a=$(mkbind); b=$(mkbind); c=$(mkbind)
  eq "$(bounded 30 d run --rm -v "$a:/m" "$IMG" sh -c 'echo one > /m/f; cat /m/f')" one
  rm -rf "$a"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" echo two)" two
  eq "$(bounded 30 d run --rm "$IMG" echo three)" three
  mkdir "$a"; chmod 777 "$a"; echo back >"$a/f"                       # same path again, so the same share key
  eq "$(bounded 30 d run --rm -v "$a:/m" "$IMG" sh -c 'cat /m/f; echo guest > /m/g')" back
  eq "$(cat "$a/g")" guest
  rm -rf "$a"; mkdir "$a"; chmod 777 "$a"; echo again >"$a/f"         # replaced with no bind in between
  eq "$(bounded 30 d run --rm -v "$a:/m" "$IMG" cat /m/f)" again
  eq "$(bounded 30 d run --rm -v "$c:/m" "$IMG" echo four)" four
}
# No container runs between the two `docker run`s, so nothing watches the folder: a name the Mac replaced then must
# not stay missing in the guest's entry cache (about 1-2 s) for the next container.
t_bind_mount_file_replaced_on_the_mac_reads_new_in_the_next_run() {
  local b; b=$(mkbind); echo v1 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v1
  rm "$b/f"; echo v2 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v2
}
t_bind_mount_file_removed_and_recreated_repeatedly_reads_new_in_each_run() {
  local b i; b=$(mkbind); echo v0 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v0
  for i in 1 2 3 4 5; do
    rm "$b/f"; echo "v$i" >"$b/f"
    eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" "v$i"
  done
  rm "$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" sh -c 'test -e /m/f && echo there || echo gone')" gone
}
# Temp folders from a test suite: 17 deleted ones used to crash the VM, and every running container with it.
t_bind_mount_many_deleted_folders_do_not_stop_running_containers() {
  local b i k; b=$(mkbind)
  d run -d --name e2e-bind-survivor "$IMG" sleep 600 >/dev/null
  for i in $(seq 1 24); do
    mkdir "$b/$i"; echo "v$i" >"$b/$i/f"
    for k in 1 2 3 4 5 6 7; do eq "$(bounded 30 d run --rm -v "$b/$i:/m" "$IMG" cat /m/f)" "v$i"; done
    rm -r "${b:?}/$i"
  done
  eq "$(d inspect -f '{{.State.Running}} {{.RestartCount}}' e2e-bind-survivor)" "true 0"
  d rm -f e2e-bind-survivor >/dev/null
}
# A folder written all the time never goes quiet: the start must not wait for it.
t_bind_mount_start_while_the_mac_writes_constantly_finishes_in_seconds() {
  local b writer t0; b=$(mkbind); echo v1 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v1
  (while :; do echo tick >"$b/noise"; sleep 0.01; done) & writer=$!
  rm "$b/f"; echo v2 >"$b/f"
  t0=$SECONDS
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v2
  kill "$writer"; wait "$writer" 2>/dev/null || true
  [ $((SECONDS - t0)) -le 6 ] || { echo "start took $((SECONDS - t0)) s while the folder was written"; return 1; }
}
t_bind_mount_two_starts_at_once_on_a_just_replaced_folder_both_read_new() {
  local b; b=$(mkbind); echo v1 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f)" v1
  rm "$b/f"; echo v2 >"$b/f"
  bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f >"$b/../one.$$" & local p=$!
  local two; two=$(bounded 30 d run --rm -v "$b:/m" "$IMG" cat /m/f); wait "$p"
  eq "$two" v2; eq "$(cat "$b/../one.$$")" v2; rm -f "$b/../one.$$"
}
# More files than one poke carries as files: each must still be revalidated, not just its folder.
t_bind_mount_300_replaced_files_all_read_new_in_the_next_run() {
  local b i; b=$(mkbind)
  for i in $(seq 300); do echo old >"$b/f$i"; done
  eq "$(bounded 60 d run --rm -v "$b:/m" "$IMG" sh -c 'cat /m/f* | sort | uniq -c | sed "s/^ *//"')" "300 old"
  for i in $(seq 300); do rm "$b/f$i"; echo new >"$b/f$i"; done
  eq "$(bounded 60 d run --rm -v "$b:/m" "$IMG" sh -c 'cat /m/f* | sort | uniq -c | sed "s/^ *//"')" "300 new"
}
t_bind_mount_read_only_bind_file_replaced_on_the_mac_reads_new_in_the_next_run() {
  local b; b=$(mkbind); echo v1 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m:ro" "$IMG" cat /m/f)" v1
  rm "$b/f"; echo v2 >"$b/f"
  eq "$(bounded 30 d run --rm -v "$b:/m:ro" "$IMG" cat /m/f)" v2
}
t_bind_mount_inotify_fires_on_host_create_and_delete() {
  local b; b=$(mkbind); mkdir "$b/sub"; echo old >"$b/sub/gone.txt"
  ino_start e2e-ino3 "$b" /m
  ino_clear e2e-ino3
  echo new >"$b/created.txt"
  wait_for 5 ino_seen e2e-ino3 created.txt
  rm "$b/created.txt"
  wait_for 5 sh -c "! '$DOCKER' exec e2e-ino3 test -e /m/created.txt"   # the guest stops seeing it right away
  d rm -f e2e-ino3 >/dev/null
  ino_start e2e-ino3 "$b" /m/sub                                      # deletions raise an event in any folder below the top
  ino_clear e2e-ino3
  rm "$b/sub/gone.txt"
  wait_for 5 ino_seen e2e-ino3 /m/sub
  fails d exec e2e-ino3 test -e /m/sub/gone.txt
}
t_bind_mount_inotify_has_no_echo_and_reaches_nested_folders() {
  local b; b=$(mkbind); mkdir -p "$b/a/b"
  ino_start e2e-ino4 "$b"
  d run --rm -v "$b:/w" "$IMG" sh -c 'i=0; while [ $i -lt 300 ]; do echo $i > /w/g$i; i=$((i+1)); done' # guest-made files
  sleep 2; ino_clear e2e-ino4
  sleep 3                                                              # nothing may keep firing on its own
  eq "$(ino_events e2e-ino4 | wc -l | tr -d ' ')" 0
  eq "$(d exec e2e-ino4 sh -c 'ls /m | wc -l' | tr -d ' ')" 301       # 300 files + dir a
  echo x >"$b/a/b/deep.txt"; sleep 1
  eq "$(cat "$b/a/b/deep.txt")" x
}
t_bind_mount_inotify_fires_on_edits_in_nested_folders() {
  local b; b=$(mkbind); mkdir -p "$b/a/b"; echo v1 >"$b/a/b/deep.js"
  ino_start e2e-ino6 "$b" /m/a/b                                      # the watcher sits two folders down
  ino_clear e2e-ino6
  echo v2 >"$b/a/b/deep.js"
  wait_for 5 ino_seen e2e-ino6 deep.js
  ino_clear e2e-ino6
  echo v3 >"$b/a/b/.deep.tmp"; mv "$b/a/b/.deep.tmp" "$b/a/b/deep.js"
  wait_for 5 ino_seen e2e-ino6 deep.js
  eq "$(d exec e2e-ino6 cat /m/a/b/deep.js)" v3
}
t_bind_mount_read_only_folder_shows_host_edits() {
  local b; b=$(mkbind); echo v1 >"$b/f"
  sleeper e2e-ino5 -v "$b:/m:ro"
  echo v2 >"$b/f"
  wait_for 5 sh -c "[ \"\$('$DOCKER' exec e2e-ino5 cat /m/f)\" = v2 ]"
}
t_tmpfs_mount_works() {
  has "$(d run --rm --tmpfs /t:size=8m "$IMG" sh -c 'df -k /t | tail -1')" 8192
}
t_vm_kernel_command_line_has_the_performance_flags() {
  c=$(d run --rm "$IMG" cat /proc/cmdline)
  has "$c" swiotlb=noforce
  has "$c" rcupdate.rcu_expedited=1
  eq "$(d run --rm "$IMG" cat /sys/module/rcupdate/parameters/rcu_expedited)" 1
}
t_image_layer_cache_is_forgotten_on_remove_and_repull() {
  # The engine remembers which layers the guest holds. Removing the image must forget them, so a re-pull unpacks again.
  d pull -q busybox:1.36 >/dev/null
  eq "$(d run --rm busybox:1.36 echo first)" first
  eq "$(d run --rm busybox:1.36 echo second)" second
  d rmi busybox:1.36 >/dev/null
  fails d image inspect busybox:1.36
  d pull -q busybox:1.36 >/dev/null
  eq "$(d run --rm busybox:1.36 echo third)" third
}
t_bind_mount_shares_keep_working_after_runs_without_binds() {
  b=$(mkbind); echo shared > "$b/f"
  eq "$(d run --rm "$IMG" echo plain)" plain
  eq "$(d run --rm -v "$b":/m "$IMG" cat /m/f)" shared
  eq "$(d run --rm "$IMG" echo plain2)" plain2
  eq "$(d run --rm -v "$b":/m "$IMG" cat /m/f)" shared
}
t_volume_create_list_inspect_remove_lifecycle() {
  d volume create e2e-v1 >/dev/null
  has "$(d volume ls -q)" e2e-v1
  eq "$(d volume inspect -f '{{.Driver}}' e2e-v1)" local
  nonempty "$(d volume inspect -f '{{.Mountpoint}}' e2e-v1)" mountpoint
  d volume rm e2e-v1 >/dev/null
  fails d volume inspect e2e-v1
}
t_volume_name_that_escapes_the_store_is_refused() {
  fails d run -d --name e2e-v-esc1 --mount type=volume,src=..,dst=/x "$IMG" sleep 60
  # The CLI turns `-v ..:/x` into a bind of the parent directory, as Docker does, so send the bind through the API.
  local out
  out=$(curl -s --max-time 30 --unix-socket "$SOCK" -w ' %{http_code}' -H 'Content-Type: application/json' \
    -d "{\"Image\":\"$IMG\",\"Cmd\":[\"true\"],\"HostConfig\":{\"Binds\":[\"..:/x\"]}}" \
    'http://localhost/containers/create?name=e2e-v-esc2')
  has "$out" '"message"'
  has "$out" " 400"
  eq "$(d ps -q --filter name=e2e-v-esc | wc -l | tr -d ' ')" 0
  d rm -f e2e-v-esc1 e2e-v-esc2 >/dev/null 2>&1 || true
}
t_volume_data_persists_across_containers() {
  d run --rm -v e2e-v2:/data "$IMG" sh -c 'echo kept > /data/f'
  eq "$(d run --rm -v e2e-v2:/data "$IMG" cat /data/f)" kept
}
t_volume_mount_keeps_noatime() {
  has "$(d run --rm -v e2e-v-atime:/data "$IMG" grep ' /data ' /proc/self/mountinfo)" noatime
}
t_volume_is_seeded_from_the_image_content() {
  nonempty "$(d run --rm -v e2e-v3:/etc/apk "$IMG" ls /etc/apk)" seeded-from-image
  d run --rm -v e2e-v3:/etc/apk "$IMG" sh -c 'rm -rf /etc/apk/*; echo preserved > /etc/apk/marker'
  eq "$(d run --rm -v e2e-v3:/etc/apk "$IMG" cat /etc/apk/marker)" preserved
  exit_is 0 d run --rm --mount type=volume,src=e2e-v3-nocopy,dst=/etc/apk,volume-nocopy "$IMG" sh -c 'test -z "$(ls -A /etc/apk)"'
}
t_volume_empty_volume_is_shared_with_a_running_container() {
  d run -d --name e2e-v3-reader -v e2e-v3-live:/data "$IMG" sh -c '
    for i in $(seq 1 100); do
      if [ -f /data/marker ] && [ "$(cat /data/marker)" = shared ]; then exit 0; fi
      sleep 0.1
    done
    exit 1' >/dev/null
  d run --rm -v e2e-v3-live:/etc/apk "$IMG" sh -c 'echo shared > /etc/apk/marker'
  eq "$(d wait e2e-v3-reader)" 0
}
t_volume_remove_is_refused_while_in_use() {
  d run --rm -v e2e-v4:/d "$IMG" sh -c 'echo retained > /d/canary'
  sleeper e2e-v4c -v e2e-v4:/d
  fails d volume rm e2e-v4
  fails d volume rm -f e2e-v4
  eq "$(d run --rm -v e2e-v4:/d "$IMG" cat /d/canary)" retained
  d rm -f e2e-v4c >/dev/null
  d volume rm e2e-v4 >/dev/null
}
t_volume_can_be_recreated_after_holding_a_deep_tree() {
  d run --rm -v e2e-v-deep:/data "$IMG" sh -eu -c '
    cd /data
    i=0
    while [ "$i" -lt 125 ]; do mkdir d; cd d; i=$((i+1)); done
    echo secret > canary'
  d volume rm e2e-v-deep >/dev/null
  d volume create e2e-v-deep >/dev/null
  d run --rm -v e2e-v-deep:/data "$IMG" sh -ec 'test -z "$(ls -A /data)"'
}
t_volume_anonymous_volume_is_removed_with_rm_v() {
  d run --name e2e-av -v /data "$IMG" true
  local v; v=$(insp e2e-av '{{range .Mounts}}{{.Name}}{{end}}')
  nonempty "$v" anonymous-volume-name
  d rm -v e2e-av >/dev/null
  fails d volume inspect "$v"
}
t_volume_volumes_from_shares_another_containers_volumes() {
  d run --name e2e-vf1 -v /shared "$IMG" sh -c 'echo shared > /shared/f'
  eq "$(d run --rm --volumes-from e2e-vf1 "$IMG" cat /shared/f)" shared
}
t_volume_prune_honours_filters() {
  d volume create --label e2e=1 e2e-v5 >/dev/null
  d volume create e2e-v5-unlabelled >/dev/null
  d volume prune -f --filter label=e2e=1 >/dev/null
  d volume inspect e2e-v5 >/dev/null
  d volume prune -a -f --filter label=e2e=1 >/dev/null
  fails d volume inspect e2e-v5
  d volume inspect e2e-v5-unlabelled >/dev/null
  d volume rm e2e-v5-unlabelled >/dev/null
}
t_volume_mount_flag_syntax_variants_work() {
  eq "$(d run --rm --mount type=volume,src=e2e-v6,dst=/d "$IMG" sh -c 'echo m > /d/f; cat /d/f')" m
}

parity_volume_fixture() {
  local c; c=$(mkctx)
  printf 'FROM %s\nRUN mkdir -p /app/node_modules && echo image-package > /app/node_modules/package.txt && echo image-only > /app/image-only\n' "$IMG" >"$c/Dockerfile"
  DOCKER_BUILDKIT=0 timeout -k 5 120 "$DOCKER" build -q -t e2e/volume-over-bind:1 "$c" >/dev/null
  VOB_BIND=$(mkbind)
  mkdir "$VOB_BIND/node_modules"
  printf host-neighbour >"$VOB_BIND/neighbour"
  printf host-package >"$VOB_BIND/node_modules/host.txt"
}

parity_volume_assert() { # flags...; copy-up must come from the image, never the enclosing bind
  parity_d run --rm "$@" e2e/volume-over-bind:1 sh -ec '
    test "$(cat /app/neighbour)" = host-neighbour
    test ! -e /app/image-only
    test "$(cat /app/node_modules/package.txt)" = image-package
    test ! -e /app/node_modules/host.txt
    echo volume-write > /app/node_modules/written'
  eq "$(cat "$VOB_BIND/neighbour")" host-neighbour
  eq "$(cat "$VOB_BIND/node_modules/host.txt")" host-package
  eq "$(find "$VOB_BIND" -type f | sed "s|$VOB_BIND/||" | sort)" "$(printf 'neighbour\nnode_modules/host.txt')"
}

t_volume_ls_filters_select_matching_volumes() {
  d volume create --label e2e.team=a e2e-fv-a >/dev/null
  d volume create --label e2e.team=b e2e-fv-b >/dev/null
  d volume create e2e-fv-used >/dev/null
  sleeper e2e-fvc -v e2e-fv-used:/d
  eq "$(d volume ls --filter label=e2e.team=a --format '{{.Name}}')" e2e-fv-a
  eq "$(d volume ls -q --filter label=e2e.team | count)" 2
  eq "$(d volume ls --filter 'name=^e2e-fv-a$' --format '{{.Name}}')" e2e-fv-a
  eq "$(d volume ls --filter name=e2e-fv- --format '{{.Name}}' | names_of)" "e2e-fv-a e2e-fv-b e2e-fv-used "
  eq "$(d volume ls --filter dangling=true --filter name=e2e-fv- --format '{{.Name}}' | names_of)" "e2e-fv-a e2e-fv-b "
  eq "$(d volume ls --filter dangling=false --filter name=e2e-fv- --format '{{.Name}}')" e2e-fv-used
  eq "$(d volume ls --filter driver=local --filter name=e2e-fv- -q | count)" 3
  eq "$(d volume ls --filter driver=nosuchdriver -q | count)" 0
}

t_volume_mounted_over_a_bind_mount_anonymous() {
  parity_volume_fixture
  parity_volume_assert -v "$VOB_BIND:/app" -v /app/node_modules
}

t_volume_mounted_over_a_bind_mount_with_missing_mountpoint() {
  parity_volume_fixture
  rm -rf "$VOB_BIND/node_modules"
  parity_d run --rm -v "$VOB_BIND:/app" -v /app/node_modules e2e/volume-over-bind:1 sh -ec '
    test "$(cat /app/neighbour)" = host-neighbour
    test "$(cat /app/node_modules/package.txt)" = image-package
    echo volume-write > /app/node_modules/written'
  eq "$(cat "$VOB_BIND/neighbour")" host-neighbour
  # The runtime may create an empty mountpoint, but cannot copy image data onto the Mac.
  if [ -e "$VOB_BIND/node_modules" ]; then
    [ -d "$VOB_BIND/node_modules" ]
    eq "$(find "$VOB_BIND/node_modules" -mindepth 1 -print)" ""
  fi
  eq "$(find "$VOB_BIND" -type f | sed "s|$VOB_BIND/||" | sort)" neighbour
}

t_volume_mounted_over_a_bind_mount_named() {
  parity_volume_fixture
  parity_d volume create e2e-vob-data >/dev/null
  parity_volume_assert -v "$VOB_BIND:/app" -v e2e-vob-data:/app/node_modules
  # Reusing the volume must preserve user writes rather than copy the image again.
  parity_d run --rm -v "$VOB_BIND:/app" -v e2e-vob-data:/app/node_modules e2e/volume-over-bind:1 sh -ec '
    test "$(cat /app/node_modules/written)" = volume-write
    echo retained > /app/node_modules/package.txt'
  eq "$(parity_d run --rm -v e2e-vob-data:/app/node_modules e2e/volume-over-bind:1 cat /app/node_modules/package.txt)" retained
}

t_volume_mounted_over_a_bind_mount_in_reverse_order() {
  parity_volume_fixture
  # Docker's mount hierarchy is independent of the order of CLI flags.
  parity_volume_assert -v /app/node_modules -v "$VOB_BIND:/app"
}

t_volume_mounted_over_a_bind_mount_in_compose() {
  [ -x "$ROOT/build/tools/cli-plugins/docker-compose" ] || skip "compose plugin missing (scripts/fetch-tools.sh)"
  parity_volume_fixture
  cat >"$VOB_BIND/compose.yaml" <<'YML'
services:
  app:
    image: e2e/volume-over-bind:1
    command: [sleep, "600"]
    volumes:
      - ./:/app
      - /app/node_modules
YML
  local dc=(timeout -k 5 40 "$DOCKER" compose -p e2e-vob -f "$VOB_BIND/compose.yaml")
  trap 'timeout -k 5 40 "$DOCKER" compose -p e2e-vob -f "$VOB_BIND/compose.yaml" down -v >/dev/null 2>&1 || true' EXIT
  "${dc[@]}" up -d >/dev/null
  "${dc[@]}" exec -T app sh -ec '
    test "$(cat /app/neighbour)" = host-neighbour
    test ! -e /app/image-only
    test "$(cat /app/node_modules/package.txt)" = image-package
    test ! -e /app/node_modules/host.txt
    echo compose-write > /app/node_modules/written'
  "${dc[@]}" down -v >/dev/null
  trap - EXIT
  eq "$(cat "$VOB_BIND/neighbour")" host-neighbour
  eq "$(cat "$VOB_BIND/node_modules/host.txt")" host-package
  eq "$(find "$VOB_BIND" -type f | sed "s|$VOB_BIND/||" | sort)" "$(printf 'compose.yaml\nneighbour\nnode_modules/host.txt')"
}

# Bind sources that appear while other containers register theirs must all reach the guest.
t_bind_mount_new_folders_reach_the_guest_under_concurrent_runs() {
  local dir round i pids rc=0; dir=$(mkbind)
  for round in 1 2 3 4 5 6; do
    pids=()
    for i in 1 2 3 4 5 6 7 8; do
      d run --rm -v "$dir/r$round-$i:/x" "$IMG" true >/dev/null 2>"$dir/err-$round-$i" & pids+=($!)
    done
    for i in "${pids[@]}"; do wait "$i" || rc=1; done
    [ "$rc" = 0 ] || { cat "$dir"/err-"$round"-*; return 1; }
  done
}

# A source image with a tree that has distinct owners, modes, a sticky directory and a symlink.
vol_tree_image() {
  d run --name e2e-vt-src "$IMG" sh -c '
    mkdir -p /seed/sub/deep /seed/private
    echo image >/seed/a.txt; echo image-only >/seed/only; echo deep >/seed/sub/deep/f; echo secret >/seed/private/key
    chmod 640 /seed/a.txt; chmod 600 /seed/private/key; chmod 750 /seed/private; chmod 1777 /seed/sub/deep
    ln -s a.txt /seed/link
    chown -R 1001:1002 /seed/sub; chown 1003:1004 /seed/private; chown 1003:1004 /seed/private/key' >/dev/null
  d commit e2e-vt-src e2e/voltree:1 >/dev/null
}
VOL_TREE_LIST='find /seed -exec stat -c "%n %u:%g %a %F" {} + | sort; readlink /seed/link'
t_volume_new_copies_whole_tree_with_ownership_and_modes() {
  vol_tree_image
  local image_view volume_view
  image_view=$(d run --rm e2e/voltree:1 sh -c "$VOL_TREE_LIST")
  has "$image_view" "/seed/private 1003:1004 750 directory"
  volume_view=$(d run --rm -v e2e-vt-new:/seed e2e/voltree:1 sh -c "$VOL_TREE_LIST")
  eq "$volume_view" "$image_view"
  has "$volume_view" "/seed/a.txt 0:0 640 regular file"
  has "$volume_view" "/seed/private/key 1003:1004 600 regular file"
  has "$volume_view" "/seed/sub/deep 1001:1002 1777 directory"
  has "$volume_view" "/seed/sub/deep/f 1001:1002 644 regular file"
  has "$volume_view" "/seed/link 0:0 777 symbolic link"
  eq "$(printf '%s\n' "$volume_view" | tail -n 1)" a.txt
  # the data really sits in the volume: a different image sees the same tree under another path
  eq "$(d run --rm -v e2e-vt-new:/seed "$IMG" sh -c "$VOL_TREE_LIST")" "$image_view"
  eq "$(d run --rm -v e2e-vt-new:/seed "$IMG" cat /seed/sub/deep/f)" deep
}
# Host-side non-blocking exclusive flock on a file: exit 0 when taken, 1 when another holder has it. macOS has no flock(1).
host_flock_try() { perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or exit 2; exit(flock($f, LOCK_EX|LOCK_NB) ? 0 : 1)' "$1"; }

# A non-root user (GitHub's runner is uid 1001) creating many files in a folder it made inside a bind. The Mac reports
# each new file, the agent pokes it for inotify, and a poke done as root made the folder look root-owned: 1-2% EACCES.
t_bind_mount_non_root_user_creates_many_files_without_eacces() {
  local b out; b=$(mkbind)
  out=$(d run --rm --user 1001 -v "$b:/m" "$IMG" sh -c 'mkdir /m/d; f=0; i=1; while [ $i -le 1000 ]; do echo x > /m/d/f$i 2>/dev/null || f=$((f + 1)); i=$((i + 1)); done; echo $f')
  eq "$out" 0
  eq "$(ls "$b/d" | wc -l | tr -d ' ')" 1000
}

t_bind_mount_appends_from_several_containers_lose_nothing() {
  local b w pids=() rc=0; b=$(mkbind); : >"$b/log"
  # every container reaches the file through the same guest inode, so O_APPEND must serialise them
  for w in 1 2 3 4; do
    d run --rm -v "$b:/m" "$IMG" sh -c "i=1; while [ \$i -le 1000 ]; do echo \"w$w-\$i\" >>/m/log; i=\$((i + 1)); done" >/dev/null & pids+=($!)
  done
  for w in "${pids[@]}"; do wait "$w" || rc=1; done
  [ "$rc" = 0 ] || return 1
  eq "$(wc -l <"$b/log" | tr -d ' ')" 4000                              # nothing lost
  eq "$(grep -c -E '^w[1-4]-[0-9]+$' "$b/log")" 4000                    # every line whole: no torn or interleaved text
  eq "$(sort "$b/log" | uniq -d | wc -l | tr -d ' ')" 0                 # every line exactly once
  for w in 1 2 3 4; do                                                  # each writer's own lines stay in order
    eq "$(grep -E "^w$w-[0-9]+\$" "$b/log" | sed "s/^w$w-//" | md5 -q)" "$(seq 1 1000 | md5 -q)"
  done
}
t_bind_mount_append_from_mac_and_container_stays_intact() {
  local b hostpid; b=$(mkbind); : >"$b/from-host.log"; : >"$b/from-container.log"
  ( i=1; while [ "$i" -le 2000 ]; do echo "h$i" >>"$b/from-host.log"; i=$((i + 1)); done ) & hostpid=$!
  d run --rm -v "$b:/m" "$IMG" sh -c 'i=1; while [ $i -le 2000 ]; do echo "c$i" >>/m/from-container.log; i=$((i + 1)); done' >/dev/null
  wait "$hostpid"
  eq "$(sed 's/^h//' "$b/from-host.log" | md5 -q)" "$(seq 1 2000 | md5 -q)"
  eq "$(sed 's/^c//' "$b/from-container.log" | md5 -q)" "$(seq 1 2000 | md5 -q)"
  # and each side reads the other's finished file whole
  eq "$(d run --rm -v "$b:/m" "$IMG" sh -c 'wc -l </m/from-host.log; wc -l </m/from-container.log' | tr -d ' ' | tr '\n' ,)" 2000,2000,
}
# Documented limit (containers.md "Shared folders"): flock is not shared between the Mac and a container.
#
# Each holder runs until the competing attempt is done: it sleeps for ten minutes, and the test checks it is still alive
# before and after the attempt (so a holder that expired early fails the case instead of faking a pass), then releases it.
holder_container_up() { # $1 bind dir: a container holding an exclusive flock on $1/lock until it is removed
  d rm -f e2e-flock-holder >/dev/null 2>&1 || true
  rm -f "$1/state-c"
  d run -d --name e2e-flock-holder -v "$1:/m" "$IMG" flock -x /m/lock sh -c 'echo held >/m/state-c; sleep 600' >/dev/null
  local n=0; until [ -s "$1/state-c" ] || [ "$n" -ge 100 ]; do sleep 0.1; n=$((n + 1)); done
  [ "$(cat "$1/state-c")" = held ]
}
holder_container_alive() { [ "$(d inspect -f '{{.State.Running}}' e2e-flock-holder)" = true ]; }
t_bind_mount_flock_is_not_shared_between_mac_and_container() {
  local b holder mac_rc=0 ctr_rc=0 alive_before alive_after=1; b=$(mkbind); : >"$b/lock"
  # container holds, the Mac tries
  holder_container_up "$b" || { d rm -f e2e-flock-holder >/dev/null 2>&1; return 1; }
  holder_container_alive || { d rm -f e2e-flock-holder >/dev/null 2>&1; return 1; }
  host_flock_try "$b/lock" || mac_rc=$?
  holder_container_alive && alive_after=0
  d rm -f e2e-flock-holder >/dev/null
  eq "$alive_after" 0                                                   # the holder lived through the attempt
  eq "$mac_rc" 0                                                        # the Mac is NOT blocked by the container's lock
  # the Mac holds, a container tries
  perl -MFcntl=:flock -e 'open(my $f, "<", $ARGV[0]) or die; flock($f, LOCK_EX) or die; $| = 1; print "held\n"; sleep 600' "$b/lock" >"$b/state-h" & holder=$!
  local n=0; until [ -s "$b/state-h" ] || [ "$n" -ge 100 ]; do sleep 0.1; n=$((n + 1)); done
  alive_before=1; kill -0 "$holder" 2>/dev/null && alive_before=0
  d run --rm -v "$b:/m" "$IMG" flock -x -n /m/lock true >/dev/null 2>&1 || ctr_rc=$?
  alive_after=1; kill -0 "$holder" 2>/dev/null && alive_after=0
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null || true
  eq "$(cat "$b/state-h")" held
  eq "$alive_before$alive_after" 00                                     # the Mac holder lived through the attempt
  eq "$ctr_rc" 0                                                        # a container is NOT blocked by the Mac's lock
}
t_bind_mount_flock_excludes_between_containers() {
  local b rc=0 alive_after=1; b=$(mkbind); : >"$b/lock"
  holder_container_up "$b" || { d rm -f e2e-flock-holder >/dev/null 2>&1; return 1; }
  d run --rm -v "$b:/m" "$IMG" flock -x -n /m/lock true >/dev/null 2>&1 || rc=$?
  holder_container_alive && alive_after=0
  d rm -f e2e-flock-holder >/dev/null
  eq "$alive_after" 0                                                   # the holder lived through the attempt
  [ "$rc" != 0 ] || return 1                                            # a second container must not get the held lock
  d run --rm -v "$b:/m" "$IMG" flock -x -n /m/lock true                 # free once the holder is gone
}

t_volume_existing_content_is_not_overwritten_by_the_image() {
  vol_tree_image
  # a volume that already has content keeps it: nothing from the image is copied in
  d volume create e2e-vt-old >/dev/null
  d run --rm -v e2e-vt-old:/v "$IMG" sh -c 'echo mine >/v/a.txt; chmod 600 /v/a.txt; chown 5:6 /v/a.txt' >/dev/null
  eq "$(d run --rm -v e2e-vt-old:/seed e2e/voltree:1 sh -c 'cat /seed/a.txt; stat -c "%u:%g %a" /seed/a.txt; ls -A /seed | tr "\n" " "')" "$(printf 'mine\n5:6 600\na.txt ')"
  # an empty volume is seeded once; later edits and deletions survive another start
  d run --rm -v e2e-vt-once:/seed e2e/voltree:1 sh -c 'echo changed >/seed/a.txt; rm -rf /seed/only /seed/sub' >/dev/null
  eq "$(d run --rm -v e2e-vt-once:/seed e2e/voltree:1 sh -c 'cat /seed/a.txt; ls -A /seed | tr "\n" " "')" "$(printf 'changed\na.txt link private ')"
}

t_volume_df_over_many_files_keeps_dns_answering() {
  d network create e2e-dfnet >/dev/null
  d volume create e2e-dfvol >/dev/null
  d run --rm -v e2e-dfvol:/v "$IMG" sh -c 'cd /v; i=0; while [ $i -lt 500 ]; do mkdir d$i; j=0; while [ $j -lt 100 ]; do : >d$i/f$j; j=$((j+1)); done; i=$((i+1)); done'
  sleeper e2e-dfpeer --network e2e-dfnet
  d run -d --name e2e-dfdns --network e2e-dfnet "$IMG" sh -c '
    m=0; f=0
    while [ ! -f /tmp/stop ]; do
      a=$(cut -d" " -f1 /proc/uptime | tr -d .)
      nslookup e2e-dfpeer >/dev/null 2>&1 || f=$((f+1))
      b=$(cut -d" " -f1 /proc/uptime | tr -d .)
      [ $((b-a)) -gt $m ] && m=$((b-a))
      echo "$m $f" >/tmp/res
    done
    sleep 600' >/dev/null
  wait_for 20 d exec e2e-dfdns test -s /tmp/res || { d logs e2e-dfdns 2>&1; return 1; }
  local i
  for i in 1 2 3; do
    d system df -v >/dev/null || { echo 'df -v failed'; return 1; }
    d volume inspect e2e-dfvol >/dev/null || { echo 'volume inspect failed'; return 1; }
  done
  d exec e2e-dfdns touch /tmp/stop
  sleep 1
  local res; res=$(d exec e2e-dfdns cat /tmp/res)
  # max lookup time in centiseconds (under 1 s) and zero failed lookups
  [ "${res% *}" -lt 100 ] && [ "${res#* }" = 0 ] || { echo "dns stalled during df: '$res'"; return 1; }
}

t_docker_socket_mount_reaches_the_engine() {
  local sock=${DOCKER_HOST#unix://}; [ -S "$sock" ] || sock=$NOODLE_HOME/run/docker.sock
  local out
  out=$(d run --rm -v "$sock:/var/run/docker.sock" curlimages/curl --unix-socket /var/run/docker.sock -s http://localhost/version)
  has "$out" '"ApiVersion"'
  out=$(d run --rm -v /var/run/docker.sock:/var/run/docker.sock docker:cli docker version --format '{{.Server.Version}}')
  [ -n "$out" ]
  fails d run --rm -v /var/run/not-docker.sock:/x "$IMG" true      # only the daemon socket is special
}

# A container holding the Docker socket gets the Docker API, never Noodle's own routes (they change the Mac side).
t_docker_socket_mount_refuses_noodle_only_routes() {
  local c="d run --rm -v /var/run/docker.sock:/var/run/docker.sock curlimages/curl --unix-socket /var/run/docker.sock -s -o /dev/null -w %{http_code}"
  eq "$($c http://localhost/_ping)" 200
  eq "$($c -X POST -H Content-Type:application/json -d {\"Enabled\":true} http://localhost/noodle/kubernetes/shared-folders)" 403
  eq "$($c http://localhost/v1.52/noodle/model-runner/connection)" 403
  eq "$($c http://localhost/noodle/proxy)" 403
  local sock=${DOCKER_HOST#unix://}; [ -S "$sock" ] || sock=$NOODLE_HOME/run/docker.sock
  eq "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$sock" http://localhost/noodle/proxy)" 200   # the Mac keeps them
}

t_volume_name_of_100_characters_creates_mounts_and_removes() {
  local v; v=e2e-long-$(printf 'a%.0s' $(seq 1 91)); [ "${#v}" -eq 100 ]
  d volume create "$v" >/dev/null
  d run --rm -v "$v:/v" "$IMG" sh -c 'echo long > /v/f'
  eq "$(d run --rm -v "$v:/v" "$IMG" cat /v/f)" long
  d volume rm "$v" >/dev/null
  fails d volume inspect "$v"
}
# A folder moved away and back must not reuse its old share: the guest still caches that share's files.
t_bind_mount_folder_moved_away_and_back_gets_a_fresh_share() {
  local i a; a=$(mkbind)
  for i in 1 2 3 4 5; do
    echo "a$i" >"$a/f"
    eq "$(d run --rm -v "$a:/m" "$IMG" cat /m/f)" "a$i"
    mv "$a" "$a.old"; mkdir "$a"; echo t >"$a/f"
    eq "$(d run --rm -v "$a:/m" "$IMG" cat /m/f)" t      # retires the moved folder's share
    rm -rf "$a"; mv "$a.old" "$a"
  done
}

t_volume_subpath_mounts_only_that_folder() {
  d volume create e2e-sp1 >/dev/null
  d run --rm -v e2e-sp1:/v "$IMG" sh -c 'mkdir -p /v/a/b /v/c && echo A > /v/a/f && echo B > /v/a/b/g && echo C > /v/c/f && ln -s a /v/inside'
  local m='--mount type=volume,src=e2e-sp1,dst=/m'
  eq "$(d run --rm $m,volume-subpath=a "$IMG" sh -c 'ls /m | tr "\n" " "; cat /m/f')" "b f A"
  eq "$(d run --rm $m,volume-subpath=a/b "$IMG" cat /m/g)" B
  eq "$(d run --rm $m,volume-subpath=inside "$IMG" cat /m/f)" A       # a link that stays inside the volume resolves
  d run --rm $m,volume-subpath=c "$IMG" sh -c 'echo new > /m/made'
  eq "$(d run --rm -v e2e-sp1:/v "$IMG" cat /v/c/made)" new
  fails d run --rm $m,volume-subpath=c,readonly "$IMG" sh -c 'echo x > /m/f'
  eq "$(d run --rm $m,volume-subpath=c,readonly "$IMG" cat /m/f)" C
}
t_volume_subpath_that_does_not_exist_fails_the_start_and_creates_nothing() {
  d volume create e2e-sp2 >/dev/null
  fails d run --rm --mount type=volume,src=e2e-sp2,dst=/m,volume-subpath=missing "$IMG" true
  eq "$(d run --rm -v e2e-sp2:/v "$IMG" ls -A /v | count)" 0
}
t_volume_subpath_refuses_paths_outside_the_volume() {
  d volume create e2e-sp3 >/dev/null
  d run --rm -v e2e-sp3:/v "$IMG" sh -c 'mkdir /v/ok && ln -s /etc /v/abs && ln -s ../../etc /v/up && ln -s ../ /v/parent'
  local m='--mount type=volume,src=e2e-sp3,dst=/m' s
  eq "$(d run --rm $m,volume-subpath=ok "$IMG" true; echo $?)" 0
  for s in ../x ok/../../x /etc abs up parent/ok; do
    fails d run --rm "$m,volume-subpath=$s" "$IMG" true
  done
  # the daemon refuses an escaping path outright, before any container exists
  has "$(d create $m,volume-subpath=../x "$IMG" 2>&1 || true)" "invalid subpath"
}

# What the container has in $2 (default the marker file under /m), or "gone" when it cannot be read.
moved_bind_sees() { d exec "$1" sh -c "cat ${2:-/m/sub/f} 2>/dev/null || echo gone"; }
moved_binds_show() { # text: every container of the case below has it
  [ "$(moved_bind_sees e2e-moved-rw)" = "$1" ] && [ "$(moved_bind_sees e2e-moved-ro)" = "$1" ] && [ "$(moved_bind_sees e2e-moved-file /f)" = "$1" ]
}
# Binding another folder sends a new share list, which used to cut the moved folder off for good.
t_running_container_sees_a_bind_folder_again_after_it_is_moved_away_and_back() {
  local top a b round c; top=$(mkbind); b=$(mkbind); a=$top/project/src
  mkdir -p "$a/sub"; echo mine >"$a/sub/f"
  sleeper e2e-moved-rw -v "$a:/m" -w /m
  sleeper e2e-moved-ro -v "$a:/m:ro"
  "${NOODLE_CLI:-$ROOT/.build/release/noodle}" share add "$top" >/dev/null    # a file bind shares the folder around it
  sleeper e2e-moved-file -v "$a/sub/f:/f"
  d run -d --name e2e-moved-cwd -v "$a:/m" -w /m/sub "$IMG" sh -c 'while :; do cat f; sleep 0.2; done' >/dev/null
  moved_binds_show mine
  for round in folder parent replaced; do
    echo "round: $round"
    case $round in
      parent) mv "$top/project" "$top/away" ;;                          # a folder above it moves
      *) mv "$a" "$top/away" ;;
    esac
    if [ "$round" = replaced ]; then
      mkdir -p "$a/sub"; echo other >"$a/sub/f"
      eq "$(d run --rm -v "$a:/m" "$IMG" cat /m/sub/f)" other           # a new container gets the folder that is there now
      eq "$(d run --rm -v "$top/away:/m" "$IMG" cat /m/sub/f)" "back parent"   # and the moved one at its new path
    fi
    d run --rm -v "$b:/x" "$IMG" true
    for c in "e2e-moved-rw" "e2e-moved-ro" "e2e-moved-file /f"; do
      case $(moved_bind_sees $c) in gone|mine|"back "*) ;; *) echo "$c got another folder"; return 1 ;; esac
    done
    case $round in
      parent) mv "$top/away" "$top/project" ;;
      *) rm -rf "$a"; mv "$top/away" "$a" ;;
    esac
    echo "back $round" >"$a/sub/f"
    wait_until 2 moved_binds_show "back $round"
  done
  d exec e2e-moved-rw sh -c 'echo made >made'; eq "$(cat "$a/made")" made         # writable, from the working directory
  fails d exec e2e-moved-ro sh -c 'echo x >/m/made'
  eq "$(cat "$a/made")" made
  sleep 0.5; eq "$(d logs --tail 1 e2e-moved-cwd 2>&1)" "back replaced"           # a process working inside it carries on
  d run --rm -v "$b:/x" "$IMG" true                                               # later binds do not cut it off
  moved_binds_show "back replaced"
  d restart -t 0 e2e-moved-rw >/dev/null
  moved_binds_show "back replaced"
}
# Deleted is not moved: the folder made at its path later is another folder, and the container must not get it.
t_running_container_never_gets_a_new_folder_made_where_its_deleted_one_was() {
  local a b; a=$(mkbind); b=$(mkbind); mkdir "$a/sub"; echo mine >"$a/sub/f"
  sleeper e2e-replaced -v "$a:/m"
  eq "$(moved_bind_sees e2e-replaced)" mine
  rm -rf "$a"; mkdir -p "$a/sub"; echo other >"$a/sub/f"
  eq "$(d run --rm -v "$a:/m" "$IMG" cat /m/sub/f)" other
  d run --rm -v "$b:/x" "$IMG" true
  eq "$(moved_bind_sees e2e-replaced)" gone
}
# Linux drops a mount once a lookup in the folder around it fails; the Mac's own folder must not show through afterwards.
moved_inner_mounts() { d exec "$1" sh -c 'cat /app/src/f; cat /app/deps/f; cat /app/deps/sub/f; cat /app/conf/f; stat -f -c %T /app/tmp' 2>/dev/null | tr '\n' ' '; }
moved_inner_mounts_are_back() { [ "$(moved_inner_mounts "$1")" = "$2" ]; }
t_mounts_inside_a_bind_folder_are_back_after_it_is_moved_away_and_back() {
  local top a b round c want="src volume inner conf tmpfs "; top=$(mkbind); a=$top/app; b=$(mkbind)
  mkdir -p "$a/src" "$a/deps" "$a/conf" "$a/tmp"; echo src >"$a/src/f"; echo mac >"$a/deps/f"; echo conf >"$b/f"
  d run --rm -v e2e-inner:/v -v e2e-inner2:/w "$IMG" sh -c 'mkdir /v/sub; echo volume >/v/f; echo inner >/w/f'
  sleeper e2e-inner-rw -v "$a:/app" -v e2e-inner:/app/deps -v e2e-inner2:/app/deps/sub -v "$b:/app/conf:ro" --tmpfs /app/tmp
  sleeper e2e-inner-ro -v "$a:/app:ro" -v e2e-inner:/app/deps:ro -v e2e-inner2:/app/deps/sub -v "$b:/app/conf:ro" --tmpfs /app/tmp
  for c in rw ro; do eq "$(moved_inner_mounts e2e-inner-$c)" "$want"; done
  for round in seen quick; do
    echo "round: $round"
    mv "$a" "$top/away"
    if [ "$round" = seen ]; then
      for c in rw ro; do wait_until 5 fails d exec e2e-inner-$c cat /app/deps/f; done   # the lookup that drops the mount
      d run --rm -v "$b:/x" "$IMG" true
    fi
    mv "$top/away" "$a"
    for c in rw ro; do wait_until 2 moved_inner_mounts_are_back e2e-inner-$c "$want"; done
  done
  d exec e2e-inner-rw sh -c 'echo more >/app/deps/more'; fails test -e "$a/deps/more"           # into the volume, not the Mac's folder
  fails d exec e2e-inner-ro touch /app/deps/x                                                  # modes are kept
  fails d exec e2e-inner-rw touch /app/conf/x
  eq "$(d exec e2e-inner-rw grep -c ' /app/' /proc/self/mountinfo)" 4                          # once each
}
# While its mount is gone the container can swap the mount point for a link: the volume must not land where it points,
# and the mounts beside it still come back.
t_restored_mount_does_not_follow_a_link_out_of_the_bind_folder() {
  local top a; top=$(mkbind); a=$top/app; mkdir -p "$a/deps" "$a/other"
  d run --rm -v e2e-link:/v -v e2e-link2:/w "$IMG" sh -c 'echo volume >/v/f; echo other >/w/f'
  sleeper e2e-link -v "$a:/app" -v e2e-link:/app/deps -v e2e-link2:/app/other
  mv "$a" "$top/away"
  wait_until 5 fails d exec e2e-link cat /app/deps/f; fails d exec e2e-link cat /app/other/f
  rmdir "$top/away/deps"; ln -s /etc "$top/away/deps"
  mv "$top/away" "$a"
  wait_until 3 d exec e2e-link cat /app/other/f
  sleep 1.5                                                             # past the last attempt
  d exec e2e-link test -e /etc/passwd
  fails d exec e2e-link test -e /etc/f
}
# The same disk plugged back in has the same path, device number and inodes, but its old share only answers with errors.
t_folder_on_a_disk_that_was_unplugged_and_plugged_back_in_can_be_bound() {
  local dir m; dir=$(mkbind); m=$dir/disk
  [ "$(stat -f %d "$dir")" = "$(stat -f %d "$HOME")" ] || skip "macOS refuses to attach a disk image in a folder on an external disk. To run it: E2E_BASE_DIR=\$HOME/noodle-disk-check tests/e2e.sh folder-on-a-disk"
  mkdir "$m"
  hdiutil create -size 40m -fs APFS -volname e2e-disk "$dir/disk.dmg" >/dev/null 2>&1
  trap "hdiutil detach '$m' -force >/dev/null 2>&1 || true" EXIT
  hdiutil attach "$dir/disk.dmg" -nobrowse -mountpoint "$m" >/dev/null 2>&1 || { echo "macOS did not attach the disk image at $m"; return 1; }
  mkdir "$m/p"; echo disk >"$m/p/f"
  sleeper e2e-disk -v "$m/p:/m"
  eq "$(d exec e2e-disk cat /m/f)" disk
  hdiutil detach "$m" -force >/dev/null 2>&1
  hdiutil attach "$dir/disk.dmg" -nobrowse -mountpoint "$m" >/dev/null 2>&1
  eq "$(d run --rm -v "$m/p:/m" "$IMG" cat /m/f)" disk
  d restart -t 0 e2e-disk >/dev/null
  eq "$(d exec e2e-disk cat /m/f)" disk
}
t_volume_with_a_bind_device_is_that_mac_folder() {
  local b; b=$(mkbind); mkdir "$b/data" "$b/other"; echo mac >"$b/data/f"
  d volume create --opt type=none --opt o=bind --opt "device=$b/data" e2e-dev >/dev/null
  eq "$(d run --rm -v e2e-dev:/m "$IMG" sh -c 'cat /m/f; echo linux >/m/g')" mac
  eq "$(cat "$b/data/g")" linux
  fails d run --rm -v e2e-dev:/m:ro "$IMG" touch /m/x
  sleeper e2e-dev-c -v e2e-dev:/m
  echo later >"$b/data/late"; eq "$(d exec e2e-dev-c cat /m/late)" later
  eq "$(d inspect -f '{{range .Mounts}}{{.Type}} {{.Name}}{{end}}' e2e-dev-c)" "volume e2e-dev"
  fails d volume rm e2e-dev
  d rm -f e2e-dev-c >/dev/null; d volume rm e2e-dev >/dev/null
  eq "$(cat "$b/data/f")" mac                                           # removing the volume never deletes the Mac's files
  eq "$(d run --rm --mount "type=volume,src=e2e-dev2,dst=/m,volume-driver=local,volume-opt=type=none,volume-opt=o=bind,volume-opt=device=$b/data" "$IMG" cat /m/f)" mac
}
t_volume_with_an_empty_bind_device_is_filled_from_the_image() {
  local b; b=$(mkbind); mkdir "$b/etc"
  d volume create --opt type=none --opt o=bind --opt "device=$b/etc" e2e-fill >/dev/null
  d run --rm -v e2e-fill:/etc/apk "$IMG" true
  [ -s "$b/etc/repositories" ] || { ls -la "$b/etc"; return 1; }
  echo mine >"$b/etc/repositories"
  eq "$(d run --rm -v e2e-fill:/etc/apk "$IMG" cat /etc/apk/repositories)" mine
}
t_volume_copy_that_fails_leaves_the_mac_folder_empty() {
  local b why; b=$(mkbind); mkdir "$b/v" "$b/ctx"
  printf 'FROM %s\nRUN mkdir /two && echo 1 >/two/Same && echo 2 >/two/same\n' "$IMG" >"$b/ctx/Dockerfile"
  d build -q -t e2e-two-cases "$b/ctx" >/dev/null
  d volume create --opt type=none --opt o=bind --opt "device=$b/v" e2e-two >/dev/null
  # The Mac's disk does not tell the two names apart. The second start must fail as the first did, not run with half the files.
  why=$(d run --rm -v e2e-two:/two e2e-two-cases true 2>&1) && return 1
  has "$why" "copy the image"
  eq "$(ls -A "$b/v")" ""
  fails d run --rm -v e2e-two:/two e2e-two-cases true
  d run --rm -v e2e-two:/two:nocopy e2e-two-cases true
}
t_volumes_from_read_only_works_with_an_empty_mac_folder() {
  local b; b=$(mkbind); mkdir "$b/etc"
  d volume create --opt type=none --opt o=bind --opt "device=$b/etc" e2e-vfro >/dev/null
  d create --name e2e-vfro-c -v e2e-vfro:/etc/apk "$IMG" true >/dev/null
  d run --rm --volumes-from e2e-vfro-c:ro "$IMG" true
  eq "$(ls -A "$b/etc")" ""
}
t_cp_reaches_mac_folders_of_a_container_that_is_not_running() {
  local b; b=$(mkbind); mkdir "$b/vol" "$b/bind"; echo in >"$b/f"; echo mac >"$b/bind/g"
  d volume create --opt type=none --opt o=bind --opt "device=$b/vol" e2e-cpd >/dev/null
  d create --name e2e-cpd-c -v e2e-cpd:/v -v "$b/bind:/b" "$IMG" cat /v/f >/dev/null
  d cp "$b/f" e2e-cpd-c:/v/f
  eq "$(cat "$b/vol/f")" in
  eq "$(d cp e2e-cpd-c:/b/g - | tar -xOf -)" mac
  eq "$(d start -a e2e-cpd-c)" in
  echo again >"$b/f"; d cp "$b/f" e2e-cpd-c:/v/f2                           # stopped after a run
  eq "$(cat "$b/vol/f2")" again
}
t_volume_options_that_cannot_be_applied_are_refused() {
  local why b; b=$(mkbind)
  why=$(d volume create --opt type=nfs --opt o=addr=10.0.0.1,rw --opt device=:/x e2e-nfs 2>&1) && return 1
  has "$why" "network file system"
  fails d volume inspect e2e-nfs
  d volume create --opt type=none --opt o=bind --opt "device=$b/missing" e2e-missing >/dev/null
  why=$(d run --rm -v e2e-missing:/m "$IMG" true 2>&1) && return 1
  has "$why" "no such file or directory"
}
t_volume_in_memory_is_shared_and_empty_again_after_the_last_container() {
  local round
  d volume create --opt type=tmpfs --opt device=tmpfs --opt o=size=5m,mode=1770,uid=1000 e2e-mem >/dev/null
  for round in 1 2; do
    sleeper e2e-mem-a -v e2e-mem:/m; sleeper e2e-mem-b -v e2e-mem:/m
    eq "$(d exec e2e-mem-a sh -c 'ls -A /m')" ""
    d exec e2e-mem-a sh -c 'echo shared >/m/f'
    eq "$(d exec e2e-mem-b cat /m/f)" shared
    eq "$(d exec e2e-mem-b sh -c 'stat -f -c %T /m; stat -c "%a %u" /m; df -k /m | tail -1 | tr -s " " | cut -d" " -f2' | tr '\n' ' ')" "tmpfs 1770 1000 5120 "
    d rm -f e2e-mem-a >/dev/null
    eq "$(d exec e2e-mem-b cat /m/f)" shared
    d rm -f e2e-mem-b >/dev/null
  done
  eq "$(d run --rm -v e2e-mem:/etc/apk "$IMG" sh -c 'test -s /etc/apk/repositories && echo filled')" filled
  d volume rm e2e-mem >/dev/null
}
t_compose_volume_with_driver_opts_uses_the_mac_folder() {
  local b; b=$(mkbind); mkdir "$b/data"; echo compose >"$b/data/f"
  cat >"$b/compose.yaml" <<Y
name: e2e-drvopts
services:
  app:
    image: $IMG
    command: cat /data/f
    volumes: ["data:/data"]
volumes:
  data:
    driver: local
    driver_opts: { type: none, o: bind, device: "\${PWD}/data" }
Y
  [ -x "$ROOT/build/tools/cli-plugins/docker-compose" ] || { echo "compose plugin required (scripts/fetch-tools.sh)"; return 1; }
  local dc=(timeout -k 5 40 env "PWD=$b" "$DOCKER" compose -f "$b/compose.yaml")
  has "$("${dc[@]}" run --rm app 2>&1)" compose
  "${dc[@]}" down -v >/dev/null 2>&1
  eq "$(cat "$b/data/f")" compose
}
t_tmpfs_mount_options_match_docker() {
  eq "$(d run --rm --tmpfs /t "$IMG" sh -c 'cp /bin/busybox /t/true; /t/true 2>/dev/null && echo ran || echo refused')" refused
  eq "$(d run --rm --tmpfs /t:exec,size=2m,mode=1770,uid=1000 "$IMG" sh -c 'cp /bin/busybox /t/stat; /t/stat -c "%a %u" /t; df -k /t | tail -1 | tr -s " " | cut -d" " -f2' | tr '\n' ' ')" "1770 1000 2048 "
  eq "$(d run --rm --mount type=tmpfs,dst=/t,tmpfs-mode=0700 "$IMG" stat -c %a /t)" 700
  fails d run --rm --mount type=tmpfs,dst=/t,readonly "$IMG" touch /t/x
  fails d run --rm --tmpfs /t:wat "$IMG" true
}
