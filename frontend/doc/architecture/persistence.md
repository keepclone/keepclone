# Persistence (Drift / SQLite)

| Table | Purpose |
|---|---|
| `notes` | Note-domain state, and the folded title the list orders by |
| `documents` | Document-domain state (one row per note), and the preview derived from it |
| `held_note_versions` | versions waiting for an editor to close |
| `labels` | the account's labels: one row per entry, four states |
| `note_labels` | which labels a note carries, one row per pair |
| `note_attachments` | which blobs a note holds, one row per reference, in the note's own order |
| `note_purge_requests` | notes the user asked to be rid of now, until the delete lands |
| `settings` | one row: where the labels and devices records live, and the account's two settings |
| `record_snapshots` | the outgoing sync queue, for records of every kind |
| `record_heads` | where each record currently is on the server, and its kind |
| `applied_record_formats` | what an applied version declared, where it declared anything |
| `scheduled_snapshots` | records whose next snapshot has not been taken yet |
| `pending_snapshot_purges` | server-side versions waiting to be purged |
| `quarantined_records` | versions this device pulled and could not apply |
| `blobs` | the attachments this device holds, and which of them the server has confirmed |
| `blob_contents` | the attachment bytes themselves, on a build with no filesystem to put them in |
| `key_value` | device id, the theme, whether the trash banner was read, and the persisted pull cursor |

The first eight are the **domain tables**: the account's own content, written
through the feature services and read by the UI. The nine below them
are sync's bookkeeping. The domain tables are what a snapshot is built *from*
([`sync-engine.md`](sync-engine.md)); the queue that carries one is
[`outbox.md`](outbox.md), and the label set has rules of its own
([`labels.md`](labels.md)).

**`note_attachments` carries a `position`, and `note_labels` deliberately
does not.** A note's labels are shown sorted by name, so the pairs are a set
and sorting them by id on the way out is what makes an unchanged note encode
byte for byte the same on every device. A note's attachments are a list in
the order the user put them in — it is what the grid draws — so the column
exists and the read is ordered by it. `position` is dense from zero:
removing an entry rewrites the survivors rather than leaving a gap, because
the next append takes the end of the list by counting.

**`documents.preview` is derived data, and it is local.** It holds what a
card draws for the note, written by the same call that writes `content_json`
— `DocumentRepository.store`, the only path content takes, whether the edit
was made here or arrived from another device. That is what keeps the two from
ever disagreeing: there is no write that can change one and not the other.
Nothing sends it: it is not on `NoteSnapshot`, not on the wire, and adding it
changed no payload format
([ADR-0026](../../../doc/adr/0026-payload-format-versioning.md)). It exists so
a card — on the notes list or in the trash ([`trash.md`](trash.md)) — can be
rendered out of one query row instead of parsing a document per card, which is
also what lets the list know how tall a card is before it builds it
([`editor.md`](editor.md)). A note nobody has opened has no row here at all,
and reads as the empty preview it renders.

**Its form is a `NotePreview`, encoded as JSON.** Lines, each with its
heading level, its indent and its runs of bold, italic and underline, plus
whether the note shows its checkboxes and how many items are ticked
(`notes/domain/note_preview.dart`). Ten lines are stored and each is cut to
what its own line budget can wrap, because a card can never show more — a
*storage* bound applied at the write, where it shrinks the column, the
query, the equality check and the shaping at once. The empty string is the
one value that is not this format and is still read: it is what the column
defaults to. Anything else that will not parse throws rather than draws a
wrong card, which is the standing answer here to a stored value this build
cannot read (`database/app_database.dart`).

**`notes.title_folded` is the same species, with a weaker guarantee.** It
holds the title as `core/util/name_order.dart` folds it — case and accents
stripped, so `Ärzte` files under `a` and not after `z` — and it exists
because the notes list orders in SQL, where a Dart comparator cannot reach.
SQLite's default `BINARY` collation compares UTF-8 bytes, `NOCASE` folds
`A–Z` only, and there is no ICU here, so the rule is stored on the row rather
than applied at read time; the label lists reach the same rule through
`compareNames` ([`labels.md`](labels.md)). Nothing sends it, for the reason
nothing sends the preview: it is not on `NoteSnapshot` and adding it bumped
no payload format
([ADR-0026](../../../doc/adr/0026-payload-format-versioning.md)).

