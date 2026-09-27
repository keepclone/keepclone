# sync — every record, sealed, sent and applied

```text
src/engine.rs    SyncEngine<H, C, P>: SyncConfig, CheckpointPolicy and
                 TailAsLargeAsCheckpoint; read_map, read_note,
                 write_records, open, close, delete_record, fork notices,
                 retry_rejected, set_keyring, set_token, status
src/pass.rs      the record pass as steps (record_start, record_answer,
                 record_cancel) and the drivers over them, sync_pass and
                 flush_on_exit; the pull; HORIZON_MILLIS, the exit margin
src/checked.rs   checked_write: a command's check and its writes in one
                 transaction
src/fetch.rs     records:fetch: bootstrap, a forked note's rows again
src/fork.rs      a note behind the horizon: its copy, reset, notice
src/account_records.rs  adopt and republish; one active label per name
src/seal.rs      owed edits sealed as a checkpoint or a delta; the gate;
                 a full account's queue folded into checkpoints
src/push.rs      the push, its refusals, the echo, a full account
src/compact.rs   a note's local history cut back to the horizon
src/apply.rs     a pulled row applied or quarantined; the retry
src/header.rs    the sealed body: header JSON, then document bytes
src/records.rs   RecordDocument: a record's type mapped to its document
src/store.rs     the sync tables
src/note_index.rs  what each held note says, beside its row: filled by
                 the walks that read the notes, emptied by the database
src/limits.rs    the server's cap on one blob: read from /server/info
                 as a session's first transfer call, kept in meta
src/http.rs      one request; what each status ends a pass in
src/http/native.rs  NativeHttp: the Http port over reqwest, every target
                 but the browser
src/wire.rs      the server's JSON
src/ports.rs     Http, Clock: what a host provides
src/status.rs    PassOutcome, AccountState, HoldReason, the details
tests/support/   FakeServer, a hand-set clock, block_on, Device
```

## The rule that makes it a slice

**It knows the wire and the order of a pass, and nothing of what a
record holds.** A record's document is reached through `SyncSurface`
alone, so `loro` is named nowhere here — `grep -rn "loro" Cargo.toml` and
`grep -rn "loro::" .` over the crate return nothing, which is what holds
that line, since `cairn arch check` does not open `.rs` files. What a
settings key, a label entry or a note register means is the document
crate's views (`Settings`, `Labels`, `MetaKey`); the engine reads them
where a pass acts on them — a pointer to adopt, a cadence, a copy's
`forked_from` — and defines none.

## Where the cut runs

**The network and the clock are ports.** `Http` sends a fully formed
request and returns whatever status came back, `Unreachable` only when
nothing did; `Clock` is milliseconds. Both are generic parameters, so a
test runs the engine against `FakeServer` with no runtime, and a shell
brings its adapter — `reqwest` natively, `fetch` in a browser. The
request says which of its phases carries a picture, and the adapter
bounds each phase by the figures beside the port (`RequestBounds`),
because only the adapter sees where the headers end.

**The tables are this crate's, the migration is not.** Their SQL is steps
0002 and 0003 of `keepclone-storage`'s list, so one `user_version` orders
every table the core has; what every column means is `src/store.rs`.

**`FakeServer` is the server's wire, not a second server.** It answers
push, pull, `records:fetch`, the purge and `/account/storage` as the
backend does, compaction and the checkpoint refusals included, with
faults a test switches on. Whether the backend really behaves so is the
backend's tests' and the live run's to say.

## What reaches it

The facade (`application`), natively: its `Account` holds a
`SyncEngine` over the ports it is given — `NativeHttp` and the system
clock for a shell, `FakeServer` and a hand-set clock in its tests. No
binding exposes the account yet (F099, F100). How the engine works is
[`../../architecture/sync.md`](../../architecture/sync.md).
