# The API

All JSON, all snake_case on the wire (Kotlin DTOs stay camelCase; Jackson
bridges them via one property in `application.yml`).

| Endpoint | Purpose |
|---|---|
| `GET /server/info` | identify the server, whether it creates accounts, the API versions it speaks and requires, and the largest blob it stores (`max_blob_bytes`) |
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
| `GET /account/storage` | what the account is storing: snapshots, blobs, their sum, and the limit it is held to |
| `POST /sync/push` | store rows — deltas and checkpoints — get back the `seq` range they occupied and what was refused, and compact the record of a stored checkpoint |
| `POST /sync/pull` | get the rows after a cursor, less checkpoints a later checkpoint supersedes, and the identity of the log they were read from |
| `POST /sync/records:fetch` | get named records by id as their newest checkpoint and stored deltas, for bootstrap, with what each one's history costs |
| `DELETE /sync/records/{recordId}?applied_seq=n` | purge a record: all its rows, plus a tombstone — refused while it holds a live row above `n` |
| `POST /sync/snapshots:purge` | purge specific versions by `seq` |
| `PUT /attachment/blobs/{hash}` | store an encrypted blob at the address its ciphertext hashes to |
| `GET /attachment/blobs/{hash}` | get those bytes back, unchanged |
| `DELETE /attachment/blobs/{hash}` | delete a blob, and keep its address refused |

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

**Every `/sync/` call names the log it reads, and is checked against it
before anything else.** `Keepclone-Log-Id` is the identity a pull last
answered as `log_id` (absent until then), `Keepclone-Log-Seen` the highest
position the device has heard in that log (absent means 0; anything but a
number of at least 0 is **400** `log_seen_invalid`). A call naming another
identity, or a position above `accounts.last_seq` — Seen, a pull's
cursor, a checkpoint's `pulled_through_seq`, a delete's `applied_seq` — is
**409** `{"error": "log_restarted", "log_id": ...}`: the server was
restored from an older backup, and the device reads the log again from
the start and puts back what it holds. The second case gives the log a new
identity first, in `LogIdentityCheck`'s own transaction, committed before
the refusal; nothing of a refused call is carried out
([ADR-0045](../../../doc/adr/0045-a-restored-log-is-found-by-its-identity.md),
`doc/architecture/wire-contract.md`). The 409 is the second error body
carrying more than a code, for the 426's reason: the device cannot go on
without the identity. Both headers are on the CORS allow list.

**`push` returns the `seq` range it occupied.** Clients use its contiguity
with their own cursor to skip their own writes without the server filtering
by device — see
[the root architecture doc on echo suppression](../../../doc/architecture/sync-loop.md).

**Reads hand back `client_change_id` and `kind`.** The change id is the
idempotency key the pushing device minted, and it comes back so a device
whose ack was lost recognises its own row; `kind` is what the pusher sent,
absent on a tombstone. Both are plaintext columns the server already
stores, so returning them reveals nothing new. Both paths answer with the
same shape on purpose — a record must apply identically whether it arrived
by cursor scan or by id.

**A push is atomic per record, not per request.** The batch is walked once
in request order — so request order becomes `seq` order exactly — and every
snapshot of a record that has any invalid snapshot in the batch is stepped
over, including the ones that would pass on their own, so a record's rows are
never half stored. The answer is a **200** carrying
`rejected: [{client_change_id, field, reason}]`, because part of the request
succeeded and the client holds precisely the rows named
([ADR-0028](../../../doc/adr/0028-outbox-gate.md)). `seq_by_client_change_id`,
`first_seq` and `last_seq` describe the stored snapshots only.

**Every pushed row says its `kind`, and a checkpoint how far its writer had
pulled.** `kind` is `checkpoint` or `delta`; `pulled_through_seq` is required
on a checkpoint and refused on a delta. A checkpoint may also carry
`cuts_history`, a boolean whose absence means false; a delta carrying it
true is refused `cuts_history_unexpected`, while one carrying it false is
stored, because absent and false say the same thing about a boolean. The
refusals are per record, with
the field named: `kind_invalid`, `pulled_through_seq_missing`,
`pulled_through_seq_unexpected`, and `pulled_through_seq_out_of_range` for a
position below zero or above the account's `last_seq` as it stood before
this push — read under the advisory lock, so a checkpoint can never claim a
row stored after it was taken; one above it is refused before, as a
restored log, so in practice this answers a negative one — and
`pulled_through_seq_behind_checkpoint`
for a new checkpoint whose position is below its record's newest stored
checkpoint. That one is not permanent: its writer pulls and checkpoints
again. A replayed checkpoint is not checked against it, so a lost ack is
acknowledged whatever landed since. There is no claim about the version a
push supersedes: rows are CRDT changes that merge wherever they land
([ADR-0040](../../../doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).

**A record the account holds a tombstone for is refused `record_deleted`**,
on every row of its group and with no field, after the shape and before the
position and the room; the rest of the batch is stored. It reads the
tombstone's `record_id` and `deleted` and nothing of the push. Not permanent
for the edit: its writer pulls, and the tombstone keeps a note's owed edit
as a note of its own
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)). A
replay of a row the purge deleted is refused with the rest, and a tombstone
already collected refuses nothing.

