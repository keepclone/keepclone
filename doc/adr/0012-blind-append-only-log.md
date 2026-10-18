---
id: ADR-0012
kind: decision
title: The change log records only what the server must know
area: system
status: accepted
built: full
decided: 2026-08-01
revised: [2026-08-09, 2026-09-17, 2026-10-18]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The server may record what it observed, never what a client
      asserted — and then only when something actually depends on it.
      That is what leaves the row at seven columns with no device id, no
      timestamps and no record type; `kind` says only whether a row is a
      checkpoint or a delta, which the server needs to read and compact.
  - id: r2
    kind: logical
    claim: >-
      `seq` comes from a per-account counter allocated inside the push
      lock. A Postgres sequence burns numbers on a failed push and
      `max(seq) + 1` reissues numbers the moment a note is purged;
      contiguity is what makes the client's echo-suppression check exact.
  - id: r3
    kind: logical
    claim: >-
      A server-wide sequence would let any client infer total server
      activity from the gaps between its own pushes — a user-count and
      activity side channel on a hosted deployment.
  - id: r4
    kind: empirical
    claim: >-
      The 1 MiB ceiling is derived from sizes already settled rather than
      picked: a note at Keep's limit is ~43 KB of document JSON and
      reaches the server at roughly 60 KB after the envelope's base64url
      expansion, and attachments are deliberately not inlined.
    evidence: ../encryption.md
  - id: r5
    kind: logical
    claim: >-
      A timestamp on every write is a precise activity timeline — working
      hours, sleep schedule, timezone, holidays — and was the most
      sensitive non-content field in the schema. Order comes from `seq`,
      so nothing needs one.
alternatives:
  - name: A server-wide sequence
    rejected_because: >-
      It lets any client infer total server activity from the gaps
      between its own pushes.
  - name: A Postgres sequence for seq
    rejected_because: >-
      It does not roll back, so a failed push burns numbers and a
      rolled-back push elsewhere becomes indistinguishable from a
      concurrent write.
  - name: max(seq) + 1
    rejected_because: >-
      It walks backwards the moment a note is purged and reissues numbers
      already handed out.
  - name: Storing a checkpoint's pulled position on the row
    rejected_because: >-
      A dump would hold how far behind each writer was, row by row; the
      push needs the position once, to compact, and the pull cursor
      already told the server as much in transit.
  - name: Keeping a device id on the log row
    rejected_because: >-
      Nothing needs it. A client that drains pull before pushing never
      pulls its own writes back, and `client_change_id` is unique per
      account without qualifying by device.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0012
binds:
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - backend/src/main/resources/db/migration/V1__init.sql
  - doc/architecture/wire-contract.md
derives_from: [ADR-0001]
detail:
  - doc/architecture.md
---

# ADR-0012: The change log records only what the server must know

The change-log `sync_snapshots` is owned by `sync` domain
([ADR-0025](0025-backend-slices-own-their-tables.md)) and a row is:

```sql
seq, account_id, record_id, content_json, deleted, client_change_id, kind
```

No device id. No timestamps. No record type: `kind` is `checkpoint` or
`delta`, null on a tombstone, and says what `seq` already implied about
size, nothing about what a record is
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)). The guiding rule is that **the
server may record what it observed, never what a client asserted** — and
then only when something actually depends on it.

## Sequence: per-account, monotonic, allocated by a counter

`seq` comes from a counter column on `accounts`, incremented inside the
advisory lock `push` already takes.

- **Per-account**, because a server-wide sequence lets any client infer
  total server activity from the gaps between its own pushes — a user-count
  and activity side channel on a hosted deployment.
- **A counter, not a Postgres sequence.** A sequence does not roll back, so
  a failed push burns numbers; a counter rolls back with its transaction.
  Within one log no committed row's `seq` is ever reused, and allocation
  is contiguous; a restore from an older backup hands out again the
  numbers the lost log had used, which is what a restored log's identity
  is for ([ADR-0045](0045-a-restored-log-is-found-by-its-identity.md)).
