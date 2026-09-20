---
id: ADR-0015
kind: decision
title: Note ordering is client-side rank strings
area: system
status: accepted
built: partial
built_note: >-
  minting, the manual order and the drag that writes it all ship; the
  rebalance in "Rebalancing" is not built and no task exists for it
decided: 2026-08-01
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
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0015
binds:
  - frontend/lib/core/util/rank_between.dart
  - core/crates/keepclone-document/src/rank.rs
  - core/crates/keepclone-core/src/application/**
  - frontend/lib/notes/domain/note_sort_order.dart
  - frontend/lib/notes/domain/note_service.dart
  - frontend/lib/notes/data/note_repository.dart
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
rank.
