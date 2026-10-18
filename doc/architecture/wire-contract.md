# The wire contract

What actually crosses the network, and the exact extent of what the server
learns from it. The client-side ordering that drives these calls is
[`sync-loop.md`](sync-loop.md); the version numbers stamped on them are
[`versioning.md`](versioning.md).

## The log

```sql
seq, account_id, record_id, content_json, deleted, client_change_id,
kind, content_bytes
```

Eight columns, and the server's knowledge of a record is exhausted by its
identity, its size, and whether a row is a document's full state or a
change to it ([ADR-0012](../adr/0012-blind-append-only-log.md),
[ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).

- **`seq` is per-account**, allocated by a counter on `accounts` under the
  account's advisory lock. Per-account because a server-wide sequence leaks
  total activity; a counter rather than a Postgres sequence because a
  counter rolls back with its transaction, so no committed row's `seq` is
  ever reused and allocation stays contiguous.
- **No device id.** Echo suppression is the client's job
  ([`sync-loop.md`](sync-loop.md)), and `client_change_id` is a
  client-generated UUID, so idempotency does not need to be qualified per
  device.
- **No timestamps.** Order comes from `seq`. A per-write timestamp is a
  precise activity timeline and buys nothing the design needs. Times the UI
  wants travel inside the payload.
- **`kind` is `checkpoint` or `delta`**, absent on a tombstone. What a
  record *is* stays in the envelope; `kind` says what a row's size and place
  in `seq` already implied.
- **No pull position, and no record of a cut.** A checkpoint push carries
  `pulled_through_seq`, the cursor its writer had pulled through, and may
  carry `cuts_history`; the push uses both and stores neither. A record's
  delete carries `applied_seq` ([below](#a-records-delete-is-the-one-write-refused-over-a-newer-row)),
  used by the call and stored nowhere either. Stored, a
  position would be a per-row history of how far behind each writer was
  and the flag a list of which records dropped a history, which a dump
  could read; in transit they say nothing the pull's own cursor and the
  push's own size did not ([`doc/security.md`](../security.md)).
- **`content_bytes` is generated, not sent.** Postgres computes it from
  `content_json` and stores it, so it is not one more thing a client tells
  the server — it is the size the server could always have measured, written
  down once so that summing it never touches the envelope
  ([ADR-0016](../adr/0016-snapshot-cadence-and-retention.md)). It is what
  `GET /account/storage` and the per-record figures on `records:fetch` add
  up; the "approximate size" the log always leaked is now exact and
  answerable, and the account it belongs to is the only one that can ask.

## Every sync call names the log it reads

```text
Keepclone-Log-Id:   <identity>    the log the device reads; absent until
                                  a pull has answered one
Keepclone-Log-Seen: <n>           the highest position the device has heard
                                  there: a page's next cursor, an ack's
                                  seqs; absent means 0

POST /sync/pull   200 {..., "log_id": "<identity>"}

any /sync/ call   409 {"error": "log_restarted", "log_id": "<identity>"}
                  the log is not the one the call names: the server was
                  restored from an older backup. Nothing of the call was
                  carried out
                  400 {"error": "log_seen_invalid"}
                  Seen is not a number of at least 0
```

**An account's log has an identity** — a random UUID the server keeps in
a table of the sync slice's own, created the first time a sync call needs
it, and answered on every pull. A device takes it from the first pull that
answers one, and names it, with Seen, on every `/sync/` call: pull, push,
`records:fetch`, a record's `DELETE`, `snapshots:purge`. Seen survives a
rejoin, which starts the cursor over; a restart sets it to 0.

**The server checks the log before the call reads or writes anything**
([ADR-0045](../adr/0045-a-restored-log-is-found-by-its-identity.md)). A
call naming another identity is refused `log_restarted` with the current
one, and changes nothing. A call naming a position above `accounts.last_seq`
— Seen, a pull's cursor, a checkpoint's `pulled_through_seq`, a delete's
`applied_seq` — with the current identity or none is a position the log
handed out and lost: the server gives the log a new identity, under the
account lock and only if the position is still above the end once the lock
is held, commits it, and refuses the call with it. A refused call stores
no row, spends no seq, compacts and purges nothing, and writes no device
cursor. The device then reads the log again from 0 and puts back a
checkpoint of every record it holds ([`sync-loop.md`](sync-loop.md#a-restored-server-is-read-again-and-refilled)).

The identity and Seen are stored nowhere per device and logged nowhere;
the identity says which log, not when it restarted or why.

## Content is opaque

Everything leaves the device in an envelope — `{"v":1,"enc":"aead-1",…}`,
sealed by the core's `seal_record` — and the server stores it without
opening it ([ADR-0001](../adr/0001-server-never-reads-note-content.md)).
Every account is encrypted, with no switch and no per-note choice
([ADR-0005](../adr/0005-end-to-end-encryption-is-always-on.md)); the format and
the key hierarchy are specified in [`doc/encryption.md`](../encryption.md).

What is sealed is a small header — the record's `type` and its format
generation — and then the document's bytes, padded to 512 bytes or the
Padmé length above it
([ADR-0041](../adr/0041-note-payloads-are-padded.md)). So `content_json`
says a row's size to a bucket and nothing of what the record is; the
record id is bound as additional authenticated data, so a row cannot be
moved onto another record.

`enc: "none"` remains a legal value and older records still open, but nothing
writes them. Readable server-side data therefore comes from a **decrypting
replica** — which is just another device — rather than from a mode in the app.

## A push is atomic per record

**A push is atomic per record, and preserves the batch's order.** The server
groups a batch by record and rejects a group whole if any row in it is
invalid, storing the rest and naming what it refused — a 200 carrying
`rejected: [{client_change_id, field, reason}]`, since part of the request
succeeded ([ADR-0012](../adr/0012-blind-append-only-log.md)). So a record the
server will never accept — one over the size ceiling — costs that record its
delivery and costs no other record anything. Per record rather than per
row, so a record's rows are never half stored. The batch is walked once
in the order it arrived and refused records are stepped over, so request
order becomes `seq` order exactly, interleaved records included. The client
deletes only the rows the ack named: on this contract "the push succeeded"
is not a single fact.

## A push is checked for shape, a tombstone and position, never for a race

**A row carries its `kind`, and a checkpoint its `pulled_through_seq`.** A row
is refused, through the same per-record channel, under a stable code naming
the field: `kind_invalid` when `kind` is absent or neither value,
`pulled_through_seq_missing` on a checkpoint without a position,
`pulled_through_seq_unexpected` on a delta with one,
`pulled_through_seq_out_of_range` for a position below zero (one above the
account's last `seq` refuses the whole push first, as a restored log:
[above](#every-sync-call-names-the-log-it-reads)),
`cuts_history_unexpected` for a delta claiming to cut, and
`pulled_through_seq_behind_checkpoint` for a new checkpoint whose position
is below its record's newest stored checkpoint. The last is not permanent:
the core's engine answers it by pulling, sealing the record again from what
it now holds and pushing once more, in the same pass, holding nothing. A
replay is never checked against it, so a lost ack is still acknowledged.

**A record the account holds a tombstone for is refused `record_deleted`**,
on every row of its group and with no `field`, since no row is at fault —
the shape of `account_full`. It is checked after the shape and before the
position and the room, so a malformed row still hears it is malformed and
a deleted record is never charged against the room. The server reads the
tombstone's `record_id` and `deleted` and nothing of the push
([ADR-0001](../adr/0001-server-never-reads-note-content.md)), and a replay
is refused with the rest: the purge deleted the row it would have found.
It is not permanent for the edit. The engine keeps the rows queued and
pulls; the tombstone ends the record and keeps an edit a note still owed
as a note of its own
([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)). Stored, the
edit would be acknowledged, owed by nobody when the tombstone arrived, and
imported by every other device under an id the account deleted. A
tombstone already collected refuses nothing.

There is no claim about the version a push supersedes and no refusal for
racing another writer. A record's rows are CRDT changes that merge wherever
they land, so a write between a device's pull and its push is not something
to refuse over.

## A record's delete is the one write refused over a newer row

```text
DELETE /sync/records/{recordId}?applied_seq=<n>

200 {"purged_count": k}       no live row above n: every live row goes,
                              k counted, and a tombstone replaces any
                              older one at the next seq; k = 0 when no
                              live row was left — a retry — and then no
                              tombstone and no seq
409 {"error": "record_changed"}
                              a live row of the record above n: nothing
                              is dropped
400 {"error": "applied_seq_invalid"}
                              n missing, not a number, or negative
```

`applied_seq` is the newest row of the record the deleting device has
applied — imported into its document, or written there and stored — and
never one it holds unread: the device names a seq below the lowest row of
the record it held in its quarantine or kept waiting on history. A delete
merges nothing and destroys every row, so a stale one would destroy a
change its device never saw: a restore another device pushed between this
device's last pull and its delete. The server compares sequence numbers
it already holds — `seq` and `deleted`, under the account lock — and
reads nothing of the record
([ADR-0001](../adr/0001-server-never-reads-note-content.md),
[ADR-0018](../adr/0018-records-on-the-wire.md)). The tombstone is never a
newer row, so a delete whose answer was lost and is sent again is answered
`purged_count: 0`, and the device takes that as done. A refused delete is
never sent again as it was: the device fetches the record back with
`records:fetch` and holds it as the account has it
([`deletion.md`](deletion.md#deletion), its "Purging" paragraph).
A parameter rather than a body, because a `DELETE`'s body has no meaning
in HTTP and a proxy may drop it. The storage ceiling is never asked
([ADR-0035](../adr/0035-an-accounts-storage-is-bounded.md)).

## A checkpoint push compacts its record; reads send the newest checkpoint

**In the push that stores a checkpoint**, the server deletes that record's
deltas with `seq` at or below the checkpoint's `pulled_through_seq`, and all
but the `keepclone.sync.checkpoints-kept` newest checkpoints (three by
default). Tombstones stay.

**A checkpoint marked `cuts_history` keeps that record's new checkpoint
alone**, a depth of one instead of three, and touches no other record. It
is how a name the user deleted leaves the account
([`history.md`](history.md)), and the server does it as blind as the rest:
a boolean beside `kind`, absent meaning false, refused
`cuts_history_unexpected` on a delta that claims it, and the same SQL as
any other compaction with a different depth. A replayed push compacts
nothing, cutting or not, because compaction follows a checkpoint the push
stored and a replay stores none.

**`/sync/pull` and `/sync/records:fetch` send a record as its newest
checkpoint and the deltas still stored.** A checkpoint a later checkpoint of
its record supersedes is left out; the older ones kept are history and are
never sent. The cursor still advances past what was left out, since the
checkpoint that supersedes it lies past the cursor too. `records:fetch`
returns each named record's rows in `seq` order, and its
`storage_by_record_id` counts every stored row.

## A checkpoint holds only what its writer had pulled

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
    - core/crates/keepclone-sync/src/**
```

The obvious rule — a checkpoint supersedes every row of its record before it
in the log — loses edits. A device pulls through `seq` 40, another device
pushes a delta at 41, and the first device's checkpoint lands at 42: the
delta is behind the checkpoint in the log and not in it. Only the position
the writer names says which deltas the checkpoint holds, so compaction
deletes up to `pulled_through_seq` and never up to the checkpoint's own
`seq`, and a position above the account's last `seq` is refused because it
would delete deltas pushed after the checkpoint was taken — the whole push
is, as a log restored from an older backup
([above](#every-sync-call-names-the-log-it-reads)).

The same holds between checkpoints. A device that pulled through 40 and
checkpoints after another device's checkpoint at 45 compacted up to 44
would store a newest checkpoint without the deltas 41–44, which are already
gone — so a checkpoint whose position is below its record's newest stored
checkpoint is refused, and the newest checkpoint plus the deltas still
stored is always the whole record.

## Attachments

**Attachments** are encrypted blobs addressed by the hash of their
*ciphertext*, keyed `(account_id, ciphertext_hash)`, in their own table with
their own endpoint — never inlined into a snapshot, which would multiply
every size in the system
([ADR-0014](../adr/0014-attachments-as-content-addressed-blobs.md)). They are
stored as `bytea` in `attachment_blobs`; a note points at one through the
`attachments` list on its own record
([ADR-0034](../adr/0034-attachments-are-a-list-on-the-note-record.md)). An
attachment belongs to exactly one note.

**The server half is built.** Three calls under
`/attachment/blobs/{hash}`: a `PUT` to the address the client names, taking a
raw octet-stream body and refusing it with `hash_mismatch` when the bytes hash
to something else; a `GET` that returns those bytes unchanged; and a `DELETE`.
A fourth, on the account rather than the store — `GET /account/storage` —
adds an account's blob bytes to its snapshot bytes and answers the total.
Uploading the same bytes twice leaves one row and answers 200 rather than
201, writing nothing. One blob is capped at the server's configured
maximum (10 MiB unless an operator sets another), enforced by the read
rather than by `Content-Length`, and published as `max_blob_bytes` on
`GET /server/info`, in bytes of the sealed blob. The server's 413 always
names `blob_too_large`, and on the same bytes it never turns into a 201,
so the device reads the number before it uploads and refuses a picture
over it before sealing it; that 413 then means the number was lowered
after the picture was sealed, and it marks the picture for good. A 413
whose body names no `blob_too_large` is a reverse proxy in front whose
body limit is below the number: the server never saw the bytes, so the
device keeps the picture owed and sends it again on every pass
([`backend/README.md`](../../backend/README.md#bounding-one-blob)). A
server that names no `max_blob_bytes` is read as 10 MiB.

**Deleting is an act, and a deleted address stays refused**
([ADR-0014](../adr/0014-attachments-as-content-addressed-blobs.md) §5). The
device that removes a picture, or forgets a note, says which addresses go;
nothing lists an account's blobs or works out which no note names. `DELETE`
answers **204** for a stored blob, a deleted one and an address never stored
alike, and leaves a marker holding no bytes and counting nothing:

```text
                     stored            deleted             never stored
GET                  200, the bytes    410 blob_deleted    404 blob_not_found
PUT                  200, nothing new  410 blob_deleted    201, stored
DELETE               204               204                 204, and a marker
```

410 and not 404, because the two send a device opposite ways: an address never
stored may still receive its bytes, and a deleted one never will. The server
sums an account's stored bytes without reading any of them, and can never say
which note a blob belongs to — both in ADR-0014. Which is why the size of a
note *including* its attachments is a client-side join; since an attachment
belongs to one note, the join is exact.

**Sealing, storing, uploading and fetching are built on the client too.** A
device seals an attachment under a fresh content key, keeps the bytes in
files of its own, and pushes the note naming it without waiting for them: it
delivers what the server has not confirmed on a transfer pass beside the
flush, and only for blobs a note names. It downloads every blob a note names
once its notes have arrived — on the web, only what something is about to
draw — reads a 404 as "not uploaded yet" and asks again later, checks the
bytes against the address they came from before any key is tried, and lets
go of a blob no note names any more without telling the server
([`core/doc/architecture/attachments.md`](../../core/doc/architecture/attachments.md),
and the framing in [`doc/encryption.md`](../encryption.md)).

**Deleting is built on the client too.** Taking a picture off a note, keep
mine dropping a picture only the original had, and a note leaving the device
each queue the blobs' deletes in the transaction that drops them, and the
next flush sends them first, before it pulls or pushes: on a full account the
room has to be free before the edit's version asks for it. Applying a version
from the account deletes nothing. A device told `blob_deleted` remembers it
and draws the note without the picture
([`core/doc/architecture/attachments.md`](../../core/doc/architecture/attachments.md#the-transfer-runs-beside-the-flush-and-the-deletes-do-not)).

## A full account refuses what adds, never what frees

**An account may be held to a storage limit, and a write past it is refused
with `account_full`**
([ADR-0035](../adr/0035-an-accounts-storage-is-bounded.md)). On a push it
comes back through the per-record channel like every other refusal —
`rejected` names each row of the record, no `field`, and the status
stays 200 while every record that fits is stored. On an upload it is a
**507** `{"error": "account_full"}`. A fresh code rather than
`content_too_large` or `blob_too_large`, because it says nothing about the
bytes: the same record or blob is accepted the moment the account frees
room, where the other two never will be.

**A checkpoint is charged net of the compaction it triggers.** A record's
rows that do not fit on what they add are still stored when they carry a
checkpoint whose compaction frees at least what they add, and are charged
only their growth otherwise — a checkpoint is how a full account shrinks
its own history, and the ceiling never refuses a way out.

**The client treats it as a state of the account, not a refusal of a row**
([ADR-0028](../adr/0028-outbox-gate.md) §3). Either answer makes the
account full: the refused rows stay queued and hold nothing, and until
there is room no upload goes out and the only rows pushed are checkpoints —
the core's engine folds each record's queued deltas into one, once a
storage read shows no room — while deletes, both purges, pulls and
downloads carry on. It reads `GET /account/storage` right after
the refusal and takes that figure as the baseline; room is a later read with
less stored, a higher limit or no limit, and what waited then goes out on
its own. A picture the server refused `blob_too_large` is marked on the
device and never sent again; a 413 without that code marks nothing
([`core/doc/architecture/attachments.md`](../../core/doc/architecture/attachments.md#the-transfer-runs-beside-the-flush-and-the-deletes-do-not)).

Only what adds bytes can be refused. A replayed row is not counted —
it is stored already — and neither is an upload of a blob the account
holds, so a retry after a lost ack is answered exactly as it would have been.
The two purges, deleting a blob and replacing key material never ask at
all: they are how a full account gets back under.

`GET /account/storage` says what the account is held to, beside what it
holds: `limit_bytes`, and `limit_until` when that limit lapses, both absent
when nothing bounds the account. The check sums the same two columns the
figure does, so a refusal teaches the server nothing it did not already
store ([ADR-0001](../adr/0001-server-never-reads-note-content.md)).

## Dart's `DateTime.toIso8601String()` omits the offset for local times

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
```

A client with a naive `DateTime` is unparseable by a server expecting an
offset. ADR-0012 puts no timestamp on the wire, so nothing trips over it
today; it is worth knowing if one is ever introduced.
