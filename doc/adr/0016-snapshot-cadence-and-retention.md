---
id: ADR-0016
kind: decision
title: Full history is kept; cadence is 5s plus a commit on close
area: system
status: accepted
built: partial
built_note: >-
  the server's retention is built — three checkpoints per record and
  compaction behind a checkpoint's pulled position (F101), and the
  horizon in the core (F098); the history view is not (F089)
decided: 2026-08-01
revised: [2026-09-10, 2026-09-12, 2026-09-16, 2026-09-17, 2026-09-21]
rationale:
  - id: r1
    kind: preference
    claim: >-
      Note history is a product requirement: every retained snapshot
      stays until the user or a cleanup job removes it. "Keep the latest,
      drop the rest" is a decision only the user can make, because only
      they know which version mattered.
    owner: user
  - id: r2
    kind: logical
    claim: >-
      The server cannot judge a version. It compacts only by what it can
      read — `kind`, `seq` and the position a checkpoint push carries —
      so supersession is never a judgement it makes.
  - id: r3
    kind: empirical
    claim: >-
      Five seconds of quiet rather than one is a five-fold cut in rows
      and API noise for no perceptible loss, and the close-triggered
      version is the one a user would recognise as "what I wrote".
  - id: r4
    kind: logical
    claim: >-
      Retained history is what makes one snapshot per note acceptable: a
      stale-body overwrite is recoverable rather than destructive.
  - id: r5
    kind: logical
    claim: >-
      App-lifecycle triggers cannot be trusted for correctness, because a
      killed process fires none of them. The schedule is written down in
      the same transaction as the change it describes, so whatever
      survives in the dirty set is what the last process owed and never
      delivered.
alternatives:
  - name: Server-side supersession compaction
    rejected_because: >-
      It arrived from an event-sourced design where the server folds
      events. The server cannot read a version, and only the user knows
      which one mattered.
  - name: A one-second debounce
    rejected_because: >-
      Five times the rows and the API noise, for a difference nobody
      perceives.
  - name: Comparing each note's updatedAt against its last version
    rejected_because: >-
      It infers the lost records instead of naming them, mistakes a
      pulled note for a local edit, covers only kinds with a single
      timestamp, and has nothing left to compare against once a snapshot
      has been delivered.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0016
binds:
  - core/crates/keepclone-storage/src/lib.rs
  - core/doc/architecture/storage.md
  - frontend/lib/sync/data/snapshot_queue.dart
  - frontend/lib/sync/data/scheduled_snapshots_table.dart
  - doc/architecture/history.md
  - backend/src/main/kotlin/com/keepclone/backend/account/AccountStorage.kt
  - backend/src/main/kotlin/com/keepclone/backend/account/AccountStorageService.kt
  - backend/src/main/resources/db/migration/V3__snapshot_content_bytes.sql
derives_from: [ADR-0001]
---

# ADR-0016: Full history is kept; cadence is 5s plus a commit on close

Note history is a product requirement: every retained snapshot stays until
the user or a cleanup job removes it. There is **no supersession
compaction** — the server never decides that one version replaces another.
What it deletes is positional: the deltas a checkpoint's writer had pulled,
once that checkpoint is stored, and checkpoints beyond the newest three
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).

## Cadence

- A snapshot is queued after **5 seconds** of quiet on a note, not 1 — a
  five-fold cut in rows and API noise for no perceptible loss.
- Closing a note commits immediately if it is dirty. This is what makes
  history meaningful: the close-triggered version is the one a user would
  recognise as "what I wrote", where the debounced ones are backups and the
  vehicle for near-live sync.
- The interval is a setting, defaulting to 5s. It is the account's, in the
  settings record, and it is `SnapshotQueue`'s debounce — not the sync poll,
  which happens to have the same period and answers a different question.

## Why no compaction

The idea arrived from a fully event-sourced design, where the server would
fold events into snapshots. That model is gone: with
[ADR-0001](0001-server-never-reads-note-content.md) the server cannot read a
version, and with [ADR-0011](0011-one-snapshot-per-note.md) each row is
already a complete note. "Keep the latest, drop the rest" is a decision only
the user can make, because only they know which version mattered.

