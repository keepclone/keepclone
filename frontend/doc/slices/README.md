# How the client is cut

Eight slices, each a directory here holding a `meta.yml` a program reads and
a page a person reads. The format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root; `cairn arch check` says whether this registry is
still true, and the pre-commit hook runs it.

How a slice is layered *inside* — presentation → service → data, the module
that wires it, the record handler where it touches the wire — is
[`../architecture/layers.md`](../architecture/layers.md). This page is the
cut.

| Slice | Owns | What it is |
|---|---|---|
| [`app`](app/app.md) | `lib/*.dart` | the entry point, the wiring, the sign-in gate and the bootstrap |
| [`core`](core/core.md) | `lib/core/` | shared plumbing: the module interface, http, crypto, theme, lifecycle, util |
| [`database`](database/database.md) | `lib/database/` | `AppDatabase`: one schema, one migration history |
| [`auth`](auth/auth.md) | `lib/auth/` | the session, the keyring, and this device's name |
| [`notes`](notes/notes.md) | `lib/notes/` | notes, documents, labels, the editor, the list and the trash |
| [`settings`](settings/settings.md) | `lib/settings/` | what the account has settled, and what stays on this device |
| [`sync`](sync/sync.md) | `lib/sync/` | the gateway, the engine, the outbox — and one banner |
| [`test-support`](test-support/test-support.md) | `test/support/` | the widget-test harness and the suite's two configs |

Feature-first, matching the backend's package-by-feature layout. Every slice
with source under `lib/` also owns its generated files: `lib/_gen/` mirrors
the source tree, so `_gen/notes/**` is the notes slice's. Those paths are
not tracked — the tree is ignored and rebuilt — and the claim is there so
that a generated file which ever *is* committed lands in a slice rather than
nowhere.

## The edges

The graph is nearly complete — every feature slice reaches every other — so
the interesting part is not *which* edges exist but what each goes through.
Sorted by import target, they collapse into five shapes:

```yaml
"<slice>/domain/**":            services, models, record handlers. Three
                                quarters of every cross-slice import in the
                                client, and most of them sync's (ADR-0023)
"<slice>/<slice>_module.dart":  the module is the published API (ADR-0022)
"<slice>/presentation/**":      a widget composed into another slice's
                                screen — the drawer opens the account and
                                settings screens, the list shows sync's
                                banners. There is no router (ADR-0009), so a
                                screen is something another slice pushes
"database/app_database.dart":   every repository's only door to the schema
"**/data/*_table.dart":         imported by app_database.dart and by nothing
                                else — the schema is one artifact
```

```text
app      ──▶ auth core database notes settings sync   composition root
database ──▶ auth core notes settings sync            the schema, one artifact
notes    ──▶ auth core database settings sync
auth     ──▶ core database settings sync
settings ──▶ core database notes sync
sync     ──▶ auth core database
core     ──▶ database                                 the one inversion
```

**`app` and `database` are composition roots**, and their wider reach is the
rule rather than drift: the bootstrap builds stores before the modules that
would own them exist, and the schema imports every table because it is one
artifact with one migration history.

**`core → database` is the one inversion**, and it is deliberate:
`DatabaseTransactor` is the single implementation of the `Transactor` a
service takes, so business logic cannot reach `AppDatabase` and a test can
prove a rollback without owning a database.

## The one exception

It reaches into another slice's `data/`, and it says what would end it:

| Where | What | Why it is tolerated |
|---|---|---|
| `sync/sync_module.dart` | `auth/data/session_store.dart` | `Session` is a value declared beside the store that persists it; moving it to `auth/domain/` ends this |

That is the whole list, and it is a number that only shrinks — the only
baseline there is. `cairn arch check` reads the imports under `lib/`
against `may_depend_on` and refuses a commit that adds a crossing neither a
`via` nor an entry above permits; it was turned on over a client that had
two, so no other baseline was needed and none is wanted. Repairing this one
is separate work with a design decision of its own: moving `Session` into
`auth/domain/`.

**The second one is gone**, and how it went is what the next repair looks
like. `notes/presentation/trash/trash_cubit.dart` reached
`settings/data/device_preferences.dart` because a device preference had no
service over it on purpose — every write through `SettingsService` marks the
account's settings record dirty, and a device preference must not. The
repair was to publish one that cannot: `DevicePreferencesService` in
`settings/domain/` is a **second** service over the key-value rows, holds no
`RecordGateway`, and is now the door the trash and the notes list both go
through ([`settings/settings.md`](settings/settings.md)).

## What this registry does not govern

`may_depend_on` covers `frontend/lib`. `frontend/test` is owned — every test
file belongs to a slice, so "which slice is this?" is answerable for a test
too — but a test constructs the collaborators of the thing it exercises, and
that is not an architectural claim. Eight of them reach another slice's
`data/` to arrange or assert state; the reasoning for the exemption is in
the schema.
