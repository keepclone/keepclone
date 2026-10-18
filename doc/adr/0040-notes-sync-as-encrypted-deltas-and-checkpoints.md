---
id: ADR-0040
kind: decision
title: Every record syncs as encrypted CRDT deltas with checkpoints; the log stays blind and linear
area: system
status: accepted
built: partial
built_note: >-
  the history view is not built (F089); every record's rows, the
  checkpoint policy, the horizon and its fork, and the cuts of an
  account record's history, are, in the core
decided: 2026-09-16
revised: [2026-09-17, 2026-09-21, 2026-09-26, 2026-10-18, 2026-10-19]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A CRDT needs no fork-tolerant wire. The server keeps a linear log
      per record, seq decides order, pull returns rows after a cursor.
      What changes is what a payload is and what a client does with one
      it did not write. ADR-0027's objection to rev-trees does not reach
      this.
  - id: r2
    kind: logical
    claim: >-
      Deltas commute, so a concurrent push is appended, never refused.
      No push names the version it supersedes, and the outbox gate has
      no stale-parent hold.
  - id: r3
    kind: logical
    claim: >-
      A blind server cannot fold deltas, so a fresh device would replay a
      note's whole log. A checkpoint, the full state, every so many
      deltas or at a size ratio, lets fetch return one checkpoint and the
      tail after it. It costs one plaintext `kind` per row, which says
      nothing seq did not, and on a checkpoint push the position its
      writer had pulled through, which the push uses and never stores.
  - id: r4
    kind: logical
    claim: >-
      Full state per push grows with edit count rather than note length
      and is re-sent every five seconds; changes make bandwidth and
      server storage proportional to edits, and the cadence stops being a
      size concern.
  - id: r5
    kind: logical
    claim: >-
      History moves into the document. Retention on the server becomes a
      recovery window rather than a history: a checkpoint push deletes its
      record's deltas at or below the position its writer had pulled
      through and all but the newest three checkpoints, which a blind
      server can do because `kind` and the position are plaintext.
  - id: r6
    kind: logical
    claim: >-
      The client compacts deleted content before a horizon, and a device
      whose delta depends on history behind it cannot merge. That device's
      edit becomes a copy, which is the case keep-both already handles:
      ADR-0027's machinery survives as the fallback for exactly this.
  - id: r7
    kind: logical
    claim: >-
      A delta whose dependency has not arrived waits on the device,
      beside its record, and is imported again when the record takes a
      row; one that never can be applied is quarantined (ADR-0024).
      Neither stalls the loop.
  - id: r9
    kind: preference
    owner: user
    claim: >-
      Deltas with checkpoints over full state per push, and a
      ninety-day horizon as the default.
  - id: r10
    kind: preference
    owner: user
    claim: >-
      Every record is a document, not notes alone: labels, settings and
      device names sync as deltas and checkpoints too.
  - id: r11
    kind: logical
    claim: >-
      A map document merges per key, which is the per-entry merge the
      account records need. Porting the hand-written merges would build a
      second sync path; one wire shape, one engine and one set of tests
      serve every record.
  - id: r12
    kind: logical
    claim: >-
      A checkpoint lets go only of what its writer had pulled. A checkpoint
      whose position is below its record's newest stored checkpoint is
      refused, because its writer had not read that one and a fresh device
      reading the newer checkpoint alone would lose what it held; the
      writer pulls, seals again and pushes once more.
  - id: r13
    kind: logical
    claim: >-
      A name the user deleted for good may not stay readable in the
      record's history, and a CRDT cannot remove one change from one. So
      the history is cut: a checkpoint with nothing behind it, the older
      rows deleted with it, and every device rebuilt from it, replaying
      the changes the cut does not hold. A device further behind loses
      the edit it never had replayed, which is the same trade the horizon
      makes for a note.
  - id: r14
    kind: logical
    claim: >-
      A label's trash, its restore and a create that brings it back out
      of the trash cut the labels record too, though they remove no name,
      and an exit flush that may not seal a checkpoint holds a record
      owing a cut back for the next pass rather than send its edit as a
      delta. Then every race between two of a rename, a trash and a
      restore meets in a rebuild, in either sync order, where ADR-0018
      merges the label's name and state one by one; as a delta, a restore
      against a rename meets it in the map's merge, which keeps one whole
      entry and lets a peer id choose it.