Retained history is also what makes [ADR-0011](0011-one-snapshot-per-note.md)
acceptable — a stale-body overwrite is recoverable rather than destructive.

## Deferred: the retention policy

Left open on purpose. It needs no schema commitment, since retention is a
policy over rows that exist either way, and marking checkpoint snapshots
later is one nullable column.

The shape it will probably take: a cleanup job flags notes carrying many
dense snapshots, and offers the user a policy (simplest: keep only the
latest). The server can support all of it blindly, and **the figures are
now built** — see the 2026-09-10 revision for what they are and how they
differ from the sketch here.

Planned surfaces, still not built: a storage metric on the profile screen, a
per-note figure in the note details ("latest snapshot 450 B; full history
6 kB"), and the cleanup job triggerable from there. What is built is what
they read.

## The purge APIs

Two, deliberately distinct, both atomic server-side so a client crash cannot
leave a half-deleted note:

| Endpoint | Purpose |
|---|---|
| `DELETE /sync/records/{recordId}` | whole record; drops all rows, writes the tombstone ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)) |
| `POST /sync/snapshots:purge` | specific versions; body is `{"seqs": [...]}` |

`seq` is unique within an authenticated account, so the purge body carries
no note id — sending both would only create requests where the two disagree.

The server **refuses to delete the highest `seq` for any record**. The purge
list is chosen by client-side logic, and that rail makes "a buggy client
deletes a record's only remaining content" structurally impossible.

The core's sync engine calls `DELETE /sync/records/{recordId}` and never
`POST /sync/snapshots:purge`: no record purges a predecessor, because
compaction behind a checkpoint is what bounds a record's rows. The
endpoint stays on the server.

## Revisions

- **2026-09-21** — *No edit stays only in memory* stands; what "written
  down" promises against is now stated, and is smaller (task `T024`).

  Every trigger above exists so that an edit reaches the disk rather than
  waiting in a buffer, and that is unchanged: an editor operation is
  still written and committed before the editor answers, with no
  debounce, no write-behind and no flush to miss. What changed is the
  promise the *commit* makes.

  SQLite was running on its compiled-in defaults — `journal_mode =
  delete`, `synchronous = FULL` — which nothing in this project had
  chosen. Under them one commit waits for the disk whatever it carries,
  and that wait is a whole frame: 14.3 ms per character natively and
  7.6–13.4 ms in a browser worker on OPFS. It is per transaction, not
  per byte, so nothing that makes the write smaller moves it.
  `Storage::open` now asks for a write-ahead log at `synchronous =
  NORMAL`, which takes the same commit to 77 µs natively and 0.08–0.18 ms
  in a browser.

  **What that gives up:** under `NORMAL` a commit in a write-ahead log
  is not synced at all — SQLite's own words, where it defines the flags:
  *"with synchronous=NORMAL in WAL mode, transaction commit is not
  synced"* (`sqlite3.c:60219`), the fsync happening in the checkpoint
  instead (`:69612`). An app that is killed, a tab that closes and a
  process that crashes lose nothing — the bytes are the operating
  system's by then, which is exactly what the 2026-08-07 entry needed —
  but a machine losing power or an OS panic may take **everything since
  the last checkpoint**.

  **So the window is bounded by the core and not by SQLite.** Left
  alone, SQLite checkpoints after a thousand pages (`sqlite3.c:14856`;
  neither build script overrides it), which at one or two pages a
  keystroke is minutes of typing and is not what was decided here. The
  core therefore empties the log itself **at the end of every sync pass**
  and on a clean close, so the window is *one sync pass, or a thousand
  pages, whichever comes first* — a pass being five seconds after the
  last (`application/sync.rs`). That is the "seconds" this decision was
  taken on, and it is now a mechanism rather than a hope.

  That window was weighed against the product this app is measured
  against: Keep's editor promises *eventually saved in Drive*, never
  *this character is on the disk before the cursor moves*, so the weaker
  promise is not weaker than Keep's.

  **The same checkpoint is what keeps a deleted name deleted.**
  `secure_delete` zeroes a freed page in the database and the log goes
  on carrying what that page held, so the cut
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md) r13
  makes — a name the user deleted for good may not stay readable in the
  record's history — reached one of the two files until the log was
  emptied. It now holds of both, one pass after the write.

  The alternative that would have kept the old promise is a debounce or
  a write-behind buffer, and it was refused here for the reason this
  record already gives: it loses the window's worth of characters to
  exactly the kill that fires no trigger. Weaker durability against a
  power cut is a smaller loss than losing an edit to a kill.

  The cadence, the triggers and the dirty set are untouched. What a
  keystroke costs, and what the two pragmas are, is
  [`core/doc/architecture/storage.md`](../../core/doc/architecture/storage.md).