Where it differs from `documents.preview` is the number of writers — three,
not one: `NoteRepository.insert`, `update` and `replace`. The column has no
default, which makes the fold a required argument of `NotesCompanion.insert`
and puts two of the three beyond forgetting; `update` writes an all-optional
companion and cannot be caught that way, so a test per write path stands in
for the compiler. **Changing the fold means backfilling the column.** Nothing
shows a stale one at runtime — the list is simply in the wrong order.

`note_purge_requests` is a domain table for the same reason
`held_note_versions` is: *which notes this domain has finished with* is a
notes rule, and sync only asks for the answer
([ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)). It is a
table rather than a column on `notes` because `NoteRepository.replace` writes
the whole row from an arriving snapshot, so a version a sibling pushed for a
requested note would silently clear the column and lose the request.

`held_note_versions` sits with the domain tables rather than with sync's,
and that placement is the decision: *when* a version waits is the note
domain's rule, not the wire's ([`editor.md`](editor.md)).
`quarantined_records` sits on the other side of that line for the mirror
reason: at the decode boundary a record has no known kind — it is inside the
payload that would not open — so there is no domain to hand it to
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md) §6).

**The two holds are not one hold**, however alike the tables look.
`held_note_versions` holds what must not be applied *yet* and keeps one row
per note; `quarantined_records` holds what **cannot** be applied and keeps
one row per version, because a merged kind's intermediate version can carry
entries its successor does not. An editor closing releases the first; a
repair — a keyring, an upgrade — releases the second. They share exactly one
thing, the outbox freeze, and sharing a release rule between them would be a
bug.

**`blobs` names bytes it does not hold.** An attachment is up to 10 MiB and
immutable, so it sits behind the `BlobBytes` port and this row is the index
over it — the address, the size, and when the server confirmed it. Two
orderings hold that pair together; they are on
[`attachments.md`](attachments.md), with the rest of the pipeline. A row a
record names stays; one goes when this device deletes the blob, or when the
transfer pass frees a confirmed one no record names any more.

`blob_contents` is where the bytes go when the port has nowhere else to put
them, which is the browser. It is a table of its own rather than a column on
`blobs` for the reason `blobs` has no such column at all: that row is read by
every transfer pass and by the free, and a 10 MiB column would join all of
those query plans. On a device it exists in the schema and stays empty.

`record_heads` is one row per record — the `seq` and change id of the newest
version this device knows the server holds, and the record's kind — written
from both directions, for every kind. It answers two questions. Per row, it
is what a queued row's `parentChangeId` is compared against
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)). Read as a
*set*, it is the records this device knows the account had, which is the only
thing a rejoining device can subtract a complete re-read of the log from to
find what was deleted while it was gone
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)) — and
that is what the `kind` column is for, since a deletion found that way has no
tombstone and therefore nothing else to say whom to ask about it.

It looks like `pending_snapshot_purges` and is not: that one has a row per
*superseded* version and only for the two kinds that keep no history, this
one has a row per record and nothing is ever owed on it. Folding them
together would still mean a filter in the purge query and a pruning rule to
stop note heads accumulating forever.

`applied_record_formats` is the other row-per-record table, and it is sparse
where `record_heads` is not: it exists only for records whose newest applied
version said something this build could not fully act on — a `min_write`
above what its decoders support, or fields the owning domain did not
understand ([ADR-0026](../../../doc/adr/0026-payload-format-versioning.md)). A
version that says neither deletes the row rather than writing an empty one,
so "there is a row" stays a fact. `min_write` is kept as the number the
writer declared rather than as a frozen flag, which is what lets an app
upgrade lift the freeze by comparison instead of by the record arriving
again.

`pending_snapshot_purges` is the memory that makes purge-on-push possible.
Labels and settings keep only their newest version, so the client needs the
predecessor's `seq` — knowledge only it has, arriving in a push ack or on a
pull. A row is removed once the purge it describes has succeeded, so a purge
attempted while offline is simply retried. It holds no content, which is what
separates it from `record_snapshots`: one is what this device owes the server,
the other is what it owes the server a *delete* of.

**The record abstraction stops at the wire.** These are real tables with real
columns, and feature work never sees a record — that view exists only in the
sync layer, where the server must not understand anything
([ADR-0018](../../../doc/adr/0018-records-on-the-wire.md)). A note syncs as one
record; the whole label set syncs as another.

