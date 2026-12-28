# ADR 0047: Ask your data

Status: built (2026-12-26). The initial design below predates the Databases section. See ADR 0049 for the command line and agent tools.

## What a person sees

A Data page under Models. They connect a Postgres that runs in Noodle with one click, paste the address of any other, or try sample data. They see up to three charts of their own tables at once, made without Claude. Then they ask in plain words. The answer forms in the order it is known: first a sentence that says what is counted, then the picture that fits its shape, with the finding as a headline. Every coloured word in the sentence can be changed, and the database answers again. Claude is not asked again.

The picture is generated from the shape of the answer by code: a line for time, a ranking for groups, steps with losses for a funnel, a number with its line for a single value. The headline is also written by code from the rows, because the rows never go to Claude.

## Decisions

- **The model chooses, code writes the SQL.** Claude answers with a small JSON form (`NoodleData/DataPlan`). Code checks every table, column and value against the database and builds the statement. A setting it does not know is refused with a sentence, and Claude gets one second try with that sentence. This is what makes the choices visible and clickable, and no text from the model reaches Postgres as SQL.
- **Claude sees the question and a description of the tables.** Table and column names, notes on columns, row counts, and common values of short text columns. A value is read only from tables of 50 rows or more, when at least 5 rows share it and the column has 15 or fewer, and never from a column whose name suggests personal data. The original design included every Postgres enum label. The privacy amendment below now applies to all readers. Rows and results never leave the Mac. The page says this before connecting, and Database shows the exact text.
- **Claude Sonnet 5.6, with the Anthropic key Tasks already keeps in the Keychain.** It is the model the questions were measured with. No model that fits a 16 GB Mac reached 25 of 30. A claude.ai login is not offered, as in Tasks.
- **Reading only, enforced by Postgres.** Every statement runs alone in a `READ ONLY` transaction with a time limit, over the protocol that accepts one statement. Stop also cancels it on the server, through a second connection. A login that could write still works, and the page shows how to make one that cannot.
- **Encrypted unless local.** A remote server's certificate is verified. `sslrootcert` accepts the provider's own certificate. `sslmode=require` skips the check, because many providers hand out addresses with it. `sslmode=disable` is refused for a remote server.
- **A repeated question skips Claude.** The choices for a question are kept in memory and used again the same day, for the same database description. The database still answers, so the numbers are fresh. Measured: 2.8 to 5.4 s the first time, 0.01 to 0.58 s after. Nothing is written to disk.
- **The key is asked for with the first question, not before.** Connecting and the first charts do not need it.
- **One click for a database in Noodle.** The page lists running containers that publish the port of a database Noodle can ask (5432, 3306 or 8123) and reads the login from the container's own settings. One whose settings do not say how to sign in is not listed.
- **Sample data is a real Postgres container**, `noodle-sample-data`, filled with 2,000 made-up people and read with a login that can only read. Its dates end today. It is an ordinary container and is deleted like one.
- **An answer has at most 5,000 rows,** and the page says when some were left out.
- **postgres-nio is the client.** MIT, and built on the SwiftNIO Noodle already uses. libpq would have to be built and shipped. The app links it; `noodled` does not.

## Learned from others

BerryDB (Apache-2.0) uses the same client. Reading it led to the server-side cancel, the provider certificate and the test for a function that writes. No code was copied. TablePro is AGPL and was not used as a source.

## Left out

Editing tables, saved questions, a local model, and tools for agents. A full database client is not the goal: free native ones exist, and they serve people who write SQL.

## Other databases

The hard part is not connecting. Each engine has its own rules for dates, weeks, medians and text, and a wrong rule gives a wrong number that looks right. An engine is added when it gives the same numbers as Postgres for the same choices.

MySQL 8, MariaDB, SQLite and ClickHouse do. The check is `DataEnginesTests`: the made-up practice data is copied into each one (`bench/ask-your-data/copy-to.sh`), every saved set of choices and 16 more are run on both sides in three time zones, and the rows must match. `odd-cases.sh` adds a small database of values that trip engines up: prices, plain days, long ids, words that differ only in case, times exactly on an edge, dates before 1970.

