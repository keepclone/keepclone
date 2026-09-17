# The sync engine

`keepclone-sync` keeps a device's records and the account's log in step:
every record is a document, every row the server stores is that
document's sealed delta or checkpoint, and the engine seals, sends, pulls
and applies them. What the rows look like on the wire, and what the
server does with them, is the repository's
[`doc/architecture/wire-contract.md`](../../../doc/architecture/wire-contract.md)
and [`sync-loop.md`](../../../doc/architecture/sync-loop.md); this page is
how the core does its half. The decisions are ADR-0040 (rows as deltas
and checkpoints), ADR-0041 (padding), ADR-0024 (quarantine), ADR-0026
(format rungs) and ADR-0028 (the gate).

```text
CD  the engine and what it holds                (ports: supplied by a host)

 keepclone-core::Account ──▶ SyncEngine<H: Http, C: Clock, P: CheckpointPolicy>
   settings_get/set,            │ read_map, write_map, close, delete_record,
   sync_pass, flush_on_exit,    │ retry_rejected, set_keyring, set_token,
   close_record, status         │ status, sync_pass, flush_on_exit
                                │
        ┌───────────────┬───────┴────────┬───────────────────┐
        ▼               ▼                ▼                   ▼
   keepclone-crypto  keepclone-document  keepclone-storage   ports
   seal_record,      SyncSurface,        Storage::transaction Http: NativeHttp
   open_record,      MapRecord           the four sync tables  (reqwest) or a
   padding                               (migration 0002)      fake; Clock
```

## What is built, and what is F098's

```yaml
built:
  record types:  settings, as a MapRecord (a Loro map of scalars)
  rows:          checkpoint or delta, sealed with seal_record, padded
  pass:          quarantine retry, deletes, pull, seal, gate, push, echo
  exit flush:    deltas without a pull after a recent pull; else pull first
  server states: unreachable, 5xx/429, 426, 401, refused record, full
  facade:        Account (native), over NativeHttp and the system clock
  proven:        against FakeServer (tests/), and live against a backend
                 (keepclone-core/tests/live_sync.rs)
F098:
  - labels, devices and notes as record types; what a settings key means
  - the checkpoint policy's tail-size rule (the seam is CheckpointPolicy)
  - the horizon, a shallow note checkpoint, the fork a stale device makes
  - bootstrap from records:fetch; the local export that keeps a note's
    history (see the trap on local bytes below)
F099/F100:
  - the browser's fetch adapter and the web shell; the bindings exposing
    Account; a runtime on each shell
```

## The sealed body

```text
padded plaintext = u32 BE body length ‖ body ‖ zeros   (512-byte floor,
                                                        Padmé above it)
body             = u16 BE header length ‖ header JSON ‖ document bytes
header           = {"type": "settings", "format": 1,
                    "min_read": 1, "min_write": 1}
```

`seal_record` pads the body and seals it under a fresh content key
wrapped by the keyring's active epoch, the record id bound as AAD
([`doc/encryption.md`](../../../doc/encryption.md)). The header is inside
the ciphertext and the padding: the server learns neither what a record
is nor which generation wrote it. `kind` is not in the header — it rides
beside the record id on the wire, because the server compacts by it.

A reader holds, never skips, a row it cannot apply: one that does not
open, whose header is malformed, whose `type` it does not know, or whose
`min_read` is above `GENERATION`. A record whose newest applied row has a
`min_write` above it is gated `needs-a-newer-writer`.

## The four tables

Step 0002 of `keepclone-storage`'s migration list; `src/store.rs` says
what every column means.

```yaml
sync_records:    one row per record: its type, its document as local
                 bytes, exported_version (through the newest sealed row),
                 delivered_version (through the newest row the server
                 stored), has_checkpoint, due_at, tombstoned,
                 pending_import, newest_min_write
sync_outbox:     sealed rows in the order they were sealed: kind,
                 envelope, the version they export through, the
                 pulled_through_seq a checkpoint carries, queued | held
                 and why
sync_quarantine: rows from the server that did not apply, by seq, with an
                 error type and the app version they failed in
sync_cursor:     one row: the cursor, the account's state, the app version
                 a 426 was seen in, when a pull last drained, and the
                 storage baseline read after an account_full refusal
```

What lives only in memory is what must not outlive the process: the
`seq`s of this process's own pushed rows still ahead of the cursor, when
storage was last read, and when a pass last completed.

## The pass

```text
SD  sync_pass

 1 retry quarantine   oldest first; a record's chain stops at its first
                      row that still does not apply
 2 send deletes       DELETE /sync/records/{id} for each tombstoned record
 3 pull to drain      page by page; each page's effects and the cursor in
                      one transaction; a tombstone forgets its record and
                      its outbox; a row carrying one of our change ids
                      retires that outbox row and is not imported
 4 seal what is due   export since exported_version as a delta, or a
                      checkpoint (pulled_through_seq = cursor) when the log
                      holds none and none is queued, or the policy asks —
                      never while the record has a quarantined row or a
                      pending import
 5 gate               frozen-by-quarantine | needs-a-newer-writer;
                      rejected-permanently stays until retry_rejected or a
                      later edit supersedes it
 6 push               one batch in outbox order; stored rows retired,
                      refused records held; account_full and
                      pulled_through_seq_behind_checkpoint keep rows queued
 7 echo               an ack contiguous with the cursor moves the cursor
                      past this device's own rows
```

