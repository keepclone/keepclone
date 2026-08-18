# The wire contract

What actually crosses the network, and the exact extent of what the server
learns from it. The client-side ordering that drives these calls is
[`sync-loop.md`](sync-loop.md); the version numbers stamped on them are
[`versioning.md`](versioning.md).

## The log

```sql
seq, account_id, record_id, content_json, deleted, client_change_id
```

Six columns, and the server's knowledge of a record is exhausted by its
identity and its approximate size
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

## Attachments

**Attachments** are encrypted blobs addressed by the hash of their
*ciphertext*, keyed `(account_id, ciphertext_hash)`, in their own table with
their own endpoint — never inlined into a snapshot, which would multiply
every size in the system
([ADR-0014](../adr/0014-attachments-as-content-addressed-blobs.md)). Designed,
not built.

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
