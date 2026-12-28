# ADR 0049: Databases from a terminal or an agent

Status: accepted.

## Context

The app can open a database running in Noodle without anyone finding its address or password. An agent could not: it had to run a client inside the container, know its flags, and be trusted not to write.

## Decision

- **Commands.** `noodle database list|tables|query`, and `database_list`, `database_tables`, `database_query` over MCP.
- **Reads only**, through the same readers as the app (ADR 0047).
- **Only databases in Noodle's containers.** The login comes from the container's settings. A connection saved in the app stays in the Keychain and has no way in: there is no argument for an address.
- **MCP is opt-in**, with `noodle mcp --databases`. The rows an agent reads go to its model.
- **A second process.** `noodle` starts `noodle-database`, sends one request on standard input and reads one reply. Neither the command nor `noodled` links the database clients. Passwords go through standard input only, so `ps` never shows one.
- **No second copy.** The clients are 16 MB. In the packaged app `noodle-database` is a link to the app's own binary, which checks the name it was started with before it touches AppKit. A question takes 0.12 s either way (Postgres, debug build, 27 December 2026).

## Container identity

A discovered login belongs to a container ID. The helper receives that ID and the engine socket the CLI used. Each driver connection goes through an ephemeral loopback listener that requests a stream for that ID over the engine socket. The engine connects to the guest and checks the publication again before it accepts the upgrade. Stopping a container removes its listener before its network address is released. A replacement cannot inherit an existing TCP connection.

A missing identity, refused upgrade or older engine never triggers a retry against the published host port. A SQL Server redirect cannot move a container login elsewhere. This applies to databases discovered in Noodle. A server address entered or imported directly still identifies a server by address.

## What read-only means for each kind

- Postgres: a read-only transaction, and the statement has to work as a table in Noodle's own `select`.
- MySQL and MariaDB: a read-only transaction still allows `into outfile`, `set global` and `shutdown`. The server therefore first prepares the statement as a table inside another `select`, where none of those can stand. `show`, `describe` and `explain` skip this.
- ClickHouse sends `readonly=1` on every request. If a profile forbids that setting, the query fails. Separate HTTP requests may reach different servers.
- SQL Server: it has no read-only transaction, so `SQLServerGuard` lets one `select` through and nothing else, in a transaction that is always rolled back. A function or a linked server can still reach further, so a login that may only read is safest.
- The rest are copied into SQLite in memory by clients that can only read.

A superuser's login can still call functions with effects of their own, such as Postgres's `pg_terminate_backend` or `lo_export`. The official images make such a login. For an untrusted agent, keep the tools off.

## Alternatives considered

1. **Let agents use `container_exec` with `psql`.** It works only on containers the agent made, and it can write.
2. **Link the clients into `noodle`.** Every `noodle` command would carry 16 MB for one of them.
3. **Ship the helper as its own binary.** About 7 MB more to download, for code that is already in the app.
