# Client Architecture

How the Flutter client is built. **The sync model is not described here** —
it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with the
reasoning in [`doc/adr/`](../../doc/adr/README.md). Read that first; this
covers only what is local to the client.

> See [`doc/history/architecture-v1.md`](../../doc/history/architecture-v1.md)
> for the original brief this was built from, and
> [`next-iteration.md`](next-iteration.md) for what is still open here.

## What this is

An offline-first notes app (a Google Keep-style clone), built as an
**architecture prototype**: the goal was a clean, extensible foundation for
multi-device sync and conflict resolution later, not a feature-complete
app yet. See [`doc/prototype.md`](../../doc/prototype.md) for the product
roadmap and what's still missing.

## Layers

```
lib/
  main.dart       entry point
  app.dart        composition root: wiring, the auth gate
  core/           shared plumbing: logging, http, theme, util, key_value
  database/       AppDatabase and the migration history
  notes/          data/ domain/ presentation/  (notes, labels, editor)
  auth/           data/ domain/ presentation/
  sync/           data/ domain/          (no UI: this one is infrastructure)
```

**Feature-first, matching the backend's package-by-feature layout.** Within a
module, dependencies point inward: `presentation -> domain -> data`, and
nothing in `data/` or `domain/` imports Flutter widgets.

**A table definition lives with the domain that owns it**, not in a schema
folder: `notes/data/notes_table.dart`, `sync/data/note_snapshots_table.dart`.
You navigate by feature, so the schema for a feature should be where you are
already looking — `Documents` sitting three folders from `Note` was a real
obstacle, not a hypothetical one.

`database/app_database.dart` is the exception and is a composition root, like
`main.dart`: it imports every table because the schema genuinely is one
artifact, with one `schemaVersion` and one ordered `MigrationStrategy`. Note
that Drift routes all runtime access through the generated `AppDatabase`
(`_db.notes`, `NotesCompanion`), so repositories import *it* rather than the
table files -- moving a table changes where you read the schema, not who
depends on it.

## Two domains, one document editor — locally only

Two things happen when you open a note, kept deliberately separate **in the
client**:

- **Note domain** — title, pinned, archived, labels, rank, timestamps.
  Simple state, lives in the `notes` table.
- **Document domain** — the rich content, owned by
  [AppFlowy Editor](https://github.com/AppFlowy-IO/appflowy-editor). We
  don't reimplement a document model; `documents.content_json` just
  stores whatever `Document.toJson()` produces.

They're joined by `noteId`, and locally a change to one never implies a
change to the other — pinning a note doesn't touch the document, and typing
doesn't touch the note row. That separation is what keeps the notes list off
the document blobs and gives `EditorSession` a single thing to own.

> **This split does not exist on the wire.** A note syncs as *one* snapshot
> carrying both halves ([ADR-0011](../../doc/adr/0011-one-snapshot-per-note.md)).
> The apparent inconsistency is deliberate: it is the right boundary for UI
> and state, and the wrong one for a blind server, which would need a
> discriminator column purely to serve a distinction it is not supposed to
> have. Read ADR-0011 before "fixing" it in either direction.

### Why AppFlowy, and when to revisit it

Decided in [ADR-0006](../../doc/adr/0006-appflowy-editor-stays.md). AppFlowy
Editor is heavier than Google Keep's actual formatting needs (Keep offers
roughly h1/h2, bold, italic, underline, and clear-formatting). It was kept
anyway: it is already integrated and working, it covers the formatting Keep
has plus room to grow, and — importantly — the sync layer no longer depends
on it. Since what crosses the network is a snapshot the server never parses,
swapping editors later is a client-local migration, not a protocol change.

The thing most likely to force a re-evaluation is the checklist experience
(drag-to-reorder items, checked items graying out and sinking to the bottom).
Note that this is *not* a second kind of note: in Keep, checkboxes are a view
toggle over the same content, and inline formatting survives toggling them.
AppFlowy already ships todo-list nodes and is used this way by AppFlowy's own
app, so this is expected to be app-layer work — but if it fights us,
`super_editor` (finer per-line control) and `flutter_quill` (a Delta model
close to Keep's line-based one) are the alternatives worth spiking.

## EditorSession: the editor's lifetime, in one object

`EditorSession.open(noteId)` loads a note and its document and builds one
`EditorState` that lives exactly as long as the editor screen is open.
Two things fall out of this almost for free:

- **Undo/redo is session-scoped.** AppFlowy's `UndoManager` belongs to the
  `EditorState`, so closing a note and reopening it starts a fresh, empty
  history — no manual bookkeeping required.
- **One funnel.** Every keystroke flows through
  `EditorSession._onTransaction` → `DocumentRepository.recordTransaction`,
  the single place that (a) overwrites the materialized document and
  (b) appends to the sync queue. A future remote-accepted change would go
  through the same funnel.

## Persistence (Drift / SQLite)

| Table | Purpose |
|---|---|
| `notes` | materialized Note-domain state |
| `documents` | materialized Document-domain state (one row per note) |
| `labels` | the account's labels, as entities rather than derived strings |
| `note_snapshots` | the outgoing sync queue: whole-note snapshots |
| `sync_metadata` | last known server version + ack, per entity |
| `key_value` | device id, and the persisted pull cursor |

One queue, not two: a note syncs as a single snapshot, so queueing it in
halves would only invite the halves to disagree. The materialized `notes`
and `documents` tables keep the domain split, because that split is real
locally — it just does not reach the wire.

`labels` exists because a label can outlive its notes: Keep lets you create
an empty one, rename it and delete it, none of which a list derived from
notes can express.

**The record abstraction stops at the wire.** These are real tables with real
columns, and feature work never sees a record — that view exists only in the
sync layer, where the server must not understand anything
([ADR-0018](../../doc/adr/0018-records-on-the-wire.md)). A note syncs as one
record; the whole label set syncs as another.

Notes reference labels **by id**, so renaming one is a single small write
rather than a rewrite of every note carrying it. An id always resolves —
through an alias for merged labels, to a marker for purged ones — so every
label comparison goes through `LabelRepository.resolve()`. Skipping it does
not crash; it silently mismatches, which is worse.

There is one schema version. Earlier upgrade steps described shapes no
installation ever shipped, so with no production data to preserve they were
folded into the initial schema — matching the backend, which carries a single
`V1__init.sql` for the same reason.

Queue rows are never deleted, only marked `synced`. It's a durable log, not
a transient outbox.

One deliberate performance detail: the queue coalesces rapid keystrokes on
the same note into a single row (debounced 5s, and flushed immediately when
a dirty note is closed), while the materialized rows still update on *every*
transaction. In testing, 44 keystrokes queued as exactly 1 sync row.
Coalescing is simply "keep the newest snapshot", since that's what gets
queued. The close-triggered flush is what makes a retained version
meaningful rather than arbitrary
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)).