**Neither `pulled_through_seq` nor `cuts_history` is ever stored.** The
push reads both to compact and drops them with the request. Kept on the
row, the position would be a history of how far behind each writer was and
the flag a list of which records dropped a history, both readable from a
dump (`doc/security.md`); in transit they say nothing the pull's own cursor
and the push's own size did not.

**A record's delete names the newest row of the record its device
applied, and is the one write refused over a newer row.**
`DELETE /sync/records/{recordId}?applied_seq=n`: under the account lock,
a live row of the record above `n` answers **409** `record_changed` and
drops nothing; otherwise every live row goes and a tombstone replaces any
older one at the next `seq`, answered **200** `{"purged_count": k}`. A
record with no live row left — a retry whose first answer was lost —
answers `0` and spends no `seq`, because a tombstone is never a newer
row. `n` missing, not a number, or negative is **400**
`applied_seq_invalid`, raised by the controller, which reads the
parameter as text so the refusal keeps the `{"error": ...}` shape; both
refusals are mapped in `SyncController` itself, since `config/` may not
point into `sync/` (ADR-0025). Every
other write merges, so a stale one converges; a delete destroys, so a
stale one would destroy a restore its device never saw
([ADR-0018](../../../doc/adr/0018-records-on-the-wire.md)'s revision of
2026-10-07, `doc/architecture/wire-contract.md`). The check reads `seq`
and `deleted` and nothing else, `n` is stored and logged nowhere, and the
storage ceiling is not asked.

**A push that stores a checkpoint compacts its record, and both read paths
send a record as its newest checkpoint and the deltas still stored.**
Compaction runs inside the push's transaction for each record it stored a
new checkpoint of — a replay stores none, so it deletes nothing — and
deletes that record's deltas at or below the checkpoint's
`pulled_through_seq` and all but the `keepclone.sync.checkpoints-kept`
newest checkpoints (default 3), or that record's new checkpoint alone where
the push said `cuts_history` — the same statements at a depth of one, which
is how a name the user deleted leaves the account
([`doc/architecture/history.md`](../../../doc/architecture/history.md)) and
why a cutting checkpoint is still measured as a way out of a full account.
Tombstones stay. The older checkpoints kept
are history: pull and `records:fetch` leave out a checkpoint a later one of
its record supersedes, through the one `SUPERSEDED` predicate in
`SnapshotsRepository`. All of it reads `kind` and `seq` and never the
payload ([ADR-0001](../../../doc/adr/0001-server-never-reads-note-content.md));
[the wire contract](../../../doc/architecture/wire-contract.md) carries the
trap on why the checkpoint's own `seq` is not the boundary.

`pull`'s page limit counts the rows it returns, not the ones it steps over,
and its cursor still advances past a superseded checkpoint: the checkpoint
that supersedes it lies past the cursor too. `records:fetch` returns each
named record's rows in `seq` order — a delta pushed between a writer's pull
and its checkpoint comes before the checkpoint.

**Push is therefore the one endpoint that does not validate at the binding
edge.** `@Valid` can refuse a request or nothing, which is the opposite of
what per-record atomicity needs, so the snapshot rules — the record-id
shape, the content ceiling, `kind` and the position — live in
`SyncService`. The constants stay
in `SyncDtos.kt` with the reasoning that argues them, and the service
imports them, so there is one definition rather than two that can drift.

**Every opaque blob is capped, and each cap is checked where its refusal
has somewhere to go.** `content_json` may be at most **1 MiB** per snapshot,
`material_json` at most **16 KiB**, and an attachment at most
`keepclone.attachment.max-blob-size` (**10 MiB** unless configured, and
never above **500 MiB**, which a `bytea` value can still hand back) —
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
rather than one object is a separate refusal with a code of its own, below.

