# ADR 0044: Options work or are refused by name

Status: accepted, 2026-12-26

## Context

An option that is accepted and dropped leaves a container less isolated, more exposed or slower than its Compose file says, and nobody is told. Run options and volume options were settled on 2026-12-25 (`RunOptionSupport.swift`, `LocalVolumeMount.swift`). Networks were not: every `driver_opts` entry was stored, shown in `docker network inspect` and never read. A project that asked for ports on `127.0.0.1` only got them on every address.

Compose throws away the warning a network create returns, so a warning reaches nobody there.

## Decision

An option is followed, or refused by name before anything is created. The refusal also says what to do next and what that changes: the reader has a Compose file that worked until today. A warning is only for container options that Docker itself drops on such a kernel, because Compose does print those.

| Option | What happens | Why |
|---|---|---|
| `com.docker.network.bridge.host_binding_ipv4` | works: the Mac address of ports that name none. `0.0.0.0` counts as not set | it limits who can connect |
| `com.docker.network.driver.mtu` | works, 68 to 65535, from 1280 with IPv6 | one attribute on the bridge and on both ends of each link |
| `enable_icc=false`, `enable_ip_masquerade=false`, `gateway_mode_*` other than `nat`, `inhibit_ipv4` | refused | each promises isolation Noodle does not set up; a network per group and `internal: true` do |
| `bridge.name`, `default_bridge` | accepted | the Linux bridge is out of sight on a Mac, so its name changes nothing |
| any other `com.docker.network.*` | refused | |
| any other key, and `ipam.options` | accepted | Docker does nothing with them either |
| `ipam.driver` other than `default`, `scope: swarm`, config-only and ingress networks | refused | no plugins, no Swarm |
| `link_local_ips`, `interface_name`, endpoint `sysctls` | refused, except the name the interface has anyway | |
| other endpoint `driver_opts` | with `com.docker.network.` refused, else shown | as for networks |
| `gw_priority` | works: networks after the first are joined by priority, and the first one that is not internal carries the default route. Refused when the container's own first network carries it with a lower priority, or a running container would have to move its route | the first network is `eth0` and holds the published ports; Compose picks it by `priority` |
| an unknown word in `docker run -v FROM:TO:WORDS` | refused | `:r0` for `:ro` gave a writable folder. Compose drops such a word itself before Noodle sees it |
| `annotations` | kept and shown by `docker inspect` | they are notes |
| `cpu_count`, `cpu_percent` | warning | for Windows containers |
| `docker update --memory-reservation` | works | the guest already took it |
| `docker update --blkio-weight`, `--cpu-rt-*` | warning, refused | the same as at create |

Bind options about nested mounts (`bind-recursive`) are accepted: a folder shared from the Mac arrives as one mount.

Networks saved by an earlier version keep working. Their `host_binding_ipv4` and `mtu` take effect; options that would be refused today stay as they were. If the Mac does not have the address, the container does not start and the error names the option.

`noodle import` brings a network's options and `internal` along, so ports do not open wider than they were. An option Noodle refuses fails the container that uses the network, by name. Mount words only Podman has are left out with a note.

NFS and SMB volumes and `/dev/net/tun` are not part of this: the kernel has no client for the first two, and the third needs a decision about devices.
