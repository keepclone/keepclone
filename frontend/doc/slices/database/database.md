# database — the schema, as one artifact

`AppDatabase`, its `schemaVersion` and its ordered `MigrationStrategy`. One
file, and the generated part beside it in `lib/_gen/database/`.

## Why it imports every table and nothing depends on it

**A table definition lives with the domain that owns it** —
`notes/data/notes_table.dart`, `sync/data/record_snapshots_table.dart` —
because you navigate by feature and the schema for a feature should be where
you already are. `Documents` sitting three folders from `Note` was a real
obstacle, not a hypothetical one.

The schema is genuinely one artifact all the same: one version number, one
ordered migration list. So this slice is a composition root like `app.dart`,
it imports every table file, and **nothing else imports a table file.** That
is the shape of the fifth port: `**/data/*_table.dart` has exactly one
caller.

Drift routes all runtime access through the generated `AppDatabase`
(`_db.notes`, `NotesCompanion`), so a repository imports *this* rather than
the table file. Moving a table changes where you read the schema, not who
depends on it.

## What a change here obliges

**Run the generator.** A table edit that is not followed by
`fvm dart run build_runner build --delete-conflicting-outputs` produces
analyzer errors that look like broken code and are stale codegen.

**A schema change is a migration**, with a bump to `schemaVersion` and a
step in the strategy — and it updates `frontend/tool/golden_path_check.py`
in the same pass. That check names the columns it reads, and nothing fails
when it goes stale.