- **Not `max(seq) + 1`**, which walks backwards the moment a note is purged
  and reissues numbers already handed out.

Contiguity is what makes the client's echo-suppression check exact: `push`
returns the range it occupied, and a client may advance its cursor straight
past its own writes when `firstSeq == cursor + 1`. With a burning sequence,
a rolled-back push elsewhere would be indistinguishable from a concurrent
write.

## What a push guarantees

Two properties the client has always depended on, stated here because they
were previously only true by implementation:

**Batch order is preserved.** Snapshots receive sequences in the order the
request lists them. The client sends its outbox oldest-first, so causal
order survives into `seq`, which is the order every device applies in.
Reordering a batch that carried two versions of one record would let the
older one win everywhere.

**A push is atomic per record, not per request.** The server groups a batch
by `record_id`; a group containing any invalid snapshot is rejected whole,
and the rest are stored, with the response naming the rejected groups. Per
record rather than per snapshot so that a version chain is never half
stored ([ADR-0028](0028-outbox-gate.md), which argues both the granularity
and why the whole request is no longer refused). Records are independent
here — nothing in apply reads across them — so a partial outcome is the
state an ordinary cursor scan already produces.

Contiguity survives both: the stored groups occupy one range allocated
under the account lock, so the echo-suppression check below stays exact.

## What a push may delete

**Compaction, inside the push that stores a checkpoint, and nothing
else.** A checkpoint push carries `pulled_through_seq`, the position its
writer had pulled through; in the same transaction the server deletes that
record's deltas at or below it and all but its three newest checkpoints.
The position is used and never stored. A push is refused for its record
alone when `kind` is missing or unknown, when a checkpoint lacks the
position or a delta carries one, when the position is negative, and when
it is below the record's newest stored checkpoint
(`pulled_through_seq_behind_checkpoint`). A position above the account's
`last_seq` refuses the whole push before anything is read: the log it was
taken in is one the server lost to a restore
([ADR-0045](0045-a-restored-log-is-found-by-its-identity.md)). No push
names the version it supersedes: every row merges, so the server checks no
claim about a record's head.

## A ceiling on `content_json`

A snapshot may carry at most **1 MiB**. A snapshot over that is refused —
its record's group is rejected with the field named, the rest of the batch
is stored — and nothing is truncated, because a server that cannot read an
envelope cannot shorten one either.

The log takes a row per version and puts **no limit on versions per record**,
so this one column is what decides whether an account can use a blind server
as free storage. Leaving it open while the account's wrapped keyring — the
one write that is naturally bounded — already carried a 16 KiB cap had the
asymmetry backwards.

The number is argued rather than picked:

- A note at Keep's ~20k character limit is **~43 KB** of document JSON, and a
  typical one ~1.5 KB ([ADR-0011](0011-one-snapshot-per-note.md)).
- The `aead-1` envelope adds base64url's ~4/3 expansion
  ([`doc/encryption.md`](../encryption.md)), so the largest legitimate note
  reaches the server at roughly **60 KB**.
- The account-scoped records are the other growth axis, and the widest of
  them is the labels record, which holds the whole label set as one map. Even
  an implausible thousand labels stays an order of magnitude below the
  ceiling.
- **Attachments are what would break that estimate**, and they are
  deliberately not inlined
  ([ADR-0014](0014-attachments-as-content-addressed-blobs.md)). That decision
  is what lets this ceiling be low enough to be worth having.

So 1 MiB refuses nothing a client would ever legitimately send, and refuses
the log being used as a general JSON store.

**It is a size check, not a format check.** The server still never looks
inside ([ADR-0001](0001-server-never-reads-note-content.md)), and this must
not become the place someone adds a "well, while we're measuring it" parse.

**It bounds a record, not an account.** A push may carry any number of
snapshots, and an account may hold any number of records, so total storage
stays unbounded here. Bounding the account — storage, request rate, traffic —
is a separate decision that only matters for a hosted deployment, and it is
not made yet.

## No device id

