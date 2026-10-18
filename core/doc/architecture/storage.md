# Storage on two targets

`keepclone-storage` is one `Storage` over SQLite: `open`, `migrate`,
`schema_version`, `get`/`set` on the `meta` table, `transaction`,
`close`, `vfs_name`, and natively `remove`.
The same type on a phone and in a browser worker; what differs is where
the file lives, and that is settled before `open` is called.

```text
CD  one crate, two backends                    (cfg on target_family = wasm)

               Storage ── rusqlite::Connection ── SQL, transactions,
                 │                                 PRAGMA user_version
      ┌──────────┴──────────┐
  native.rs               web.rs
  rusqlite "bundled"      rusqlite over sqlite-wasm-rs 0.5
  SQLite compiled in      SQLite compiled for a target without libc
  the platform's VFS      sqlite-wasm-vfs 0.2 sahpool: the file in the
  ("unix" / "win32")      origin private file system, "opfs-sahpool"
```

## `rusqlite` on both targets

The plan expected two backends — `rusqlite` natively, raw
`sqlite-wasm-rs` on wasm — and the storage spike found one. `rusqlite`
0.40's own default feature `ffi-sqlite-wasm-rs` swaps `libsqlite3-sys`
for `sqlite-wasm-rs` on `wasm32-unknown-unknown`, so the SQL, the
`Connection` and the migration code are one path and only two things are
target-gated: which crate compiles the C (`bundled` natively), and the
VFS. Raw `sqlite-wasm-rs` is `unsafe` FFI, which the workspace forbids;
going through `rusqlite` is what keeps `#![forbid(unsafe_code)]` true in
this crate on both targets.

## A freed page is given back zeroed, and the log is emptied after it

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/lib.rs
    - core/crates/keepclone-sync/src/pass.rs
```

`Storage::open` sets `PRAGMA secure_delete = ON`, on both targets. A record
that cuts its history shrinks, and SQLite frees the pages the old bytes sat
in without overwriting them by default, so the name a user deleted for good
would stay readable in the file itself
([`doc/architecture/history.md`](../../../doc/architecture/history.md)). The
pragma is a property of the **connection**, not of the file: no migration
can set it, every `open` must, and a shell that opens the database any
other way loses it. It is proven on the `meta` table, where a value can be
written, overwritten and looked for in the file's bytes — the record
documents are Loro's encoding and are shown clean by decoding them, not by
searching the file.

**The pragma is not enough on its own, because the log keeps the page it
zeroed.** `secure_delete` zeroes the freed page in the database image;
the write-ahead log still carries what that page held before, and a
killed process checkpoints nothing. Probed on the same `meta` row: after
a large value is overwritten, the old string is **absent from the
`.sqlite` and present in the `-wal`** — so on its own the promise above
would be true of one file out of two, which is the one a thief is less
likely to read.

Emptying the log is what takes the old image with it, and
[the sync pass](#what-a-keystroke-waits-for) does that at the end of
every pass. **The window is therefore one pass**: a name deleted for
good is out of both files at the next pass — five seconds, or the next
start if the process ends first — rather than the moment the row is
written. The three paths that delete for good (a history cut, a note
deleted forever, a label name removed) are not given a checkpoint of
their own: they are all followed by the pass that sends them, so the
image is gone by the time the delete has reached the server, and a
second mechanism would buy one pass interval on a file only that
device's owner can read.
`a_value_overwritten_is_in_neither_file_once_the_log_is_checkpointed`
is what holds this true. A name removed by a cut is the one
exception: the device keeps its document from before the cut until the
server stores the cut, so when the cut's push fails the name stays in
the database until a later pass stores it, as it stays on the server
([`history.md`](../../../doc/architecture/history.md), "A removed name
leaves the account").

## Removing a database removes the files beside it, the log first

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/native.rs
```