**An account's storage is bounded, and a write past the limit is refused
where the write is.** The limit is the account row's own
`storage_limit_bytes` while it is set and its `storage_limit_until` has not
passed, otherwise `keepclone.account.storage.default-bytes`, otherwise
nothing — which is the default, because on a private network the disk is
the ceiling ([ADR-0035](../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).
No endpoint sets the columns; an operator writes them by hand, and a hosted
plan will ([ADR-0036](../../../doc/adr/0036-a-hosted-plan-is-a-blind-signed-entitlement.md)).
What is compared with it is `total_bytes` below, so a refusal reads nothing
the figure did not already read.

```text
POST /sync/push           200; the record's group in `rejected` with reason
                          account_full and no field, every group that fits
                          stored beside it
PUT  /attachment/blobs/…  507 {"error": "account_full"}, nothing stored
```

A push refuses **per record**, for the reason any refusal there is per
record ([ADR-0028](../../../doc/adr/0028-outbox-gate.md)): room is checked
after shape, the tombstone and the position — a record refused
`record_deleted` is never charged against it — group by group in request
order,
each against the figure plus what the push has already accepted — so a
smaller group behind a refused one may still be stored. An upload has only
a status, and 507 rather than 413 because 413 already means "these bytes
will never be accepted" to the client; the same bytes are accepted the
moment the account frees room.

**A checkpoint is charged net of the compaction it triggers.** A group that
does not fit on what it adds but carries a checkpoint is stored and
compacted inside a JDBC savepoint, its record's bytes read before and after,
and rolled back (`Savepoints`); it is charged the growth, and nothing when
compaction frees at least what it adds. So a checkpoint that shrinks a full
account is stored however full it is — a way out, which the ceiling never
refuses — while one that would grow it past the limit, and every delta, is
refused as `account_full`. The measurement runs the push's own statements
under the lock push holds, so a replay or a concurrent push cannot make it
and the write disagree, and it runs only on an account already out of
room.

**What adds nothing is never refused.** A snapshot whose `client_change_id`
is already stored is not counted, so a replay after a lost ack is
acknowledged however full the account is — its bytes are in the figure
already. An upload of a blob the account holds answers 200 and writes
nothing. A new blob is checked and inserted in one short
transaction after its body has been read, and the check holds the account
row until the insert commits, so two uploads racing for the last of the
room cannot both be stored ([`persistence.md`](persistence.md)).

**Four calls never ask.** `DELETE /sync/records/{recordId}`,
`POST /sync/snapshots:purge` and `DELETE /attachment/blobs/{hash}` are how an
account gets back under, and `PUT /account/key-material` is a keyring an
account cannot be opened without. A ceiling that could refuse any of them
would have no exit.

**The request rate is not this application's.** A publicly reachable
deployment already needs a TLS-terminating proxy, and a per-IP or per-token
rate bound is a line of its configuration —
[`../../README.md`](../../README.md) shows one. The 429 it answers is one the
client already treats as temporary.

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

**201 stored, 200 already there.** The second is a replayed upload after a
lost ack, and it writes nothing: the row it finds is left as it is. **404
carries `blob_not_found`** on a download of an address this account never
stored anything at, which a device reads as bytes that may still be on their
way.

**The blob cap is enforced by the read, not by `Content-Length`.** The body
is read one byte past the configured maximum and refused there with **413**
`blob_too_large`, so a client that sends a wrong length or a chunked body
with none is refused all the same and nothing is stored. `Content-Length` is
only the cheap first refusal. `server.tomcat.max-swallow-size` is raised for
a related reason: past it Tomcat aborts the connection rather than
swallowing a body the application declined to read, and a refusal that
reaches the client as a reset looks like a network failure and is retried
forever. It is set to the highest cap the server accepts, 500 MiB, and not
to the cap in force: the refused body is a picture sealed under an earlier,
higher cap, so its size is bounded by the highest cap ever set. The
operator sets nothing for it. `TooLargeOverASocketTest` fails if it drops
below that ceiling, and drives a real port, where a client that sends the
whole body before reading gets the 413.

**The blob cap is published, because its refusal is permanent.**
`GET /server/info` carries it as `max_blob_bytes`, in bytes of the sealed
blob, straight from `AttachmentProperties.maxBlobSize`. The same bytes are
refused on every attempt, so a client that learnt the cap from a 413 would
learn it by losing a picture; reading it from the anonymous answer lets the
client refuse the picture before sealing it, and this server's 413 is left
for a cap an operator lowered after the picture was sealed. **Its body
always names `blob_too_large`, and that is a contract**: a reverse proxy in
front whose body limit is below the cap answers a 413 of its own, the
request never reaches this server, and a device reads a 413 without the
code as the proxy's, keeping the picture and sending it again rather than
marking it for good
([`backend/README.md`](../../README.md#bounding-one-blob)). The server's
413 body names no number: the answer that teaches it is the one read
before any upload.

**Deleting is an act, and the server carries it out blind.**
`DELETE /attachment/blobs/{hash}` answers **204** every time: for a stored
blob, for an address already deleted, and for one never stored. Which blobs
go is decided on the device that removes a picture or forgets a note — only a
client can read which blobs a note names — so every device that forgets the
same note may send the same deletes, and a repeat has nothing new to be told
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§5). There is no listing and no proposal: nothing on either side infers that a
blob is unreferenced.

**A delete leaves a marker, and the marker refuses the address.** The bytes go
at once and the row stays, in an explicit deleted state with no bytes and a
size of 0 ([`persistence.md`](persistence.md)). A download of it answers
**410** `blob_deleted`, and so does an upload, which stores nothing and asks
the ceiling nothing:

```text
                        stored blob     marker             never stored
GET    /blobs/{hash}    200, the bytes  410 blob_deleted   404 blob_not_found
PUT    /blobs/{hash}    200, nothing    410 blob_deleted   the ceiling, then
                        written                            201 stored
DELETE /blobs/{hash}    204, a marker   204, unchanged     204, a marker
```

410 and not 404, because the two tell a device opposite things. An address
never stored may still receive its bytes, so the device asks again later; the
only bytes that can arrive at a deleted one are the deleted ones, from a device
that has not heard of the delete yet, and accepting them would bring back
storage the user freed. An address never stored gets a marker on a delete for
that reason: it is the picture removed before its upload finished.

A delete is one statement over the primary key, and that key is what orders it
against an upload of the same address — whichever inserts second conflicts with
the first, so once a delete has answered no upload stores bytes there. It never
asks the ceiling and never takes the account row, so it does not wait behind an
upload asking for room.

**`GET /account/storage` says what an account holds, blindly.** Two figures
and their sum:

```json
{"snapshots": {"count": 12, "bytes": 34567},
 "blobs": {"count": 3, "bytes": 900000},
 "total_bytes": 934567,
 "limit_bytes": 1073741824,
 "limit_until": "2026-10-12T00:00:00Z"}
```

Separate rather than one number because they grow for different reasons and
a user looking at a full account has to see which half is growing: history
accumulates a version at a time, attachments a megabyte at a time.
`total_bytes` is the figure the limit above is enforced against. The account
comes from the token, as everywhere else; there is no parameter that could
name another.

`limit_bytes` is the limit that applies now and `limit_until` when it
lapses, and both are **absent** — not null, `non_null` inclusion drops them
— when nothing bounds the account, so a client reads a missing limit as
"unlimited" and never as zero. `limit_until` is absent as well for a limit
that does not lapse: the row's own limit with no `until`, or the
deployment's default. After `limit_until` the account falls back to the
default, and the answer changes with it.

Neither figure reads anything. The snapshot bytes are a sum over
`content_bytes`, a column Postgres generates from `content_json` and stores
beside it, and the blob bytes a sum over `size_bytes`, denormalised for this
one question a migration earlier — so no statement on either read path names
`content_json` or `bytes`, which is a property the next reader can check by
eye ([`persistence.md`](persistence.md)). The snapshot **count** is over
versions carrying content, not over rows, so a record left holding only a
tombstone reads as zero and zero: a tombstone is a fact about a record, not
a version of it, and counting it would make the count and the bytes describe
different sets. Key material is deliberately in neither figure — it is one
row an account cannot work without, and refusing an account for the size of
its own keyring would not be a quota.

**`records:fetch` answers with a figure per record; `pull` does not.**
`storage_by_record_id` sits beside `snapshots` — `{"snapshot_count": n,
"content_bytes": n}` per record — the way `push` answers with
`seq_by_client_change_id`. A caller that names records is asking about those
records, so what their history costs is metadata about something already
being asked for rather than a second endpoint. Its keys are exactly the
records the answer carries.

`pull` leaves the field **absent**, not null: the DTO is shared and Jackson's
`non_null` inclusion drops it, so a pull answers exactly as it did before the
field existed. That asymmetry is the design. A pull page holds many versions
of one record rather than one of many, so the group-by would land on a call
every device makes every five seconds; and echo suppression means a record
only this device edits never arrives by pull at all, so the figure that
mattered most would be the one that went stale.

**What no endpoint will answer is the size of a note including its
attachments.** That needs to know which blobs a record references, which is
readable only from an encrypted document, so it is permanently a client-side
join: the client takes the per-record figures from `records:fetch` and adds
the size of each blob the note names. An attachment belongs to exactly one
note, so the join is exact and the notes together add up to `total_bytes`
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
r4, r8, r10).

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
