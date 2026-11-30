# Noodle guest agent

PID 1 for Noodle's Linux VM, in Zig: a static aarch64-linux binary with no libc that runs containers itself. No containerd, no runc, no systemd, no shell.

## What it does

- Boots the VM (`boot.zig`): mounts, cgroup v2, the data disk, networking, then tells the host it is ready on vsock port 1031.
- Serves the host over vsock ([protocol.md](../../docs/architecture/protocol.md)): JSON control frames on port 1032, one stream per connection on port 1033 for attach, exec, logs, archives and layer unpacking.
- Runs containers (`container.zig`): namespaces, cgroups, seccomp (`bpf.zig`), capabilities, device rules (`devcg.zig`), rootfs from image layers (`layers.zig`, `tar.zig`, `tarfs.zig`), TTYs and exit reporting.
- Networking (`net.zig`, `netlink.zig`, `netns.zig`, `resolver.zig`, `dnsredir.zig`, `hostlo.zig`): bridges, veth pairs, nftables rules, port publishing, an embedded DNS resolver and the relay to Mac loopback services.
- One epoll loop in PID 1. Long work (unpacking, builds, streams) runs in forked children, so `ping` always answers.

`machine.zig` builds a second binary, `machine`, PID 1 for Linux machines (systemd guests hosted by [`noodle-machine`](../../Sources/noodle-machine/README.md)).

## Build and test

```sh
just guest                              # zig-out/bin/init and zig-out/bin/machine
cd guest/agent && ../../scripts/zig.sh build test
```

The Zig version is pinned in `mise.toml`; `scripts/zig.sh` resolves it. `scripts/mkinitramfs` packs `init` with tini (`docker-init`) into the initramfs.

## Numbers

- Binary: 361 KB for `init` (budget 500 KB), 57 KB for `machine`.
- Resident memory: 540 kB VmRSS after the bench's lifecycle, API and resources suites.

## Tests

72 Zig `test` blocks run with `zig build test` on the Mac (parsers, framing, tar bounds, DNS messages, netlink encoding). Behaviour inside a real VM is covered by `tests/e2e.sh`, including hostile-guest cases on the host side (`HostileGuestTests`).

## Boundary notes

`container.zig` (about 2,200 lines) and `stream.zig` (about 1,200) each hold several mechanisms and are due to be split into smaller files, with no wire change.