A database here is up to four files: `<name>`, the write-ahead log
`<name>-wal` and its index `<name>-shm`, and a `<name>-journal` where
SQLite last ran in rollback mode. `Storage::remove` takes all four and
opens none of them, so a file SQLite cannot read goes as surely as one
it can; a file that is not there is not an error. It is native only,
and its one caller is the core's start over
([`account.md`](account.md#a-start-over-replaces-the-database-and-keeps-every-entry)),
which makes sure no connection holds the file.

**The side files go first and the database last.** SQLite pairs a
database with its log and journal by name alone, so a log left beside
no database can be read into the next database opened at that path,
its pages with it ("How To Corrupt An SQLite Database File",
mispairing a database and its journal). A removal cut off half way
therefore leaves the database and not the log, and the next removal
takes both
(`a_side_file_that_cannot_be_removed_is_an_error_and_keeps_the_database`).

## What a keystroke waits for

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/lib.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-sync/src/pass.rs
```

`Storage::open` puts the connection on a write-ahead log at the normal
sync level — `journal_mode = WAL`, `synchronous = NORMAL`, and on wasm
`locking_mode = EXCLUSIVE` before them — because **an editor operation
is one committed transaction**, so what the journal costs is what
typing costs.

SQLite's compiled-in defaults are `delete` and `synchronous = FULL`, and
nothing here had chosen them. Under them one commit waits for the disk
whatever it carries: a 40-byte insert and a whole note cost the same.
Measured on a laptop SSD, one 40-byte commit:

```yaml
delete + FULL (the default):  10 119 us
delete + NORMAL:               6 977 us
WAL + FULL:                    4 176 us
WAL + NORMAL (as opened):         77 us
WAL + OFF:                        76 us
```

So the pair is worth a hundredfold on the write, and `OFF` buys nothing
over `NORMAL` — which is also the pairing SQLite documents for a
write-ahead log. One editor operation end to end, on a file:

| note | as the defaults left it | as the core opens it |
| --- | --- | --- |
| 200 B | 14 326 µs | **282 µs** |
| 5 KB | 15 226 µs | **271 µs** |
| 100 KB | 18 521 µs | **294 µs** |

and in a browser worker on OPFS, one committed write, median of a
hundred: Chromium 7.6 ms → **0.075 ms**, Firefox 13.4 ms → **0.18 ms**.

Every figure above is a median, release, on one machine — an i7-9750H
laptop, ext4 on LVM, Chromium 153 and Firefox 153 headless — and a busy
machine moves the absolute numbers by a factor of two. What does not
move is the shape: the wait is per transaction and not per byte.
`doc/toolbox.md` has the row that re-takes both.

**What that gives up is stated, and is ADR-0016's to state.** Under
`NORMAL` on a write-ahead log, a commit is **not synced at all** — the
amalgamation says so where it defines the flags: *"with
synchronous=NORMAL in WAL mode, transaction commit is not synced"*
(`sqlite3.c:60219`), and *"all I/O barrier operations (a.k.a fsyncs)
occur in this routine when SQLite is in WAL-mode in synchronous=NORMAL"*
— that routine being the checkpoint (`sqlite3.c:69612`). An app that is
killed, a tab that closes and a process that crashes still lose nothing,
because the bytes are the operating system's by then. **A machine losing
power or an OS panic may take everything since the last checkpoint.**

So what bounds that window is how often the log is emptied, and SQLite's
own answer is far too slow to call it seconds: the automatic checkpoint
waits for **a thousand pages** (`sqlite3.c:14856`, set per connection at
`:190852`, and neither `libsqlite3-sys`'s nor `sqlite-wasm-rs`'s build
script defines the flag), which at one or two pages a keystroke is
hundreds of keystrokes — minutes of typing. **The core therefore empties
the log itself, at the end of every sync pass** and on a clean close, so
the window is *one sync pass, or a thousand pages, whichever comes
first*. A pass runs five seconds after the last one
(`application/sync.rs`, `INTERVAL_MILLIS`), and it runs whether or not
the pass reached the server — the window is the device's own.

That checkpoint is `TRUNCATE`, not the `PASSIVE` one SQLite runs on its
own: passive rewinds the log and leaves the bytes in the file, and
emptying the file is what the heading above needs. It costs 7–22 ms on
this host's file system and 6.5–32 ms on OPFS (Chromium and Firefox
after a hundred commits, the high end on the first checkpoint of a cold
file) — **once a pass, never on a keystroke**. While the log holds
rewrites of the same few pages, the cost is the fsync rather than the
copying: a 4 MB log of them emptied faster than a 200 KB one. A
picture's bytes are pages of their own, and copying those is not free
(below).

**A keystroke waits for the step running on the core's thread, and the
end of a pass costs it about 13 ms at most.** The
phone's core is one thread with one inbox
(`bindings/flutter/src/actor.rs`), and it serves one command or one
step of a pass at a time (ADR-0038, "One writer, and what it
serialises"). A keystroke that arrives while a step runs waits for that
step to return: not for a lock, and not for the rest of the pass. The
step that ends a record pass empties the log at its end
(`pass.rs`, `empty_the_log`), and the first write after it starts the
log again, which SQLite does by writing and syncing the log's header.

Measured by `what_the_end_of_a_pass_adds_to_a_keystroke` in
`keepclone-core/tests/keystroke_over_a_session.rs`: the tick while
typing, each record step timed, and a second connection on the file
that empties the log just before the ending step and times one small
write right after the pass and one between ticks. Release, median of 48
ticks, this host at a load of 3 to 4 on 12 cores:

```yaml
closed notes:                               1        20       100
the step that ends the pass (on a file):  9.4 ms    9.2 ms   9.6 ms
  the log emptied apart, just before it:  8.0 ms    8.1 ms   8.0 ms
  the same step in memory, no log:                  1.0 ms
the log's restart (write after - between): 3.4 ms   3.4 ms   3.4 ms
the first Edit after the tick:            4.6 ms    4.6 ms   4.6 ms
a steady Edit:                            1.1 ms    1.1 ms   1.1 ms
```

The pass has three steps, and the ending one is its longest. Emptying
the log is nearly all of it, and the restart is nearly all of the first
keystroke's excess. Neither grows with the closed notes.

**Both stay as they are.** A keystroke that meets the end of a pass
waits for the ending step and then, as the first write after it, pays
the restart too: its answer comes about 13 ms late. One typed after the
pass has ended pays the restart alone, 3.4 ms. Both are far under 50
ms, half the 100 ms at which an answer stops reading as immediate, with
room for a phone slower than this host. The editor
draws the character without waiting for the core
([`editor.md`](../../../mobile/doc/architecture/editor.md#no-keystroke-waits-for-the-core)),
so what comes late is the save and an automatic change such as "* "
turning into "• ", never a frame. Two hundred keystrokes over the
bridge measured a median of 982 µs and a slowest of 1 426 µs, so
nothing of that size showed there either. The restart stays with the
next write: a write inside the pass right after the checkpoint would
move it into the step, where a keystroke arriving then waits for it
anyway. The emptying stays at the end of the pass and stays `TRUNCATE`:
`PASSIVE` leaves the freed page images in the file (the heading above),
a step of its own only reorders the inbox, and emptying less often
widens what a power cut may take (ADR-0016).

**Pictures make the emptying grow, up to SQLite's own threshold.** A
picture's bytes are pages of their own, and the checkpoint copies each
one: a pass that ends after a 3 MiB picture was written takes 16 to 33
ms more across runs of the fork arm
([`attachments.md`](attachments.md#the-re-seal-holds-the-pull-pages-transaction)).
A log past a thousand pages (4 MiB at the default page size) is copied
into the database by SQLite itself, `PASSIVE`, inside the commit that
took it past; that rewinds the log and leaves its bytes in the file,
and whichever step or keystroke made the commit pays for the copy. The
fork arm shows where it lands: in its cells over 4 MiB the pass's
ending step stops growing. What it costs comes only from a probe by
hand that no toolbox row re-runs — `wal_autocheckpoint = 0` added to
`Storage::open`, never committed — and two runs of it disagree by about
half: 3 to 9 ms per MiB, and about 50 to 90 ms inside the step that
writes one picture at the 10 MiB cap, a third to a half of what a
horizon copy's re-seal costs on a file. By that rate the end of a pass,
which copies at most about 4 MiB, spends 12 to 36 ms copying, on top of
the 8 ms its emptying costs with nothing to copy.

**A second connection would not take any of it off a keystroke's
path.** An `Edit` is a write, and a connection for reads frees no
write. A second connection on the core's thread still waits for the
step; a thread with a connection of its own is what ADR-0038 rejects
("A sync thread with its own connection, on the phone"); and in the
browser the file is held through one exclusive handle, which refuses a
second connection.

**The answer is read back, and a refusal is an error.** `PRAGMA
journal_mode` returns the mode in force rather than failing, so a
database that will not take the log reads as a success unless the answer
is looked at, and the core would be running on a durability and a speed
nobody chose. A mode other than `wal` — `memory` aside, which is what a
database held in memory answers and has nothing to lose — is
`JournalModeRefused`, naming what it got. The core does not fall back
to a rollback journal: it would cost every keystroke about a
hundredfold, at a durability nobody tested.

The refusal keeps its name up to the shell, because clearing the
database does not cure it: the same storage answers the same. The
facade's `StorageError` carries it as `JournalModeRefused { granted }`.
The Flutter binding turns it into the kind `JournalModeRefused`, on
`CoreUnavailable` from `start` and on `CoreStorageError` from the
`CoreStorage` handle, with the kept mode in `message`. A file a newer
core wrote and a device with no room have kinds of their own from
`start` too, `SchemaAhead` and `DeviceFull`; every other failure to
open is `CannotOpen` from `start`
([`bindings.md`](bindings.md#start-answers-a-future-of-its-stream-and-throws-its-refusal)),
and `Database` or `SchemaAhead` from the handle.
It happens where the file system offers no shared memory or no
locking, such as a network share; the unnamed location `""`, SQLite's
temporary database, is the stand-in the tests use, since it answers
`delete` too.

**The database is a pair of files, and the second one carries the
data.** A write-ahead log means a commit goes to `<file>-wal` and
reaches `<file>` only at a checkpoint, which a clean `close` runs and a
killed process does not. Measured here: a database copied away from a
live connection **without** its `-wal` has not even got the `meta`
table — the migration and every row are in the log. So anything that
copies, moves, deletes or backs up the database takes `-wal` and `-shm`
with it, and a test that reuses a path removes all three rather than
the one; a fresh database beside a foreign log is the shape that loses
or resurrects rows. Between passes the log is where the account is: at
the end of each one it is emptied into the database and truncated, so a
database at rest is one file with an empty one beside it. `a_row_written_before_a_kill_is_read_back_from_the_log`
pins the recovery, and the phone's session is exactly the case it
stands for: `actor.rs` holds one connection for the life of the
process, so the ordinary end of that database is a kill.

**The browser needs the third line, and it works.** The pool VFS
implements no `xShm*` methods, so there is no shared memory for the
wal-index; SQLite takes a write-ahead log without one only while the
pager holds the file exclusively, which is why `locking_mode` is set
first and only there. The core opens exactly one connection per worker
(ADR-0038 r5), so the lock costs nothing it was using — and a second
`Storage::open` on a file held that way fails with `database is locked`
rather than appearing to work.

## A trimmed note's save grows with the changes it holds, and that is accepted

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-document/src/loro/document.rs
    - core/crates/keepclone-core/tests/keystroke_over_a_session.rs
```

Every keystroke writes the whole note: `merge_edit` stores
`to_local()` of the kept copy, which is Loro's snapshot export
(`loro/document.rs`, `export_local`). **For a note whose history has
been trimmed, that export re-encodes every change held since the trim,
on every keystroke.** Loro 1.16.0 takes its shallow-snapshot path for
such a document each time (`fast_snapshot.rs`, "TODO: PERF: this can be
optimized by reusing the bytes of gc store"). A note that was never
trimmed does not pay this: its export grows within a session and
starts the next one low again, whatever the history.

A note is trimmed once it has changes older than the ninety-day
horizon, on every device: on the device that compacts it, and on a
device that first receives it, since a checkpoint cut at the horizon
arrives as a trimmed document. A note younger than the horizon arrives
whole.

What a change costs depends on how it was typed. Measured by
`what_the_rows_export_costs_as_the_history_held_grows` in
`keepclone-core/tests/keystroke_over_a_session.rs`: the same session
typed over a row holding the history, words typed and deleted again.
Release, this host, each figure the median of a row's three largest
50-keystroke windows, median of 20 runs:

```yaml
changes held:                      20,000
trimmed, words of 1:               4.5 ms
trimmed, words of 8:               2.1 ms
trimmed, words of 40:              1.7 ms
never trimmed, any of the three:   at most 0.4 ms
per change held, trimmed:          0.08 to 0.22 us, by word length
emulator, trimmed, words of 8:     4.7 ms (measures this host's CPU;
                                   not a phone figure)
```

**It is accepted, against the bar a keystroke's answer is held to
here: 50 ms** (the heading above). The editor draws the character
without waiting for the core
([`editor.md`](../../../mobile/doc/architecture/editor.md#no-keystroke-waits-for-the-core)),
so what comes late is the save, never a frame, and 13 ms of it is
already recorded above as not felt. The worst figure, 4.5 ms, is an
order of magnitude under the bar.

**The cost stops growing at the trim and does not fall back.** The
trim cuts at the horizon and no closer (`compact.rs`), so a note held
for longer keeps the changes of its last ninety days: a note typed into
steadily stays at its ninety-days figure. 20,000 changes is about 220
keystrokes a day over those ninety days. The heaviest profile written
down here, a list gaining about 2,000 characters a day
([`sync.md`](sync.md#ninety-days-of-typing-keep-a-note-under-the-row-limit-and-a-list-only-just),
`B224`), holds about 180,000:
14 to 40 ms on this host by the rate above, not measured, and more on
a phone. That note is where the bar could be reached, and `U017`, which
decides whether a note is stored in a second form, judges it with
phone figures. Writing the row less often is not an answer: ADR-0016
keeps no edit only in memory.

## The schema grows through one list

`migrations.rs` is an ordered list of SQL batches; step `n` brings a file
from `user_version` `n - 1` to `n` inside its own transaction, and
`LATEST_VERSION` is the list's length. A file ahead of the build is
refused (`SchemaAhead`), never rewritten. Migration 0001 creates
`meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)` — not a probe to be
deleted later: a schema needs a place for its own bookkeeping, and the
tables that follow land beside it. Migration 0002 is the sync engine's
four tables (`sync_records`, `sync_outbox`, `sync_quarantine`,
`sync_cursor`), 0003 what records as documents need, 0004 the two
columns a cut needs (`sync_records.cut_due`, `sync_outbox.cuts_history`),
0005 a note's pictures (`blobs`, `blob_contents`, `blob_deletes`),
0006 the pulled rows waiting on history not read yet (`sync_waiting`)
and the drop of the `sync_records` flag that table stands for, 0007
the index of what each note says (`note_index`,
`note_index_addresses`) with the three triggers that empty it
([below](#a-derived-table-is-invalidated-by-the-database-never-by-its-writers)),
0008 the mark a rejoin sets on each note the account had
(`sync_records.awaiting_reread`,
[`sync.md`](sync.md#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains)),
0009 what a record's delete names (`sync_records.applied_seq`,
`sync_records.unapplied_seq`) and the note a picture's delete waited on
(`blob_deletes.waits_on`), 0010 those waits as rows of their own
(`blob_delete_waits`, the column dropped,
[`sync.md`](sync.md#a-notes-delete-is-stored-state-not-a-step-of-the-pass)),
0011 the records written since the readers last asked
(`changed_records`) with the three triggers that number them
([below](#a-derived-table-is-invalidated-by-the-database-never-by-its-writers)),
0012 the flag on a record a push carried that no answer has spoken
for (`sync_records.push_unanswered`,
[`sync.md`](sync.md#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains)),
0013 what finds a server restored from an older backup and what the
device then owes it (`sync_cursor.log_id`, `sync_cursor.log_seen`, seeded
from the cursor, and `sync_records.put_back_due`,
[`sync.md`](sync.md#a-restored-log-is-read-again-and-every-record-put-back)),
and 0014 an account record's document as it stood before a cut the
server has not stored (`sync_records.uncut_document`,
[`sync.md`](sync.md#a-devices-own-unstored-cut-keeps-the-history-it-dropped));
0006 is the first step to use `DROP COLUMN`, which needs SQLite 3.35 at
run time (the host's bundled build and `sqlite-wasm-rs`'s 3.53.0 both
carry it); their SQL is here so one `user_version` orders every step,
and what their columns mean is `keepclone-sync`'s
([`sync.md`](sync.md),
[`attachments.md`](attachments.md#the-bytes-live-in-sqlite-on-both-targets)).
A blob's bytes are a row rather than a file beside the database, so that
a row and its bytes are written and removed in one transaction and one
code path serves both targets. Another crate writes its tables through
`Storage::transaction`, which hands it a `rusqlite` connection inside one
transaction. A step once committed is never edited, only followed by
another.

**That transaction is `BEGIN IMMEDIATE`**, so it holds the write lock
from its first statement rather than from its first write: a check the
closure reads is still true when the same closure writes, whoever else
holds the file. A deferred transaction would take the lock only at its
first write, and under a write-ahead log a reader blocks no writer, so
another writer's commit could land between the read and the write. The
core opens one connection and runs one transaction at a time, so the
lock costs it nothing; what it buys is that a command's check read in
the transaction that writes stands on the database, not on how the
owner happens to schedule (ADR-0038 r8, and
[`application-api.md`](application-api.md) for the commands that read
before they write). Read-only calls take the lock too, and with one
writer none contends.

## A derived table is invalidated by the database, never by its writers

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/migrations.rs
    - core/crates/keepclone-sync/src/note_index.rs
    - core/crates/keepclone-sync/src/changed_records.rs
    - core/crates/keepclone-sync/src/store.rs
    - core/crates/keepclone-document/src/model.rs
```

`note_index` holds, per closed note, the whole `Note` its row reads as
(serde JSON) and its `updated_at` apart; `note_index_addresses` the
addresses that note names, in its order. It exists so that a view, the
picture count, the owed list and the transfer's walk read a row where
they decoded every note: a keystroke with 100 closed notes decoded 200
rows, a tick 600.

**Who empties it is the database.** Three triggers on `sync_records`,
created in step 0007, delete a note's entry inside the transaction
that inserts its row, rewrites its `document` (`WHEN old.document IS
NOT new.document`, so a write of flags alone keeps it) or deletes its
row. Every writer of a note row — a keystroke's merge, a pull, a
fetch, a fork's reset and copy, a compaction, a label strip, a delete,
and whichever is added next — goes through `save_record` or
`forget_record`, and none of them knows the index exists; a writer
cannot forget what it never had to remember. The insert trigger is
there because an upsert that inserts fires no update trigger; `INSERT
OR REPLACE` would fire no delete trigger either.

**Who fills it is a reader, on a miss, from the row's own bytes**, in
the transaction that read them (`note_index.rs`): the row is decoded
once, counted, and the entry and its addresses written together. An
entry whose JSON does not parse is a miss. So a write costs one later
decode, and an index empty over notes the device holds one walk that
decodes every note once. That happens after a step that empties the
index, which a change to `Note`'s shape requires (below), and on a disk
too full to write entries, where every walk decodes its misses again.
A sign-in, an enrolment and a rejoin do not: their notes arrive a page
at a time, and each step's status fills that page's entries. In the
app the first walker is `Start`, whose trash sweep reads every note.

**A walk that meets many misses decodes them on worker threads, and
only the owner touches the file** (`fill_misses`). From 32 misses on, the
rows are read on the owner's connection 256 at a time, decoded into
notes and their entries' JSON on one thread per core, and the entries
written back on the owner, in the walk's transaction, in the order one
at a time writes them. A worker holds bytes and returns a note; it
never sees a connection, so ADR-0038's one writer holds. A fill stops
at the miss one at a time stops at, with its error, so the rules below
are the same on both paths. The browser build has no threads without
shared memory, which this project does not build, so it compiles only
the one-at-a-time fill: a cold `Start` at 10,000 notes costs it what it
costs a single core. Below 32 misses — a keystroke's walk meets one or
none — starting threads costs more than it saves.

**A fill the file refuses fails no read.** The decode is the answer
and the entry only spares the next reader one, so a phone whose disk
is full (`SQLITE_FULL`) still lists its notes, counts its pictures and
runs its transfer. A fill is written inside a savepoint, and a refusal
by the file — full, read-only, failing to write, held by another — that
leaves the transaction open is rolled back to it and let go; any other
error writing an entry is a fault and fails the fill. A real
`SQLITE_FULL` does not leave the transaction open: SQLite rolls all of
it back, the savepoint with it, and the fill fails with the disk's
error. So the readers rely on `note_index::walked`, which runs the
listing, the picture count and the transfer's `free_unnamed` and reads
again without filling when the transaction fails on the storage — the
commit included, where a full disk also refuses. `free_unnamed` is not
read-only: it forgets the blobs no note names, and the second attempt
forgets them again, which is safe because the first was rolled back
whole. Either way the entry stays unwritten and the next reader tries
again. A writer's transaction — a keep-copy, a delete, a pull, a fork —
walks with the same fill and gets no second attempt: a full disk fails
it at the fill or at its commit, with the error the disk gave, as its
own write would have.

**The note a shell holds open is never read from it or written into
it.** Its session answers the account and the engine's kept copy the
walks; its row is rewritten by every keystroke, so an entry would cost
a decode each time and be read never. A walk inside a pull, which has
no kept copy, decodes the open note without filling.

**What was written is numbered the same way** (step 0011,
`changed_records.rs`). Three more triggers on `sync_records` give a
record the next number inside the transaction that inserts its row,
rewrites its `document` or its `tombstoned`, or deletes it — the
writes that take an entry away, and the tombstone a view has to see.
An open view keeps the number it is current through and re-reads only
the notes numbered after it, so a keystroke reads one note where a
walk reads every one (`application-api.md`, "What a reprojection
costs"). AUTOINCREMENT keeps a number from being handed out twice once
the rows below it are let go; a number lower than a view's — the
tables built again under it — sends that view back to a walk. The
application lets rows go once every open view has read them, and the
read itself writes nothing but the entries its misses fill, so a full
disk does not stop a view following the writes; a trim the file
refuses is let go, since no view reads those rows again.

**The status's queries rely on the numbering too.** The owed list,
the refused list and the count of pictures not on this device are
queries over `note_index_addresses` and the blob tables; what they
cannot answer from the index — a note it misses — they find in
`changed_records`, because every held note without an entry is named
there: the write that took the entry away numbered it, step 0011
numbered each note the index missed when it ran, and a row is let go
only once its note has an entry or is no longer held. So a reader
never scans `sync_records` for the notes the index misses, which at
10,000 notes costs 6 ms a time.

**What goes wrong without knowing this**: a writer that "keeps the
index fresh" by writing an entry from the document it holds can write
a state its row does not (a session may hold a reset the row lacks), and
a `Note` whose shape changes is read from an old entry as the new shape
— serde reads a missing `Option` field as `None` and says nothing.
There is no format stamp: a change to `Note`'s shape adds a migration
step that empties both tables, and one walk refills them. **That step
numbers every note in `changed_records` too**, as 0011 did: an emptied
index whose notes are not numbered there is one the status's queries
read as complete, and they answer without those notes. Nothing empties
them on its own, and an added `Option` or defaulted field is the
dangerous case, because an old entry parses.

**It lives in the same file as `sync_records`**, a step of this list and
never a side file, so the cover SQLCipher gives the file when it is
built covers the index too ([`doc/security.md`](../../../doc/security.md),
"On the device"). An entry holds a note's current state and no history,
and the delete trigger takes it with its row under the same
`secure_delete` and log window
([above](#a-freed-page-is-given-back-zeroed-and-the-log-is-emptied-after-it)),
so ADR-0040 r6's horizon — deleted text does not outlive a checkpoint
here — is not undercut.

## The OPFS VFS exists only in a dedicated worker

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/web.rs
    - core/crates/keepclone-core/src/storage.rs
    - core/bindings/wasm/**
```

The pool VFS keeps the database in the origin private file system
through `FileSystemSyncAccessHandle`, which a page's main thread has not
got: it is a worker-only API, and acquiring the pool's handles is
asynchronous. So installing the VFS is a separate, awaited step —
`install_vfs().await`, once per worker, before the first `open` — and an
`open` without it is `VfsNotInstalled`, not a database on the in-memory
default by accident: `web.rs` names the VFS explicitly. Code that opens a
database on the main thread, or forgets the install in a second worker,
fails at run time in a browser and nowhere else; the native build has no
such step. The browser check never opens a database on the page for
this reason, and a shell that spawns a fresh worker installs again.

## What the browser check proved

Both browsers, headless, served with the cross-origin isolation pair:
`crossOriginIsolated: true` on the page and in
the worker, the VFS `opfs-sahpool`, migrated to `LATEST_VERSION`, and a counter row
written by one worker read back at the old value plus one by a fresh
worker after the first was terminated. Firefox 153.0.4 and Chromium
153.0.8010.12; Safari was not run, as `F090` did not run it. The command
and what the YAML says are on [`bindings.md`](bindings.md).

**The fallback was not taken.** The plan allowed a second backend — the
core reaching the official sqlite-wasm build through JavaScript interop —
if `sqlite-wasm-rs` did not compile or a row did not survive a reload.
Neither happened, so ADR-0038 r5's wording stands and there is one
storage backend.

## A wasm build needs `getrandom`'s backend chosen in `.cargo/config.toml`

```yaml
trap:
  binds:
    - core/crates/keepclone-crypto/src/random.rs
    - core/crates/keepclone-crypto/Cargo.toml
    - core/.cargo/config.toml
```

`getrandom` 0.4 has no default source on `wasm32-unknown-unknown`. It
needs two things at once: the `wasm_js` feature on the dependency
(target-gated in the crypto crate's `Cargo.toml`) and
`--cfg getrandom_backend="wasm_js"` in the target's `rustflags`, which
`core/.cargo/config.toml` carries. Either alone fails the wasm build in
`random.rs` with an error naming the crate's backend; the native build
never notices. cargo reads that file from the directory it is started
in, which is one of the two reasons every toolbox row is `cd core && …`.

## The C in `sqlite-wasm-rs` needs a system clang that targets wasm32

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/**
    - core/.cargo/config.toml
```

`sqlite-wasm-rs` compiles SQLite and a musl shim with `cc`, through
whatever `clang` is on the machine. No Rust pin carries a C compiler, so
this is the one prerequisite ADR-0010's pins cannot travel with: a clang
of at least 14 with the wasm32 backend. The shim uses the C23
`[[noreturn]]` attribute, which clang 14 refuses in its default `gnu17`
mode; `-std=c2x` gets past that and then loses musl's `off_t` (strict
ISO defines `__STRICT_ANSI__`, so musl's `features.h` defines no
`_BSD_SOURCE`); `-std=gnu2x` builds. It is set as
`CFLAGS_wasm32_unknown_unknown` under `[env]` in `core/.cargo/config.toml`,
scoped to the target so the native `bundled` build is untouched. A wasm
build failing on `[[noreturn]]` is that line missing or a clang older
than 14 — a compiler flag, not the fallback trigger.
