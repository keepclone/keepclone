# The API

All JSON, all snake_case on the wire (Kotlin DTOs stay camelCase; Jackson
bridges them via one property in `application.yml`).

| Endpoint | Purpose |
|---|---|
| `GET /server/info` | identify the server, whether it creates accounts, and the API versions it speaks and requires |
| `POST /accounts` | create an account, returning its first API key |
| `POST /auth/enrol` | trade an API key for this device's token |
| `GET /auth/devices` | the account's devices, without their names |
| `DELETE /auth/devices/{id}` | sign a device out for good |
| `GET /auth/keys` | the account's API keys, without revealing them |
| `POST /auth/keys` | mint a key, returned exactly once |
| `DELETE /auth/keys/{id}` | revoke a key |
| `GET /account/key-material` | the account's wrapped keyring, for a device that is unlocking |
| `POST /account/key-material` | store an account's first keyring, adopting an account that has none |
| `POST /account/key-material:restore` | put back a keyring the server lost, from a device that still holds it |
| `PUT /account/key-material` | replace it, after a passphrase change |
| `POST /sync/push` | store snapshots, get back the `seq` range they occupied and what was refused |
| `POST /sync/pull` | get snapshots after a cursor |
| `POST /sync/records:fetch` | get named records by id, for bootstrap |
| `DELETE /sync/records/{recordId}` | purge a record: all its rows, plus a tombstone |
| `POST /sync/snapshots:purge` | purge specific versions by `seq` |
| `PUT /attachment/blobs/{hash}` | store an encrypted blob at the address its ciphertext hashes to |
| `GET /attachment/blobs/{hash}` | get those bytes back, unchanged |
| `GET /attachment/blobs` | the account's stored set as `(hash, size)`, a page at a time |
| `POST /attachment/blobs:collect` | propose blobs for removal against the account position you observed |

`push` and `pull` mirror the client's `SyncTransport` exactly — that
interface is the specification this was built to satisfy.

**Key material is created once and replaced by a holder.** `POST` answers
**409** `key_material_exists` when the account already has some and `PUT`
answers **404** `no_key_material` when it has none, so which call a client
sends is what says whether it means to adopt an account or to rewrap one.
Both are single conditional statements — `insert ... on conflict do nothing`
and a filtered `update` — whose affected-row count is the answer, which is
what makes two devices adopting one keyless account at the same moment
resolve to exactly one winner without the server reading either document
([`doc/encryption.md`](../../../doc/encryption.md)).

**Adoption is refused once an account has written**, with **409**
`account_has_records`. Fresh keys on such an account open none of what is
already stored, and a first adoption is one nothing may replace, so the
destructive path is closed at its source rather than raced. The check reads
`accounts.last_seq` and runs *before* the insert, so an account that has
written is refused whether or not the slot is free. Every legitimate adoption
happens at `last_seq == 0` — an account cannot push before it has keys — so
the rule refuses nothing a real client does.

**`POST /account/key-material:restore` is the way back from that state**, for
a device that still holds the account's keyring after the server lost the
row. It is the same create-only write without the records guard. It needs its
own route because the two calls are indistinguishable here: both fill an
empty slot on an account with records, and only the client knows whether it
holds the account's own keyring or one it generated a moment ago — which the
server cannot check without reading a record. So the claim rides the route,
and the route without it keeps the guard.

**`/auth` is a mixed-authentication prefix.** `POST /auth/enrol` is anonymous
because a device that has not enrolled has nothing to authenticate with,
while the two credential-management routes beside it are not. The chain lists
every public path individually and by method; a `/auth/**` permitAll would
hand an anonymous caller the account's keys, so
`CredentialManagementApiTest` asserts the 401 and says so in the test names.

**Every request declares the client's API version, and the floor is
enforced before authentication.** `ApiVersionFilter` reads
`Keepclone-Api-Version` and answers **426** to anything below
`keepclone.server.api.min-version` (default 1) — including a request that
declares nothing, which is every build predating the header
([ADR-0029](../../../doc/adr/0029-api-version-negotiation.md)). It sits before
`DeviceTokenAuthFilter` so a client too old to be served is told that
instead of being handed a 401 for a token this server was never going to
honour. Two paths are exempt: `/server/info`, which carries the explanation
and must stay reachable by exactly the client that can reach nothing else,
and `/actuator/health`, because a liveness probe is the operator's and not
a client's. The 426 body is the only error carrying more than a code —
`{"error": "api_version_too_old", "api_version", "min_api_version"}` — since
a client cannot act on the floor without knowing what it is.

