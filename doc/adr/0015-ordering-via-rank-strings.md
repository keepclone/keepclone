---
id: ADR-0015
kind: decision
title: Note ordering is client-side rank strings
area: system
status: accepted
built: partial
built_note: >-
  minting, the manual order and the drag that writes it all ship; the
  rebalance in "Rebalancing" is not built and no task exists for it;
  "Every note has a rank" is not built either: the core's rank is
  optional, and a pulled note without a valid one is admitted (T112)
decided: 2026-08-01
revised: [2026-10-03]
rationale:
  - id: r1
    kind: logical
    claim: >-
      `rankBetween(prev, next)` inserts between two items in effectively
      O(1) instead of renumbering the tail. That matters more here than
      usual: every reordered note rewrites its whole snapshot, so integer
      ranks would turn one drag into a re-upload of the entire list.
  - id: r2
    kind: logical
    claim: >-
      Bootstrap needs no server-side ordering. A new device pulls the
      latest snapshot per note by `seq` as a best-effort order and sorts
      locally once the payloads are decrypted.
  - id: r3
    kind: empirical
    claim: >-
      Rank strings grow about one character every fourth insertion in the
      worst case, so a rebalance is eventually worth doing — and it is
      expensive here, because it touches every note and re-uploads every
      body.
  - id: r4
    kind: preference
    owner: user
    claim: >-
      Every note has a rank, as a guarantee of the data model rather
      than a case every reader handles: the rank is a type only a rank
      the core can mint against fills, so each path that creates a note
      must write one, and a pulled note without one is a bug, logged as
      an error and held, never repaired.
alternatives:
  - name: Integer ranks renumbered on insert
    rejected_because: >-
      Under one snapshot per note a single drag would re-upload the whole
      list.
  - name: Server-side ordering
    rejected_because: >-
      The server never learns the order. A new device orders by `seq`
      until it can decrypt, then sorts locally by whichever key the user
      prefers.
  - name: Admit a note without a rank, first in the order until a drag places it
    rejected_because: >-
      Every reader of the order keeps a second case for good, and the
      core itself made such notes beside a rank it cannot mint against.
  - name: Read a missing rank as a stand-in at the view, writing nothing
    rejected_because: >-
      The stored note still breaks the rule, so every reader has to
      apply the same stand-in, which is the second case again.
  - name: Give a pulled note without a valid rank one at intake
    rejected_because: >-
      Only a writer other than this core can produce such a note, and
      none exists; repairing it is a write no command asked for, sent
      back from every device, and a second rule beside every other
      field of the note, where a broken note is a bug to see, not to
      hide.
depends_on:
  - ADR-0024
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0015
binds:
  - core/crates/keepclone-document/src/rank.rs
  - core/crates/keepclone-core/src/application/**
  - core/crates/keepclone-core/src/account/notes.rs
  - core/crates/keepclone-sync/src/fork.rs
  - mobile/lib/notes/list/drag/**
---

# ADR-0015: Note ordering is client-side rank strings

Manual note order is a lexicographic rank string stored in the note's
metadata, inside the payload. The server never learns the order.

## Why

`rankBetween(prev, next)` inserts between two items in effectively O(1) by
finding a string that sorts between their ranks, instead of renumbering
every subsequent item. That matters more here than usual: under
[ADR-0011](0011-one-snapshot-per-note.md) every reordered note rewrites its
whole snapshot, so integer ranks would turn one drag into a full re-upload
of the entire list.

Bootstrap needs no server-side ordering either. A new device pulls the
latest snapshot per note by `seq` as a best-effort order, then sorts locally
once the payloads are decrypted — by rank, creation, or edit time as the
user prefers.

## Every note has a rank

A note carries a rank from the commit that creates it: a new note, a
conflict copy, a note an importer brings in, wherever each places it.
The rank is a type that only `rank_between` or a check of a stored
value can make, and the note's rank is not optional, so a path that
creates a note without one does not compile. Concurrent writes of the
register still leave one rank.

A pulled note whose rank is missing, or one the core would never mint
(empty, outside `a`-`z`, ending in `a`), can only come from a writer
other than this core, and none exists: it is a bug. It is logged as an
error and the record is held, as
[ADR-0024](0024-unapplicable-records-are-quarantined.md) holds any
record this device cannot apply; the note domain is what declares a
missing rank such a record. The person does not see that note, or its
newer versions, until the bug is fixed.

The rule covers notes. A checklist line's rank stays minted lazily, as
[ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md) describes.

## Rebalancing

Rank strings grow about one character every fourth insertion in the worst
case, so a rebalance is eventually worth doing. It is expensive here: it
touches every note, and therefore re-uploads every body.

Treat it as a **history-preserving rewrite, not a new version**. Push the
rebalanced snapshots, then call `POST /sync/snapshots:purge` with the
superseded sequences, so history gains nothing and storage ends up lower
after GC. It is a rare, explicit maintenance action — never something that
runs opportunistically.

**No lock spans it, and none can.** This said the rebalance holds the
account's advisory lock, and nothing in the protocol lets a client hold one:
`SyncService.purgeSnapshots` does take it, through
`SnapshotsRepository.lockAccount`, but that is `pg_advisory_xact_lock` —
held for the duration of that one request's transaction and released with
it. The rebalance is therefore a sequence of ordinary requests, each
serialized on the account's lock server-side and none of them serialized
against the next. A device that pushes an edit between the rewrite and the
purge is a device whose edit lands normally.

Dropping rows out from under a device whose cursor is behind is safe in this
specific case because the replacement is content-identical apart from the
rank. Nor does a rebalance move any note in the Last edited sort: a
rank write leaves the edited time alone (ADR-0039 r22).

## Revisions

- **2026-10-03** — **Every note has a rank** (r4, "Every note has a
  rank"), the maintainer's call. The old client refused a
  note without one (F026); the core admitted one, stood it first, and
  made one itself beside a rank it cannot mint against, so every
  reader of the order carried a case the old rule said would not
  exist. The maintainer wants the rule kept by the type, an importer
  included, and a pulled note that breaks it treated as the bug it is,
  the same way as a note any other field of which is broken: no other
  build of this app exists, so only another program could write one.
  The alternatives considered move to `alternatives`.
