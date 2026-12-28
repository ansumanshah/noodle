#!/usr/bin/env bash
# shellcheck shell=bash disable=SC2016,SC2086
# E2E checks: security-and-limits. Sourced by tests/e2e.sh; do not run directly.

# ===================================================================== checks: security and limits
t_limits_memory_flag_sets_the_cgroup_memory_max() {
  eq "$(d run --rm --memory 64m "$IMG" cat /sys/fs/cgroup/memory.max)" 67108864
}
t_limits_container_over_its_memory_is_oom_killed() {
  d run --name e2e-oom --memory 32m --memory-swap 32m "$IMG" \
    sh -c 'x=$(head -c 200000000 /dev/zero | tr "\0" a); echo survived' >/dev/null 2>&1 || true
  eq "$(insp e2e-oom '{{.State.ExitCode}}')" 137
  eq "$(insp e2e-oom '{{.State.OOMKilled}}')" true
}
t_limits_cpus_flag_sets_the_cgroup_cpu_max() {
  eq "$(d run --rm --cpus 0.5 "$IMG" cat /sys/fs/cgroup/cpu.max)" "50000 100000"
}
t_limits_pids_flag_sets_the_cgroup_pids_max() {
  eq "$(d run --rm --pids-limit 8 "$IMG" cat /sys/fs/cgroup/pids.max)" 8
}
t_limits_ulimit_nofile_applies_inside_the_container() {
  eq "$(d run --rm --ulimit nofile=1234:1234 "$IMG" sh -c 'ulimit -n')" 1234
}
t_limits_ulimit_nofile_applies_to_a_non_root_user() {
  eq "$(d run --rm --user 65534:65534 --ulimit nofile=1234:1234 "$IMG" sh -c 'ulimit -n')" 1234
}
t_limits_shm_size_sets_the_dev_shm_size() {
  eq "$(d run --rm --shm-size 16m "$IMG" sh -c 'df -k /dev/shm | awk "NR==2{print \$2}"')" 16384
}
t_security_cap_drop_all_clears_every_capability() {
  eq "$(d run --rm --cap-drop ALL "$IMG" sh -c 'awk "/CapEff/{print \$2}" /proc/self/status')" 0000000000000000
}
t_security_cap_drop_all_with_cap_add_keeps_only_the_added_one() {
  eq "$(d run --rm --cap-drop ALL --cap-add CHOWN "$IMG" sh -c 'awk "/CapEff/{print \$2}" /proc/self/status')" 0000000000000001
}
t_security_cap_add_grants_net_admin() {
  local v; v=$(d run --rm --cap-add NET_ADMIN "$IMG" sh -c 'awk "/CapEff/{print \$2}" /proc/self/status')
  [ $(( 16#$v & 0x1000 )) -ne 0 ] || { echo "NET_ADMIN missing from CapEff=$v"; return 1; }
}
t_security_default_container_cannot_mount_filesystems() { fails d run --rm "$IMG" mount -t tmpfs none /mnt; }
t_security_no_new_privileges_flag_is_set_in_the_process() {
  eq "$(d run --rm --security-opt no-new-privileges "$IMG" sh -c 'awk "/NoNewPrivs/{print \$2}" /proc/self/status')" 1
}
t_security_read_only_root_filesystem_allows_only_tmpfs_writes() {
  fails d run --rm --read-only "$IMG" touch /x
  exit_is 0 d run --rm --read-only --tmpfs /tmp "$IMG" touch /tmp/x
}
t_security_sysctl_values_apply_inside_the_container() {
  eq "$(d run --rm --sysctl net.core.somaxconn=1234 "$IMG" cat /proc/sys/net/core/somaxconn)" 1234
}

t_security_sysctl_refuses_shared_and_unsafe_settings() {
  fails d run --rm --network host --sysctl net.core.somaxconn=1234 "$IMG" true
  fails d run --rm --sysctl kernel.hostname=unsafe "$IMG" true
}

t_limits_cpu_max_accepts_every_supported_form() {
  eq "$(d run --rm "$IMG" cat /sys/fs/cgroup/cpu.max)" "max 100000"
  eq "$(d run --rm --cpus 1.5 "$IMG" cat /sys/fs/cgroup/cpu.max)" "150000 100000"
  d run -d --name e2e-cq --cpus 0.5 "$IMG" sleep 600 >/dev/null
  eq "$(insp e2e-cq '{{.HostConfig.NanoCpus}}')" 500000000
}

t_limits_cpu_quota_and_period_set_the_cgroup_cpu_max() {
  eq "$(d run --rm --cpu-quota 25000 --cpu-period 50000 "$IMG" cat /sys/fs/cgroup/cpu.max)" "25000 50000"
}

t_limits_cpu_quota_actually_throttles_a_busy_container() {
  # a busy loop capped at 0.2 CPU for 3 seconds must use well under a full CPU of time
  local used
  used=$(d run --rm --cpus 0.2 "$IMG" sh -c 'timeout 3 sh -c "while :; do :; done"; grep usage_usec /sys/fs/cgroup/cpu.stat | cut -d" " -f2')
  [ "$used" -lt 1500000 ] || { echo "used ${used}us of a 3s run capped at 0.2 CPU"; return 1; }
  [ "$used" -gt 100000 ] || { echo "used only ${used}us; loop did not run"; return 1; }
}

# ------------------------------------------------------------------------- cpu controls
t_limits_cpu_shares_set_the_cgroup_cpu_weight() {
  eq "$(insp "$(d run -d --name e2e-cs --cpu-shares 512 "$IMG" sleep 600)" '{{.HostConfig.CpuShares}}')" 512
  # cgroup v2 weight from shares: 1 + ((shares - 2) * 9999) / 262142
  eq "$(d exec e2e-cs cat /sys/fs/cgroup/cpu.weight)" 20
  eq "$(d run --rm "$IMG" cat /sys/fs/cgroup/cpu.weight)" 100      # default 1024 shares
}

t_limits_cpu_limit_can_be_changed_on_a_running_container() {
  sleeper e2e-cu
  d update --cpu-shares 2048 --cpus 0.25 e2e-cu >/dev/null
  eq "$(insp e2e-cu '{{.HostConfig.CpuShares}}')" 2048
  eq "$(d exec e2e-cu cat /sys/fs/cgroup/cpu.max)" "25000 100000"
  eq "$(d exec e2e-cu cat /sys/fs/cgroup/cpu.weight)" 79         # 1 + (2046 * 9999) / 262142
}

t_limits_cpuset_cpus_restricts_which_cpus_run_the_container() {
  eq "$(d run --rm --cpuset-cpus 0 "$IMG" cat /sys/fs/cgroup/cpuset.cpus.effective)" 0
  eq "$(d run --rm --cpuset-cpus 0 "$IMG" cat /sys/fs/cgroup/cpuset.cpus)" 0
  eq "$(d run --rm --cpuset-cpus 0 "$IMG" grep Cpus_allowed_list /proc/self/status | cut -f2)" 0
  eq "$(d run --rm --cpuset-mems 0 "$IMG" cat /sys/fs/cgroup/cpuset.mems)" 0
  # Invalid sets fail with a message naming the flag, and leave no container behind.
  local before why; before=$(d ps -aq | wc -l | tr -d ' ')
  why=$(d run --rm --cpuset-cpus 99 "$IMG" true 2>&1 || true);   has "$why" "--cpuset-cpus"; has "$why" "99"
  why=$(d run --rm --cpuset-cpus 3-1 "$IMG" true 2>&1 || true);  has "$why" "invalid --cpuset-cpus"
  why=$(d run --rm --cpuset-cpus 0,,1 "$IMG" true 2>&1 || true); has "$why" "invalid --cpuset-cpus"
  why=$(d run --rm --cpuset-cpus abc "$IMG" true 2>&1 || true);  has "$why" "invalid --cpuset-cpus"
  why=$(d run --rm --cpuset-mems 7 "$IMG" true 2>&1 || true);    has "$why" "--cpuset-mems"
  eq "$(d ps -aq | wc -l | tr -d ' ')" "$before"
}

t_limits_cpuset_shows_in_inspect_and_updates_live() {
  sleeper e2e-cs --cpuset-cpus 0
  eq "$(insp e2e-cs '{{.HostConfig.CpusetCpus}}')" 0
  eq "$(d exec e2e-cs grep Cpus_allowed_list /proc/self/status | cut -f2)" 0
  local n; n=$(d exec e2e-cs sh -c 'grep -c ^processor /proc/cpuinfo')
  if [ "$n" -gt 1 ]; then
    d update --cpuset-cpus 0-1 e2e-cs >/dev/null
    eq "$(insp e2e-cs '{{.HostConfig.CpusetCpus}}')" 0-1
    eq "$(d exec e2e-cs cat /sys/fs/cgroup/cpuset.cpus.effective)" 0-1
  fi
  local why; why=$(d update --cpuset-cpus 99 e2e-cs 2>&1 || true); has "$why" "--cpuset-cpus"
  why=$(d update --cpuset-cpus x e2e-cs 2>&1 || true);             has "$why" "invalid --cpuset-cpus"
}

t_security_unsupported_host_options_are_refused_and_create_nothing() {
  local why before; before=$(d ps -aq | wc -l | tr -d ' ')
  why=$(d run --rm --pid=host "$IMG" true 2>&1 || true);        has "$why" "--pid=host is not supported"
  why=$(d run --rm --cgroup-parent=/x "$IMG" true 2>&1 || true); has "$why" "--cgroup-parent is not supported"
  why=$(d run --rm --device /dev/null "$IMG" true 2>&1 || true); has "$why" "--device /dev/null is not supported"
  why=$(d create --pid=host "$IMG" true 2>&1 || true);          has "$why" "not supported"
  why=$(d run --rm --gpus all "$IMG" true 2>&1 || true);        has "$why" 'could not select device driver "" with capabilities: [[gpu]]'
  eq "$(d ps -aq | wc -l | tr -d ' ')" "$before"                  # nothing was created behind the refusal
}

# The named driver gives the container the model endpoint, not a device.
t_limits_gpus_flag_with_models_driver_gives_the_model_endpoint() {
  local env; env=$(d run --rm --gpus driver=noodle-models -e OPENAI_API_KEY=mine "$IMG" env)
  has "$env" "OPENAI_BASE_URL=http://host.docker.internal:"
  has "$env" "MODEL_RUNNER_HOST=http://host.docker.internal:"
  has "$env" "OPENAI_API_KEY=mine"
}

t_limits_memory_reservation_sets_the_cgroup_memory_low() {
  eq "$(d run --rm --memory-reservation 32m "$IMG" cat /sys/fs/cgroup/memory.low)" 33554432
  d run -d --name e2e-reserve "$IMG" sleep 60 >/dev/null; d update --memory-reservation 48m e2e-reserve >/dev/null
  eq "$(d exec e2e-reserve cat /sys/fs/cgroup/memory.low)" 50331648
}

t_limits_memory_swap_sets_the_cgroup_swap_max() {
  eq "$(d run --rm --memory 64m --memory-swap 64m "$IMG" cat /sys/fs/cgroup/memory.swap.max)" 0
  eq "$(d run --rm --memory 64m --memory-swap 128m "$IMG" cat /sys/fs/cgroup/memory.swap.max)" 67108864
}

# control.zig: volume_size and diff run as forked jobs in a 16-slot table; a full table answers "guest busy, try again".
t_limits_guest_busy_jobs_fail_clearly_and_free_their_slots() {
  d volume create e2e-busyv >/dev/null
  d run --rm -v e2e-busyv:/v "$IMG" sh -c 'cd /v; i=0; while [ $i -lt 40 ]; do mkdir d$i; cd d$i; seq 1 500 | xargs touch; cd ..; i=$((i+1)); done'
  d run -d --name e2e-busyc "$IMG" sh -c 'mkdir /w; cd /w; seq 1 5000 | xargs touch; sleep 600' >/dev/null
  wait_for 30 d exec e2e-busyc test -e /w/5000
  local out i; out=$(mktemp -d "$E2E_BASE/busy.XXXXXX")
  for i in $(seq 1 40); do
    # cases run under set -e: capture the status instead of letting a failed call end the subshell
    if [ $((i % 2)) = 0 ]; then ( rc=0; timeout -k 5 90 "$DOCKER" system df -v >"$out/$i.out" 2>&1 || rc=$?; echo $rc >"$out/$i.rc" ) &
    else ( rc=0; timeout -k 5 90 "$DOCKER" diff e2e-busyc >"$out/$i.out" 2>&1 || rc=$?; echo $rc >"$out/$i.rc" ) &
    fi
  done
  wait
  local rc bad=0
  for i in $(seq 1 40); do
    rc=$(cat "$out/$i.rc")
    case $rc in 0) ;; 124 | 137) echo "call $i hung"; bad=1 ;; *) grep -qi "busy" "$out/$i.out" || { echo "call $i failed without the busy message (rc $rc): $(head -c 300 "$out/$i.out")"; bad=1; } ;; esac
  done
  rm -rf "$out"
  [ "$bad" = 0 ] || return 1
  # every slot is released once the jobs finish
  wait_for 30 timeout -k 5 30 "$DOCKER" diff e2e-busyc
  has "$(timeout -k 5 30 "$DOCKER" diff e2e-busyc)" "A /w"
  has "$(timeout -k 5 60 "$DOCKER" system df -v)" e2e-busyv  # grep -q would SIGPIPE docker under pipefail
}