**The account always comes from the token, never from the request body.**
There is no parameter a client could set to reach another account's data;
isolation is not a filter that could be forgotten but the only way the query
can be written.

**`push` returns the `seq` range it occupied.** Clients use its contiguity
with their own cursor to skip their own writes without the server filtering
by device — see
[the root architecture doc on echo suppression](../../../doc/architecture/sync-loop.md).

**Reads hand back `client_change_id`.** It is the idempotency key the
pushing device minted, and it comes back on both read paths because clients
name the version an edit was based on by it: without it a device cannot map
a payload's parent onto a version it has actually seen, and every concurrent
edit looks like a fork
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)). It is a
plaintext column the server already stores and already deduplicates on, so
returning it reveals nothing new. Both paths answer with the same shape on
purpose — a record must apply identically whether it arrived by cursor scan
or by id.

**A push is atomic per record, not per request.** The batch is walked once
in request order — so request order becomes `seq` order exactly — and every
snapshot of a record that has any invalid snapshot in the batch is stepped
over, including the ones that would pass on their own, so a version chain is
never half stored. The answer is a **200** carrying
`rejected: [{client_change_id, field, reason}]`, because part of the request
succeeded and the client holds precisely the rows named
([ADR-0028](../../../doc/adr/0028-outbox-gate.md)). `seq_by_client_change_id`,
`first_seq` and `last_seq` describe the stored snapshots only.

**A push also names, per record, the version it believes it is
superseding.** `expected_seq_by_record_id` sits beside `snapshots`: one key
per record, whose value is the `seq` that device thinks is the record's
newest, and `0` when it thinks the account has none yet. Under the advisory
lock `push` already takes, and before anything is stored, a record is
refused when a **non-deleted** version of it above the named `seq` exists
that this batch did not write — under `reason: "record_version_moved"` and
no `field`, through the same per-record channel. That closes the gap between
a client's pull and its push, which its own outbox gate cannot see into
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)).

Three parts of that formula each carry their weight. **Shape faults are
decided first**, because a malformed or oversized snapshot is one the server
will never accept and the client must not be told to retry with a fresher
number. **Tombstones are excluded**, so what a purge and a resurrecting push
do to each other is exactly what it was
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)). And
**the batch's own `client_change_id`s are excluded**, which is what keeps a
replay storable: a client whose ack was lost retries verbatim, its rows are
already stored, and without the exclusion the record's newest version would
sit above the expectation the retry names — see the trap on
[the wire contract](../../../doc/architecture/wire-contract.md). A record
absent from the map is checked against nothing, so the field is additive and
the API floor did not move
([ADR-0029](../../../doc/adr/0029-api-version-negotiation.md)).

The check reads `seq` and `client_change_id`, both plaintext columns the
server already stores, and never the parent inside the payload
([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md)). It is
a coordination mechanism and not a security control: a client may name any
sequence it likes, exactly as `RECORD_ID_PATTERN` already says of itself.

**Push is therefore the one endpoint that does not validate at the binding
edge.** `@Valid` can refuse a request or nothing, which is the opposite of
what per-record atomicity needs, so the two snapshot rules — the record-id
shape and the content ceiling — moved into `SyncService`. The constants stay
in `SyncDtos.kt` with the reasoning that argues them, and the service
imports them, so there is one definition rather than two that can drift.

**Every opaque blob is capped, and each cap is checked where its refusal
has somewhere to go.** `content_json` may be at most **1 MiB** per snapshot,
`material_json` at most **16 KiB**, and an attachment at most **10 MiB** —
the first in `SyncService.push` and named in `rejected`, the second by
`jakarta.validation` on its request DTO, which still answers 400 because key
material has no per-record answer to give, and the third by the bounded read
in `AttachmentService.upload`, because a converter that has already buffered
the body has spent exactly what the cap exists to bound. The snapshot ceiling
is the one that decides whether an account can use the server as free
storage, since the log takes a row per version and caps versions at nothing;
1 MiB is roughly 17× the largest note a client could legitimately send — see
[ADR-0012](../../../doc/adr/0012-blind-append-only-log.md) for the arithmetic.
No cap looks inside; they bound size and nothing else. Bounding an *account*
rather than one object is a separate, unbuilt concern, and the attachment
store deliberately has no total of its own.