There is one schema version. Earlier upgrade steps described shapes no
installation ever shipped, so with no production data to preserve they were
folded into the initial schema — matching the backend, which carries a single
`V1__init.sql` for the same reason. A table added since is simply part of
that initial schema, which is why an existing dev install has to be
reinstalled rather than migrated.

## The database does not resolve its own storage

`AppDatabase` takes its executor and has no default, because where the
database lives is a platform question and a browser's answer is not a file at
all ([ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md)). The
composition root answers it once, in `platform_storage.dart` beside
`main.dart`, which conditionally exports one of two halves:

```text
CD  what main.dart holds
main.dart
  |-- openDatabaseExecutor() --> platform_storage.dart --,
  |-- openBlobBytes(database) ---------------------------|
  '-- askToKeepStorage() --------------------------------'
                                                         |
  device ----------------------------------+  browser ---+------------------+
  | LazyDatabase over NativeDatabase,      |  | WasmDatabase.open, drift    |
  |   on a path_provider file              |  |   probing the browser       |
  | FileBlobBytes, a file per address      |  | DatabaseBlobBytes, a row    |
  | nothing to ask the platform for        |  | navigator.storage.persist() |
  +----------------------------------------+  +-----------------------------+
```

Native is the default half and web is taken on `dart.library.js_interop`, so
every VM test and every device build opens the same database in the same
place it always did. The `LazyDatabase` around it is drift's own shape for
`createInBackground` and buys no startup time: the bootstrap reads a row out
of the database and asks `path_provider` for the blob directory before
`runApp`, so both answers are in by the first frame either way.

**A browser can have nowhere to keep an account, and then the app does not
start.** `openDatabaseExecutor` throws `StorageUnavailable` when the database
will not open — a `sqlite3.wasm` the server did not hand over, a blocked
worker — and when what drift settled on is `inMemory`, which is what a
private window or a browser with site data switched off leaves. `main.dart`
renders one page saying so instead of the app
(`storage_unavailable.dart`). Running on that database is the option this
rules out: every edit would look saved and none would be.

**In a browser the whole database is in the origin**, through drift over
sqlite3 compiled to wasm: the origin private file system where the browser
allows it, IndexedDB where it does not, and memory where neither is there.
drift probes and picks; the app logs which it got and branches on nothing but
the last of them. **Which storage an origin gets is decided by whoever serves
the build, not by this code.** OPFS wants either a shared worker that may
spawn a dedicated one — Firefox alone, so far — or cross-origin isolation,
which is a pair of response headers. The image that serves the build sends
that pair — nginx, in `frontend/nginx.conf` — so a Chromium browser on a
deployed install lands on the origin private file system: measured on a
fresh profile against a stack of this branch, the database is `drift_db` in
OPFS and IndexedDB holds nothing but drift's own `drift_mock_db` probe
([ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md) r3,
[`doc/architecture/deployment.md`](../../../doc/architecture/deployment.md)).
A dev server sets no such headers, so `fvm flutter run -d chrome` is the
`sharedIndexedDb` case and not what a user gets. Attachment bytes are
`blob_contents` in that same database, so there is one thing for the browser
to evict and one thing a sign-out clears.

**On IndexedDB the database is in memory while it is open.** sqlite3's wasm
build needs a synchronous file system, and the one over IndexedDB gives it
by reading the whole file into the wasm heap and writing changes back — so
the tab holds the notes, the bookkeeping *and* every attachment byte in
`blob_contents` at once. What bounds that is the same rule that bounds the
cache: the web build keeps only what something drew
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
r13, [`attachments.md`](attachments.md)), so the working set is the pictures
on screen rather than the account's. Cross-origin isolation would move the
database to OPFS, where sqlite3 reads pages instead, which is one more thing
the serving side decides.

The app asks `navigator.storage.persist()` once — from a launch that already
has an account in it, never from the sign-in gate, because in some browsers
the ask is a permission prompt and one raised over an empty origin is a
question about nothing. It asks `persisted()` first and skips the rest where
the answer is already yes, and the answer is logged rather than surfaced: a
wiped origin is a new device, and enrols again.

## A drift stream re-runs on any write to the tables it reads

```yaml
trap:
  binds:
    - frontend/lib/database/**
    - frontend/lib/notes/data/**
```

It emits the result without comparing it to the last one. A query watching a
single row therefore fires for every change to every other row — so a
watcher whose emissions cost something (a rebuild, a notification) wants
`.distinct()` and a value-equal model to make it mean anything.

## Two one-to-many left joins in one query multiply each other

