# The identity a change carries, and what a fresh one per session costs

- **Area**: system
- **Date**: 2026-09-17
- **Occasion**: `B038` — a peer id minted afresh on every load that writes

## The question

Loro stamps every operation with a **peer id**, and the word claims a
replica with continuity: a device, whose successive changes are one
writer's. In this codebase it is not one. `set_peer`
(`core/crates/keepclone-document/src/loro/map_record.rs`,
`core/crates/keepclone-document/src/loro/document.rs`) is documented as
the affordance that fixes an id so a test can run both orders of a tie,
and it has no production caller — the two in-crate uses carry an
existing peer through a cut, they do not choose one. So each `LoroDoc`
draws a random id, and a device mints a new one on every load that
writes. The question is what that costs, and what a durable identity
would cost instead.

## What it costs

A probe on the real engine path, N edit sessions against one record:

| N edit-sessions | VV entries | local bytes | after a B037 cut | VV after cut |
|---|---|---|---|---|
| 10 | 10 | 779 | 434 | 10 |
| 100 | 100 | 6 077 | 1 575 | 100 |
| 1000 | 1000 | 62 350 | 21 325 | 1000 |

Exactly linear, one entry per edit session — a read-only load mints
nothing, and neither does a `set` writing the value a key already holds.
About 62 B per peer locally, 21 B per peer surviving a cut, 29.5 B per
peer in a note's pushed checkpoint.

Nothing reclaims a peer: a `B037` cut drops the operations and carries
the peer set through unchanged, and a note's horizon compaction does the
same. The version vector rides inside the sealed blob, so every dead
peer is bytes on every push and pull, and bytes the server stores for as
long as the record exists.

## The frame this is measured against

The promise is an open, transparent, end-to-end encrypted,
privacy-friendly alternative to Google Keep. A fix that trades privacy
for bytes is measured against that promise, not against convenience — so
the cheapest option is not automatically the right one, and the most
private one still has to earn its machinery.

## Five ways to bound it, and how each fell

- **Leave it.** Unbounded linear growth, never reclaimed, paid on every
  checkpoint push and pull and held on the server for good.
- **Truncate at a cut.** Measured and dead: the version vector survives
  a cut intact.
- **Rotate more slowly** — a peer per day rather than per launch. Buys
  roughly 3x and stays unbounded.
- **Replay-built checkpoints.** Re-issue a record's current state as
  fresh operations instead of exporting the document, so the
  checkpoint's version vector is size 1 and every historic peer id
  leaves that record. Strongest on privacy, and it loses on two counts.
  It works only where history is disposable, so it bounds the account
  records and leaves notes growing. And it is a second sync mechanism to
  learn and maintain — the same shape of trade the
  [causal-graph note](2026-09-17-account-records-and-the-causal-graph.md)
  weighs for per-key registers — bought with a privacy win that is
  already spent once the exposure is accepted anywhere.
- **A stable peer id per device.** The decision. One durable identity
  bounds every record, notes included; it is the smallest change, as a
  required constructor parameter rather than a setter, so no operation
  can be stamped before the identity exists; it restores the semantics
  the word claims, for any future feature that reasons per device; and
  it makes a tie-break attributable to a device, so it can be explained
  rather than merely happening.

## What a stable peer id exposes

A durable per-device pseudonym inside every operation, permanently. The
server never sees it — it is inside the ciphertext
([ADR-0001](../adr/0001-server-never-reads-note-content.md)) — so a
server breach does not expose it. It bites where an attacker holds both
the account's keys and the data: there it reveals historic device count
and usage, including devices the user deleted and believes are gone.
That last part is what makes this a promise question rather than a
volume question — the same axis `B037` worked on.

It is accepted, because key or device loss is already inside the risk a
user takes on by syncing at all, and because once the exposure is
accepted for any record there is nothing further to buy by avoiding it
on a subset, only machinery to maintain. Derivation is per account and
never from a global device identifier, so one device is not correlatable
across accounts.

## What the export carries instead

A backup is immutable and never merged, so CRDT metadata has no function
in it. An export carries what the product shows — full document state
per history entry — not the operations behind it, which keeps peer ids
out of the file by construction rather than by a trade-off inside the
format. Two questions follow, and belong to `F045`: whether history
belongs in an export at all while the app offers no history view, and
how a restore seeds a record that can still merge afterwards
(`Labels::replay` and `Devices::replay` are the precedent).

## Outcome

```yaml
principles: none
decisions: none — the trade is weighed here; B038 pays it
tasks:
  - B038  one peer id per device per account, not one per edit session
  - F045  two questions added: whether an export carries history at all,
          and how a restore seeds a mergeable record
records:
  - doc/security.md, "Known residuals" — the per-device pseudonym an
    attacker holding both keys and data can read, written before
    release rather than after; owed by B038
  - a `trap:` on the derivation, so a later tidy-up does not
    re-randomise it as an apparent oversight; owed by B038
  - with it the honest limit: deleting a device can never remove its
    traces from notes, because horizon compaction leaves the version
    vector intact, so a UI implying otherwise would lie

still_open:
  - the derivation function, pending confirmation of Loro's accepted
    peer-id range
```
