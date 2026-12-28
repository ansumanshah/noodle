# NoodleDatabase

`noodle-database`: answers one question about a database running in Noodle and exits. `noodle database` and the `database_*` MCP tools start it, so `noodle` and `noodled` stay free of the database clients (ADR 0049).

The packaged app has no such binary: `noodle-database` there is a link to the app, which holds the same code. This target is for a build without the app.

It reads a `DatabaseRequest` from standard input and writes a `DatabaseReply` to standard output. Passwords come in that way only and never go out.

## Dependencies

`NoodleCore`, `NoodleData`.

## Tests

`DatabaseAnswerTests` in `tests/NoodleDataTests`, `DatabaseCommandTests` in `tests/NoodleEngineTests`.