alternatives:
  - name: Full CRDT state on every push, nothing on the server changes
    rejected_because: >-
      The smaller change to the code and the wrong shape for the data: a
      long note with a long history re-sent every five seconds, and every
      one of them retained.
  - name: Deltas only, no checkpoints
    rejected_because: >-
      A fresh device replays a note's whole log, and the server can
      compact nothing because it cannot tell one row from another.
  - name: A fork-tolerant wire, rev-trees or a DAG the server keeps
    rejected_because: >-
      Parents live inside the ciphertext, so the server could not answer
      "current version of X"; ADR-0027 refused this and the refusal
      stands, because a CRDT does not need it.
  - name: Whole snapshots with fork detection and keep-both, as today
    rejected_because: >-
      Every concurrent edit, including pinning while typing, is a copy
      the user reconciles; a note open on two devices holds one editor.
      Right without a merge, unnecessary with one.
  - name: Whole-record last-writer-wins rows for labels, settings and devices beside deltas for notes
    rejected_because: >-
      Two sync paths, two wire shapes and two sets of tests, where a map
      document gives the per-entry merge through the one engine.
  - name: Storing the writer's pulled position on each checkpoint row
    rejected_because: >-
      A dump would hold a per-row history of how far behind each writer
      was, and in transit it says nothing the pull cursor did not; the
      push needs it once, to compact.
  - name: A hand-rolled block-granular merge over snapshots
    rejected_because: >-
      Merges lines, not a line; forks on the same block; a merge of our
      own to get right, where a crate gives the finer one.
refines:
  - ADR-0012
  - ADR-0016
  - ADR-0018
  - ADR-0024
  - ADR-0027
  - ADR-0028
  - ADR-0034
supersedes:
  - ADR-0002
  - ADR-0011
  - ADR-0030
