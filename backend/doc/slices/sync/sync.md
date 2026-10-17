# sync — the log, and everything that is allowed to touch it

Push, pull, the two purges, the device cursors, the log's identity and
the tombstone sweep. Nothing in the server points into this slice: it is
the top of the graph, and the only thing that reads `sync_snapshots`,
`sync_device_cursors` and `sync_log_identities`.
Keeping it the top is what shapes the one port it implements for somebody
else, below.

## The rules that live here

**The server never reads note content.** `content_json` is a string this
slice stores and hands back — never parsed, validated, indexed or logged
([ADR-0001](../../../../doc/adr/0001-server-never-reads-note-content.md)).
Anything that would need the plaintext belongs on the client.

**The log is append-only, with two exceptions.** Rows are deleted through
the two purge endpoints, and `snapshots:purge` refuses to delete a record's
highest `seq` — the rail that stops a buggy client deleting a record's only
remaining content. And a push that stores a checkpoint deletes its record's
deltas at or below the checkpoint's `pulled_through_seq` and all but the
`keepclone.sync.checkpoints-kept` newest checkpoints; a delta above the
position was pushed after the writer's pull and is never touched. Pull and
`records:fetch` send a record as its newest checkpoint and the deltas still
stored, leaving out the older checkpoints through the one `SUPERSEDED`
predicate in `SnapshotsRepository`
([ADR-0040](../../../../doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).

**Every call is checked against the log first** (`LogIdentityCheck`,
[ADR-0045](../../../../doc/adr/0045-a-restored-log-is-found-by-its-identity.md)).
`SyncController` reads `Keepclone-Log-Id` and `Keepclone-Log-Seen`, takes
the highest position the call names — Seen, a pull's cursor, a
checkpoint's `pulled_through_seq`, a delete's `applied_seq` — and asks
for a verdict before it calls `SyncService`. A call naming another
identity than the account's, or a position above `last_seq`, is refused
409 `log_restarted` with the identity to read from now on; the second
replaces the identity first, under the account lock and only once the
position is found above the end again with the lock held. **The verdict
is its own transaction**, committed before the controller throws: thrown
out of the service's transaction, as `record_changed` is, the new
identity would roll back with the refused call. Nothing of a refused call
runs, so it writes no device cursor, spends no `seq` and compacts or
purges nothing. `SyncController` maps the refusal itself, with the
identity in the body, for the same reason as `record_changed` below. The
identity is never logged; `LogRestartedException` carries it as a field,
not in its message.

**A row's `kind` and a checkpoint's `pulled_through_seq` are checked in
`SyncService`, per record**, beside the id shape and the content ceiling.
The position may not be negative — one above the account's `last_seq`
never reaches the service (above) — and a
new checkpoint's may not fall below its record's newest stored checkpoint:
that checkpoint's compaction already deleted deltas the new one lacks.
**The position is never stored**; kept, it would record how far behind each
writer was.

**A record's delete is refused over a row its device never applied.**
`purgeRecord` takes the `applied_seq` the device names and, under the
account lock and before it deletes anything, asks `holdsLiveRowAbove` —
`seq` and `deleted`, nothing else. A live row above it is
`RecordChangedException`, a 409 `record_changed`, and nothing is
dropped; the tombstone is never such a row, so a retried delete answers
0 and spends no `seq`. The number is compared and dropped, stored and
logged nowhere (`../../architecture/api.md`). `SyncController` maps
that refusal, and the 400 `applied_seq_invalid`, onto the
`{"error": ...}` body itself, with handlers of its own: mapped in
`config/`'s `ApiExceptionHandler`, they would be the first arrow into
this slice
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md)).

**A push is idempotent**, on `(account_id, client_change_id)` with
`on conflict do nothing returning`, and it answers with the `seq` range it
occupied so a client can tell its own writes from a sibling's.

**`pull`'s cursor keeps advancing** even when a page comes back empty.