- **2026-09-17** — Retention is built on the server (`F101`): a checkpoint
  push deletes its record's deltas at or below the position it carries and
  all but three checkpoints, a server setting. The second retention rule
  below has no job, since labels and settings are documents whose rows
  compact the same way, and the core never purges a predecessor.

- **2026-09-16** — [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  re-cuts retention. History moves into the CRDT document, to a horizon;
  the server keeps checkpoints to a depth and compacts deltas behind the
  newest retained one. That is a compaction r2 said the server could not
  do, and it now can, because `kind` is plaintext and no judgement of a
  version is involved. r1's product requirement is met by the document
  rather than by the log. The cadence (r3), the schedule written down (r5)
  and the second retention rule for labels and settings stand. The
  retention policy this record deferred is answered there.

- **2026-08-01** — Record-scoped, and extended with a second retention rule
  for records that have no history requirement
  ([ADR-0018](0018-records-on-the-wire.md)).

  Notes keep every version until the user removes it, as above. **Settings
  and labels do not**: the client purges the predecessor in the same flush
  that pushes a new version, so the steady state is exactly one row per
  record. That is what makes append-only affordable for data a developer
  would otherwise expect to be a mutable row — it looks like one, because in
  practice it is one.

  The two rules are not in tension. Retention is policy per kind, and the
  kind is only known to the client, which is precisely who decides.

- **2026-08-03** — "Closing a note commits immediately" needed a companion
  rule for closing the *app*. The cadence above says when a snapshot is
  queued; it said nothing about a process that ends before the queue is
  drained, and the debounce window is exactly where a note written seconds
  before the app closes lives.

  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) settles it: a
  lifecycle observer flushes pending edits into queue rows as the app
  backgrounds, then makes a best-effort push inside whatever grace the
  platform gives. The flush is the load-bearing half — it is what makes the
  edit durable — and the push is opportunistic. A process killed outright
  loses the delivery attempt, never the edit.

  This does not change the cadence. Five seconds of quiet, plus a commit on
  close, plus now a flush on the app leaving: three triggers for one rule,
  which is that no edit stays only in memory.