t_update_pids_limit_minus_one_removes_the_limit() {
  sleeper e2e-upl --pids-limit 8
  eq "$(d exec e2e-upl cat /sys/fs/cgroup/pids.max)" 8
  d update --pids-limit 16 e2e-upl >/dev/null
  eq "$(d exec e2e-upl cat /sys/fs/cgroup/pids.max)" 16
  d update --pids-limit -1 e2e-upl >/dev/null
  eq "$(d exec e2e-upl cat /sys/fs/cgroup/pids.max)" max
  eq "$(insp e2e-upl '{{.HostConfig.PidsLimit}}')" -1
  d update --pids-limit 4 e2e-upl >/dev/null   # a limit can be set again after it was removed
  eq "$(d exec e2e-upl cat /sys/fs/cgroup/pids.max)" 4
}
t_update_memory_swap_minus_one_removes_the_swap_cap_and_keeps_the_memory_limit() {
  sleeper e2e-ums --memory 64m --memory-swap 128m
  eq "$(d exec e2e-ums cat /sys/fs/cgroup/memory.swap.max)" 67108864
  d update --pids-limit 100 e2e-ums >/dev/null   # flags not given arrive as 0 and leave the limits alone
  eq "$(d exec e2e-ums cat /sys/fs/cgroup/memory.max)" 67108864
  eq "$(d exec e2e-ums cat /sys/fs/cgroup/memory.swap.max)" 67108864
  d update --memory-swap -1 e2e-ums >/dev/null
  eq "$(d exec e2e-ums cat /sys/fs/cgroup/memory.swap.max)" max
  eq "$(d exec e2e-ums cat /sys/fs/cgroup/memory.max)" 67108864
}

