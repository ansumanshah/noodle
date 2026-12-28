# ADR 0050: Settings a company can force, and a record of opened databases

Status: accepted.

## Context

A company that lets people open production databases with Noodle asks two things: can we limit it, and can we see what was opened. Both have to hold for the app, the `noodle` command, the engine and the agents that use them.

## Decision

- **Managed preferences**, domain `dev.getnoodle.Noodle`, the way every device management product already delivers settings. Only a value macOS calls forced counts (`CFPreferencesAppValueIsForced`), so `defaults write` can neither set nor undo one.
- **Six settings:** cloud AI, allowed databases, databases for commands and agents, public links, ports on this Mac only, updates. Keys and effects are in `company-macs.mdx`.
- **Read at each use**, from one type in `NoodleCore` (`CompanySettings`), so a profile that arrives while Noodle runs counts from the next use.
- **Checked where the thing happens**, not in a screen: opening a database (`DataAddress.open(by:)`, the only public way to a reader), the request to Claude, the start of an agent's run, `startPublicLink`, `PortListener.publish`, the model server's network switch, the update check, install and a rollback someone asks for.
- **Servers an address does not name** get the same check and their own line: where SQL Server routes a login, and the members of a MongoDB cluster. MongoKitten follows members by itself, so with a list Noodle asks one allowed member directly. Without a list a MongoDB cluster is recorded by the name in its address.
- **A wrong value is the strict choice.** A typo in a profile must not open what it meant to close.
- **A record of every opening**, allowed or not: time, kind, host, database, and the app, a command or an agent. One JSON line in a file only its owner can read, with one older file of up to 1 MB beside it. On a managed Mac the line also goes to the system log, because the owner can edit the file.
- **Never a password, query, question or row** in the record. Neither is the login's name: for S3 and DynamoDB that is an access key's ID.

## Limits

- An open port, model server or link stays open until it stops.
- An agent with a terminal can run `noodle database` itself and is recorded as a command. `DisableDatabaseCommands` therefore turns off both.
- A copy of Noodle someone builds from source follows nothing it does not want to. A company blocks that by allowing our Team ID only.
- A failed write of the record does not stop the opening.

## Alternatives considered

1. **A file such as `/etc/noodle.json`.** Another thing for IT to deliver and protect, when every Mac already has a channel for this.
2. **Reading the setting once at start.** Cheaper by nothing that matters, and `noodled` can run for weeks.
3. **Sending the record to a server.** Noodle has none, and the system log already has collectors.