- **2026-08-07** — Three triggers were not enough, because a process can end
  without any of them firing.

  A backgrounded app is killed whenever the system wants the memory, and it
  is told nothing when that happens. Every trigger above is a chance to
  write the snapshot down, and a kill is precisely the case where no chance
  arrives: the debounce window is exactly where a note written seconds
  before the process ends lives, and the edit was correct on the device and
  unknown to the server.

  The fix is not a fourth trigger. **The schedule is written down, not just
  the snapshot.** When a record is scheduled it gets a row in
  `scheduled_snapshots` — the record's id and its kind, no content — which
  is deleted in the same transaction that writes its queue row. Whatever
  survives in that table is what the last process owed and never delivered,
  so the next launch takes those snapshots and only those.

  What this buys, against the obvious alternative of comparing each note's
  `updatedAt` to the last version taken of it:

  - It **names** the lost records rather than inferring them, so a note that
    arrived from a pull is not mistaken for a local edit and pushed straight
    back at the sibling that sent it.
  - It covers **every kind**, not only notes: the kind is known when the
    schedule is made, and labels, settings and device names have no single
    timestamp to compare anyway.
  - The queue is an **outbox** ([ADR-0021](0021-foreground-sync-and-best-effort-delivery.md)),
    so a delivered row is gone. There is nothing to compare a note against
    once its snapshot has been pushed, which is the steady state of an
    online device.

  This is what makes ADR-0021's "a killed process loses the delivery
  attempt, never the edit" true rather than aspirational — down to the
  moment of the edit itself. **A schedule is written in the transaction
  that wrote the change it describes.** A repository committing its
  own rows and its schedule separately can be killed between the two, and
  the version it wrote would then wait for the next edit to that record to
  be noticed at all; so `RecordGateway.markDirty` writes a row and is
  awaited, inside the caller's `Transactor.run` block. Drift resolves a
  statement through the current zone, which is what makes the price a
  wrapper in the four services and nothing more — the queue does not
  have to be handed anything for its write to join. `markDirty` reads the
  zone marker and refuses outside a transaction, so the rule is a rail
  rather than a convention each caller has to remember.

  That same zone mechanism is a trap in the other direction, recorded
  because it cost real time to find: a debounce timer armed inside the
  caller's transaction fires its flush *into* that transaction, minutes
  after it committed, and drift rejects it. The queue creates its timers in
  the zone it was built in for that reason.

  **Which trigger fires is a platform matter; the rule is not.**
  `AppLifecycleState.paused` is only ever entered on iOS and Android, and
  `detached` only there and on the web, so the flush listens on `hidden` —
  the one state every platform reaches, and which Flutter synthesizes on the
  way to the others precisely so a cross-platform handler can be written
  once. A desktop window closing goes through none of them and is caught by
  the exit request instead, which is also the only one of these the app can
  finish writing for rather than merely start.

  That variance is affordable because the flush is the **optimization** and
  the stored schedule is the **guarantee**. Where a platform says nothing —
  a killed process anywhere, a closing browser tab — the next launch is what
  makes the edit whole, and no trigger has to be trusted for correctness.

  The recovery is deliberately not on the startup path. Nothing on screen
  reads a queue row, so it runs after the first frame: how fast the app
  opens is what a user notices, and an edit reaching the server a few
  hundred milliseconds later is not.

- **2026-08-12** — Assembling at flush time has a cost this entry did not
  name, and it is now closed rather than merely accepted
  ([ADR-0030](0030-versions-arriving-under-a-live-editor.md)).

  Between a change and its flush, the edit exists **only in the domain
  tables** — the dirty row says a record is owed, not what it would say. So
  an arriving version applied over those tables destroys an edit that was
  never assembled, and no outbox rule can see it: the gate
  ([ADR-0028](0028-outbox-gate.md)) inspects queued rows, and there is no
  queued row yet. The window is small for a pinned note and is the whole
  session for an open editor.

  The rule that closes it does not change the cadence: a record's pending
  snapshot is flushed **before** an arriving version is applied to it, which
  turns the unassembled edit into a queued row the gate can resolve. The
  exception is a note whose editor is open and dirty, where the arriving
  version is held instead — a live session would only overwrite the applied
  version with its next keystroke.

- **2026-08-10** — The cadence is unchanged; who assembles the snapshot is
  not, and the transaction rule got an owner and a guard
  ([ADR-0023](0023-records-route-to-their-domain.md)).

  **`scheduled_snapshots` is a dirty set**, and calling it that is most of
  the change. A row is a record id and a kind: *something changed here, it
  is owed to the server, do not put it on the wire yet*. The kind is what
  tells the recovery path which handler can assemble the record — which is
  exactly why the entry above stored it.

  **The domain assembles its own payload**; the queue keeps the cadence and
  the durability. Assembling at flush time rather than at trigger time is
  the property being protected, not an implementation detail: it is what
  coalesces a burst into one record holding the latest of everything, and
  what lets a dirty row left by a dead process be assembled against whatever
  the database holds at the next launch. Passing a payload at the trigger
  would serialise the whole label set on every rename and would have to
  persist it to survive the process.

  **The transaction rule names the service, and is enforced rather than
  remembered.** "A schedule is written in the transaction that wrote the
  change" was a convention five repositories each had to keep; a caller that
  forgot lost an edit silently. The service owns the transaction boundary
  ([ADR-0022](0022-features-are-modules.md)) because it is the only thing
  that sees both the write and its publication, and the gateway refuses a
  trigger arriving outside one — read from the zone the transaction runs in,
  the same mechanism that lets the write join it in the first place.

