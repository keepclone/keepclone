# The wire contract

What actually crosses the network, and the exact extent of what the server
learns from it. The client-side ordering that drives these calls is
[`sync-loop.md`](sync-loop.md); the version numbers stamped on them are
[`versioning.md`](versioning.md).

## The log

```sql
seq, account_id, record_id, content_json, deleted, client_change_id,
content_bytes
```

Seven columns, and the server's knowledge of a record is exhausted by its
identity and its size
([ADR-0012](../adr/0012-blind-append-only-log.md)).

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
- **`content_bytes` is generated, not sent.** Postgres computes it from
  `content_json` and stores it, so it is not a seventh thing a client tells
  the server — it is the size the server could always have measured, written
  down once so that summing it never touches the envelope
  ([ADR-0016](../adr/0016-snapshot-cadence-and-retention.md)). It is what
  `GET /account/storage` and the per-record figures on `records:fetch` add
  up; the "approximate size" the log always leaked is now exact and
  answerable, and the account it belongs to is the only one that can ask.

## Content is opaque

Everything leaves the device in an envelope — `{"v":1,"enc":"aead-1",…}`,
written by `SyncCodec` — and the server stores it without opening it
([ADR-0001](../adr/0001-server-never-reads-note-content.md)). Every account is
encrypted, with no switch and no per-note choice
([ADR-0005](../adr/0005-end-to-end-encryption-is-always-on.md)); the format and
the key hierarchy are specified in [`doc/encryption.md`](../encryption.md).

That the codec is the *only* thing that changed to get here is the point of
the envelope: the server stores the same opaque string it always did, and the
one interface change on the client was passing the record id in, because it is
bound as additional authenticated data.

`enc: "none"` remains a legal value and older records still open, but nothing
writes them. Readable server-side data therefore comes from a **decrypting
replica** — which is just another device — rather than from a mode in the app.

## A push is atomic per record

**A push is atomic per record, and preserves the batch's order.** The server
groups a batch by record and rejects a group whole if any snapshot in it is
invalid, storing the rest and naming what it refused — a 200 carrying
`rejected: [{client_change_id, field, reason}]`, since part of the request
succeeded ([ADR-0012](../adr/0012-blind-append-only-log.md)). So a record the
server will never accept — one over the size ceiling — costs that record its
delivery and costs no other record anything. Per record rather than per
snapshot, so a version chain is never half stored. The batch is walked once
in the order it arrived and refused records are stepped over, so request
order becomes `seq` order exactly, interleaved records included. The client
deletes only the rows the ack named: on this contract "the push succeeded"
is no longer a single fact.

## A push names what it supersedes

**A push claims, per record, the version it believes it is superseding, and
the server refuses a record another writer has moved past it.** The claim is
`expected_seq_by_record_id`, a map beside `snapshots`: one key per record in
the batch, whose value is the `seq` that device thinks is the record's newest
and `0` when it thinks the account has no version of it yet. Zero is the
position before the first sequence — what `accounts.last_seq` starts at and
what an unset pull cursor means — so a record's first version and its
hundredth go through one comparison.

A record is refused when the log holds a version of it above the named `seq`
that this batch did not write, ignoring tombstones. The refusal comes back
through the same per-record channel as any other, under
`reason: "record_version_moved"` and no `field`, since nothing in the bytes
is at fault; every other record in the batch is stored and the answer stays a
200.

**A record nobody claimed is checked against nothing.** A client that sends
no map pushes exactly as it did before the field existed, which is why it is
additive and why the API floor did not move
([ADR-0029](../adr/0029-api-version-negotiation.md)).

This closes the gap the client's own outbox gate cannot see into: the gate
reads the record's head, and the push that follows is a second round trip, in
which another device can land a version
([ADR-0027](../adr/0027-fork-detection-and-resolution.md)). The claim is over
`seq` and never over the parent inside the payload — `seq` is the server's
own plaintext column, so checking it teaches a blind server nothing it did
not already store ([ADR-0001](../adr/0001-server-never-reads-note-content.md)).

**A coordination mechanism, not a security control**, the same shape the
record id pattern already states about itself: a client may name any sequence
it likes and a large one passes everything, exactly as it may write a payload
claiming a parent it never read. What this closes is the race between honest
devices (`doc/security.md`).

## A stale expectation must not refuse the pusher's own replay

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
    - frontend/lib/sync/**
```

The obvious implementation compares the claimed `seq` against the record's
newest one. That breaks idempotent retry the first time a client loses an
ack: its rows are already stored, so the record's newest version is *above*
the expectation the retry names — written by the retrying device itself — and
the push is refused for racing nobody.

The comparison must therefore exclude the batch's own `client_change_id`s for
that record. By change id rather than by "is the newest one ours", so a batch
that was only partly stored replays too. Without it, "a replayed push stores
nothing new and consumes no sequence" is gone, and with it every client that
ever loses a response is wedged.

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
201, writing nothing. One blob is capped at 10 MiB, enforced by the read
rather than by `Content-Length`.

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
([`frontend/doc/architecture/attachments.md`](../../frontend/doc/architecture/attachments.md),
and the framing in [`doc/encryption.md`](../encryption.md)).

**Deleting is built on the client too.** Taking a picture off a note, keep
mine dropping a picture only the original had, and a note leaving the device
each queue the blobs' deletes in the transaction that drops them, and the
next flush sends them first, before it pulls or pushes: on a full account the
room has to be free before the edit's version asks for it. Applying a version
from the account deletes nothing. A device told `blob_deleted` remembers it
and draws the note without the picture
([`frontend/doc/architecture/attachments.md`](../../frontend/doc/architecture/attachments.md#deleting-is-an-act)).

## A full account refuses what adds, never what frees

**An account may be held to a storage limit, and a write past it is refused
with `account_full`**
([ADR-0035](../adr/0035-an-accounts-storage-is-bounded.md)). On a push it
comes back through the per-record channel like every other refusal —
`rejected` names each snapshot of the record, no `field`, and the status
stays 200 while every record that fits is stored. On an upload it is a
**507** `{"error": "account_full"}`. A fresh code rather than
`content_too_large` or `blob_too_large`, because it says nothing about the
bytes: the same record or blob is accepted the moment the account frees
room, where the other two never will be.

**The client treats it as a state of the account, not a refusal of a row**
([ADR-0028](../adr/0028-outbox-gate.md) §3). Either answer makes the
account full: the refused rows stay queued and hold nothing, and until
there is room no push and no upload goes out, while deletes, both purges,
pulls and downloads carry on. It reads `GET /account/storage` right after
the refusal and takes that figure as the baseline; room is a later read with
less stored, a higher limit or no limit, and what waited then goes out on
its own. A picture refused `blob_too_large` is marked on the device and not
sent again until the user asks for a sync
([`frontend/doc/architecture/attachments.md`](../../frontend/doc/architecture/attachments.md#a-full-account-and-a-picture-too-large)).

Only what adds bytes can be refused. A replayed snapshot is not counted —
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
    - frontend/lib/sync/**
    - backend/src/main/kotlin/com/keepclone/backend/sync/**
```

A client with a naive `DateTime` was unparseable by the server for that
reason. Retired by ADR-0012 — no timestamp crosses the wire any more — but
worth knowing if one is ever reintroduced.