```yaml
trap:
  binds:
    - frontend/lib/notes/data/**
```

A left join to a table holding many rows per note gives one result row per
match, which is what `_groupRows` collapses. Adding a *second* such join does
not add rows — it multiplies them: a note with three labels and four
attachments comes back as twelve rows, each carrying one label and one
attachment. Collecting either side by appending then yields every label four
times and every picture three times.

The fix is to collect both by a key that is unique per note rather than by
position in the list — a set for the label ids, a map keyed on
`note_attachments.position` for the blobs. It is silent otherwise: the query
works, the counts are wrong, and the symptom is a card drawing the same
photograph once per label.

`documents` is not one of these. It is keyed by the note id, so it
contributes the same row to every result row and multiplies nothing.

## A drift `textEnum` column needs its enum imported by `app_database.dart`

```yaml
trap:
  binds:
    - frontend/lib/database/**
```

Not just by the table file. The generated code is a `part` of that library,
and a part sees only what its parent imports — so the analyzer stays happy
while the compiler fails with "'LabelState' isn't a type" from a file you
did not write.

## A drift transaction travels by `Zone`, in both directions

```yaml
trap:
  binds:
    - frontend/lib/core/transactor.dart
    - frontend/lib/sync/data/**
```

That is what lets `SnapshotQueue` write its dirty row into whatever
transaction the calling service opened, without being handed anything. It is
also why a debounce timer armed inside that call is a bug: the timer
inherits the transaction's zone, so its flush resolves to a transaction that
committed minutes earlier and drift throws "Cannot use the database after
the transaction completed". The queue captures the zone it was *built* in
and creates its timers there.

## A transaction around each helper is not a transaction around the operation

```yaml
trap:
  binds:
    - frontend/lib/core/transactor.dart
    - frontend/lib/notes/domain/**
```

`LabelService.purge` writes the `purged` marker and then strips the id from
every note carrying it. Each half opened one of its own — enough for either
alone, and it reads as covered — so the operation had no boundary at all: a
process ending between them left the label reading as gone while every note
still carried an id that resolved only to a marker, and nothing came back to
strip it. Transactions nest, so the fix is one `Transactor.run` around the
caller. The boundary belongs where the invariant is, and an invariant
spanning two writes is never inside either one.

## A statement `flutter test` binds can be too big for the SQLite a phone ships

```yaml
trap:
  binds:
    - frontend/lib/*/data/**
```

`isIn` binds one variable per value, and SQLite refuses a statement with more
variables than its build allows. The app ships `sqlite3_flutter_libs`' own
SQLite, whose standard build allows 32766. `flutter test` does not use that
library: `NativeDatabase` loads the machine's system SQLite, and Ubuntu builds
that one with a far higher limit. So a query over tens of thousands of values
passes every test and fails on the first phone with that many.

It is not hypothetical here. The transfer pass's free asks which of every
confirmed blob on the device a note still names
(`NoteRepository.namedAmong`), so an account with more pictures than the
limit would free nothing, every pass. That query asks in chunks of 10,000,
and a list that can grow with the account has to be split the same way.
`unnamed_blob_free_test.dart` runs over a database whose interceptor refuses
any statement above 32766 variables, which is the only way a test here can
see the phone's limit.

## The two files the web database opens through are pinned by hand

```yaml
trap:
  binds:
    - frontend/web/**
    - frontend/lib/platform_storage_web.dart
    - frontend/pubspec.yaml
    - frontend/pubspec.lock
```

`web/sqlite3.wasm` and `web/drift_worker.js` are committed release
artefacts, not build output: `drift_dev` ships no command that produces the
worker, and compiling one here would add a second compile target to the
toolchain. They have to match the versions in `pubspec.lock`, so **upgrading
drift or sqlite3 owes the matching file a refresh** from its release:

```text
https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-<v>/sqlite3.wasm
https://github.com/simolus3/drift/releases/download/drift-<v>/drift_worker.js
```

Nothing in the build notices a mismatch: `flutter test` opens a
`NativeDatabase` and `flutter build web` only copies the two files, so the
symptom is a browser that cannot open its database on a tree that compiled
and tested clean. What does notice is `web/artefacts.lock`, which records
the version each file came from and its sha256, and
`test/web_artefacts_test.dart`, which fails when `pubspec.lock` moves past
either version or when a file stops matching its digest. Refreshing a file
means editing that record in the same pass.