- **2026-08-13** — The interval stopped being a future setting and became one
  (task `F025`): 2s, 5s, 10s or 30s, defaulting to the 5s above, carried in
  the settings record so it is the account's rather than one device's.

  Two things the building settled. The queue is constructed before any module
  exists — it outlives all of them and belongs to none — so it cannot take a
  settings service in its constructor; the cadence is *installed* on it
  afterwards, as a reader, the way `RecordGateway` installs its assembler. And
  a timer already armed keeps the window it was armed with: re-arming every
  pending timer on a change would shorten a window nobody asked to shorten,
  and the next edit to that record picks the new value up anyway.

  The retention policy above stays deferred. What became configurable is how
  often a version is taken, not how many are kept.

- **2026-09-10** — The metrics this record sketched exist (task `F027`), in
  a wider form than it imagined and by a different mechanism. The retention
  policy above is still deferred; what is built is the figures a policy
  would be chosen from, and the ones a quota would be enforced against.

  **Where they are.** `GET /account/storage` answers the account's snapshot
  count and bytes, its blob count and bytes, and the sum of the two.
  `POST /sync/records:fetch` answers, per record it returns, that record's
  snapshot count and content bytes. `POST /sync/pull` deliberately carries
  no figure: its page holds many versions of one record rather than one of
  many, it runs every few seconds on every device, and echo suppression
  means a record only one device edits never arrives by pull at all — so the
  figure that mattered most would be the one that went stale.

  **Wider than the sketch, in one direction and not the other.** The total
  spans attachment blobs as well as snapshots
  ([ADR-0014](0014-attachments-as-content-addressed-blobs.md)), because that
  is where an account's bytes actually go and a quota that ignored them
  would bound the wrong thing. The two are separate fields, since they grow
  for different reasons. What it does **not** answer, and no column will be
  added to make it able to, is the size of a note *including* its blobs:
  that needs the reference set only a client can read, so per-note figures
  do not sum to the account total, deliberately.

  **`count(*)` and `sum(length(content_json))` grouped by record, as
  sketched above, is not how it is done.** Two corrections. The sum is over
  `content_bytes`, a stored generated column Postgres maintains from
  `content_json`: computing it at read time detoasts the account's whole log
  on every call, and the same denormalisation was already argued once for
  `attachment_blobs.size_bytes`. And the count is over that column rather
  than over rows, so the count and the bytes describe the same set and a
  record left holding only a tombstone reads as zero and zero — a tombstone
  is a fact about a record, not a version of it.

  The property that made this record's sketch acceptable is unchanged and is
  now checkable by eye: no statement outside the generated column's own
  definition measures `content_json`
  ([ADR-0001](0001-server-never-reads-note-content.md)).

  Quota *enforcement* is not built and is not here. It needs a typed hold
  reason on the client's outbox that nothing carries yet.

- **2026-09-12** — The figure is enforced now, on the server (task `F035`,
  [ADR-0035](0035-an-accounts-storage-is-bounded.md)). An account may be held
  to a storage limit, and a push or an upload that would carry it past
  `total_bytes` is refused as `account_full`; the purges this record
  describes are never refused, because they are how a full account gets
  back under. The retention policy is still deferred — a limit bounds how
  much history an account may keep, and choosing which versions go is still
  the user's. The typed hold the previous revision named is `F077`'s, and
  is still not built.
