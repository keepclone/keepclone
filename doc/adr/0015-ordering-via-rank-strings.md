# ADR-0015: Note ordering is client-side rank strings

- **Status:** Accepted, partly built; no manual reordering yet
- **Decided:** 2026-08-01
- **Implementation:** [`frontend/lib/core/util/rank_between.dart`](../../frontend/lib/core/util/rank_between.dart)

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
after GC. It is a rare, explicit maintenance action holding the account's
advisory lock — never something that runs opportunistically.

Dropping rows out from under a device whose cursor is behind is safe in this
specific case because the replacement is content-identical apart from the
rank.
