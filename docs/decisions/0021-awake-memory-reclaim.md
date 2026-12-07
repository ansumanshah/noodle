# ADR 0021: The balloon returns free guest memory while the VM is awake

Status: accepted

## Context

Another container engine documents that its balloon gives unused memory back while the VM runs. Noodle only did that when the VM slept, and its balloon inflated only when the guest held 32 MiB or more of file cache. Memory a process allocated and then freed stayed in the Virtualization helper until the VM slept. A container that allocated and freed 1 GiB left the helper at 1116 MB for a whole 90-second watch.

## Decision

- 20 seconds after the last API call or container start or exit, the host runs `balloon_hint` (sync, drop caches, compact). The agent then reports what the guest uses: MemTotal minus MemAvailable, minus the balloon's own pages. The host sets the balloon target to that figure plus a quarter plus 256 MiB, at least 512 MiB. When the agent reports no figure, the host logs it and leaves the balloon alone. This now happens whatever the cache size, and also with no containers running, before the 60-second idle sleep.
- Any API call that reaches the guest deflates the balloon first, so a container start has the guest's full memory. The device's `DEFLATE_ON_OOM` lets the guest take pages back from the balloon before its OOM killer runs.
- The timer is armed only by activity. With nothing changing, no timer runs and the guest is not asked. The 120-second second look still happens only when the reclaim found 32 MiB or more of cache.
- `balloon_hint` is sent without marking the VM active, so the reclaim does not move the idle-sleep clock. The VM still sleeps 60 seconds after the last real activity.
- The reply is applied only if no activity and no reboot happened while the host waited for it. Otherwise the answer is stale, the balloon stays as it is and the reclaim stays due.
- Protocol: `balloon_hint` gains an optional `used` field ([protocol.md](../architecture/protocol.md)).

**A busy guest keeps its memory.** Containers can work for minutes without one API call: a CI job, a build, a database. The first version treated that as quiet, dropped the file cache the work was reading and shrank the guest to its anonymous use plus headroom. A live GitHub Actions build then ran with a 3357 MiB balloon in a 4 GiB VM, 598 MiB available and 74 MiB of cache. A build that takes 8 seconds took between 61 and 335 seconds, once over 15 minutes. Now, while containers run, the host samples guest CPU over one second (`vm_usage`, `cpu_busy` and `cpu_total`, with no activity marked) before each reclaim. At 5% of all CPUs or more it postpones the reclaim by 30 seconds. While the balloon is inflated the same check runs 30 seconds after the reclaim and then every 60 seconds, and a busy guest deflates it. With the balloon down and no reclaim owed, no timer runs. In a measurement with a container that logs `nr_balloon_pages` itself, busy work starting 160 seconds after an inflate got the full guest back 65 seconds later, and the reclaim still ran 20 seconds after the work stopped.

## Consequences

- `tests/memory-reclaim.sh` shows a freed 1 GiB returning within 25 seconds (busy path) and 30 seconds (idle path).
- A job that starts without an API call while the balloon is inflated can still run up to about a minute short of memory. A guest-side PSI memory trigger, pushed to the host as an event, would cut that to seconds without polling.
- Memory freed inside a long-running process that makes no Docker API call is not seen until the next call, container start or exit. Catching it would need polling.
- On the development Mac (macOS 27.2, M4), ballooned pages leave the helper's footprint within one 5-second sample. An earlier measurement on an older macOS build showed them staying resident until host memory pressure, so other macOS versions may keep them resident.
- Tests: `tests/memory-reclaim.sh` (busy and idle paths, footprint every 5 seconds, a growth check through deflate-on-OOM), `ReclaimPolicyTests`, `ReclaimRaceTests`, the `meminfo.zig` tests, and a lifecycle benchmark.

## Alternatives considered

1. **Free page reporting or free page hinting.** The guest kernel has `CONFIG_PAGE_REPORTING=y`, but Virtualization.framework's traditional balloon offers neither feature. The device's feature bits are `MUST_TELL_HOST` and `DEFLATE_ON_OOM` only, and a kernel rebuild cannot add what the device does not offer.
2. **Balloon target from the guest's measured use on every quiet window, whatever the cache size.** Chosen.
3. **A guest push of MemAvailable when it changes.** Linux has no event for "memory was freed", so the agent would have to poll, which adds guest and host wakeups while nothing changes.
4. **`drop_caches` or compaction alone.** Already done by `balloon_hint`. It frees guest pages but returns nothing to macOS without the balloon.