## Sync

The protocol, the cursor rules and the conflict model are in the root
[`doc/architecture.md`](../../doc/architecture.md). What's client-specific:

```
SyncEngine.flush()
  -> SyncTransport.pull(cursor)    drain first, then
  -> SyncTransport.push(snapshots) ack carries the seq range it occupied
  -> advance and persist the cursor
```

**Pull before push is load-bearing, not tidiness.** A device that hasn't
caught up ships a stale body inside its next metadata write and reverts
someone else's typing.

`HttpSyncTransport` talks to the real backend; `MockSyncTransport` remains
for tests. Swapping the real one in required no change to `SyncEngine` or
the repositories, which is what the abstraction was for.

**Content leaves the device inside an envelope**
(`{"v":1,"enc":"none","data":…}`, see `SyncCodec`), which is what leaves
opt-in end-to-end encryption as a client-only change later
([ADR-0005](../../doc/adr/0005-opt-in-end-to-end-encryption.md)). One
unreadable payload is skipped with a warning rather than stalling the loop
or corrupting a note.

**Applying a pulled snapshot goes through `SyncRepository`, not the
repositories.** It writes the materialized rows directly and deliberately
does *not* re-enter `SnapshotQueue`: a device that queued everything it
received would push it straight back and never settle.

## Auth

The app opens on a sign-in gate when there's no stored session
(`presentation/auth/login_screen.dart`). It asks for a server address as well
as credentials — this is self-hosted software, so there's no host to assume.

A successful login stores a **never-expiring bearer token** in the platform
keychain via `flutter_secure_storage`, so you sign in once per device. That's
deliberately different from the device id in `key_value`, which identifies but
doesn't authorize, and lives in plain SQLite.

`App` builds the sync stack *after* login (it needs the server URL and token),
which is why `SyncEngine` is constructed there rather than in `main.dart`. If
the server ever rejects the token, the app drops back to the gate rather than
retrying forever.

## What's not here (yet)

Reminders, background colors/images, FTS search, real conflict resolution.
Trash/soft-delete, ordering, and attachments are now designed but unbuilt
(ADRs [0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md),
[0015](../../doc/adr/0015-ordering-via-rank-strings.md),
[0014](../../doc/adr/0014-attachments-as-content-addressed-blobs.md)); note
that `rank_between.dart` is in place ahead of the UI that will use it. See
[`doc/prototype.md`](../../doc/prototype.md) for the fuller picture.

## A few things that bit us building this

Worth knowing if you're setting this up fresh:

- **Flutter/AGP version matters.** `device_info_plus` (pulled in
  transitively by `appflowy_editor`) fails to build against Android
  Gradle Plugin < 8.3. We're on Flutter 3.32.0 with AGP 8.3.2 / Gradle
  8.4 for that reason.
- **`Document.blank(withInitialText: false)` has zero nodes.** A brand
  new note needs `withInitialText: true`, or there's nowhere for a
  cursor to land — the note looks fine but is silently untappable.
- **freezed/json_serializable output lives in `lib/_gen/`**, mirroring
  the source tree, via a `build_extensions` override — see `build.yaml`.

## Testing

`fvm flutter test` covers the database, repositories, `EditorSession`,
`SyncEngine`, `HttpSyncTransport`, `SyncCodec`, `AuthService`, and the
screens. `tool/golden_path_check.py` drives the real app on a connected
device/emulator via `adb` — create, edit, pin, label, force-restart, and
check the on-device SQLite file directly — as an end-to-end sanity check
beyond what widget tests can cover.

`test/integration/live_backend_sync_test.dart` runs the real sync stack
against a real backend (`cd ../backend && docker compose up -d`), driving
two simulated devices through push and cross-device pull. It's the only
test that catches the client and server disagreeing about the wire format,
since everything else stubs the network out. It skips itself when no
backend is reachable.