# Every option Noodle cannot follow is named, and nothing is created behind the refusal.
t_security_unsupported_run_options_are_refused_by_name() {
  local why before flag want; before=$(d ps -aq | wc -l | tr -d ' ')
  while IFS='|' read -r flag want; do
    why=$(d run --rm $flag "$IMG" true 2>&1) && { echo "accepted: $flag"; return 1; }
    has "$why" "$want" || { echo "for $flag"; return 1; }
  done <<'OPTIONS'
--ipc=host|--ipc=host is not supported
--uts=host|--uts=host is not supported
--cgroupns=host|--cgroupns=host is not supported
--runtime=kata|unknown or invalid runtime name: kata
--storage-opt size=1G|--storage-opt size is not supported
--volume-driver nfs|--volume-driver nfs is not supported
--device-read-bps /dev/vda:1mb|--device-read-bps is not supported
--security-opt systempaths=unconfined|systempaths=unconfined is not supported
--security-opt apparmor=mine|apparmor=mine is not supported
--oom-score-adj 2000|range for oom score adj is [-1000, 1000]
OPTIONS
  printf '{"defaultAction":"SCMP_ACT_ALLOW"}' >"$WORK/seccomp.json"
  why=$(d run --rm --security-opt "seccomp=$WORK/seccomp.json" "$IMG" true 2>&1 || true); has "$why" "custom --security-opt seccomp profile is not supported"
  eq "$(d ps -aq | wc -l | tr -d ' ')" "$before"
  # What every container gets anyway is no reason to refuse, and Docker drops these three with a warning on such a kernel.
  eq "$(d run --rm --ipc=private --cgroupns=private --userns=host --runtime=runc --security-opt label=disable "$IMG" echo fine)" fine
  why=$(d create --name e2e-warned --memory-swappiness 10 --oom-kill-disable --blkio-weight 300 --log-driver syslog "$IMG" true 2>&1)
  has "$why" "Memory swappiness discarded"; has "$why" "OomKillDisable discarded"; has "$why" "Weight discarded"; has "$why" "syslog log driver is not available"
}
t_security_group_add_and_oom_score_adj_apply_to_the_container_and_exec() {
  local out; out=$(d run --rm --user 1000 --group-add 4242 --group-add audio "$IMG" id -G); has " $out " " 4242 "; has " $out " " 18 "  # audio in Alpine
  out=$(d run --rm --group-add nobodys "$IMG" true 2>&1 || true); has "$out" "Unable to find group nobodys"
  d run -d --name e2e-groups --user 1000 --group-add 4242 --oom-score-adj -500 "$IMG" sleep 60 >/dev/null
  has " $(d exec e2e-groups id -G) " " 4242 "
  eq "$(d exec e2e-groups cat /proc/1/oom_score_adj)" -500
  eq "$(d exec e2e-groups cat /proc/self/oom_score_adj)" -500
}
t_security_pid_container_shares_processes() {
  local out
  out=$(d run --rm --pid container:e2e-none "$IMG" true 2>&1 || true); has "$out" "No such container"
  d run -d --name e2e-owner "$IMG" sleep 4321 >/dev/null
  d run -d --name e2e-guest --init --pid container:e2e-owner "$IMG" sh -c 'sleep 8765 & wait' >/dev/null
  has "$(d exec e2e-guest ps)" "sleep 4321"; has "$(d exec e2e-owner ps)" "sleep 8765"
  eq "$(d exec e2e-guest cat /proc/1/cmdline | tr '\0' ' ')" "sleep 4321 "
  # A later container is on its own again.
  eq "$(d run --rm "$IMG" sh -c 'echo $$')" 1
  # Stopping the joined container takes its own processes along and leaves the owner's.
  d stop -t 1 e2e-guest >/dev/null
  lacks "$(d exec e2e-owner ps)" "sleep 8765"; has "$(d exec e2e-owner ps)" "sleep 4321"
  # The kernel ends everything in the namespace with its process 1.
  d start e2e-guest >/dev/null; d stop -t 1 e2e-owner >/dev/null
  wait_for 10 sh -c "[ \"\$($DOCKER inspect -f '{{.State.Running}}' e2e-guest)\" = false ]"
  out=$(d start e2e-guest 2>&1 || true); has "$out" "not running"
  # Both come back after the owner crashes, whichever is tried first.
  d run -d --name e2e-crash --restart always "$IMG" sh -c 'sleep 2; exit 1' >/dev/null
  d run -d --name e2e-follow --restart always --pid container:e2e-crash "$IMG" sleep 600 >/dev/null
  wait_for 20 sh -c "[ \"\$($DOCKER inspect -f '{{.RestartCount}}' e2e-follow)\" -ge 2 ]"
  d rm -f e2e-follow e2e-crash >/dev/null
  out=$(d run --rm --privileged --pid container:e2e-owner "$IMG" true 2>&1 || true); has "$out" "different VMs"
}
