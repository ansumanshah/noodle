# NoodleData

Ask your data: a question about a database becomes choices (one Claude request), code turns the choices into SQL, and a person changes a choice without asking Claude again.

- `DataPlan`: the choices, and their strict reading from the model's JSON. An unknown setting is refused.
- `DataSchema`: tables, columns, links. Its `description` supplies the preview and model prompt. `DataPrivacy` screens notes and labels. Correction messages use the same filtered choices.
- `DataQuery`, `DataSource`: choices to SQL.
- `DataEngine`: how PostgreSQL, MySQL and MariaDB, SQL Server, SQLite and ClickHouse each write names, text, days, weeks, medians and time zones. The only place that knows.
- `DataReader`: reads one database and never writes. `PostgresReader` and `MySQLReader` use a read-only transaction (`MySQLReader` also has the server refuse whatever is not a question, as such a transaction still writes files), `SQLiteReader` opens the file for reading only, `ClickHouseReader` sends `readonly=1`. Every statement has a time limit.
- `SQLServerReader`: SQL Server has no read-only transaction. `SQLServerGuard` lets through one SELECT and nothing else, whoever wrote it, and it runs in a transaction that is always rolled back. A new connection is used after any error.
- `TDSLine`: one connection to SQL Server, written from Microsoft's MS-TDS specification. `TDSTalk` signs in and asks, `TDSTokens` and `TDSType` read the answer as it arrives, `TDSLogin` and `TDSPacket` write the bytes. `DataZone+Windows` has the names Windows gives time zones, from Unicode's CLDR.
- `DocumentReader`: MongoDB, DynamoDB, Elasticsearch, Redis, S3 and RabbitMQ have no SQL. What a question uses is copied into SQLite in memory (`SQLiteMemory`) and asked there. A `DocumentStore` (`MongoStore`, `DynamoStore`, `ElasticStore`, `RedisStore`, `BucketStore`, `RabbitStore`) only lists, samples and hands over documents. `BSONReader` reads MongoDB's bytes.
- `RedisLine`: one connection to Redis with a fixed list of commands that read. `RedisFamilies` works out which keys are rows of one table.
- `AskData`: puts them together.
- `DataNearby`: the address of a database from its container's settings. `DatabaseAnswer`: answers `noodle database` (ADR 0049).

## Dependencies

`NoodleCore`, PostgresNIO, MySQLNIO, MongoClient (MongoKitten), SQLite, CryptoKit, NIOPosix and NIOSSL. Linked into `NoodleApp` and `noodle-database` only, never `noodled` or the CLI.

## Tests

`tests/NoodleDataTests`. `PretendSQLServer` answers like SQL Server in the same process, so its protocol tests need no server. `bench/ask-your-data` measures how often answers are right.
