# ADR-0002: Notes sync as whole snapshots, not editor operations

- **Status:** Accepted
- **Decided:** 2026-07-30 (revised 2026-08-01)
- **Detail:** [`doc/architecture.md`](../architecture.md)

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

## To change

A protocol change on both sides plus the conflict algorithm that was
avoided. Do not reach for it before there is a concrete problem snapshots
cannot solve.

## Revisions

- **2026-08-01** — Retitled from "Documents sync as whole snapshots". The
  original assumed a note-domain change log alongside the document snapshot
  log; there is now one snapshot covering the whole note, per
  [ADR-0011](0011-one-snapshot-per-note.md). Added the note that e2ee is not
  what costs us OT, since that trade was raised and rejected.
- **2026-08-01** — Removed the claim that the server can compact superseded
  snapshots. Full history is a product requirement; see
  [ADR-0016](0016-snapshot-cadence-and-retention.md).