`pull` used to exclude the caller's own rows with `device_id <> :caller`.
It does not need to: a client that drains `pull` before pushing, and then
applies the contiguity check above, never pulls its own writes back. When
another device *did* interleave, the ack tells the client which sequences
were its own so it can drop them on arrival.

Idempotency no longer needs it either. `client_change_id` is a
client-generated UUID, so `(account_id, client_change_id)` is unique without
qualifying by device — the old constraint needed the device only because two
devices both numbered their local rows from 1.

Device identity still exists in the auth domain, where it is genuinely
required ([ADR-0003](0003-opaque-per-device-tokens.md)). It no longer leaks
into the change log.

## No timestamps

Order comes from `seq`. Retention and cleanup key off snapshot count and
byte totals, which are enough to flag a note for attention without knowing
*when* anything happened. Device liveness lives on the device row, which is
per-device rather than per-write.

A timestamp on every write is a precise activity timeline — working hours,
sleep schedule, timezone, holidays — and was the most sensitive non-content
field in the schema. Client-asserted times that the UI needs travel inside
the payload, where they are encrypted with everything else.

This also retires a wire-format hazard: Dart's `DateTime.toIso8601String()`
omits the offset for local times, which previously made a client with a
naive `DateTime` unparseable by the server.

## Cost accepted

- In the rare interleaved-push case a client downloads its own snapshot back
  once and discards it.
- Nothing in the log is human-readable, and there is no "when did this
  arrive" to debug with. `seq` ordering has to be enough.
- Tombstone GC needs per-device cursors on the device row, so the server
  cannot be entirely device-blind; it is only the *log* that is.

## Revisions

- **2026-10-18** — The server keeps one fact beside the log: which log an
  account's devices read, as a random identity in a table of sync's own
  ([ADR-0045](0045-a-restored-log-is-found-by-its-identity.md), `B163`).
  It is what this record asks of anything stored — something depends on
  it: after a restore from an older backup, a second device could not
  learn of the restore the first one found. It names no device and no
  time. `last_seq` "only grows" within one log; a restore is the one thing
  that makes it fall, and a position above it is how a device shows one.

- **2026-09-17** — The row gains `kind`, and a checkpoint push carries a
  pulled position it compacts by and never stores (`F101`,
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).
  Compaction behind that position is the one deletion a push makes, and
  no push carries a per-record expected `seq`.

- **2026-08-12** — Per-record atomicity is built (task `F043`).

  `SyncService.push` walks the batch once in request order and steps over
  the records it refuses, so order preservation is exact rather than
  approximate: an interleaved batch keeps its full request order, not
  merely the order within each record. The refusals are named in the
  response — `rejected: [{client_change_id, field, reason}]` — and the
  status stays 200, because part of the request succeeded. Snapshot
  validation moved out of `@Valid` at the binding edge and into the service
  to make that possible; bean validation can only refuse a whole request.

- **2026-08-09** — The push contract says what it guarantees.

  Order preservation and per-record atomicity were added above. The first
  changes nothing: request order has always become `seq` order, and it is
  written down now because the client depends on it and no test pinned it.
  The second is a real change, argued in
  [ADR-0028](0028-outbox-gate.md) — a batch used to be refused whole when
  any snapshot in it failed validation, so one record the server would
  never accept blocked every other record's delivery indefinitely. The
  size ceiling above is the first rejection reachable in practice, which
  is why its wording changed with this.

- **2026-08-01** — `note_id` renamed to `record_id`
  ([ADR-0018](0018-records-on-the-wire.md)). No behavioural change: the
  server never knew what a note was, so the column was claiming knowledge it
  did not have. Everything else here — the per-account counter, contiguity,
  the absence of device id and timestamps — applies to every record kind
  unchanged, which is what made the generalisation cheap.
- **2026-08-06** — `content_json` gained a 1 MiB ceiling. Nothing already
  decided moves: the row keeps its six columns, the server still reads
  nothing, and the ceiling is derived from sizes ADR-0011 and ADR-0014
  already settled rather than from a new judgement about content.
