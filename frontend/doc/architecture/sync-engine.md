# The sync engine

The protocol, the cursor rules and the conflict model are in the root
[`doc/architecture.md`](../../../doc/architecture.md). What's client-specific:

```
SyncEngine.flush()
  -> BlobService.deletePending     the blobs this device's acts deleted
     (AccountStorage.freed         read now, if any delete was answered)
  -> replay quarantined_records    retry what earlier passes could not apply
  -> SyncTransport.pull(cursor)    drain first, then
  -> AccountStorage.mayAddBytes    no push while the account is full
  -> gate the outbox               release a record's rows, or hold them
  -> SyncTransport.push(snapshots, naming what each record supersedes)
                                   the ack says what it stored and refused
  -> advance and persist the cursor
     (AccountStorage.refused       read, if the push met account_full)
  -> purge superseded versions, then finished records
     (AccountStorage.freed         read now, if either purged anything)
```

**The one blob step sits first, and uploads are not here at all.** Deletes
go before anything is replayed, pulled or pushed: on an account at its
storage limit the push of an edit adds a version, so the room a removed
picture frees has to be free before that push asks for any, and nothing a
delete needs is learnt from the pull. It is a callback rather than a
dependency: the engine drives the order of a flush and owns none of what
runs in it. **Bytes move on a pass of their own**, `AttachmentTransfers`,
which the scheduler starts beside each flush: a note is pushed as soon as it
is written, and an upload of ten megabytes holds no edit back
([`attachments.md`](attachments.md#transfers-beside-the-flush),
[`sync-scheduler.md`](sync-scheduler.md)).

## A full account pauses the push and nothing else

**One state of the session's account, which the engine and the transfer
pass share** (`AccountStorage`, `sync/domain/account_storage.dart`;
[ADR-0028](../../../doc/adr/0028-outbox-gate.md) §3). A push whose `rejected`
list names `account_full` holds nothing: the row stays queued, and once the
push's bookkeeping is written the storage is refused — full, and read for a
baseline. An upload answered 507 `account_full` does the same from the
transfer pass. While full, nothing that adds bytes goes out: no push and no
upload. The deletes, the pull, the gate and both purges run as ever, because
the server never refuses what frees
([ADR-0035](../../../doc/adr/0035-an-accounts-storage-is-bounded.md) §4).

**Storage is read at these moments and no others:**

```yaml
while_full:
  - right after the refusal          the baseline, never counted as room
  - right after this device frees    a delete answered, or a purge sent,
                                     so the same flush's push sees the room
  - once a minute otherwise          asked at every flush's push step,
                                     whatever is queued, so space freed on
                                     another device is noticed all the same
  - on "Sync now", and when the sync screen opens
while_not_full:
  - on "Sync now", and when the sync screen opens
```

**Room is less stored than the baseline, a higher limit, or no limit.** Any
room below the limit would not do: a write that does not fit would go out
and be refused again at every check. A read that does not come back —
unreachable, a timeout, a 5xx, an answer in another shape — changes nothing
and throws nothing, so it cannot fail the flush for a reason that is not
its; a refused session is rethrown as everywhere else. The state is in
memory and per session, so a launch finds out on its first refused write.

**The read after a refusal waits for the push's bookkeeping.** It reaches the
server, and a session refused there must not leave a delivered row forgotten
with its version unremembered.

**The domain tables are primary, and the client keeps no local change log.**
`notes`, `documents`, `labels` and `settings` are written through their
services; a snapshot is assembled *from* those rows at flush time, never
the other way round. History lives on the server
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)), so there
is nothing local to replay — a pulled record is applied and discarded.

**Pull before push is load-bearing, not tidiness.** A device that hasn't
caught up ships a stale body inside its next metadata write and reverts
someone else's typing.

**What cannot be applied is held, and the replay is why it comes first.**
A version that would not open, or opened and could not be read, goes into
`quarantined_records` keyed by `seq`
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)), and
every flush walks that ledger before it pulls, so a repair lands ahead of the
versions that follow it. A record's chain stops at its first failure: the
versions after it stay held even where they would apply on their own, because
putting a later state on a record whose earlier one is missing drops entries
for a kind that merges. Every retry is one `SyncTransport.reopen` and no
network, which is what makes retrying on every flush the cheap answer to
"which event changed the answer".

**Every payload declares which generation wrote it, and the reader acts on
that rather than on hope**
([ADR-0026](../../../doc/adr/0026-payload-format-versioning.md)).
`PayloadFormat` reads `format`, `min_read` and `min_write` out of the
envelope — required on every payload, so a missing one is `malformed-envelope`
and is held — and `rungFor` compares them against the generation the *kind's*
decoders were written for, which each `RecordHandler` declares. `RecordGateway`
resolves the rung before the domain is asked anything, because the rung is
what says whether asking is safe. Three of the four apply; the fourth throws
`newer-payload-generation`, which is an ordinary `UnreadableRecord` and so
lands in the same ledger, retried on every flush and released by the upgrade
that raises the number it was compared against.

**What the two degraded rungs cost is paid on the way out, not on the way
in.** `SyncEngine` writes what each applied version declared into
`applied_record_formats` — a sparse table, a row only where there is
something to remember. It keeps two things with one lifetime: the `min_write`
the writer set, which `_frozenRecords` compares against this build to hold a
read-only record's queued rows back, and the payload fields the owning domain
did not understand, which `SnapshotQueue` merges back into the next payload it
assembles for that record. That merge is where the round-trip rule actually
happens, and its order is the precedence: carried fields first, the domain's
payload over them, the stamp over both. Which fields are "not understood" is
answered against each handler's `payloadFields` rather than by diffing what
this build would assemble — a note out of the trash carries no `trashed_at`,
and a diff would put it back.

**A hold is retried forever, and nothing is dropped.** A payload from a
record type this build has never heard of is indistinguishable from one a
release next month will understand, so there is no rule that could safely
discard either; the accepted cost is a ledger that can grow, and the
mitigation is that its depth is readable (`SyncModule.quarantineDepth`).
What is reported about a held version — through `SyncModule.quarantinedRecords`
— names the record, the `seq`, the kind, the failing app version and a
constant naming the failure. Never a message: `FormatException` prints its
`source`, and `parseRecordTime` puts the field it choked on into its
`message`, so the obvious implementation copies note text into a bug report.

## Dart's own exceptions quote the payload that broke them

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/**
```

`FormatException` prints its `source` from `toString()`, and this app's
`parseRecordTime` puts the offending field into its `message` — so the
obvious "report what went wrong" on a quarantined record ships note text
into a field the user pastes into a bug report. What is stored and logged is
a constant from `sync/domain/unreadable_record.dart` and never a message;
`QuarantineDetail` exists as a separate type from `QuarantinedRecord` so the
reportable shape has no payload field to leak.

## A `pull` whose cursor does not advance is an infinite loop

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/sync_engine.dart
```

The loop ends on an empty page, so a server handing back rows beyond the
cursor it returns spins forever. `SyncEngine` now breaks and warns instead;
it was a test fake that got this wrong first, which is the cheap way to find
out.