- **One form, one writer.** `DataQuery` writes the question and asks `DataEngine` for the few words that differ. A full join became a union that is grouped again, because MySQL has none, and Postgres uses the same.
- **Time zones are written into the question** for MySQL and SQLite, which may not know them. The hour that happens twice in autumn counts as one hour there, and clock changes before 1970 are not known, so older times can be an hour off.
- **Words are compared exactly,** also in MySQL, which by itself puts "Pro" and "pro" in one group.
- **MySQL's `tinyint(1)` is yes or no only when it holds nothing but 0 and 1.** Star ratings use the same type.
- **ClickHouse looks things up with joins.** A look-up per row was refused in some places and gave a wrong number in one, without an error.
- **SQLite columns are typed by their values,** because SQLite has no type for a time. Text, seconds and milliseconds are told apart, row by row where a column holds more than one. The file is opened for each question and let go. Core Data files count from 2001 and their times are left as numbers.
- **A period also limits the stored column,** a day wider on both sides, so MySQL, SQLite and ClickHouse can use an index.
- **mysql-nio is the client** (MIT, by the makers of postgres-nio). SQLite is the one in macOS. ClickHouse is asked over HTTP with URLSession.

### Databases of documents

MongoDB groups in a language of its own, Elasticsearch cannot join and DynamoDB can do neither. Writing the question three more times would have meant three more sets of rules for weeks, medians and time zones, each a chance for a wrong number. So **what a question needs is copied into SQLite in memory and asked there**, with the words that already match Postgres. All three, and OpenSearch, give its numbers for every practice question in three zones and for the odd values in four.

- **SQLite says what a question uses.** The question is prepared against empty tables, SQLite reports each column it reads (`sqlite3_set_authorizer`), and only those fields are fetched. A collection of 20,000 documents or fewer is copied whole.
- **A copy lives five minutes** and is let go after five idle ones. It is filled under another name first, so half a copy is never counted.
- **The limit is a million documents or 20 seconds.** Past that the page says so. Sending a period to the server would raise it, and is not done.
- **Fields come from a sample,** up to 20,000 documents or 64 MB. The 150 most common are kept, lists are left out, and `_id` is called `id`. Names that look like data are dropped, because names go to Claude.
- **What does not fit the sample is counted, not guessed at.** SQLite reads `"12,50"` as 12 and `"$8"` as 0. Such values are left out and the answer says how many. A time in another form that is clear, such as milliseconds among dates, is converted.
- **An `id` is a key only while no two documents share it.** Multi-tenant apps and tables with a sort key repeat it, and a join would count money twice. A link whose values are not found on the other side is dropped too.
- **Tables of one answer are copied within 30 seconds of each other,** and an answer from a copy older than a minute says when it was made.
- **MongoKitten connects** (MIT): login, TLS and the servers of a cluster. It cannot read MongoDB's decimals, which hold prices, so the documents are read by `BSONReader`.
- **DynamoDB is asked with URLSession and a signature of our own,** checked against what AWS's Python library makes. Soto would have added a dozen packages for three requests. The address takes a region or this Mac, no other host, so a signed request cannot be sent elsewhere.
- **A table with a fixed capacity is read slowly:** half of what AWS saves up over five minutes, then half of what comes in. At its limit it is left alone.
- **Stop does not wait for MongoKitten.** It forgets who waits when a connection closes or a task is cancelled, so requests end by themselves in a task of their own and whoever asked goes on at once.

Checked with MongoDB 8, DynamoDB Local, Elasticsearch 8.17 and OpenSearch 3. Not checked: a `mongodb+srv` address and DynamoDB at AWS, which need accounts.

The original document readers have since been joined by readers for Redis, S3 and RabbitMQ. See [the current database guide](../../website/content/docs/models/data.mdx).

## Privacy amendment for schema details

Enum labels stay available for local choices. The model receives them only when they pass the checks for common values. The same rule applies when correcting a rejected choice. Compound ClickHouse types can contain entire enum definitions, so their unsupported variants share only the outer type. Noodle also omits multiline notes and notes with likely email addresses, phone numbers or keys. The preview uses the same description as the model. These checks are heuristic.
