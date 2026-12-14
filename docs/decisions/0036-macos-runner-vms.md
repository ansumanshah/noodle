# ADR 0036: macOS jobs can run in a throwaway VM cloned from a base machine

Status: accepted. Implemented in 26.12.8 as experimental and off by default (`noodle runners macos-vm`, `noodle-runner-vm`).

## Context

[ADR 0019](0019-github-runners.md) runs macOS jobs on the host as the user. That is fast and not a sandbox: a workflow can read and change anything the user can, and tools it installs stay. Noodle can already install a macOS machine with Virtualization.framework, and APFS clones a disk in no time.

## Decision

Off by default. `noodle runners macos-vm <machine>` turns it on for this Mac; `--reset` turns it off. Host jobs are unchanged. Which repos get macOS jobs is still `add --macos`, with the same labels.

**One VM per job.** The helper spawns `noodle-runner-vm run`, which holds the base's lock while it clones `Disk.img` and `AuxiliaryStorage` into `Noodle Runner VMs/<runner name>` next to the base, boots the clone with a new machine identifier and MAC address, and deletes it when the job ends. Its output is the runner's log, so the existing job history (repo, job, URL, result, duration, log) is the record of what ran; the log's first line names the base and its macOS build. The idle timeout, job limit, crash guard and stop path of ADR 0019 apply as they are.

**Guest agent and registration.** The same JIT config as host jobs (single use, one job). The guest agent is `noodle-runner-vm agent`, started by a LaunchAgent at login. It connects to the host over virtio socket port 4747, reads one line (the config), runs `~/actions-runner/run.sh`, streams its output back and ends with its exit status. No SSH, no key, no address to discover, no shared folder while a job runs. A base started from the app has no listener, so the agent gives up after a minute.

**Base image, once.** Install macOS in the app, finish Setup Assistant, shut down. `noodle runners macos-vm prepare <machine>` boots it in a window with a read-only share holding the pinned runner (same version and SHA-256 as host jobs), `noodle-runner-vm` and `install.sh`. In the guest: install Xcode, run the script, turn on automatic login, shut down. The guest must run macOS 26 or later. A new runner pin means preparing again; the pinned runner otherwise updates itself inside each clone, which is thrown away. `--xcode N` adds the `xcode-N` label; the host's Xcode is not offered for VM jobs.

**Two macOS VMs and memory.** Apple allows two concurrent macOS guests. The runner cap for macOS is already 1, which leaves one for the app's machine; if something else holds both, Virtualization refuses the start, the job stays queued and the crash guard paces retries. No VM waits warm after a job. A VM starts only with the health gate open (disk, critical memory pressure) and only if the base asks for at most half of the Mac's memory. A base that is running or suspended is not cloned; jobs wait and `status` says why.

**Cleanup on crash.** The helper keeps the VM host's stdin open. If the helper dies, the host sees end of file, stops the VM and deletes the clone. If the host is killed, or the Mac restarts, the clone's lock is free and the next helper start removes it; the helper also removes a runner's clone when it reaps it. If the guest agent has not connected in 240 s the host gives up.

**Secrets.** The GitHub token stays in the helper, read through git's credential helper as before. The JIT config goes over a pipe and the socket and is only ever in memory and in the runner's environment, never in argv or a host file. GitHub's runner writes its single-use credentials, and a job may write its secrets, inside the guest; those blocks land in the clone's disk on the host, which is deleted after the job. FileVault is what protects them until then.

**Not protected.** The guest has NAT networking, so a job can reach the network and the host's listening services as any local VM can. A setting that cannot be read makes macOS jobs wait; they never fall back to the host.

## Consequences

- A job starts later than on the host: it waits for a macOS boot and login.
- Each job starts from the base, with no caches kept between jobs.
- The base and its clones must be on one APFS volume.
- A public repo is still refused without `--allow-public`, even with VMs on.

## Alternatives considered

1. **SSH into the guest.** Needs a key in the base, an address lookup and a listening server.
2. **A shared folder carrying the config.** Puts the config on the host disk.
3. **Hosting the VM in the app.** Ties runners to the app being open, and the helper is a CLI process.
4. **A long-lived VM rolled back between jobs.** Saves a boot, holds memory and a guest slot while idle.
