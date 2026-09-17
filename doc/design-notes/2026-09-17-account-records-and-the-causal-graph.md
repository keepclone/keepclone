# Account records on a causal document, and the cut it forces

- **Area**: system
- **Date**: 2026-09-17
- **Occasion**: `B037` — a name deleted for good staying readable in the
  labels record's history

## The question

[ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)'s
`r10` makes every record a CRDT document, labels, settings and device
names along with notes; `r11` supports it — a map document merges per key,
which is the per-entry merge
[ADR-0018](../adr/0018-records-on-the-wire.md) had specified by hand for
labels and devices, so one wire shape, one engine and one set of tests
serve every record rather than two sync paths.

The narrower question is what part of the document model the account
records actually use, and what they carry without using.

## What the document buys them

- **The per-key merge.** Two devices setting different keys both keep
  theirs; two setting the same key converge on one value, everywhere, with
  no rule written per record type.
- **Order by Lamport clock, not by a writer's wall clock.** No account
  record compares a physical timestamp, so a device whose clock is hours
  off cannot win every conflict it takes part in.

## What it costs

A Loro document's dependencies are **document-wide frontiers, not
per-key**: an operation touching one label causally depends on everything
its writer had seen, whichever key that was about. So a name cannot be
taken out of the history on its own — excising one key's operations leaves
a graph that can no longer place *any* concurrent operation, because what
was removed is what the rest points at.

The only move left is the whole-record one, and it is the one
[`history.md`](../architecture/history.md) describes: cut the history at a
frontier, keep the state, delete every row behind the cut, rebuild every
device from it, and let a device further behind lose the changes the cut
does not hold. It is sound, and it is much larger than the thing it
removes.

## The design that would not have this property

Per-key last-writer-wins registers, each stamped with a Lamport clock, and
no causal graph at all. It keeps both of the properties above — the
per-key merge and the independence from wall clocks — and makes this class
of bug impossible: dropping one key's data becomes a local operation on
that key, with no cut, no rebuild and no rows dropped from a device that
was behind.

Its cost is exactly the one `r11` rejects: a second sync path for account
records, with its own wire shape, engine and tests.

Replay-built checkpoints are the same shape of trade, weighed in
[the peer-id note](2026-09-17-the-identity-a-change-carries.md).

## Not taken: a comparator that recovers intent

Where a tie-break discards a concurrent write, no comparator recovers the
writer's intent as well as not choosing at all does — saying that two
devices disagreed and keeping the loser retrievable. That is an affordance
over the merge, in the client, and needs no change to the CRDT.

## Outcome

```yaml
principles: none
decisions: none — the cost is named here, not paid
tasks: none

still_open:
  - whether the second sync path is worth what it would buy. It is not
    being paid now: B037 is fixed and shipped, and reopening means a new
    decision record, a rewrite of both account records' sync and a
    migration, for a class of bug seen once. This note exists so that a
    second occurrence has the reasoning to hand instead of finding it
    again.
```
