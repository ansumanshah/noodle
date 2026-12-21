# ADR 0031: Password-protected public links

Status: accepted, implemented.

## Context

`noodle link` publishes a container port through a cloudflared quick tunnel. Anyone who learns the URL can connect, and the only protection is that the URL is hard to guess. Sharing a dev server with one person should not mean sharing it with everyone who sees the URL in a chat.

## Decision

Opt-in per link: `noodle link CONTAINER --password`.

1. **The CLI picks the password.** `--password` generates 25 random characters (about 125 bits) and prints them once. `--password-stdin` reads one line from stdin (8 to 256 characters). A password never travels in argv or the environment. It goes to noodled in the request body on the local unix socket.
2. **noodled keeps only a salted slow hash.** PBKDF2-HMAC-SHA256, 16-byte random salt, 210,000 rounds, via CommonCrypto. The hash and a random 32-byte session key live in memory for the life of the link. Links are never restored after a restart, so nothing is written to `~/.noodle`; `public-links.json` records only `protected: true`.
3. **A small authenticating proxy runs inside noodled.** It listens on `127.0.0.1` (port claimed in `NoodleOwnedPorts`) and cloudflared targets it instead of the relay. It uses Network.framework on one dispatch queue, so there are no threads per link, and it exists only while a protected link does. The PBKDF2 check runs on a global queue, never on the proxy queue.
4. **A login page, not Basic auth.** A request without a valid session gets a 401 with a small HTML form. A correct password gets a 303 back to the page asked for and a cookie `noodle_link_session=<expiry>.<HMAC-SHA256>`, `HttpOnly; Secure; SameSite=Lax; Path=/; Max-Age=86400`, signed with the link's key. The cookie is stripped before the request reaches the container. Hash comparison and signature checks are constant-time.
5. **Rate limiting.** Per client IP (`CF-Connecting-IP`; cloudflared is the only client) the first 5 wrong passwords are free, then the IP is locked for 30 s, doubling per further failure up to 15 min (429 with `Retry-After`). A second, global counter with a higher threshold slows a distributed guesser. The limiter trusts `CF-Connecting-IP` because only cloudflared should reach the loopback proxy; a local process could spoof it, and the global limiter caps that case.
6. **Streaming and WebSockets.** After the request head is checked the proxy forwards bytes untouched in both directions, so bodies, server-sent events and upgraded WebSocket connections pass. Every request is checked because cloudflared reuses origin connections across visitors: the proxy forces `Connection: close` on the request and on the response head (except `101`), so one connection carries one request.
7. **Teardown.** Stopping a link, a container stop or a daemon exit stops the proxy and drops the hash and key. `noodle link list` marks protected links.

## Update: --auth, Basic auth and live changes (26.12.10)

- `--auth PASSCODE` or `--auth USER:PASS` sets the password on create; `--auth -` reads it from stdin. A value given in argv is visible in the process list while the CLI runs, so `--password-stdin` and `--auth -` stay the private forms. With a user name the login form asks for it too.
- HTTP Basic credentials (`curl -u`) are accepted when there is no valid session, checked with the same limiter and constant-time comparison, and stripped before forwarding. The last verified header is remembered as an HMAC so a script pays PBKDF2 once.
- Every link now has the proxy, with no check when no password is set, in which case it relays bytes untouched. `noodle link auth ID (--auth VALUE | --password | --password-stdin | --off)` and `POST /noodle/links/auth` swap the check on a live link: same tunnel and URL, a new session key so earlier sign-ins end, and open connections closed so pooled ones are checked again. Settings > Network has the same control per link.
- Stopping a link quiesces the proxy (refuses connections, keeps the port bound) and releases its port only after the helper is confirmed dead, as the relay already does. Before this, a protected link released the proxy port at once.

## Consequences

- A local process can send a fake `CF-Connecting-IP` to the loopback port. It can already reach the relay's port, so this adds no exposure.
- Sessions cannot be revoked one by one; stop the link to invalidate all of them.
- The proxy parses only the request head. Pipelined requests after an upgrade that the container refuses are not re-checked; an unauthenticated client never reaches that state.
- Cloudflare still sees traffic, including the password typed into the form, as stated in the existing consent text.