depends_on:
  - ADR-0001
  - ADR-0039
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0040
binds:
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - core/crates/keepclone-sync/**
  - doc/architecture/records.md
  - doc/architecture/wire-contract.md
  - doc/architecture/sync-loop.md
  - doc/architecture/history.md
detail:
  - doc/architecture.md
  - doc/design-notes/2026-09-16-one-core-thin-shells.md
---

# ADR-0040: Every record syncs as encrypted CRDT deltas with checkpoints

What crosses the wire for a record — a note, the labels, the settings, the
device names — is the encrypted delta since this device's last push, and
every so often the encrypted full state instead, a checkpoint. The
server's log stays append-only, blind and linear; `seq` still orders it
and a cursor still reads it. A new device fetches a record's latest
checkpoint and the tail after it, not its history.

```text
OD  one note's log, as the blind server sees it

  seq 41  kind: checkpoint   ciphertext   <- full state
  seq 42  kind: delta        ciphertext   <- a sentence typed
  seq 43  kind: delta        ciphertext
  seq 57  kind: delta        ciphertext   <- from the phone; merged wherever it lands
  seq 58  kind: checkpoint   ciphertext   <- policy: every N deltas, or a size ratio
```

```text
SD  two devices push at once; nothing is refused

  phone core                 server                     laptop core
    |-- push(delta d1) ------>| append 42                |
    |                         |<------- push(delta d2) --| append 43
    |-- pull(cursor 41) ----->|                          |
    |<- - [42, 43] - - - - - -|                          |
    | import d2               |                          |
    |                         |<------- pull(cursor 41) -|
    |                         |- - [42, 43] - - - - - - >| import d1
    |                         |                          | the two states are equal
```

## Why the wire barely moves

The [2026-09-07 assessment](../design-notes/2026-09-07-crdt-assessment.md)
found that a CRDT needs nothing from the server it does not already do.
[ADR-0027](0027-fork-detection-and-resolution.md) refused rev-trees
because parents inside the ciphertext would leave a blind server unable
to name a record's current version. A CRDT does not ask it to: order is
`seq`, convergence is the client's, and the server hands out rows.

The one thing added is `kind`, checkpoint or delta, a plaintext field
beside the record id and outside the envelope. The server reads it for two
purposes and no other: to answer a fetch with one checkpoint and its tail,
and to compact. It learns nothing new from it, and nothing about what a
record is, because every record writes both. A checkpoint push also
carries `pulled_through_seq`, the log position its writer had pulled
through; the push compacts by it and stores it nowhere. It already sees every push and
its size, and [ADR-0041](0041-note-payloads-are-padded.md) is what keeps
the size from saying more than it did.

## What the client does differently

The outbox still holds what this device owes, and the five-second cadence
and the exit hold still decide when a row is written. What the row carries
is a delta exported from the document since the version last pushed, or a
checkpoint when the policy says so. On pull, a delta is imported into the
document; if it depends on one that has not arrived, the device keeps
it beside the document and imports it again when a row of the record
applies. A concurrent push is never refused, so the gate's
stale-parent reason has nothing to hold for notes.

The one case that does not merge is a device behind the horizon. The
client compacts a document's deleted content before a horizon, ninety
days by default, and a delta whose dependencies were compacted cannot be
imported. That device's edit becomes a copy carrying `copy_of`, the
user is told and never asked, exactly as
[ADR-0027](0027-fork-detection-and-resolution.md) does today for every
concurrent edit. The machinery that exists keeps its place and fires for
one rare case instead of every one.

An editor open on the note imports what arrives and shows it. The hold
[ADR-0030](0030-versions-arriving-under-a-live-editor.md) built was the
right answer without a merge and has no job with one.

## Retention

[ADR-0016](0016-snapshot-cadence-and-retention.md) kept every version so a
losing write stayed recoverable. A CRDT loses no write, and the document
carries its own history to the horizon. The server therefore keeps
checkpoints to a depth, for disaster recovery and for a history view that
reaches past the horizon. In the transaction that stores a checkpoint it
deletes the record's deltas at or below the checkpoint's
`pulled_through_seq` and all but the three newest checkpoints
(`keepclone.sync.checkpoints-kept`); tombstones stay. A read returns a
record's newest checkpoint, the deltas still stored and its tombstone. It
can do that blind because `kind` and the position are plaintext and it
never has to judge a version.

A checkpoint push marked `cuts_history` keeps that record's new checkpoint
alone. It is how a name a user deleted leaves the account, and the server
does it as blind as the rest: a flag beside `kind`, used by the push and
stored nowhere.

**A checkpoint lets go only of what its writer had pulled.** A delta
another device pushed between a writer's pull and its checkpoint sits
above the position and survives. A checkpoint whose position is below its
record's newest stored checkpoint is refused
`pulled_through_seq_behind_checkpoint`: that writer never read the newer
one, which may already have let go of deltas the older state lacks, and a
fresh device reading only the newest checkpoint would lose them. The
writer pulls, seals again and pushes once more; a replay of a stored
checkpoint is acknowledged, not refused.

**A checkpoint is a way out of a full account.**
[ADR-0035](0035-an-accounts-storage-is-bounded.md) never refuses a way
out, and a checkpoint whose compaction frees at least what it adds is one:
the server stores it on a full account, and the engine folds a record's
queued deltas into one checkpoint while the account is full. The cadence is unchanged: five seconds of quiet,
a commit on close, the flush on the app leaving, and the schedule written
down so a killed process owes what it never delivered.

## History

A history view reads the document: any past version renders locally to
the horizon, two versions diff with the device and time that changed
them, and operations are grouped by time gap rather than listed by
keystroke. Restoring an old version is a forward edit that makes the
state equal to it, so it merges with whatever another device did
meanwhile. Past the horizon, the server's retained checkpoints are
fetched and decrypted. Keep has no history view; this one owes nothing to
it.

## Every record is a document

The maintainer's call (r10): labels, settings and device names are CRDT
documents as notes are, each a map merged per key. Two devices setting
different keys both keep theirs; two setting the same key converge on one
value. That is the per-entry merge
[ADR-0018](0018-records-on-the-wire.md) wrote by hand for labels and
devices, given by the document, so there is one wire shape, one engine and
one set of tests (r11). What a record is travels as `type` in a header
sealed in front of the document's bytes, so `kind` says only checkpoint or
delta. An account record is tiny, so its checkpoint carries its history
rather than a horizon's worth of it — until a write cuts it. The
checkpoint that follows a cutting write carries the state alone, its push
is marked `cuts_history` so the server keeps it as that record's only
checkpoint, and every device rebuilds the record from it, replaying the
changes the cut does not hold. The horizon stays a note's.

Two reasons make a write cut:

```yaml
removes a name (r13):
  - deleting a label for good
  - renaming a label
  - renaming a device
meets a rename in a rebuild (r14):
  - moving a label to the trash
  - taking a label out of the trash
  - creating a name a label in the trash has, which brings it back
```

A cut costs each other device one rebuild and one more pass. A label set
is a handful of entries, so the second list is cheap; a create of a new
label, and every other write, still goes as a delta.

**An exit flush sends no cutting write as a delta.** A checkpoint needs a pull
in the same sync (r12), and an exit flush after a recent pull sends
without one. It therefore seals nothing of a record owing a cut: the
edit waits on the device, owing, and the next pass that pulls sends it
as the cut. Sent as a delta, it would meet another device's change of
the same label in the map's merge (r14). The rest of the flush is
unchanged.

## Cost accepted

A number in the middle of the design: the horizon decides how far behind
a device may be and still merge, how much deleted text a document
carries, and how far history reaches offline. A device further behind
forks. Checkpoint and compaction policy are two more numbers. The server
gains a column, a read shape, a refusal and a compaction inside the push
that stores a checkpoint, and its sync slice is small.

## To change

The horizon and the checkpoint policy are numbers in the core and the
server. Dropping deltas for full state is a client change alone. Dropping
the CRDT is [ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md) over
again.

## Relations

Refines [ADR-0012](0012-blind-append-only-log.md) with one plaintext
column and a compaction the log's blindness permits.
Refines [ADR-0016](0016-snapshot-cadence-and-retention.md): the cadence
and the written-down schedule stand, retention becomes a window.
Refines [ADR-0018](0018-records-on-the-wire.md): every record's rows are
deltas and checkpoints, and a map document is the per-entry merge.
Refines [ADR-0024](0024-unapplicable-records-are-quarantined.md): a delta
that never can be applied is what quarantine holds — except a delta
written before a cut of its record, which is let go rather than held: the
device that wrote it still holds the history it was written against and
replays it after its own rebuild, where quarantine would freeze the record
on every other device for good.
Refines [ADR-0027](0027-fork-detection-and-resolution.md): keep-both
survives as the horizon fallback, and the parent inside the payload
becomes the document's own version vector. The copy is made from the
device's own document of the note, history included, so nothing it
shows is stored only under the original's record, and deleting the
original for good takes nothing from it.
Refines [ADR-0028](0028-outbox-gate.md): the gate has no stale-parent
reason, and its outbound freeze keeps a checkpoint from claiming a row it
lacks.
Refines [ADR-0034](0034-attachments-are-a-list-on-the-note-record.md): the
list is a set in the document's metadata, still outside the text.

Supersedes [ADR-0002](0002-notes-sync-as-whole-snapshots.md): operations
cross the wire after all, as a CRDT's, which is what that record said an
editor's could not be. Supersedes
[ADR-0011](0011-one-snapshot-per-note.md): a note is still one record with
no discriminator the server groups by, but its rows are no longer each a
whole snapshot. Supersedes
[ADR-0030](0030-versions-arriving-under-a-live-editor.md), whose hold has
no job when the arriving version merges.

Depends on [ADR-0001](0001-server-never-reads-note-content.md), whose
blindness is why the server folds nothing and why `kind` is the most it
may read, and on [ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md),
without whose document there is nothing to export a delta from.

## Revisions

- **2026-10-19** — The copy's register naming the note it was made of is
  `copy_of` ([ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md)'s
  fields, RFC025).

- **2026-10-18** — A trash, a restore and a create that brings a trashed
  label back cut the labels record (`B235`, r14), though they remove no
  name: the outcome the maintainer chose for a label renamed on one
  device and trashed on another (`RFC016`, `RFC024`;
  [ADR-0018](0018-records-on-the-wire.md) r6) is reached only where the
  two changes meet in a rebuild, and a write that cuts is what makes the
  device that syncs later rebuild. For the same reason an exit flush that
  may not seal a checkpoint holds a record owing a cut back for the next
  pass instead of sending its edit as a delta. The rebuild hands the
  record's view the value it started from beside its own, so the labels
  merge their name and state one by one. "Every record is a document"
  lists the writes that cut and the reason for each.

- **2026-09-26** — Where a waiting delta waits (r7, re-derived). A
  document keeps a waiting import only while it is in memory: what a
  device stores is the document's snapshot of what applied, which
  leaves a waiting import out, so "waits in the document" does not hold
  for a record read from its stored row. And a delta does wait in the
  ordinary course: one another device pushed between a writer's pull and
  its checkpoint survives below the checkpoint (r12), and every device
  that has not read it yet reads it before the history it depends on.
  So the delta waits beside its record, sealed, in the transaction that
  moved the cursor past it, and is imported again whenever a row of the
  record applies; a record of which nothing has applied stores no
  document. It is not a quarantine hold and freezes nothing, but a
  device does not checkpoint or compact a record while a delta of it
  waits. The mechanism is in
  [`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md).

- **2026-09-21** — What "may not stay readable" reaches, on the device
  (task `T024`). The cut takes the name out of the record's history and
  the server's rows. On the device it takes it out of the database file
  at once and out of the write-ahead log beside it at the end of the
  next sync pass: SQLite hands a freed page back zeroed
  (`secure_delete`), and the log goes on carrying what that page held
  until it is emptied. So the promise r13 makes holds of both files, one
  pass later — five seconds, or the next start if the process ended
  first. The mechanism and its window are in
  [`core/doc/architecture/storage.md`](../../core/doc/architecture/storage.md),
  and [ADR-0016](0016-snapshot-cadence-and-retention.md) carries the
  same checkpoint as what bounds the durability window.

- **2026-09-17** — An account record's history is cut by the write that
  removes a name (`B037`): a checkpoint marked `cuts_history`, the server
  keeping it as that record's only one, and every device rebuilding from
  it (r13).

- **2026-09-17** — Built for every record in `F098`: a checkpoint once the
  deltas since the last one weigh what it does, a note's checkpoint and
  local history cut at a ninety-day horizon in the core, and the copy a
  device behind it makes.

- **2026-09-17** — The scope is every record, the maintainer's decision
  (r10, r11), and r8 is removed with it.
  Built in `F101` as the server stores it — `kind` on the row, compaction
  by a position the push carries and never stores, and the
  `pulled_through_seq_behind_checkpoint` refusal (r12) — with the settings
  record the first type; notes and the horizon are `F098`'s.