**A record the account holds a tombstone for is refused**, as
`record_deleted` on every row and with no field, and the rest of the
batch is stored
([ADR-0013](../../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)).
The check is the second in `refusedRecords`, after shape and before the
checkpoint's position and the room, so a deleted record is never charged
against the room nor told `account_full`. `tombstonedRecordIds` asks once
per push, under the lock, and reads `record_id` and `deleted` alone. A
replay of a row the purge deleted is refused with the rest; once the
tombstone is collected, nothing is refused.

**A record that would carry the account past its storage limit is
refused**, as `account_full` with no field, and every group that fits is
stored beside it
([ADR-0035](../../../../doc/adr/0035-an-accounts-storage-is-bounded.md)).
The check is the last in `refusedRecords`, after shape, the tombstone and
the checkpoint's position, under the
advisory lock push already holds. A group carrying a checkpoint that does
not fit is measured net of its compaction inside a savepoint and charged
only its growth, so a checkpoint that frees at least what it adds is stored
on a full account. Groups are checked in request order against the figure
plus what this push has already accepted, so a smaller group behind a
refused one may still fit. A group is charged only for its snapshots whose
`client_change_id` is not stored yet, because a replay is in the figure
already. Its bytes are measured on the request as UTF-8, which is what `content_bytes` stores, and asking
`StorageCeiling` holds the account row until push commits
([`../account/account.md`](../account/account.md)).

## The one boundary an import scan cannot see

`SnapshotsRepository.nextSeq` writes `accounts.last_seq` in plain SQL —
`account/`'s table, from this slice, under the account's advisory lock. It
is deliberate and documented on both sides (`account/Account.kt` says the
column is read and written only through that method), and it exists because
sequence allocation has to happen inside push's transaction: a Postgres
sequence would not roll back, and a failed push would burn numbers a client
cannot tell apart from a sibling's write.

It is written here rather than as an `approved_exception` because there is
no import to record. No registry field can hold it, and `cairn arch
check` cannot find it either — the scan reads import statements, and there
is none — which is exactly why it is on this page.

## The one port this slice implements rather than publishes

`SyncSnapshotStorage` implements `account.SnapshotStorage` — a port declared
in `account/` and implemented here, which is the reverse of every other edge
on this side.

It is the shape "nothing points into `sync/`" forces. The question is
`account/`'s (a quota is a fact about an account, and `GET /account/storage`
is where it is answered), the answer is this slice's, and an
`account -> sync` import would be the first arrow ever aimed at this
package. Declaring the port on the asking side turns it round
([ADR-0025](../../../../doc/adr/0025-backend-slices-own-their-tables.md),
2026-09-10). It stays one method over one account, like `DeviceDirectory`'s
three going the other way — there is no way to walk it into a listing.

**It costs no read of content.** `SnapshotsRepository` sums `content_bytes`,
a column Postgres generates from `content_json` and stores beside it, so no
statement here names `content_json` to get a size
([`../../architecture/persistence.md`](../../architecture/persistence.md)).
The count is over versions carrying content, so a tombstone adds to neither
figure.

The same figures per record ride on `records:fetch`, in
`storage_by_record_id`. **`pull` deliberately carries none** — it runs every
few seconds on every device, its page holds many versions of one record
rather than one of many, and echo suppression means a record only one device
edits never arrives by pull at all, so the figure that mattered most would
be the one that went stale. The field is nullable and left null there, which
`non_null` inclusion turns into an absent field rather than a null one.

## Two persistence styles, deliberately

This slice uses `JdbcClient` and plain SQL where the rest of the server uses
JPA: keyset scans, `insert … on conflict do nothing returning` and
`greatest(…)` upserts are not things JPA expresses. Do not unify them.

## What a change here obliges

Anything touching sync semantics needs a test for the **sibling-device**
path, not only the happy local one, and a check in
`backend/tool/smoke_test.py` for any new endpoint or guarantee. The sync
model itself is described once at the repository root
(`doc/architecture.md`) because it spans both sides of the wire — read that
before changing anything here.
