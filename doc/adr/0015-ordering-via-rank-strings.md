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
  "Every note has a rank" is not built either: a note can lack one,
  and the core repairs none at intake (U023)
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
      than a case every reader handles: each path that creates a note
      writes one in the commit that creates it, and the core gives one
      to a pulled note that arrives without a rank it can mint against.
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
  - name: Hold a note without a rank as a record that cannot be applied
    rejected_because: >-
      The person loses sight of a note over its place in one order.
depends_on:
  - ADR-0039#r22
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
The core is the only writer of notes, so this holds for every note it
writes, and concurrent writes of one register still leave one rank.

A pulled note can break it only if another program wrote it. A note
whose rank is missing, or one the core would never mint (empty, outside
`a`-`z`, ending in `a`), is given a rank before every ranked note
when the pull is applied. That is a write
no command asked for, sent back once from each device that pulls the
note, all of them converging on one rank. It costs nothing in any other
sort only because a change of place is not an edit
([ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md) r22).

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
  exist. No other build of this app exists, so only another program
  can write such a note; the maintainer wants the rule kept in the
  data model, an importer included. The alternatives considered move to
  `alternatives`.
