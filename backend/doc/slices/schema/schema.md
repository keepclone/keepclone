# schema — the migration sequence

`backend/src/main/resources/db/migration/`, and nothing else. One SQL file
per version, applied in order, and it is the only thing that changes the
database.

## Why it is a slice at all

Every other slice owns its tables in the sense that names them and reaches
them ([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)),
but the *schema* is one artifact with one linear history — the same shape
the client's `AppDatabase` has. It cannot sit inside `account/` or `sync/`
without one of them owning the other's DDL, so it is its own slice with no
Kotlin in it and no dependencies.

## What a change here obliges

**A migration is immutable once merged.** Add `V<n>__<name>.sql`; never edit
one that has been applied, anywhere. Flyway records a checksum, and an
edited file fails the next startup against every existing database rather
than the one you are testing on.

**The exception is `V1__init.sql` under F101**, edited in place by the
maintainer's decision because nothing built on it had shipped. A database
created from a checkout before F101 fails its checksum, and a local stack
built from one needs its volume dropped (`docker compose down -v`).

**Hibernate is `validate` and may not alter anything.** If the entity and
the table disagree, the fix is a migration, not a mapping.

**The table belongs to a slice even though the DDL is here.** Adding a table
means deciding which slice reaches it — and that slice's repository is then
the only way in, including for tests.
