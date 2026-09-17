# sync — every record, sealed, sent and applied

```text
src/engine.rs    SyncEngine<H, C, P>: SyncConfig, CheckpointPolicy;
                 read_map, write_map, close, delete_record,
                 retry_rejected, set_keyring, set_token, status
src/pass.rs      sync_pass and flush_on_exit, in the order they run;
                 the pull; HORIZON_MILLIS and the exit margin
src/seal.rs      owed edits sealed as a checkpoint or a delta; the gate;
                 a full account's queue folded into checkpoints
src/push.rs      the push, its refusals, the echo, a full account
src/apply.rs     a pulled row applied or quarantined; the retry
src/header.rs    the sealed body: header JSON, then document bytes
src/records.rs   RecordDocument: a record's type mapped to its document
src/store.rs     the four sync tables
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
settings entry means is the record type's (F098), not the engine's.

## Where the cut runs

**The network and the clock are ports.** `Http` sends a fully formed
request and returns whatever status came back, `Unreachable` only when
nothing did; `Clock` is milliseconds. Both are generic parameters, so a
test runs the engine against `FakeServer` with no runtime, and a shell
brings its adapter — `reqwest` natively, `fetch` in a browser.

**The tables are this crate's, the migration is not.** Their SQL is step
0002 of `keepclone-storage`'s list, so one `user_version` orders every
table the core has; what every column means is `src/store.rs`.

**`FakeServer` is the server's wire, not a second server.** It answers
push, pull, `records:fetch`, the purge and `/account/storage` as the
backend does, compaction and the checkpoint refusals included, with
faults a test switches on. Whether the backend really behaves so is the
backend's tests' and the live run's to say.

## What reaches it

The facade (`application`), natively: its `Account` holds a
`SyncEngine` over `NativeHttp` and the system clock. No binding exposes
the account yet (F099, F100). How the engine works is
[`../../architecture/sync.md`](../../architecture/sync.md).
