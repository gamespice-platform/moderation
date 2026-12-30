<p align="right"><a href="README.md">← Back to docs</a></p>

# Storage

## The store is what makes it a community's list rather than a machine's

`GSPunishmentStoreFile` is right for one server and wrong the moment there are two: a player muted on one server walks into the next one unmuted, which is "he just reconnects" one level up. Use `GSPunishmentStoreSql` or `GSPunishmentStoreRest`, or subclass `GSPunishmentStore`.

Three rules the shipped stores obey and a subclass must too:

- **A failed load keeps whatever is already in force.** Returning an empty list on an error readmits everybody who was ever removed, silently.
- **Writes are awaited before the in-memory set changes**, so a store that refuses does not leave a punishment that exists on one server and nowhere else. A failed revoke is rolled back for the same reason.
- **`is_writable() == false` is legitimate.** A server enforcing a centrally managed list says so rather than appearing to work and losing the record on the next refresh.

**One bad entry does not condemn the file.** Nine hundred good records and one typo should moderate with the nine hundred and say which one was dropped. Same as GameSpice Map's catalogue.

The file store copies a file it could not take in whole (unparseable, from a newer version, or with entries it skipped) to `<path>.unreadable-<unixtime>` before the next write replaces it, and refuses the write if the copy fails.

## SQL

The table is defined once, in `GSPunishmentSchema.table_spec()`, as plain data, the same everywhere, so a JSON file, a SQLite file, a Postgres cluster and a MySQL instance never disagree about what a punishment is. A schema written once per backend disagrees with itself within a month, and you find out when a ban reads back with no expiry.

**The SQL itself is GameSpice SQL's.** This addon once carried its own `GSSqlDriver*` classes and DDL per dialect; a `class_name` declared twice fails every script in a project that links both, and the DDL had MySQL bugs no suite here could see. Both are handled once, in GameSpice SQL's `GSSqlSchema`, for every addon that keeps a table. Do not add SQL dialect code here.

**The store reaches its driver duck-typed.** `GSPunishmentStoreSql.driver` is untyped and asked for `migrate`, `query`, `execute` and `upsert_sql`, so this addon depends only on GameSpice Core and parses in a project without GameSpice SQL. Only the suites link GameSpice SQL (the `/addons/gs_sql` line in `.gitignore`).

**The schema is versioned** through GameSpice SQL's migrator under the component `gs_moderation:<table>`. A database from a newer build is refused rather than read with columns that changed meaning underneath it.

What the dialects still differ in, and why the spec is shaped the way it is: `id`, `subject` and `scope` are `key` columns (VARCHAR on MySQL) because all three are indexed and MySQL cannot index TEXT; `revoked` is 0/1 everywhere and `from_row` reads back a bool, an int or a string because each backend returns a different one; and time is Unix seconds in a BIGINT, never a timestamp type, because a timestamp carries a zone or pretends not to and two servers reading this table are in different places. Placeholders are `?` in every dialect (GameSpice SQL's contract). A NULL column, as in a row written by hand, reads as the field's default.

**Statements are always parameterised.** A ban reason is typed by a moderator and quotes the offender's name half the time. The suite asserts that a reason containing a quote never appears in the statement text, and the live suite writes one with a quote and an emoji and reads it back.

## The REST store

`GSPunishmentStoreRest` is what a community with an existing ban system uses. It is tested against a real small HTTP server in `examples/punishment_api_server.gd` rather than a mock, because a mock returns whatever was assumed:

- **`GSHttp.get_json` returns the parsed body, not a wrapper around it.**
- **The `punishments` key must be present.** `document.get("punishments", [])` accepted any JSON object at all (a different shape, a paginated envelope, an error body that happened to be 200) as a successful read of nothing, which means nobody is banned. **The single worst failure this addon has, one default argument away.** The suite serves `{"data": []}` to prove it is refused.

## The layered store

`GSPunishmentStoreLayered` puts a shared list (`remote`, normally the REST store) over this server's own (`local`), for a server that must keep moderating while a website is down.

- **A write lands locally first and that result is the answer.** The remote is then offered the record; what it does not take is retried after the next good read, also after a restart.
- **A failed remote read keeps the remote's last list.** It never fails the load. That list and the owed writes are kept in `cache_path` (`moderation.shared.json` beside a file store), so a server restarted during an outage still enforces the site's bans.
- **The remote's copy of a record wins**, except over a lift made here that it has not heard about.
- **`site-` ids are the remote's own** (`remote_id_prefix`): lifting one here is refused.
- **`to_remote` / `to_local` translate the subject**, because two systems rarely spell a person alike and a mismatch enforces nothing without an error. `to_remote` returning `""` keeps a record local.

## Testing

`moderation_selftest` drives the SQL store against gs-sql's recording driver: which statements, which parameters, in which order, and the row mapping. `moderation_sql_live` runs the same store against real SQLite, Postgres and MySQL through gs-sql's reference gateway: `../gs-sql/tools/test_live.sh . res://examples/moderation_sql_live.tscn`, with `GS_SQL_PG_DSN` and `GS_SQL_MYSQL_DSN` set. Both matter: the recording driver cannot see a dialect bug.
