# sync — the log, and everything that is allowed to touch it

Push, pull, the two purges, the device cursors and the tombstone sweep.
Nothing in the server points into this slice: it is the top of the graph,
and the only thing that reads `sync_snapshots` and `sync_device_cursors`.

## The rules that live here

**The server never reads note content.** `content_json` is a string this
slice stores and hands back — never parsed, validated, indexed or logged
([ADR-0001](../../../../doc/adr/0001-server-never-reads-note-content.md)).
Anything that would need the plaintext belongs on the client.

**The log is append-only, with one exception.** Rows are deleted only
through the two purge endpoints, and `snapshots:purge` refuses to delete a
note's highest `seq` — the rail that stops a buggy client deleting a note's
only remaining content.

**A push is idempotent**, on `(account_id, client_change_id)` with
`on conflict do nothing returning`, and it answers with the `seq` range it
occupied so a client can tell its own writes from a sibling's.

**`pull`'s cursor keeps advancing** even when a page comes back empty.

## The one boundary an import scan cannot see

`SnapshotsRepository.nextSeq` writes `accounts.last_seq` in plain SQL —
`account/`'s table, from this slice, under the account's advisory lock. It
is deliberate and documented on both sides (`account/Account.kt` says the
column is read and written only through that method), and it exists because
sequence allocation has to happen inside push's transaction: a Postgres
sequence would not roll back, and a failed push would burn numbers a client
cannot tell apart from a sibling's write.

It is written here rather than as an `approved_exception` because there is
no import to record. No registry field can hold it, and `bin/cairn arch
check` cannot find it either — the scan reads import statements, and there
is none — which is exactly why it is on this page.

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
