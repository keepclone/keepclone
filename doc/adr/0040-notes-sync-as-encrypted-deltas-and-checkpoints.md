---
id: ADR-0040
kind: decision
title: Notes sync as encrypted CRDT deltas with checkpoints; the log stays blind and linear
area: system
status: accepted
built: none
decided: 2026-09-16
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
      The compare-and-swap and the outbox gate's stale-parent hold have
      no job for notes.
  - id: r3
    kind: logical
    claim: >-
      A blind server cannot fold deltas, so a fresh device would replay a
      note's whole log. A checkpoint, the full state, every so many
      deltas or at a size ratio, lets fetch return one checkpoint and the
      tail after it. It costs one plaintext `kind` per row, which says
      nothing seq did not.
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
      recovery window rather than a history: checkpoints are kept to a
      depth and deltas behind the newest retained checkpoint are
      compacted, which a blind server can do because `kind` is plaintext.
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
      A delta whose dependency has not arrived waits in the document for
      it; one that never can be applied is quarantined (ADR-0024).
      Neither stalls the loop.
  - id: r8
    kind: logical
    claim: >-
      Labels, settings and device names stay plain records with
      last-writer-wins, as ADR-0018 has them. None of them is a document,
      and a register per field is enough.
  - id: r9
    kind: preference
    owner: user
    claim: >-
      Deltas with checkpoints over full state per push, and a
      ninety-day horizon as the default.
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
  - frontend/lib/sync/**
  - frontend/lib/notes/domain/note_snapshot.dart
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - doc/architecture/records.md
  - doc/architecture/wire-contract.md
  - doc/architecture/sync-loop.md
  - doc/architecture/history.md
detail:
  - doc/architecture.md
  - doc/design-notes/2026-09-16-one-core-thin-shells.md
---

# ADR-0040: Notes sync as encrypted CRDT deltas with checkpoints

What crosses the wire for a note is the encrypted delta since this
device's last push, and every so often the encrypted full state instead,
a checkpoint. The server's log stays append-only, blind and linear;
`seq` still orders it and a cursor still reads it. A new device fetches a
note's latest checkpoint and the tail after it, not its history.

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

The one thing added is `kind`, checkpoint or delta, in the plaintext
envelope beside the record id. The server reads it for two purposes and
no other: to answer a fetch with one checkpoint and its tail, and to
compact. It learns nothing new from it. It already sees every push and
its size, and [ADR-0041](0041-note-payloads-are-padded.md) is what keeps
the size from saying more than it did.

## What the client does differently

The outbox still holds what this device owes, and the five-second cadence
and the exit hold still decide when a row is written. What the row carries
is a delta exported from the document since the version last pushed, or a
checkpoint when the policy says so. On pull, a delta is imported into the
document; if it depends on one that has not arrived, the document keeps
it until it does. A concurrent push is never refused, so the gate's
stale-parent reason has nothing to hold for notes.

The one case that does not merge is a device behind the horizon. The
client compacts a document's deleted content before a horizon, ninety
days by default, and a delta whose dependencies were compacted cannot be
imported. That device's edit becomes a copy carrying `forked_from`, the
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
reaches past the horizon, and compacts deltas behind the newest retained
checkpoint. It can do that blind because `kind` is plaintext and it never
has to judge a version. The cadence is unchanged: five seconds of quiet,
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

## What stays a plain record

Labels, settings and device names are records with last-writer-wins and
one live row each, as [ADR-0018](0018-records-on-the-wire.md) and
ADR-0016's second retention rule have them. None is a document, and none
gains a `kind`: their one row is its own checkpoint.

## Cost accepted

A number in the middle of the design: the horizon decides how far behind
a device may be and still merge, how much deleted text a document
carries, and how far history reaches offline. A device further behind
forks. Checkpoint and compaction policy are two more numbers. The server
gains a column, a fetch shape and a compaction job, and its sync slice is
small.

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
Refines [ADR-0018](0018-records-on-the-wire.md): a note is the one kind
whose rows are deltas; the other kinds are unchanged.
Refines [ADR-0024](0024-unapplicable-records-are-quarantined.md): a delta
that never can be applied is what quarantine holds.
Refines [ADR-0027](0027-fork-detection-and-resolution.md): keep-both
survives as the horizon fallback, and the parent inside the payload
becomes the document's own version vector.
Refines [ADR-0028](0028-outbox-gate.md): the gate loses its stale-parent
reason for notes and keeps every other.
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
