# ADR 0011: Containers reach Mac loopback services through host.docker.internal

Status: accepted. Included in v26.11.1.

Extended by [ADR 0043](0043-models-without-a-key-per-project.md): containers of some Compose projects reach the models without a key.

## Context

`host.docker.internal` and `host-gateway` resolve to the Mac end of the VM NAT link. Before this change, a Mac service bound to 127.0.0.1 or ::1 was out of reach. Docker Desktop, OrbStack, Podman machine and Lima all reach Mac loopback through that name by default. A dev server or database bound to localhost is the common case, and Compose files written for Docker Desktop rely on it.

A container that can reach Mac loopback is a TCP client the Mac sees as 127.0.0.1. Services that use "bound to loopback" as their only access control become reachable: another engine's Docker TCP API (2375, 2376), browser debugging ports (9222), dev consoles that trust 127.0.0.1, databases with local trust auth, Ollama and Noodle's own model server. Containers could already reach every Mac service bound to 0.0.0.0.

## Decision

On by default, like Docker Desktop, with the host refusing Noodle's own loopback listeners.

**Path.**
- In the main VM, TCP from a container on a non-internal network, from `--network host` and from build `RUN` steps to the `host-gateway` address (except port 53) is redirected by an nftables `redirect` rule to an agent listener on port 61034.
- The agent reads `SO_ORIGINAL_DST`, drops the connection unless the original address is the gateway, and forks a child that dials the host on vsock port 1034. It sends an 8-byte header (version, family, port, original address), then relays bytes. The wire contract is in [protocol.md](../architecture/protocol.md), "Port 1034".
- `noodled` listens on vsock 1034 for the main VM only, from daemon start. For each connection it connects to 127.0.0.1:port, then [::1]:port, then the header address when that address belongs to a Mac `bridge100`-or-above interface, and pumps bytes with `FDChannel`. Connections reach the Mac from 127.0.0.1.

**Refusals and limits.**
- Noodle's own loopback listeners are refused: the model server (11345 and the port in `models/session.json`), the Finder server, public-link front ports and local-name ports. For those ports the host skips both loopback targets, so they keep the reach they had before the relay, the NAT address only. The model server's `--workloads <bridge IP>` opt-in keeps working that way.
- Noodle-owned ports are claimed in a per-user directory before their listeners listen, so every daemon's relay refuses them whichever `NOODLE_HOME` owns them, and the relay checks again after it connects.
- There is no extra deny list for third-party ports. 2375, 2376 and 9222 stay reachable, as on Docker Desktop.
- `"host_loopback": false` in `vm.json` turns the relay off from the next daemon start. `noodled` then registers no 1034 listener and never sends `host_loopback`, so the guest installs no redirect. A `vm.json` that does not decode makes `noodled` refuse to start, because it could hold the off switch.
- No relay on `--internal` networks, so agent sandboxes ([ADR 0010](0010-agent-sandbox.md)) stay closed. Only non-internal IPv4 bridges get the rule, and a guest input guard drops every connection to the agent port that no redirect rewrote, even from an internal network that shares the Mac's gateway address.
- No relay in the workload VM. A root process there can open vsock directly, so leaving the listener off is the boundary. Privileged containers keep NAT-only reach, a documented difference from Docker Desktop.
- UDP is not relayed. The `host-gateway` address and every hostname stay the same.
- Ports a container publishes only to Mac loopback (`-p 127.0.0.1:...` or `::1`) stay reachable from other containers through `host.docker.internal`, as in Docker Desktop. This includes ports published by privileged containers in the workload VM: that VM's isolation protects the Mac from privileged workloads, not ordinary containers from them.
- The host parses the header as data: an unknown version or family, or a zero port, closes the connection. At most 64 relayed connections are open at once on each side, and one more is closed without a byte. The guest accepts at most eight per event-loop turn.
- When the main VM stops, `noodled` closes both sides of every open relay, so a Mac service that ignores EOF cannot hold a slot. Relay children keep only their own socket. Guest TCP keepalive detects vanished container connections (15 seconds idle, 5-second interval, three probes).

## Consequences

- Compose files that use `host.docker.internal` for a Mac service on localhost work as on Docker Desktop, including services bound to `::1` only (Vite, Node 17 and later).
- Any ordinary container on a non-internal network can reach every Mac loopback TCP port except Noodle's own. Use `--internal` networks for untrusted workloads, or turn the relay off.
- Mac services bound to 0.0.0.0 now see container connections from 127.0.0.1 instead of the NAT address.
- A closed or refused Mac port shows in the container as a reset after connect, not "connection refused", because the agent accepts before the host connects.
- Idle cost is one vsock listener on the host and one socket plus nftables rules in the guest. There is no idle polling timer and no host process per connection. The connect runs on its own Dispatch queue, never a NIO event loop. In a memory check with the relay on, `noodled` used 2.3 MB idle with the VM never started and 4.5 MB with the VM awake or after it slept, against a 15 MB budget. A relay-off comparison and an idle-wakeup check are still to be run.
- `VMController.setGuestListener` keeps one handler per port, so the SSH agent (1030) and the relay (1034) listen side by side.
- A later change can rewrite a loopback proxy setting to `host.docker.internal`.
- Tests: unit tests for hostile headers, target order, owned-port deny, settings parsing and a socket-level round trip, a Zig test of the redirect batch, and e2e cases in `tests/e2e/host-access.sh`.

## Alternatives considered

1. **All Mac loopback TCP ports, no policy.** Matches Docker Desktop but exposes Noodle's own loopback listeners.
2. **An opt-in allow list per port or per container.** Lowest exposure, but it breaks Compose files that work on Docker Desktop and needs a new label or setting, which is an invented mechanism.
3. **On by default, with the host refusing Noodle's own loopback listeners.** Chosen.
