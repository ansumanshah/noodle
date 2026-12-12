# 0032: SOCKS5 proxy for pulls, pushes, builds and downloads

Status: accepted

## Context
Corporate users behind a SOCKS5 proxy could not pull, build or download anything. `ALL_PROXY` was not read, and the macOS SOCKS setting was ignored.

## Decision
- **Sources, in order:** Noodle settings (`noodle proxy`, custom mode with a `socks5://` or `socks5h://` URL; off means direct), then `ALL_PROXY` / `all_proxy`, then the macOS SOCKS setting. The macOS setting is used only when no web or automatic proxy is enabled, since CFNetwork already handles those.
- **Resolver:** `NoodleCore/Proxy/ProxyResolver` is the one place that decides. Registry transport, update checks, model pages and every curl download use it. NoodleCLI does not link NoodleImages, so it lives in Core.
- **Auth (RFC 1929):** user and password from the URL, else a Keychain internet password for that host, port and user, looked up without UI. Descriptions and logs show `user:***`. Child curl processes get the proxy through the environment, never argv.
- **Exceptions:** the existing no-proxy logic (`ProxyExceptions`) applies to hosts, domains, `*`, IPv4 ranges and `<local>`. Exceptions from settings, `NO_PROXY` and macOS are merged.
- **Transports:** URLSession uses Network.framework `ProxyConfiguration`, which sends the host name to the proxy. curl gets `ALL_PROXY=socks5h://...`. `Socks5Client` is a small blocking client used by `noodle doctor` for its test connection.
- **Builds:** a host-only registry route makes the Mac pull base images through the proxy instead of the guest pulling them anonymously.
- **Containers:** no bridge yet. Injection refuses SOCKS5 with a message that says what to do. The bridge, and proxying `RUN`/`ADD` inside builds, are planned follow-ups.
- **Doctor:** `noodle doctor` prints the effective proxy and its source, and opens a connection through it to Docker Hub (`NOODLE_DOCTOR_PROXY_TARGET` overrides the target).

## Loopback
A session with any `connectionProxyDictionary`, even an empty one, makes CFNetwork connect to loopback hosts directly and ignore `proxyConfigurations`. The SOCKS route leaves the dictionary unset. The e2e checks prove it with a registry named `reg.localhost`, which the test proxy maps to the local registry.

## Consequences
No new dependencies, and the macOS settings are never changed. URLSession cannot do local DNS, so `socks5://` and `socks5h://` act the same there.
