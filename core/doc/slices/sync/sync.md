# sync — every record, sealed, sent and applied

```text
src/engine.rs    SyncEngine<H, C, P>: SyncConfig, CheckpointPolicy and
                 TailAsLargeAsCheckpoint; read_map, read_note,
                 write_records, open, close, delete_record, fork notices,
                 retry_rejected, set_keyring, set_token, status
src/pass.rs      the record pass as steps (record_start, record_answer,
                 record_cancel) and the drivers over them, sync_pass and
                 flush_on_exit; a record's delete and its answers; the
                 pull; HORIZON_MILLIS, the exit margin
src/checked.rs   checked_write: a command's check and its writes in one
                 transaction
src/fetch.rs     records:fetch: bootstrap, a forked note's rows again, a
                 record whose delete was refused
src/fork.rs      a note behind the horizon: its copy, reset, notice;
                 a note deleted for good elsewhere: an owed edit's copy
src/rebuild.rs   an account record rebuilt on a cut (ADR-0040)
src/rejoin.rs    a device coming back to an account it still holds
src/account_records.rs  adopt and republish; one active label per name
src/seal.rs      owed edits sealed as a checkpoint or a delta; the gate;
                 a full account's queue folded into checkpoints
src/push.rs      the push, its refusals, the echo, a full account
src/compact.rs   a note's local history cut back to the horizon
src/apply.rs     a pulled row applied or quarantined; the retry
src/header.rs    the sealed body: header JSON, then document bytes;
                 RecordType, and the class questions the engine asks
                 of it
src/records.rs   RecordDocument: a record's type mapped to its document
src/peer.rs      the CRDT peer id, one per account per device
src/change_id.rs a random v4 id: a change id or a new record's id
src/store.rs     the sync tables
src/note_index.rs  what each held note says, beside its row: filled by
                 the walks that read the notes, emptied by the database
src/changed_records.rs  which records were written since the readers
                 asked, numbered by the database: what a view re-reads
src/blobs.rs     a note's pictures as this device holds them: rows,
                 bytes, the deletes owed the server and the ones waiting
                 on a note's own delete
src/transfer.rs  the pictures' transfer beside the record flush: the
                 free, the uploads, the downloads; the blob deletes'
                 steps
src/orders.rs    an upload handed to the shell as an order under its
                 mover: what is owed, the orders out, the start report,
                 an answer read as a pass reads its own, the cancels
src/limits.rs    the server's cap on one blob: read from /server/info
                 as a session's first transfer call, kept in meta
src/http.rs      one request; what each status ends a pass in
src/http/native.rs  NativeHttp: the Http port over reqwest, every target
                 but the browser
src/wire.rs      the server's JSON
src/ports.rs     Http, Clock: what a host provides
src/status.rs    PassOutcome, AccountState, HoldReason, the details
src/error.rs     SyncError: what stops the engine, not what it expects
tests/support/   FakeServer, a hand-set clock, block_on, Device; the
                 FakeServer records every blob upload whole, so a test
                 can tell one sender's request from another's
```

## The rule that makes it a slice

**It knows the wire and the order of a pass, and nothing of what a
record holds.** A record's document is reached through `SyncSurface`
alone, so `loro` is named nowhere here — `grep -rn "loro" Cargo.toml` and
`grep -rn "loro::" .` over the crate return nothing, which is what holds
that line, since `cairn arch check` does not open `.rs` files. What a
settings key or a label entry means is the document crate's views
(`Settings`, `Labels`); the engine reads them where a pass acts on them
— a pointer to adopt, a cadence, a name to collapse — and defines none.

**It names no record's model.** Outside `header.rs`, the crate's source
names no kind as a string, compares no record's type with a named kind,
and reads or writes no note register or attachment: how a class of
record is treated is `RecordType`'s methods, and what a note holds — its
attachment hashes, its trash stamp, its rank, a copy's marks and
rewritten pictures — is the document crate's functions. The facade's
reads (`CheckedWrite::note`, `read_note`, `HeldNote`) hand the document
crate's `Note`, or a read the caller names, on without reading it. The type-to-document mapping in
`records.rs` and `engine.rs` is the one place a `RecordType` variant is
named; an `Edited` variant, which types an edit by the document it
carries, is named where that edit is handed in (a label repair in
`account_records.rs`, a command's writes in `checked.rs`).
The grep in `doc/toolbox.md` holds that line (ADR-0023's latest
revision).

## Where the cut runs

**The network and the clock are ports.** `Http` sends a fully formed
request and returns whatever status came back, `Unreachable` only when
nothing did; `Clock` is milliseconds. Both are generic parameters, so a
test runs the engine against `FakeServer` with no runtime, and a shell
brings its adapter — `reqwest` natively, `fetch` in a browser. The
request says which of its phases carries a picture, and the adapter
bounds each phase by the figures beside the port (`RequestBounds`),
because only the adapter sees where the headers end.

**The tables are this crate's, the migration is not.** Their SQL is in
`keepclone-storage`'s list of steps, where each step this crate uses
says so, so one `user_version` orders every table the core has; what every
column means is the module that reads it (`src/store.rs`,
`src/blobs.rs`, `src/note_index.rs`, `src/changed_records.rs`).

**`FakeServer` is the server's wire, not a second server.** It answers
push, pull, `records:fetch`, the purge and `/account/storage` as the
backend does, compaction and the checkpoint refusals included, with
faults a test switches on. Whether the backend really behaves so is the
backend's tests' and the live run's to say.

## What reaches it

The facade (`application`), natively: its `Account` holds a
`SyncEngine` over the ports it is given — `NativeHttp` and the system
clock for a shell, `FakeServer` and a hand-set clock in its tests. The
Flutter binding reaches it only through the facade's `Session`; the
browser's binding does not reach it (F099). How the engine works is
[`../../architecture/sync.md`](../../architecture/sync.md).