An edit is scheduled, not sent: `write_map` sets `due_at` to now plus the
cadence (5 s by default, restarted by every edit), and `close` makes it
due now. **The exit flush** seals every owed edit whatever its schedule.
When the last drained pull is inside `HORIZON_MILLIS -
EXIT_WITHOUT_PULL_MARGIN_MILLIS` (60 days) it pushes deltas without
pulling; otherwise it pulls first, and a pull that does not complete
leaves the edits sealed as deltas and queued.

**A full account.** An `account_full` refusal sets the state `full` and
reads `GET /account/storage` as a baseline. Nothing is held: while full,
and once a storage read is due and shows no room, each record with queued
deltas is folded into one checkpoint, and only checkpoints are pushed —
the server stores one when the deltas it lets go free what it adds
(ADR-0035). A later read showing less stored, or a higher limit, ends the
state.

**How a status is classified** is `src/http.rs`: 2xx answered; 426
records `upgrade_required` with the app version, and no pass runs until
the version changes; 401 records `signed_out` until `set_token`; 429 and
5xx end the pass with everything queued; 400, 409, 413 or 422 on a push
hold the batch `refused-whole-request`; anything else is
`SyncError::UnexpectedStatus`. `Unreachable` ends the pass as offline.

## A checkpoint is sealed only in a sync that pulled

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/push.rs
```

A checkpoint's `pulled_through_seq` tells the server it may delete the
record's deltas up to that position. That is only true if everything of
the record up to there is in the checkpoint, which only a pull in the
same sync makes so; and a row still quarantined, or an import still
pending inside the document, is past the cursor without being in it. So
`Checkpoints::Forbidden` in an exit flush that did not pull, and
`kind_for` answers a delta for a frozen record. A test that expects a
checkpoint has to drive a sync that pulls: the exit flush after a recent
pull sends a delta.

## `pulled_through_seq_behind_checkpoint` is a retry, not a refusal

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/push.rs
    - core/crates/keepclone-sync/src/seal.rs
```

The server refuses a checkpoint whose position is below the record's
newest stored checkpoint: another device checkpointed in between, and
storing this one would make a fresh device read a checkpoint that lacks
what the other one deleted. Holding the row `rejected-permanently` would
freeze the record for good over an ordinary race. The engine pulls to
drain, drops the record's queued rows, seals one row from
`delivered_version` — a checkpoint if one is still owed — and pushes once
more in the same pass. In an exit flush without a pull the rows wait,
queued, for the next pass.

## A record's local bytes must keep its history

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/records.rs
```

`sync_records.document` is what `RecordDocument::to_local` returns, and a
delta is exported from it since `exported_version` or, after a refusal,
since `delivered_version`. Both can be older than what the document last
checkpointed. A `MapRecord`'s checkpoint is Loro's full snapshot, so it
serves as local bytes. A note's `export_checkpoint` is shallow (ADR-0040's
horizon) and cannot: a delta since a version behind its shallow root does
not export. Notes need a local export that keeps history before they go
through the engine (F098).

## The native adapter needs a tokio runtime

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http/native.rs
    - core/crates/keepclone-core/src/account.rs
```

`NativeHttp` is `reqwest` (rustls, no default features beyond it), and
`reqwest` drives its connections on tokio's reactor: awaiting
`Account::sync_pass` outside a tokio runtime panics with "there is no
reactor running". The engine itself needs no runtime — its tests poll the
future by hand against `FakeServer` — so the requirement is the adapter's
and every native shell's. The live tests use `#[tokio::test]`. What
`reqwest` buys is HTTP/1.1 and TLS without writing either; what it costs
is tokio, hyper and `aws-lc-rs` in every native build, the Flutter
binding's included.

## The ports return `impl Future`, not `async fn`

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/ports.rs
```

`trait Http { fn send(&self, Request) -> impl Future<Output = …>; }` is
what an `async fn send` in the trait would mean, without rustc's
`async_fn_in_trait` lint, which `-D warnings` turns into an error. An
implementer still writes `async fn send`. Generics rather than boxed
futures, and `cargo build --target wasm32-unknown-unknown -p
keepclone-sync` builds, so the browser's adapter can implement the same
trait.

## The live tests

`core/crates/keepclone-core/tests/live_sync.rs`, every test `#[ignore]`,
reading `KEEPCLONE_SERVER_URL` and failing when it is unset or the server
does not answer. Each creates an account (`POST /accounts`), enrols its
devices (`POST /auth/enrol`) and generates a keyring locally; nothing
uploads key material. Run them against a stack of your own
(`backend/README.md`), never the shared one: `doc/toolbox.md` has the
row. A replayed push is produced without a fault injector: the device's
database is copied while it owes a sealed row, and both copies send it
from an exit flush after a recent pull, which pushes without pulling.
