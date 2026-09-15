# sync — infrastructure, and one banner

Everything that moves a change between this device and the server: the
engine, the transport, the codec, the outbox and its gate, the quarantine,
the scheduler, and the status every surface reads.

## Why every slice imports it

Three quarters of the client's cross-slice imports are this slice's
`domain/`, and that is by design.
[ADR-0023](../../../../doc/adr/0023-records-route-to-their-domain.md) makes a
*record* the unit that crosses the wire, and gives each slice a
`RecordHandler` — the only class in that slice which knows a record exists.
So every slice speaks this vocabulary: `RecordKind`, `RecordPayload`,
`RecordGateway`, `OutboxHold`, `ForkOutcome`, `SyncStatus`.

That makes `sync/domain/**` the client's widest port, and the rule that
keeps it honest is the other half: **nothing outside this slice imports
`sync/data/**`**, apart from the composition root, which builds it. The
queue, the repositories and the quarantine are not vocabulary.

## What it owns that is not a record

An **attachment** is sync's too, and it is not a record: no `seq`, no
versions, nothing to order, and its bytes never enter a snapshot. It is here
rather than in a slice of its own because everything an upload needs is
already here — the session's `ApiClient`, the keyring it is sealed under, and
the flush it runs inside — so it adds no edge to the registry at all
([`attachments.md`](../../architecture/attachments.md)).

Where the bytes themselves go is not this slice's to decide. They sit behind
the `BlobBytes` port, and which implementation answers it — a file per
address on a device, a row in `blob_contents` in a browser — is resolved by
the composition root (`lib/platform_storage.dart`). Nothing under
`lib/sync/` asks `path_provider` where this installation writes, or asks a
browser anything at all.

## What it depends on, and what it deliberately does not

It takes the keyring from `auth/domain/` — a payload is sealed with it — and
nothing else from any feature slice. It does **not** import `notes/` or
`settings/`: a record reaches its domain through the handler that domain
registered, not through a call from here. That inversion is what lets a new
record kind be added without editing this slice
([`record-gateway.md`](../../architecture/record-gateway.md)).

## What a change here obliges

**The sync model spans both sides of the wire** and is described once at the
repository root (`doc/architecture.md`). Read it before changing the
engine, the codec or the payload format — the properties that are easy to
break here are a blind server, a totally-ordered log and idempotent pushes,
and none of them fails loudly.

**A payload format change is a rung**, not an edit
([ADR-0026](../../../../doc/adr/0026-payload-format-versioning.md)): an older
client has to keep reading what it can and quarantine what it cannot
([ADR-0024](../../../../doc/adr/0024-unapplicable-records-are-quarantined.md)).

**The live backend check is this slice's**, and it is not in the default
suite: `test_live/` is a test root of its own, outside the directory
`flutter test` collects. A change that touches the wire is the reason to
run it — `cd frontend && fvm flutter test test_live/`, against a stack
built from the branch — because nothing else here will.