**An attachment is addressed by the hash of its own ciphertext, and the
client names the address.** `PUT /attachment/blobs/{hash}` takes a raw
octet-stream body and is refused with **400** `hash_mismatch` when the bytes
hash to something else. The client holds the hash before it uploads either
way — it is what the note record points at
([ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md))
— so a PUT to a known URL is idempotent by construction, which is what a lost
ack needs. Recomputing the digest is a checksum over opaque bytes and not a
read of them: nothing sniffs a content type, compresses, thumbnails, indexes
or logs a body, and the `Content-Type` on the way out is a constant
([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md)).

**201 stored, 200 already there** — and the second is not a no-op. A dedup
hit refreshes the blob's age, because attaching an image the account already
holds is exactly the case the grace window below exists for, and leaving the
timestamp alone would be the hole in it. **404 carries `blob_not_found`**,
which is what tells an uploading device to send the bytes again rather than
to retry the fetch.

**The blob cap is enforced by the read, not by `Content-Length`.** The body
is read one byte past **10 MiB** and refused there with **413**
`blob_too_large`, so a client that sends a wrong length or a chunked body
with none is refused all the same and nothing is stored. `Content-Length` is
only the cheap first refusal. `server.tomcat.max-swallow-size` is raised to
clear the cap for a related reason: past it Tomcat aborts the connection
rather than swallowing a body the application declined to read, and a refusal
that reaches the client as a reset looks like a network failure and is
retried forever.

**Collection is a proposal, and the server holds two of its four rails.**
`POST /attachment/blobs:collect` carries `observed_seq` — the account
position the proposing device computed its reference set at — and the
hashes. The whole proposal is refused with **409** `account_seq_moved` if the
account has allocated anything since, because a note written in that gap
carries references that device never saw; and a blob younger than the
configured grace window (**1h**) survives, named in `kept` with reason
`too_young`. The answer is a **200** carrying both lists, for the reason a
partially refused push is: part of it succeeded. Which blobs are unreferenced
is decided entirely on the device — only a client can read the documents that
reference them — and the other two rails run there
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)).

**The listing answers `(hash, size)` and never bytes.** It is the stored set
a collecting device subtracts its reference set from, so it walks everything
the account has; a byte count is not a read, and `size_bytes` is a stored
column precisely so that answering costs no blob bytes. What it will never
answer is which note a blob belongs to — that needs the reference set, which
only the client can see.

**The purge endpoints are atomic server-side**, so a client crash cannot
leave a half-deleted note, and `snapshots:purge` refuses to delete the
highest `seq` for any record. That rail matters because the list of versions
to delete comes from client-side logic.

**`pull`'s cursor keeps advancing** even when a page comes back empty,
otherwise the only active device on an account would rescan its whole
history forever — but it never advances past a row the same call did not
deliver, which is what
[`persistence.md`](persistence.md)'s read order buys.

## A servlet filter is outside `@RestControllerAdvice`'s reach

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/server/**
    - backend/src/main/kotlin/com/keepclone/backend/config/**
```

Anything it throws unwinds past `DispatcherServlet`, so `ApiExceptionHandler`
never sees it and the container renders its own error page — a different body
shape than the whole API otherwise has. `ApiVersionFilter` injects the
`handlerExceptionResolver` bean and resolves through it, which puts the
failure back on the ordinary path. The alternative, writing the JSON by hand
in the filter, gives the client two error shapes to parse.

## Jackson's `SNAKE_CASE` strategy renames bean properties, not map keys

```yaml
trap:
  binds:
    - backend/src/main/kotlin/com/keepclone/backend/server/**
    - backend/src/main/kotlin/com/keepclone/backend/config/**
```

A handler returning `mapOf("minApiVersion" to 1)` sends camelCase, silently
breaking the wire convention that every DTO follows. Error bodies carrying
more than the `error` code are data classes for that reason.

## Cascading validation into a list needs a compiler flag

```yaml
trap:
  binds:
    - backend/build.gradle.kts
    - backend/src/main/kotlin/com/keepclone/backend/server/**
```

Hibernate Validator deprecated `@Valid` on the container itself (`HV000271`)
in favour of the type argument, `List<@Valid SnapshotDto>` — but Kotlin drops
`TYPE_USE` annotations when writing bytecode unless the build passes
`-Xemit-jvm-type-annotations`. Without the flag the annotation compiles,
disappears, and every nested constraint silently stops firing. Push no longer
uses that form — its snapshot rules are service code now, for the reason
above — so the trap is only waiting for the next endpoint that takes a list
of objects. Keep the flag, and keep a test that would notice.
