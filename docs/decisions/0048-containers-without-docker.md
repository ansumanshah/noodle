# ADR 0048: Test containers without the Docker CLI, from a terminal or an agent

Status: accepted.

## Context

Noodle left every container command to `docker`, and `noodle mcp` could only read. An agent that needs a throwaway Redis or Postgres had to have the Docker CLI, know its flags, poll for readiness and clean up. The owner wants agents to do this with Noodle alone.

## Decision

- **Commands.** `noodle container run|list|logs|exec|start|stop|rm` and `noodle image list|rm`. They cover one test container's life. Builds, Compose and everything else stay with `docker`.
- **One core.** `ContainerEngine` speaks the Docker Engine API over Noodle's socket, for the commands and the MCP tools alike. It never runs a `docker` binary and needs nothing new from the daemon.
- **Ready means reachable.** `run` waits for the health check, or for each published port to be listened on inside the container (`/containers/{id}/noodle/ports`), because Noodle's forwarder accepts connections on the Mac before the server does. A start that fails removes the container and shows its last log lines.
- **MCP is opt-in.** `container_list`, `container_run`, `container_exec`, `container_logs` and `container_remove` are served only by `noodle mcp --containers`, which `noodle mcp install --containers` writes. Running code and deleting data are a different grant from reading a web page.

## Limits of the MCP tools

- Ports are published on 127.0.0.1 only.
- There is no argument for host folder mounts, privileged mode, the host network or capabilities, and unknown arguments are refused.
- Every container they make carries the label `dev.getnoodle.mcp`. `container_exec` and `container_remove` refuse one without it. Only the create request can set it: the engine drops it from an image's own labels, so an image made from such a container does not pass it on.
- `container_logs` and `container_list` also see other containers, so their logs can reach the agent. The list never shows environment values.
- Output of `container_exec` and `container_logs` keeps the last 64 KB of each stream and says when it was cut.
- `container_exec` has a time limit (60 s unless asked, at most 600). The Docker API cannot kill an exec, so a command over the limit may keep running until the container is removed.
- A container can reach the network as any container can. These limits keep an agent off the Mac's files and other people's containers; they are not a sandbox for hostile code.

## Also true

- The commands bind ports to 127.0.0.1 too. Use `docker run` to publish on the network.
- `container rm` keeps anonymous volumes, as `docker rm` does. `container_remove` and a failed `run` delete them.
- Only TCP ports.

## Alternatives considered

1. **Run the bundled `docker` CLI.** Another process and another download to depend on, and its flags would have to be filtered to enforce the limits.
2. **Tools on by default.** Every agent already connected to `noodle mcp` would gain the power to run code without its user asking.
