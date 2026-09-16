---
id: ADR-0002
kind: decision
title: Notes sync as whole snapshots, not editor operations
area: system
status: superseded
built: full
decided: 2026-07-30
revised: [2026-08-01, 2026-08-09, 2026-09-16]
rationale:
  - id: r1
    kind: logical
    claim: >-
      An operation only means something against the exact document state
      that produced it. Two devices editing offline produce operations
      whose positions no longer refer to anything real; a snapshot is
      self-contained, so applying one never depends on what the receiver
      did meanwhile.
  - id: r2
    kind: empirical
    claim: >-
      AppFlowy itself reconciles concurrent editing with a separate Rust
      CRDT rather than with editor transactions, so the editor's own
      operation stream was never going to be the merge mechanism.
  - id: r3
    kind: logical
    claim: >-
      Dropping end-to-end encryption would not buy operational
      transformation. OT is weeks of work whether or not the server can
      read content, and for one user's devices it buys little over
      last-write-wins, so the two questions are independent.
  - id: r4
    kind: logical
    claim: >-
      The accepted cost is bounded by other decisions rather than by
      hope: full history keeps a losing write recoverable, and fork
      detection later retired the silent loss altogether.
alternatives:
  - name: Operational transformation or a CRDT over editor operations
    rejected_because: >-
      It is the conflict algorithm this project deferred. Positions from
      an offline device no longer refer to anything real, and reconciling
      them is weeks of work that AppFlowy does in a separate Rust CRDT
      rather than in the editor.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0002
binds:
  - frontend/lib/sync/**
  - frontend/lib/notes/domain/note_snapshot.dart
  - doc/architecture/wire-contract.md
detail:
  - doc/architecture.md
---

# ADR-0002: Notes sync as whole snapshots, not editor operations

What crosses the network is a whole-note snapshot. AppFlowy transactions
stay local, driving undo/redo and deciding *when* to queue.

## Why

An operation only means something against the exact document state that
produced it. Two devices editing offline produce operations whose positions
no longer refer to anything real, and reconciling that is OT or a CRDT — the
thing this project explicitly deferred, and which AppFlowy itself solves
with a separate Rust CRDT rather than with editor transactions.

A snapshot is self-contained: applying one never depends on what the
receiver did meanwhile, and last-write-wins is well defined.

Note that dropping end-to-end encryption would *not* buy operational
transformation. OT is weeks of work regardless of whether the server can
read content, and for a single user's devices it buys little over
last-write-wins. The two questions are independent; see
[ADR-0005](0005-end-to-end-encryption-is-always-on.md).

## Cost accepted

More bytes per sync than a diff would use, and concurrent edits to one note
lose one side under last-write-wins. Because full history is retained
([ADR-0016](0016-snapshot-cadence-and-retention.md)), the losing side is
recoverable rather than destroyed.

*The concurrent-edit half of this cost was retired on 2026-08-09:*
[ADR-0027](0027-fork-detection-and-resolution.md) *detects the fork
client-side and keeps both sides. Whole snapshots stand unchanged.*

## To change

A protocol change on both sides plus the conflict algorithm that was
avoided. Do not reach for it before there is a concrete problem snapshots
cannot solve.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md).
  Operations cross the wire after all, as a CRDT's deltas, which is the one
  kind of operation r1 does not describe: a CRDT's commute where an
  editor's positions refer to a state the receiver no longer has. The
  reasoning here was right about editor transactions and stays as the
  record of why they were never the merge mechanism.

- **2026-08-01** — Retitled from "Documents sync as whole snapshots". The
  original assumed a note-domain change log alongside the document snapshot
  log; there is now one snapshot covering the whole note, per
  [ADR-0011](0011-one-snapshot-per-note.md). Added the note that e2ee is not
  what costs us OT, since that trade was raised and rejected.
- **2026-08-01** — Removed the claim that the server can compact superseded
  snapshots. Full history is a product requirement; see
  [ADR-0016](0016-snapshot-cadence-and-retention.md).

- **2026-08-09** — The accepted cost narrowed: silent loss under
  last-write-wins is no longer accepted.
  [ADR-0027](0027-fork-detection-and-resolution.md) detects concurrent
  edits before they push (a causal parent in every payload, checked at the
  outbox) and resolves per kind — for notes, by keeping both sides. What
  this decision chose remains chosen: whole snapshots, no OT, no CRDT.
  Fork *detection* is not the conflict algorithm this ADR avoided — merging
  operations is; detection is a comparison of two ids.
