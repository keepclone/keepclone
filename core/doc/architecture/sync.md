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
   notes, labels, device      │ read_map, read_note, write_map,
   names, settings, bootstrap,│ write_note, write_records, open, close,
   sync_pass, flush_on_exit,  │ delete_record, fork_notices, bootstrap,
   fork notices, status       │ sync_pass, flush_on_exit, status
                              │
        ┌───────────────┬─────┴──────────┬───────────────────┐
        ▼               ▼                ▼                   ▼
   keepclone-crypto  keepclone-document  keepclone-storage   ports
   seal_record,      SyncSurface over    Storage::transaction Http: NativeHttp
   open_record,      MapRecord and       the sync tables      (reqwest) or a
   padding           LoroDocument;       (migrations 0002,    fake; Clock
                     Settings, Labels    0003)
```

## What is built

```yaml
record types:  settings, labels, devices (each a MapRecord, a Loro map of
               scalars) and note (a LoroDocument)
rows:          checkpoint or delta, sealed with seal_record, padded
checkpoints:   the first row a record's log holds, then whenever the
               deltas pushed since the last one weigh what it weighs; a
               note's is cut at the horizon, an account record's keeps
               its history back to the last cut
cuts:          a write that removes a name — a label deleted for good, a
               label renamed, a device renamed — and a label's trash,
               restore or create that brings it back leave their record
               owing a cut; the checkpoint that follows carries the state
               alone and its push says cuts_history
pass:          quarantine retry, blob deletes, record deletes, pull, the
               fetch a fork owes, adopt and republish, seal, gate, push,
               echo, compaction
attachments:   a note's pictures, sealed as blobs at the hash of their
               ciphertext, with a transfer pass of their own beside this
               one ([`attachments.md`](attachments.md))
bootstrap:     a fresh device fetches the settings, then the labels and
               devices records they point at, then passes
exit flush:    deltas without a pull after a recent pull, a record owing
               a cut held back for the next pass; else pull first
server states: unreachable, 5xx/429, 426, 401, refused record, full
facade:        Account (native), over any Http and Clock
proven:        against FakeServer (tests/), and live against a backend
               (keepclone-core/tests/live_sync.rs, live_convergence.rs,
               live_attachments.rs)
not here:      the browser's fetch adapter and the web shell; the bindings
               exposing Account; a runtime on each shell (F099, F100)
```

## The sealed body

```text
padded plaintext = u32 BE body length ‖ body ‖ zeros   (512-byte floor,
                                                        Padmé above it)
body             = u16 BE header length ‖ header JSON ‖ document bytes
header           = {"type": "settings" | "labels" | "devices" | "note",
                    "format": 1, "min_read": 1, "min_write": 1}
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

**A note row that leaves the note breaking its types is held as
`malformed-payload`** ([ADR-0039](../../../doc/adr/0039-a-note-is-a-crdt-document-of-our-own.md)'s
fields). `apply.rs`'s import checks the merged note
(`RecordDocument::breaks_its_types`, the document crate's
`Document::check`) after it imports and before it stores, and the
reset of a note behind the horizon checks the checkpoint before any
copy is made (`fork.rs`). The note this device holds stays as it was;
a later row of the record is held behind the first; a retry of the
held row goes back through the same import and the same check. The
quarantine entry (record, seq, reason, never a byte) is the record of
the bug; no line is logged beside it.

## The tables

Steps 0002 to 0014 of `keepclone-storage`'s migration list;
`src/store.rs` says what every column means, `src/blobs.rs` the
blob tables', `src/note_index.rs` the index's and
`src/changed_records.rs` the one that numbers what was written.

```yaml
sync_records:    one row per record: its type, its document as local
                 bytes, exported_version (through the newest sealed row),
                 delivered_version (through the newest row the server
                 stored), has_checkpoint, due_at, tombstoned,
                 newest_min_write; checkpoint_bytes and deltas_bytes
                 (what the checkpoint rule compares), created_here,
                 compact_due, refetch_due, cut_due; awaiting_reread, a
                 note a rejoin owes a verdict on (step 0008;
                 [below](#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains));
                 applied_seq, the newest row of the record applied here,
                 and unapplied_seq, the lowest row a delete here forgot
                 unread — what the record's delete names (step 0009;
                 [below](#a-notes-delete-is-stored-state-not-a-step-of-the-pass));
                 push_unanswered, a record a push carried that no
                 answer has spoken for, which the server may hold
                 (step 0012; [below](#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains));
                 put_back_due, a record owing its put-back after the
                 log restarted (step 0013;
                 [below](#a-restored-log-is-read-again-and-every-record-put-back));
                 uncut_document, an account record's document as it
                 stood before a cut the server has not stored (step
                 0014; [below](#a-devices-own-unstored-cut-keeps-the-history-it-dropped))
sync_outbox:     sealed rows in the order they were sealed: kind,
                 envelope, the version they export through, the
                 pulled_through_seq a checkpoint carries, cuts_history,
                 queued | held and why
sync_quarantine: rows from the server that did not apply, by seq, with an
                 error type and the app version they failed in
sync_waiting:    rows from the server whose import waits on history not
                 read yet, sealed, by seq (step 0006); one still waiting
                 when a pull drains moves to sync_quarantine as
                 missing-history
sync_cursor:     one row: the cursor, the account's state, the app version
                 a 426 was seen in, when a pull last drained, the
                 storage baseline read after an account_full refusal,
                 and the log's identity and Seen, the highest position
                 heard in it (step 0013)
sync_notices:    the copies a fork made, until the shell acknowledges
                 them: copy id, note id, cause
blobs,           a note's pictures on this device: what the account
blob_contents,   holds at each address, the sealed bytes themselves, the
blob_deletes,    addresses this device owes a delete of, and each address
blob_delete_     a note deleted here named with that note, whose own
  waits:         delete holds back the address's (step 0010). Step 0005,
                 and column by column in `src/blobs.rs`
                 ([`attachments.md`](attachments.md))
note_index,      what each closed note says, derived from its row: the
note_index_      Note as JSON and its updated_at, and the addresses it
  addresses:     names in its order. Filled by the walks that read the
                 notes, emptied by three triggers on sync_records; no
                 writer touches it. Step 0007
                 ([`storage.md`](storage.md#a-derived-table-is-invalidated-by-the-database-never-by-its-writers))
changed_records: each record written since the readers last let it go,
                 numbered in the order of its last write: what an open
                 view re-reads, and where the status's queries find a
                 note the index misses. Numbered by three triggers on
                 sync_records, let go by the application once every view
                 has read it; no writer touches it. Step 0011 (same page)
meta:            the key/value table migration 0001 creates. One row is
                 the engine's: peer_id, this device's CRDT peer id for
                 this account
```

The `peer_id` row is a random `u64` the engine mints on the first open
and reads on every one after (`src/peer.rs`). It is device-local by
construction — never synced, never inside a record, never derived from
anything that travels — and every document the engine builds is
constructed on it, which is what keeps a record's version vector growing
with the devices that touched it rather than with the times they were
opened ([`document.md`](document.md#a-peer-id-is-minted-once-per-device-and-never-leaves-it)).
The row holds the account it was minted for beside the value,
`"<settings id> <decimal peer>"`: this database is otherwise untied to an
account, so a row naming another one is re-minted rather than adopted,
and two accounts on one device can never share a peer.

What lives only in memory is what must not outlive the process: the
`seq`s of this process's own pushed rows still ahead of the cursor, when
storage was last read, when a pass last completed, the records a shell
holds open, the notes a fork reset since the shell last asked, whether a
pull has reached the end of the log in this session, the addresses a
drawing is waiting on, and the addresses whose bytes arrived and did not
hash.

## The pass

Every call of the pass to `/sync/` names the log's identity and Seen
(`http.rs`, `log_request`); one answered `log_restarted`, whichever step
sent it, restarts the log and goes back to step 4 from 0
([below](#a-restored-log-is-read-again-and-every-record-put-back)).

```text
SD  sync_pass

 0 settings aside     a settings record whose stored bytes do not decode
                      owes a fetch (step 5), keeps its bytes and loses
                      what it owed; the exit flush does this too
                      ([below](#an-unreadable-settings-record-is-set-aside-and-fetched-again))
 1 retry quarantine   oldest first; a record's chain stops at its first
                      row that still does not apply; a released row that
                      waits on history becomes a waiting row, unless it
                      was held as missing-history: that one stays held
                      and stops no chain
 2 send blob deletes  DELETE /attachment/blobs/{address} for each address
                      this device owes; first, so on a full account the
                      room a delete frees is free before the edit's
                      version asks for it (ADR-0014 §5); a 204 makes a
                      full account's storage read due (step 10)
 3 send deletes       DELETE /sync/records/{id}?applied_seq=n for each
                      record deleted here; taken, it is forgotten and its
                      pictures' deletes are owed, and sent at once; a 200
                      makes a full account's storage read due (step 10);
                      refused record_changed, it owes a fetch (step 5)
                      ([below](#a-notes-delete-is-stored-state-not-a-step-of-the-pass))
 4 pull to drain      page by page; each page's effects and the cursor in
                      one transaction; a tombstone forgets its record,
                      after keeping an edit this device owes of a note
                      as a copy, and merging a labels or devices record
                      the settings left into the one they point at; a row
                      carrying one of our change ids retires that outbox
                      row and is not imported; a note checkpoint cut after
                      this device's history forks it; an account record's
                      checkpoint cut where this device's history does not
                      start rebuilds it, and a row of one written before
                      that cut is let go and leaves the record owing one;
                      a row whose import waits on history not read yet is
                      kept waiting beside its record's document, and a
                      record's waiting rows are imported again whenever a
                      row of it applies; every row but a tombstone clears
                      its record's rejoin mark, and a pull that drains
                      ends each note still marked as a tombstone would,
                      then holds a row still waiting as missing-history;
                      a row of a record deleted here is dropped; a row of
                      the settings set aside is left to step 5
 5 refetch            records:fetch every note a fork reset, every
                      record whose delete was refused, and the settings
                      set aside: the last two are forgotten and their
                      rows applied as for a record never held, in one
                      transaction; a refused delete's rows count as
                      received
 6 account records    adopt and republish; a purged id repaired; one
                      active label per name
 7 open records due   every record a shell holds open owes its edit now,
                      so a note somebody is writing goes out with the
                      rest; one owing nothing is left alone
 8 seal what is due   export since exported_version as a delta, or a
                      checkpoint (pulled_through_seq = cursor) when the log
                      holds none and none is queued, or the policy asks —
                      never while the record has a quarantined row or a
                      waiting row; a record owing a cut seals one
                      instead, marked cuts_history, and its queued rows go;
                      in pieces of RECORDS_PER_STEP records or
                      STEP_BUDGET_MILLIS, the records owed as it starts,
                      then the cuts
 9 gate               recomputes two of the three holds on each queued
                      row; skips a row the push (step 10) held
                      rejected-permanently, which only a later edit or
                      the person's retry releases
10 push               nothing while a note awaits a rejoin's re-read;
                      otherwise one batch in outbox order, each record in
                      it flagged push_unanswered until an answer speaks
                      for it; stored rows retired,
                      refused records held; account_full,
                      pulled_through_seq_behind_checkpoint and
                      record_deleted keep rows queued, the last two
                      answered by one pull: in the same pass after the
                      first batch when the pass may pull, otherwise in
                      the next pass
11 echo               an ack contiguous with the cursor moves the cursor
                      past this device's own rows
12 compact            every note owing it that is not open and has nothing
                      due, queued, held or waiting; in pieces as step 8
```

**The three holds are described once, at the root**: what each means,
how a row gets it and loses it, and what is not a hold are in
[`sync-loop.md`](../../../doc/architecture/sync-loop.md#the-outbox-gate).

**The pass is steps, and the network is between them.** A step is a
plain call on the engine that runs its transactions and answers the
next request or the end (`record_start`, `record_answer` in
`src/pass.rs`); the request borrows nothing of the engine, so whoever
holds the engine sends it and serves other commands while it is out
(ADR-0038, "One writer, and what it serialises"). Every write is
already one transaction — a page and its cursor, an ack and its cursor,
the seal, the gate, compaction — so the store is consistent at every
wait. `sync_pass` and `flush_on_exit` are the same steps driven in one
call, as `bootstrap` drives them inside a join. **Each step ends in the
open notes' refresh** (`keepclone-core`'s `Account::record_answer`),
with no wait between the page's transaction and it: a page that
rewrote an open note is merged into its session, a fork reset reopens
the session and renews its view log, and a tombstone drops it with its
view log and carets, before the next command is served; a purge the step's pull brought is taken
off the notes it left the label on in the same step.

**A step may also end with no call.** A sync's seal (step 8) and its
compaction (step 12) each grow with the notes owed — a person back
from writing offline owes hundreds — so a step seals or compacts at
most `RECORDS_PER_STEP` (10) records, or what `STEP_BUDGET_MILLIS`
(8 ms on the engine's clock) allows, always at least one, and ends in
`RecordStep::Continue`; `record_continue` takes the next piece. The
pass is parked and in flight between two pieces as on a call:
`record_start` is refused, an answer is refused, and `record_cancel`
leaves what the pieces sealed queued and the rest owed. Above the
engine the continue is a call that sends nothing and answers as soon
as it is polled (`application/calls.rs`), so a binding posts its turn
behind the commands already waiting, and a keystroke waits for the
piece that was running, not for the seal.

What a sync seals is fixed as its sealing starts: the records owing an
edit due by then, in their order, and once those are sealed the
records owing a cut. Each piece reads each record again in its own
transaction. One still owing an edit is sealed with whatever was
typed into it meanwhile, even when that moved its due time past the
pass's own — so the open note step 7 brought due goes out in this
pass however much is typed into it. One sealed before an edit goes
out as it was sealed; the edit sets `due_at` again and the next pass
seals it as a delta from the version the piece exported, as an edit
made while the push is out always has. One deleted meanwhile is
passed over. Nothing pulls between two pieces, so every checkpoint
names the cursor the pass drained to. The compaction takes the notes
owing it as it starts, each re-checked in its piece.

**The push stays one batch**, so the gate, the push's request and its
ack still grow with what is owed; they read no document and no
envelope they do not send, which keeps them to a few ms at 500 notes
(`application-api.md`). Four seals stay one step each. The exit flush
and bootstrap run inside one command that holds the core across its
network waits too. The re-seal after a behind checkpoint names only
the records the push's refusals named. A full account's fold runs in
an ordinary sync's step and seals every record with rows queued, so it
still grows with what is queued; it runs only on a full account, at
most once a minute (`READ_WHILE_FULL_EVERY_MILLIS`) or after a *Sync
now* or a delete the server took made the read due.

**The uploads and the downloads are not in it.** They run in
`transfer_pass`, beside this one and never inside it (ADR-0014 §7), and
[`attachments.md`](attachments.md#the-transfer-runs-beside-the-flush-and-the-deletes-do-not)
is the whole of that side. The deletes are here because they are an act
rather than a transfer.

An edit is scheduled, not sent: a write sets `due_at` to now plus the
cadence — the settings record's `snapshot_cadence_seconds` when the
account chose one and this device can read it, else the configured 5 s,
restarted by every edit — and `close` makes it due now. A write that
merges nothing into the stored document schedules nothing. A settings
record whose stored bytes do not decode reads as one that chose
nothing, so an edit still lands
([below](#an-unreadable-settings-record-is-set-aside-and-fetched-again)).

**The checkpoint rule** is `TailAsLargeAsCheckpoint`, one rule for every
record: a checkpoint once the padded envelopes of the deltas this device
pushed since the newest checkpoint it knows of weigh as much as that
checkpoint's. Sizes are counted when a row is retired, which is what the
server stores; a checkpoint pulled or pushed resets the tail. A fresh
device then reads at most about twice a checkpoint, and a record nobody
edits is never rewritten. `CheckpointPolicy` is the seam a test swaps. **The exit flush** seals every owed edit whatever its schedule.
When the last drained pull is inside `HORIZON_MILLIS -
EXIT_WITHOUT_PULL_MARGIN_MILLIS` (60 days) it pushes deltas without
pulling; otherwise it pulls first, and a pull that does not complete
leaves the edits sealed as deltas and queued. Either way an account
record owing a cut is not sealed without a pull: it waits, owing, for
the next pass ("A write that cuts its record's history").

**A full account.** An `account_full` refusal sets the state `full` and
reads `GET /account/storage` as a baseline. Nothing is held: while full,
and once a storage read is due and shows no room, each record with queued
deltas is folded into one checkpoint, and only checkpoints are pushed —
the server stores one when the deltas it lets go free what it adds
(ADR-0035). A later read showing less stored, or a higher limit, ends the
state; a read that answers no figure changes nothing.

**When a full account's storage is read.** The push reads it once
`READ_WHILE_FULL_EVERY_MILLIS` (a minute) has passed since the last
read, the refusal's baseline and a transfer's 507 read included — a due
pass inside that minute reads nothing and pushes nothing at all,
checkpoints included. Two things call `read_storage_on_next_push`,
which forgets when the storage was last read, so the next push reads
whatever the floor says: the running pass's when it has not pushed
yet, else the next pass's.

- A person's *Sync now* (`Command::SyncNow`): room may have been freed
  on another device.
- A delete of this device's that the server answered 2xx: a record's
  200, `purged_count` 0 included — a retry whose first answer was lost,
  and nothing has read since that first try freed the room — and a
  blob's 204. Emptying the trash, Delete forever, the seven-day sweep
  and a picture's removal all end in one. The deletes run before the
  pull, so the same pass's push uses the room; a pass that ends before
  its push leaves the read due for the next. A refused delete freed
  nothing and brings nothing forward. A checkpoint the fold stored does
  not count: the fold runs only after a read that found no room, and
  counting it would read and fold again on every pass while the person
  types.

Only the time is forgotten; the baseline and the judgment stay, so
neither ends the full state itself, a pass reads once however many
deletes it sent, and either on an account that is not full changes
nothing a push does.

**How a status is classified** is `src/http.rs`: 2xx answered; 426
records `upgrade_required` with the app version, and no pass runs until
the version changes; 401 records `signed_out` until `set_token`; 429 and
5xx end the pass with everything queued; 400, 409, 413 or 422 on a push
hold the batch `refused-whole-request`, and on a record's delete end the
record here — save a 409 whose body names `record_changed`, which a
refusal carries for the step to read (`Refusal::code`); anything else is
`SyncError::UnexpectedStatus`. The storage read is the one record call
that reads no error into such a status: it only asks whether a full
account has room again, so an answer carrying no figure changes nothing
and the pass goes on (`SyncEngine::storage_answered`). `Unreachable`
ends the pass as offline: no route, a refused connection, a body cut
off, or a request bound that expired
([below](#every-request-is-bounded-by-phase-or-a-silent-server-holds-its-pass)).
The one exception is a picture's download whose body stalled after its
headers: the server answered, so the transfer puts that picture off
and goes on, and the status does not read offline. A drawing's own
download of that picture is still refused `Offline`, inside the
put-off too
([`attachments.md`](attachments.md#the-transfer-runs-beside-the-flush-and-the-deletes-do-not)).
An upload that finds no route ends only the transfer's uploads: its
downloads go on, and the transfer ends offline unless a later download
ends it with an outcome of its own (a 5xx, a 429, a 426, a 401).
Only 426 and 401 are classified for every caller; the rest belongs to
the endpoint, because a blob reads four of those statuses differently
([`attachments.md`](attachments.md#a-507-is-not-a-5xx)).

## What a pass says it did, beside how it ended

A `PassOutcome` says how the pass ended and nothing about what moved,
which is not enough for a status that has to answer ADR-0032's activity
axis or the question "is everything here delivered". So the engine
observes, without deciding anything:

```yaml
last_pass_moved() -> PassMoved { received, sent, drained }:
  cleared at the top of a pass and of the exit flush, so a pass that
  never reached the server answers zero. `received` counts work this
  device did not write — a row carrying one of our own change ids is an
  echo and is not counted. `drained` is set where the pull writes
  `last_pull_at`: false for a pass that ended before its pull read the
  log to its end, and for an exit flush that skipped its pull
last_transfer_moved() -> TransferMoved:
  { uploaded, refused, rejected, downloaded } — the transfer pass's
  own, by address: cleared at its top and written as each row commits,
  so a transfer that ends in an error still says what it moved.
  `rejected` is an upload refused with a status no blob answer reads,
  still owed (attachments.md)
owes_edits():
  a record here owes an edit that is not sealed yet. `due_at IS NOT
  NULL`, with no time bound on purpose: bringing an open record's due
  date forward is step 7's job, and a status must not read an edit
  somebody is still typing as delivered
owes_uploads():
  a picture sealed here that the account does not hold yet
queued_records:
  the distinct record ids of the outbox rows nothing is holding
last_pull_at:
  off the cursor row — "since when may this device not be seeing other
  devices' changes"
meta / set_meta:
  a row of this device's own table, for what a device chose and the
  account does not carry
retry_rejected_record(id) -> bool:
  sends the record's rejected-permanently rows once more, and says
  whether it released any, so a retry that could do nothing can be told
```

**These observe; they do not decide.** Nothing about when a row is
sealed, gated, held, pushed or compacted reads any of them, and adding a
counter must not become a way to change the pass. Who classifies them is
[`application-api.md`](application-api.md), where the two axes and the
ladder live.

## One record pass is in flight per device, and the engine refuses a second

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/push.rs
    - core/crates/keepclone-core/src/application/record.rs
```

A record pass (`sync_pass` or `flush_on_exit`) is written as the only
one in flight, and both its echo rule and its bookkeeping depend on
that. `record_ack` concludes "nothing interleaved" from
`first_seq == cursor + 1`, but the stored cursor cannot see a pull
already sent from it. Suppose a second pass has read the cursor and is
waiting for its page. The ack steps the cursor over this device's rows
and retires their outbox rows. The page then brings those rows back
with neither an own sequence nor an outbox row to recognise them by,
so they are imported as foreign work and counted as received.
`record_ack` also retires every row of the batch it sent from its own
list. A row another pass's pull already retired is therefore retired
again, and a delta's size counts twice toward the checkpoint rule. And
a pass's state lives on the engine, where any second pass shares it:
`pass_moved` is cleared at the top of each pass, and there is only one
`own_sequences`, one `received_records` and one `pulled_to_end` (which
the transfer pass reads) for both passes. A checkpoint's
`pulled_through_seq` is not at risk, because it is read in the
transaction that exports it
([ADR-0040](../../../doc/adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
r12).

A pass waits at the network between its steps while commands are served
(ADR-0038, "One writer, and what it serialises"), so `&mut self` is no
guard: the engine holds the pass's plan between two steps, and
`record_start` while one is parked is `SyncError::RecordPassInFlight`
and changes nothing. It is refused rather than forgotten, as a transfer
is: a record pass forgotten after its push went out would lose the ack.
A cancel (`record_cancel`) is the one early end, and what it leaves is
what a process killed mid-push leaves: the rows queued, sent again under
the same change ids. Above the engine the application coalesces a
`SyncPass` sent while one is in flight — `Accepted`, no request, no
`PassFinished` of its own — so the refusal is what a caller that forgot
the guard meets, not what a person does.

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
same sync makes so; and a row still quarantined, or one still waiting
on its history, is past the cursor without being in it. So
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

## A row waiting on its history is kept beside the document, never in it

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/store.rs
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/pass.rs
```

A checkpoint lets go only of what its writer had pulled, so a delta
another device pushed between the writer's pull and the checkpoint's
push survives *below* the checkpoint in the log. A device that has not
read it yet reads it first, and its import waits: the history it was
written after went with the checkpoint's compaction, and the checkpoint,
one row later, is what carries it.

```text
SD  a device that has not read the note since d2

  writer W        other device O          server log for N
  pull (to s0)                            ... d1 d2 (<= s0)
                  push delta dO  ------>  dO at s1 > s0
  seal checkpoint cW (pulled_through s0)
  push cW  --------------------------->   cW at s2 > s1
                                          prune: d1 d2 go (<= s0)
  device F: pull  ->  dO (s1), then cW (s2), in one page or two
    dO: import waits    -> sync_waiting += dO; no row if nothing
                           of N applied; cursor past s1       (one txn)
    cW: import applies  -> N's row; then its waiting rows, oldest
                           first: dO applies -> sync_waiting -= dO
                                                              (one txn)
```

The waiting import cannot stay in the document: the stored row is
Loro's snapshot of what applied, which leaves a waiting import out
(`document.md`, "A local export leaves out an import still waiting").
Left to the row, it is lost, at a cost that depends on the device: one
holding nothing of the record stores a blank document with residue in
it, which parks the checkpoint too, and the note stays blank for good;
one holding the record takes the checkpoint as updates and looks
settled, the delta's edit silently missing; an account record loses the
key the same way. No pull brings the delta again.

So the sealed row goes to `sync_waiting` in the page's transaction, with
the cursor that passed it, and a record of which nothing applied gets no
row at all (no blank note in the list between the two rows). Whenever a
row of the record applies — pulled, fetched, or released from the
quarantine — its waiting rows are imported again in the same
transaction, oldest first and until a sweep applies nothing; one that
applies leaves the table. A row imported again is older than the one
that applied, so it leaves `newest_min_write` to that row: an older
row's generation would otherwise open or shut the gate's
`needs-a-newer-writer` hold against the newest one. A row that waited
in the quarantine first (a key epoch not held yet) waits here once
released, and does not hold its checkpoint behind it. One the retry
refuses (`BehindCheckpoint`: written behind the checkpoint's horizon)
is held in the quarantine with that error type, as it would have been
had it come after. A fork drops the note's waiting rows with its other
rows, and the refetch brings them again
(`a_forked_note_fetches_again_a_delta_its_checkpoint_does_not_hold`). A
rebuild drops an account record's the same way, and no refetch follows:
a dropped row is its writer's to replay after its own rebuild, as a row
let go is (ADR-0040;
`a_rebuild_drops_a_row_waiting_beside_the_record_it_rebuilds`).

**While it waits it is not a hold.** Nothing is wrong with it, and in
the ordinary case its checkpoint arrives in the same drain: it holds none
of its record's later rows behind it, freezes no outbox, and is not
reported. What it forbids is a checkpoint of the record and a compaction,
since this device's state lacks it while the cursor is past it ("A
checkpoint is sealed only in a sync that pulled").

**One still waiting once a pull has drained the log is held, as
`missing-history`.** In a well-formed log none is: a delta waits because
a checkpoint's compaction took what it builds on, and that checkpoint was
stored above it in the same transaction, so the drain has read it. One
still waiting builds on a row no checkpoint will carry: another client's
delta pushed without its predecessor, the purge call naming a delta no
checkpoint covers, or a server restored from an older backup. Left
waiting, it would forbid the note's checkpoint for good with nothing on
the sync screen, and turn every Delete forever into a delete the server
refuses and a fetch that brings the row back to wait again.

So once a pull drains, a transaction of its own, after the re-read is
settled and before the drain is recorded, moves every such row to the
quarantine, stamped with the record type its header gives. Two are left
waiting: a row whose record holds a quarantined row, since that row may
be what carries the history (a checkpoint under a key epoch not held
yet), and a row whose record owes a fetch, which brings the record's rows
again. The second happens in a well-formed log: a note that forks on a
checkpoint is reset to it, losing the rows read below it, and a delta
pulled after the checkpoint that builds on one of them waits until the
refetch brings that row again
(`a_forks_refetch_is_not_set_aside_as_missing_history`). A pull cut off
part-way moves nothing.

Held, the row is reported, its remedy a report: no action of the
person's brings the history back. Delete forever and the trash's sweep
leave its note alone, and its delete names a seq below it, as for any
held row. It freezes only what it froze while waiting, the checkpoint
and the compaction: the record's later rows apply beside it and its
outbox goes out, since a delta lets the server delete nothing (ADR-0024's
2026-10-09 revision). The retry at each pass's start keeps it held while
it still waits, and it stops no chain; one that applies is released as
any held row is, so a checkpoint carrying its history releases it at the
next pass (`a_row_missing_its_history_applies_once_a_checkpoint_carries_it`).
A later row of the record that builds on it waits in `sync_waiting`,
unreported, behind it, since its record already shows. Its arrival
counted as received work; the move counts nowhere (ADR-0032 §4).

## A local edit's import never waits, and is refused if it does

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-core/src/account/notes.rs
```

`merge_edit` imports the edited document's updates since the stored
row's version. Such an export carries every change the row lacks along
with what those changes stand on, with one exception: a *shallow*
document leaves out what is before its root (Loro clamps the span to
its `shallow_since_vv`). A dependency that is in the row but before the
row's own root is refused (`BehindCheckpoint`), not left waiting. So a
local import waits only when the edited document is shallow at a root
whose history the row lacks.

No caller hands the engine such a document, because every edited
document descends from the row it is merged into:

- **An open note's session** was opened from the row, or created here,
  and the row's version does not shrink while it is open: compaction
  skips an open note, and pulls, fetches and releases only add. The one
  shrink is a fork reset, and the step of the pass whose page reset the
  note reopens the session from the reset row, with no wait between the
  page's transaction and the reopen, so no keystroke can merge in
  between. A reset that will not reopen ends the session in that same
  step, as a tombstone does: nothing is left that holds the document
  the reset replaced, and the note opened again is read from the reset
  row.
- **A note no session holds, an account record, and the engine's own
  repairs** each decode the row, edit it and merge it in one call or
  one transaction.

That is a contract on the callers, which `merge_edit` cannot see:
`write_note` takes any document, and anything that ran the refresh
later than the step that reset the note — at the pass's end, or at its
drain — would open a window between the reset and the reopen in which
a keystroke is served.

A waiting part of a local edit has nowhere to go. `sync_waiting` holds
sealed rows keyed by the `seq` a pull brought them at, and a local edit
has neither; what it waits for is behind the edit's own root, which no
pull brings, so it would wait for good. Stored anyway, the row would
lack the edit (or its waiting part), and a checkpoint sealed from it
would claim a state without it. So `merge_edit` reads `pending` before
`applied` and refuses the write with `DocumentError::Refused`: the
write's transaction rolls back, the row and its `due_at` stay as they
were, and the caller keeps its document
(`a_local_edit_that_would_wait_on_history_the_row_lacks_is_refused`,
`a_local_edit_that_would_apply_in_part_stores_none_of_it`). After it,
`!applied` means that nothing applied and nothing waits.

The refresh of an open note imports the row's updates into the session
and reads only `applied`, by the same argument with the two documents
swapped: the session descends from the row. A waiting answer there
would leave the view behind the row and lose nothing from it, so it is
left unguarded rather than refused on every tick.

## A note keeps history back to the horizon, and no further

`HORIZON_MILLIS` (`src/pass.rs`) is ninety days, a constant: not an
account setting, and not shown. A note's checkpoint is
`export_checkpoint_at(now - HORIZON)`, a shallow snapshot cut at the
newest causally closed set of changes older than the horizon, so a device
a few edits behind still merges into it and only a device behind the
horizon cannot (`document.md`, the sync surface). An account record's
checkpoint is its snapshot back to its last cut: the maps are small, and
an account record never forks.

**Locally, the same cut.** A retired note checkpoint marks the note
`compact_due`, and the pass's last step replaces the stored document by
`compact_to(horizon)`, so deleted text lives on a device no longer than
the account keeps it (ADR-0040). A note a shell holds open, or one with a
row due, queued, held or waiting, is left for a later pass: compaction
reopens the document, which empties a session's undo, and an outbox row
exports from a version the compacted document must still hold.

## Ninety days of typing keep a note under the row limit, and a list only just

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-document/src/loro/document.rs
```

Until a change is ninety days old, every checkpoint of its note carries
it, so a typed character is in the checkpoint twice: as text, and as
the change that typed it. The server refuses a row longer than
1,048,576 characters of `content_json` (`content_too_large`), and the
device then holds that row for good, so the note stops reaching other
devices. Nothing copies a note grown large yet (ADR-0039, "Cost
accepted"). With 2,000 characters a day into one note, ninety days put
a journal's checkpoint at 51% of the limit and a list's at 94%; the
list reaches the limit after about 101 days. A longer horizon, or fewer
keystrokes merged into one change, brings that day closer.

The figures come from `what_a_typed_character_adds_to_the_stored_note`
in `editor_write_cost.rs`, run by its row in
[`doc/toolbox.md`](../../../doc/toolbox.md), and were taken on
2026-10-10; they hold for the Loro version `core/Cargo.lock` pins.
Characters are drawn at
random from printable ASCII, so nothing compresses them; seven
keystrokes a second; a 200-byte note to start from. The largest
document one row carries is 769,989 bytes: framed, padded, sealed and
encoded, that is 1,048,576 characters.

**One character, in four places.** Bytes of the document for the first
three, `content_json` characters for the sealed checkpoint and the
deltas (characters and bytes are one number there: the envelope is
ASCII, and `content_bytes` is its `octet_length`):

```yaml
measured: 2,000 characters through a device and the fake server, a pass
          every five seconds of typing; then 20,000 typed into a document
          alone, the second figure, to see whether the cost stays flat
stored:   export_local(), what the device keeps
state:    export_checkpoint(), the note with no history
checkpoint: export_checkpoint_at(now - 90 days), what a pass seals
deltas:   the delta rows the passes sealed, over the characters typed
```

| per typed character | stored | state | checkpoint | sealed | deltas | history |
|---|---|---|---|---|---|---|
| in sequence (a journal) | 2.22, 2.18 | 1.03, 1.01 | 2.31, 2.22 | 3.07, 2.97 | 21.6 | 49%, 53% |
| scattered, one at a time | 7.14, 7.53 | 3.26, 3.38 | 7.21, 7.54 | 9.90, 10.07 | 24.5 | 53%, 55% |
| a word of six, scattered (a list) | 3.78, 3.76 | 1.99, 1.95 | 3.86, 3.81 | 5.46, 5.15 | 23.1 | 45%, 48% |
| typed, then backspaced | 1.59, 1.56 | 0.03, 0.00 | 1.82, 1.62 | 2.56, 2.29 | 42.3 | 86%, 98% |

`history` is the share of the stored form that is not the state. The
first measurement's 2.67 and 9.23 bytes were 200 characters, where the
note's fixed part still shows; 2.2 and 7.1 to 7.5 are the slope.

**What the history is made of.** The same keystrokes committed as one
change instead of one change a second save 1.2 bytes a change typed in
sequence, 1.8 to 2.1 for a list and 1.1 typed then deleted: 14% to 21%
of the history. Scattered one at a time, they save nothing: there the
history is each character's own operation, its id and its place, and
not the change around it. So merging keystrokes harder could take at
most a fifth off; the rest is the operations, and only a cut removes
them. Deleted text keeps costing about 1.6 bytes a character until the
horizon.

**Flat, except where a caret wanders.** Typed in sequence, as a list or
typed then deleted, the stored form moves by 2% or less between 2,000
and 20,000 characters; the checkpoint falls a little (2.31 to 2.22,
1.82 to 1.62) as its fixed part spreads over more characters.
Scattered one at a time rises 5%, and a list's stored form rises from
3.76 bytes a character at 20,000 to 3.97 at ninety days: a
multiplication from 20,000 would have put its ninety-day checkpoint 7%
too low. So the day, the month and ninety days are typed outright, not
multiplied.

**A delta costs its padding, not its typing.** Every delta the passes
sealed was 941 characters: the 512-byte floor of
[ADR-0041](../../../doc/adr/0041-note-payloads-are-padded.md), sealed
and encoded. Five seconds of typing at seven keystrokes a second is 27
characters a keystroke, whatever was typed, and slower typing pays more
a character. The day's measured 21 to 24 is lower only because a pass
that seals a checkpoint seals no delta.

**A day, a month, ninety days.** 2,000 characters a day into one note,
seven a second, one change a second; sealed figures in `content_json`
characters:

| profile | days | changes | stored B | state B | sealed checkpoint | of the limit | history | held at most | uploaded at most |
|---|---|---|---|---|---|---|---|---|---|
| journal | 1 | 286 | 4,946 | 2,486 | 7,085 | 1% | 50% | 28,340 | 116,241 |
| journal | 30 | 8,572 | 131,118 | 60,616 | 180,483 | 17% | 54% | 721,932 | 3,408,113 |
| journal | 90 | 25,715 | 391,924 | 180,665 | 535,469 | 51% | 54% | 2,141,876 | 10,214,595 |
| list | 1 | 286 | 8,074 | 4,397 | 11,864 | 1% | 46% | 47,456 | 121,020 |
| list | 30 | 8,572 | 233,057 | 120,641 | 317,016 | 30% | 48% | 1,268,064 | 3,544,646 |
| list | 90 | 25,715 | 714,797 | 371,501 | 983,299 | 94% | 48% | 3,933,196 | 10,662,425 |

`of the limit` is the sealed checkpoint over 1,048,576. The last two
columns are bounds, not runs:

```yaml
held at most: 4 x the sealed checkpoint, plus one delta. The server
              keeps three checkpoints (ADR-0040, Retention), each no
              larger than the newest, and TailAsLargeAsCheckpoint seals a
              checkpoint once the deltas after the newest weigh at least
              as much as it, so the tail can pass the newest checkpoint
              by up to one delta, 941 characters. The column leaves that
              delta out; it changes no verdict
uploaded at most: 2 x the deltas (one per five seconds of typing, 941
              characters each) + one checkpoint. A checkpoint is sealed
              only after deltas of its own weight, so no more
              checkpoint than delta goes up, and one more at most
measured, one day through a device (two runs):
  journal: uploaded 88,630 and 83,169; held 19,037 and 22,806, 2.7 and
           3.2 checkpoints; 12 or 11 checkpoints and 46 or 47 deltas
           for 58 passes
  list:    uploaded 90,933; held 32,197, 2.7 checkpoints; 9
           checkpoints and 49 deltas for 58 passes
```

Each pass sealed one row of the note, so no delta carried more than
five seconds of typing. Past the horizon a checkpoint is the state plus
ninety days of history, and the stored form of a note a shell keeps
open keeps all of it. After ninety days of the profile the stored form
is 392 KB for a journal and 715 KB for a list, 25,715 changes either
way: what a keystroke's write rewrites
([`storage.md`](storage.md#what-a-keystroke-waits-for)) and what
opening the note decodes.

**Characters typed before the checkpoint reaches the row limit.** Inside
the horizon the checkpoint grows by its own slope; past it, by the
state's, on top of ninety days of history:

```yaml
journal:  550,908 characters, 275 days of the profile
list:     202,843 characters, 101 days
scattered one at a time: 102,097 characters, 51 days; read from 20,000
          typed, and its cost rises with the note, so sooner
typed then deleted: never; past the horizon its checkpoint stays put
```

Google Keep stops a note at about 20,000 characters, so a note this
large exists only here; what Keep's heaviest notes look like is the
last row, a short note edited for a long time, and that one never
reaches the limit.

**Against the follow-up bars.** Neither is met, and nothing was filed.

```yaml
A - ninety days of either profile puts a checkpoint past the row
    limit (a bug in v2.1): not met. The list is at 94%, the journal at
    51%
B - one note holds more than 10 MiB on the server (a task with no
    milestone): not met. At most 3.9 million characters for the list
    after ninety days, 2.1 million for the journal
```

What the bars leave open is the list past day 101. At ninety days its
history is 48% of its checkpoint, under half, so cutting history harder
would not keep it under the limit for long: at 2.06 bytes a character,
the state alone reaches the limit at about 373,000 characters, 187 days.
Copying a note grown large (ADR-0039) is what would.

The figures move by the peer id a device draws, about 1% and only in the
rows through a device (typed then deleted stored 1.58 bytes a character
in one run, 1.59 in another); the rows typed alone use one fixed peer
and come out the same on every run. Typing alone skips the editor and
writes each character with the document's own insert, which is what
the editor writes for a character that is not a line break: ninety days
of the journal through the editor stored 33 bytes more, of 391,924, and
sealed the same checkpoint.

## A record's local bytes must keep its history

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/records.rs
    - core/crates/keepclone-sync/src/compact.rs
```

`sync_records.document` is what `RecordDocument::to_local` returns, and a
delta is exported from it since `exported_version` or, after a refusal,
since `delivered_version`. Both can be older than what the document last
checkpointed. So local bytes are `export_local`, Loro's full snapshot
(which on a compacted note keeps its own shallow root), never
`export_checkpoint_at`: a delta since a version behind a shallow root does
not export. Compaction moves that root forward only when nothing exports
from behind it.

## A pass ends by emptying the write-ahead log

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-storage/src/lib.rs
```

Whatever the pass did — completed, refused, ended offline or returned an
error — it finishes by copying the write-ahead log into the database and
truncating it. It is the device's own business rather than the
account's: it bounds what a power cut may take to one pass instead of
SQLite's thousand-page threshold, and it takes with it the freed page
images `secure_delete` zeroed in the database and the log went on
holding. Both reasons hold for a device that never reached the server,
which is why it is outside every early return.

**A log that will not empty is not a pass that failed.** Something still
reading leaves it where it is and the next pass asks again; a database
that refuses outright refuses the next write too, which is where a
caller finds out. A pass that pulled, pushed and sealed does not call
itself failed because the log could not be tidied.
[`storage.md`](storage.md#what-a-keystroke-waits-for) has the numbers
and the citations.

## An open record's document is kept decoded between keystrokes

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/fork.rs
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/compact.rs
    - core/crates/keepclone-sync/src/rebuild.rs
    - core/crates/keepclone-sync/src/fetch.rs
    - core/crates/keepclone-sync/src/account_records.rs
```

`merge_edit` merges the caller's edit into the **stored** document
rather than replacing it, so rows a pass imported while the caller held
its copy survive. Rebuilding that document from `sync_records.document`
costs 152 µs on a short note and 961 µs on a 100 KB one, and an editor
operation pays it on every character — it is the one term of a keystroke
that grows with the note. So the engine keeps the decoded document of a
record in `open_records`, and a keystroke merges into the copy.

**The copy is keyed by the row it was decoded from, not by a promise to
invalidate it.** Seven other places write a record row — a pull
(`apply.rs`), a fork reset, a seal, a compaction, a rebuild, a fetch and
an account record's own repair — and none of them has to remember to
drop the copy: a copy is used only where `sync_records.document` is
still byte for byte what it was decoded from. Each of them that changes
the document writes different bytes there; a seal that does not cut
writes the document back as it was, which the copy still describes, and
rightly. A missed invalidation is therefore impossible by construction;
what a changed row costs is one decode. `SyncEngine::documents_decoded`
counts a write's, and `SyncEngine::note_rows_decoded` every decode of a
note row the engine makes; the tests assert on those rather than on a
time.

**It is a cache of the stored bytes and never a second live document.**
Only a keystroke's merge takes it out. It puts back what it wrote, or,
when it applied nothing, the document it holds, which is still the
decode of the row it did not write.
Everything else that reads it reads it in place and never writes into
it, so *A seal never reads the live session*
([`application-api.md`](application-api.md)) holds, and so does what
makes an undo stack survive a pass. Compaction still skips every open
record, and `close` drops the copy, so a compaction never meets one.

**One slot, not a map.** A shell holds one note open at a time; a write
of another record takes the slot. The cost of that is a decode, which is
what a write of an unopened record pays anyway.

**The copy is opened for editing.** A merge that decodes an open
record's row takes it in with `for_editing` before it keeps it. Loro
keeps each keystroke's delta as a piece of body text of its own, so
the copy grows a piece a keystroke in any form; decoded the way a
reader decodes, it would also carry every piece the row took in
earlier sessions, and write them all back
([`document.md`](document.md), "A note reopened for editing takes its
history in as updates"). A merge of a record nobody holds open keeps
the reader's decode, since its document is thrown away.

**A merge that applied nothing keeps its document too.** Nothing
applied and nothing waiting means the document is still the decode of
the row, which the merge did not write; a merge left waiting is
refused before this and keeps nothing. Two writes reach it on an open
note. A command that changes nothing, such as the colour the note
already has, would otherwise empty the slot, so the next keystroke
decodes the row. And a note opened and not typed into, or one a pull
just wrote, has no copy describing its row until a write keeps one:
the refresh's write is that write, so the tick after it reads the copy.
A document `for_editing` refuses is not kept, and the write still
answers that it changed nothing.

**Every step a sync tick runs reads the copy, under the same byte
compare.** The tick is a sync pass and a transfer pass every five
seconds while the note is open. Eight of its steps meet the open note,
and a decode of that row costs 0.3 ms early in a session and 3 ms after
1,500 keystrokes, so a tick that decoded it would stall typing longer
the longer the note stays open
([`application-api.md`](application-api.md), "A tick reads the open
note from the kept copy"). The readers:

```yaml
seal (a seal that does not cut):  exports the owed delta or the
                                  checkpoint from the copy; a cutting
                                  seal changes the document it exports,
                                  so it decodes its own
refresh of the open note:         asks SyncEngine::kept_note_is_current
                                  and reads nothing when the answer is
                                  yes (application-api.md)
the transfer's one walk:          the free, the uploads and the download
                                  order (attachments.md)
the count of pictures not here:   after every writing command
                                  (application-api.md)
the next keystroke's merge:       takes it and puts back what it wrote
```

The fold on a full account and the re-seal after a pull decode the row:
they run on a rare pass, and a copy handed to them would be one more
reader to reason about for nothing a person feels.

**Every other note those walks meet is read from the device's index**
(`note_index.rs`), not decoded: the copy answers for the open note and
the index for the closed ones, and neither reads the other's. The two
are the same stance — a cache of a row's bytes that the row itself
invalidates — with the kept copy compared byte for byte in memory and
the index emptied by the database
([`storage.md`](storage.md#a-derived-table-is-invalidated-by-the-database-never-by-its-writers)).
The open note is never written into the index: every keystroke would
take the entry away again.

## Only the device behind the horizon forks

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/fork.rs
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/fetch.rs
```

A pulled note checkpoint that fails with `DocumentError::BehindCut` —
cut after history this device never had — will never import, and no row
the server holds can bring what is missing. `fork::behind_horizon` runs in
the page's transaction:

```text
SD  a device back after more than the horizon

 pull page ── note checkpoint ─▶ import ─▶ BehindCut
   1 reset  = a blank note ⊕ the checkpoint (malformed, or a note that
              breaks its types: held instead, no copy made)
   2 owes an edit (due_at or outbox rows)?
        copy = this device's note + copy_of, copy_cause = horizon,
               a rank above every note, a new random id, due now;
        a row in sync_notices
   3 drop the note's outbox and quarantine rows
   4 note := reset, delivered at its version, refetch_due
 refetch ─▶ records:fetch the note, apply     (a delta stored between the
                                               checkpoint's
                                               pulled_through_seq and its
                                               seq arrived before it)
 seal ─▶ the copy's first row is a checkpoint ─▶ push
 Account::sync_pass ─▶ a reset note a shell holds open is reopened
                      (one that would not read is closed, and reported
                       changed)
```

**Step 2 seals the copy's pictures again**, in the same transaction:
every address the arriving checkpoint also names gets a fresh content
key, so the two notes share none. A shared address would mean removing
the picture from either note deletes it for both
([`attachments.md`](attachments.md#a-horizon-copys-pictures-are-sealed-again),
ADR-0014 §4), and it is what that page's measurement of the pull's
transaction is about.

A note owing nothing gets no copy and no notice: everything it delivered
is in the account's history, so the reset loses nothing of the user's.
**A delta another writer pushed without pulling** that fails with
`BehindCheckpoint` is not a fork: its receiver quarantines it and holds
the record. Every other device would otherwise make its own copy of the
same edit; the writer is the one behind, and it forks when it pulls.

**A copy is resolved onto its note by writing, never by importing.**
The review's keep-the-copy (`Command::KeepCopyContent`,
`account/copies.rs`) cannot import the copy's changes into the note:
they build on the history step 1 dropped, and an import merges two
states rather than putting one in the other's place. This device
writes the note until it reads as the copy, as new changes of the
note's own stamped now (a line diff, `document.md`), and
`SyncEngine::write_copy_onto_note` stores them in one transaction with
the copy trashed and stripped of its pictures, the deletes of the
pictures only the note had, and the notice's removal. The note keeps
its record and its history, so the next pass pushes the write as
changes to it, and an edit another device made to the note before
pulling merges with them like any concurrent edit (ADR-0040). An edit
to the copy made elsewhere afterwards lands on the copy in the trash
(ADR-0013) and never reaches the note.

## A note deleted for good takes nothing from its copy

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/fork.rs
    - mobile/lib/notes/editor/widgets/confirm_delete_forever.dart
```

A copy is an independent note. `behind_horizon` builds it with
`LoroDocument::from_local` from this device's whole document of the
note, history included, under a new id, and its first row on the
account is a checkpoint of its own record. The fork's step 2 has
already sealed again every picture the copy shows that the note also
shows, so the copy names no address the note names. What the two
notes have in
common is older than the checkpoint the device could not import, so
the account holds it in the note as content, not as history.
`copy_of` records which note the copy came from; no sync or delete
reads it, and the copy review reads the notice instead.

So a delete forever of the note — `delete_record`, or its tombstone
arriving in `apply.rs` — forgets one record and queues the deletes of
the pictures only it names, and the copy keeps its text, its version,
its pictures and its history. Of what the copy holds there is nothing
to count and nothing to warn about, so no query counts what a delete
takes from copies. A picture this device held no bytes or no key for
at the fork is not among them: step 2 leaves it off the copy, and the
note that stays is then the only note naming it. Whatever takes the
picture off that note, a delete forever among them, deletes it, and
the copy never had it. The maintainer accepted this on 2026-09-23 as
rare, with no warning. A
history view reads a record's own document and its retained
checkpoints, and does not follow `copy_of`. `tests/notes.rs` and
`tests/attachments.rs` each hold the test that fails the day this
stops being true.

## A tombstone forgets an owed edit unless the copy comes first

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/store.rs
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/fork.rs
```

`store::forget_record` drops the record row with its outbox and
quarantine rows, so it takes the stored document, and with it every
edit this device has not delivered: a sealed row, an edit only
`due_at` marks, and the text an open editor merged into the document.
The pull (step 4) runs before the seal (step 8), so an edit typed since
the last seal is never in the outbox when a tombstone arrives.
ADR-0013 says that edit comes back as a note of its own, and the one
place it still exists is the stored document between reading the
record and forgetting it. `apply.rs`'s tombstone arm calls
`fork::deleted_elsewhere` there, in the page's transaction, before
the picture deletes and the forget:

```text
SD  a tombstone for a note this device owes an edit of

 pull page ── tombstone ─▶ apply_tombstone
   a note held here, not this device's own delete, owing an edit
   (due_at or outbox rows), not in this device's trash?
     copy = the note's state alone (export_checkpoint, then
            from_checkpoint) + copy_of, copy_cause =
            deleted_elsewhere, a rank above every note, a new id,
            due now; every picture sealed again, one with no bytes or
            no key here left off; a row in sync_notices
   queue_deletes_of_note        the copy names none of the addresses
   forget_record
 seal ─▶ the copy's first row is a checkpoint ─▶ push
```

**The copy starts with no history**, unlike the horizon copy: the purge
deleted the note's history on the account, which is what the person
asked for, and a copy carrying it would put it back under another id.
**A note in this device's trash gets no copy**: the person here put it
there or saw it there, and the account agrees it is gone; that also
drops an edit that is only a trashing (ADR-0013's revisions of
2026-08-12 and 2026-09-24). Its cost is an edit typed here, then a
trashing pulled from elsewhere and a delete forever there, all before
this device's next push: dropped.

**The copy holds what the core took before the page's step, and
nothing after it.** The step that applies the tombstone also drops an
open note's session (the application's refresh, in the same step), so
a keystroke that reaches the core after it is refused `NoteNotOpen` and
is written nowhere: no row under the forgotten id, nothing added to the
copy. What that loses is what one round trip over the bridge holds,
and the editor closes saying so (ADR-0013, "What the copy keeps is what
the core took"; `application-api.md`).

`forget_record`'s other callers are this device's own delete:
`store::delete_here`, which takes the document when the person deletes, and
`pass.rs`'s delete step and `fetch.rs`'s refetch, which forget the row
that is left once the server answers. None makes a copy: the person here
asked for the delete, and a note whose delete is refused comes back from
the account, not from anything kept
([below](#a-notes-delete-is-stored-state-not-a-step-of-the-pass)). An
account record's tombstone makes none either. A delta this device
pushes after the tombstone reached the server — the purge landing
between this device's pull and its push, or an exit flush that pushes
without pulling — is refused `record_deleted` and stays owed, so the
tombstone the next pull brings finds it here (the section after next).

## A note's delete is stored state, not a step of the pass

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/checked.rs
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/fetch.rs
    - core/crates/keepclone-sync/src/blobs.rs
```

A delete forever, or the trash's emptying when a note's seven days are
up, reaches the server only with this device's next pass, which on a
phone can be hours later — days, for a phone emptying offline; another
device's restore pushed in between would be among the rows the `DELETE`
drops, with no copy anywhere. So the `DELETE` names `applied_seq` and
the server refuses it over a newer row
([`wire-contract.md`](../../../doc/architecture/wire-contract.md#a-records-delete-is-the-one-write-refused-over-a-newer-row)).
The obvious way to build the device's side — keep the note until the
answer, send the delete before the pull, act on the answer in the same
step — is wrong twice: no step may hold the database while it waits on
the network, and the app can be killed between any two steps, so a rule
that holds only because one step runs before another does not hold.
Each state is a row of the record, and each answer is one transaction
that reads that row first:

```text
SC  a record's way out (each arrow one transaction; a call goes between
    two, never inside one)

 live --delete_record (Delete forever, emptying, a merged account
        record)--> [deleted here]
   tombstoned, refetch_due = 0, document empty, outbox, held and
   waiting rows gone; applied_seq kept, unapplied_seq = the lowest
   held or waiting row; a wait on every address it named
 [deleted here] --DELETE answered-->
   200 (any count), or a refusal but record_changed --> forgotten; its
                                     waits gone, and a picture's delete
                                     no other wait holds sent at once
   409 record_changed              --> [fetch owed]: refetch_due = 1
 [fetch owed] --records:fetch answered-->
   rows of it  --> forgotten, then applied as for a record never held:
                   the note as the account has it, counted as received,
                   and named to the shell as back (in memory, until the
                   facade takes it); once a row of it applies, its waits
                   gone and the deletes of the addresses they named
                   dropped
   a tombstone, or nothing --> gone; its waits gone
 either state --a tombstone pulled--> gone; its waits gone
```

**What the delete names may be too low, never too high.** Too low, the
server refuses and the note is fetched back once more; too high, the
server purges a row the device never saw. So `applied_seq` rises only
where every row of the record below it is in the document, held, or
waiting: a pulled row imported, a waiting or held row that applies
later, a row an account record's cut let go, a pull's own-row skip
(by change id or by `seq`), and an ack contiguous with the cursor. A
fork's reset and a rebuild on a cut start it again from nothing, and a
note deleted while it still owes the fork's refetch names 0: the rows
the reset dropped are unread, a restore below the checkpoint perhaps
among them, whatever applied after it. The
delete names the lower of it and the row below the lowest it held
unread, which the delete is the moment to read, since it forgets them.
A row pulled for a record deleted here is dropped, not held, and raises
nothing; the delete's answer decides, and a refusal's fetch brings every
row. The one raise of a record already deleted here is the contiguous
ack: a Delete forever tapped while the note's own trashing is in flight
would otherwise be refused by that trashing. A non-contiguous ack raises
nothing, because another device's row may sit between.

**A note's pictures wait for its delete.** The server may refuse it, and
the note has to come back with its pictures, so the note deleted here
leaves a wait on every address it named, and no delete of a waited
address is sent until the note's delete is answered — the owed ones
then in the same pass, after the record deletes and before the pull
(ADR-0014 §5). A wait holds back every delete of its address, whichever
act owed it: another note naming the same address may leave meanwhile,
by its own delete, a pulled tombstone or an edit removing the picture,
and the first note still comes back naming it. Two notes name one
address only on a device holding both halves of another device's
keep-the-copy before both reached the account (ADR-0014 §4); the
waits are rows (`blob_delete_waits`) because each of the two may be
waited on at once. A note that comes back drops the deletes of the
addresses it waited on, whether or not its returned version still names
them. The free counts a waited address as kept, so a picture whose only
copy is this device's keeps its bytes until each note waiting on it is
back or gone for good ([`attachments.md`](attachments.md)).

`fork.rs`'s `deleted_elsewhere` relies on the first state, not on any
order: a record deleted here has no document, no outbox and no
`due_at`, and refuses writes, so whatever tombstone reaches it finds no
note to copy. The exit flush sends no delete; the next pass does. A
note whose newer row this device holds in the quarantine is refused the
same way, and its rows go back to the quarantine with the fetch; what the
device shows and says meanwhile is not settled here.

## `record_deleted` is answered by a pull, and held only when the pull cannot end it

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/push.rs
```

The server refuses a push for a record it holds a tombstone for. Any
code `Refusals::of` does not know is held `rejected-permanently`, and a
held row of a note would still be copied when the tombstone came —
`owes_an_edit` counts held rows — but would show meanwhile as a record
that could not be sent, with a retry the server refuses. So
`record_deleted` keeps the rows queued, like `account_full` and
`pulled_through_seq_behind_checkpoint`. A push that may pull pulls once
for both of the latter two, not once each; the tombstone that pull
brings runs `apply_tombstone`, whose copy reads the rows still owed,
and forgets the record with them. A record still in the outbox after
that pull is one whose tombstone was already behind this device's
cursor — a record re-created here under the id, which only
`delete_record` on the settings record's derived id reaches — and
nothing ends it while the tombstone lives, so its rows are held
`rejected-permanently` with `record_deleted` as the reason. The exit
flush without a pull does none of this: the rows wait, queued, and the
next pass pulls before it pushes.

## A rejoin finds a purge by absence, and only once the re-read drains

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/rejoin.rs
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/push.rs
    - core/crates/keepclone-sync/src/store.rs
    - core/crates/keepclone-sync/src/http/native.rs
```

A device the server signed out holds no cursor there, so a tombstone
above its position is collected once every device still enrolled has
passed it. Enrolling again rejoins (`rejoin.rs`): the cursor goes to 0
and the log is read again. The note the collected tombstone named is in
no row of that re-read, so no tombstone arm ever runs for it, and the
server, holding nothing of the id any more, stores a push under it as a
new record — an owed edit sent under the old id brings the deleted note
back on every device (ADR-0013). Absence is the only evidence, and it
is evidence only of a read that reached the end.

```text
SD  a rejoin after a purge whose tombstone was collected

every push, before it goes (one transaction)
  push_unanswered = 1 on each record it carries
its answer
  an ack                      push_unanswered = 0 on each record, in
                              the transaction that retires the rows
  any other status but 502    back to 0 on the records this push set;
  or 504, or no connection    a flag an earlier push set stands
  none, body lost, 502, 504   left as it is
rejoin (one transaction)
  cursor 0, last_pull_at none, signed_out forgotten
  awaiting_reread = 1 on every note with delivered_version or
  push_unanswered, not deleted
pull, page by page (one transaction each)
  every row but a tombstone: awaiting_reread = 0 on its record, BEFORE
  apply_pulled - applied, echoed, held or waiting, the log named it
  cursor saved; a page cut off leaves the rest marked, and the next
  pass resumes from the cursor
empty page (drained; not the rail, not a cut-off read)
  settle_the_reread (one transaction): each note still marked goes
  through apply_tombstone - a copy of an owed edit unless in this
  device's trash, the picture deletes, forget_record - and counts as
  received
push
  returns at once while any note is marked
```

**The mark is cleared before the row is applied, whatever the import
comes to.** A row held in the quarantine or waiting on its history still
proves the account has the note; clearing only on an applied row would
forget a live note whose row this build cannot read. **The verdict is
reached only on an empty page**: the rail (a page that did not move the
cursor) and a read cut off part-way have not seen what they did not
reach. **The push guard is the whole push, not a hold**: it is a wait of
a pass, not a row that could not be sent, and a hold would be reported.
**Only notes, and only those the server may hold**: an account record is
never judged by absence (ADR-0013's 2026-08-12 entry, ADR-0027 §3), and a
note made here, or a copy a fork made, that no push has carried without
an answer is this device's to send. **The mark lives in its own
column**, written and read only by the four `store.rs` functions that
name it: `RecordRow` does not carry it, so `save_record`'s upsert
neither sets nor clears it, and `forget_record` takes it with the row —
which is also why a tombstone the re-read still delivers ends the note
once: the tombstone forgets it, mark and all, before the drain looks.

**A push sent without an answer counts as stored.** A note made here
whose first push the server stored, with the answer lost before the
sign-out, has no `delivered_version`: the same row as a note never
sent. The server's replay check is the `client_change_id` on the stored
row, so once the purge takes the row and maintenance the tombstone, the
server cannot tell a replay from a first push either, and stores it
under the old id. So every push flags its records `push_unanswered`
before it goes, in a transaction of its own — a process that ends with
the push out leaves the flag — and the rejoin marks a flagged note as
it marks a stored one. Unnamed by the drained re-read, it ends as any
purged note with an edit owed: a copy under a new id with the
`deleted_elsewhere` notice, never the old id again. The flag, like the
mark, has functions of its own in `store.rs` and is not on `RecordRow`.

**Which answer clears the flag** is the line between "the server said"
and "it may have stored it", and what it said is about the push it
answers. An ack clears the flag of every record in the batch, in the
transaction that retires what it stored: the batch carries each
record's queued rows again, an earlier unanswered push's included, and
the server answers a replay with the seq it stored, so a stored note
never has neither the flag nor `delivered_version`. Any other status —
4xx, and the 5xx the backend sends before or instead of storing (500,
503, 507), but not 502 and 504, which a proxy sends when it lost the
backend's answer — says only that this push was not stored, so it puts
back the flags this push set and no others. A 503 or a 401 on the exit
flush, which pushes without pulling, after an unanswered push would
otherwise clear the earlier push's flag with no echo of its stored row
first, and bring the deleted note back. **A push that made no
connection** — `Unreachable::NotConnected`, which the native adapter
returns for reqwest's connect errors: refused, no route, TLS failed,
the connect bound expired — does the same: the server never saw it.
Without that, a phone offline for months would turn every note its exit
flush tried to send into a copy with a notice after a rejoin. The
headers bound expiring mid-connect is `BeforeHeaders`, so "may be
stored".

**The cost is a false notice.** A note whose push never reached the
server, with no answer and no later pass before the sign-out, comes
back after a rejoin as a copy saying it was deleted elsewhere. Its
content is intact, and it takes the same rare order of events as the
case it guards. The sibling with no sign-out — the same lost answer,
the tombstone still alive, the next pull ending the note as a copy — is
not this flag's to tell apart: only a tombstone that named the change
ids it ended could.

A re-read that names none of the notes the server may hold ends every
one of them: forgotten, or a copy where this device owes an edit and
the note is not in its trash. The log cannot tell an account whose
notes were all purged from a server that lost the account's rows, and
the second is the one [`doc/recovery.md`](../../../doc/recovery.md)
warns of: a rejoin takes the log it reads as the truth. A server
restored from its own backup is the exception it can tell, and the
rejoin's verdict then never runs (next section).

## A restored log is read again, and every record put back

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/restart.rs
    - core/crates/keepclone-sync/src/http.rs
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/push.rs
    - core/crates/keepclone-sync/src/fetch.rs
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/store.rs
```

A server restored from an older backup has a log that ends below what
its devices heard. Nothing on the server can tell — what it would
remember is in the database the restore replaced — so every `/sync/`
call names the log's identity and Seen, the highest position the device
heard there, and the server refuses one that names a position above its
end, or an identity it replaced, as `log_restarted`
([the wire contract](../../../doc/architecture/wire-contract.md#every-sync-call-names-the-log-it-reads),
ADR-0045). Without it, the device's cursor stays above the restored end
and every row another device pushes below it is never delivered; its
own rows' seqs in `own_sequences` belong to other devices' rows in the
restored log, and are skipped as echoes; and its checkpoints and
deletes act on positions from the lost log.

```text
SD  a restart

any /sync/ call answered 409 log_restarted (http.rs, record_answer_of,
                                            before any other 409 reading)
restart (one transaction, store::restart_log)
  sync_cursor   log_id = the new one, log_seen 0, cursor 0, no last pull
  outbox        every row gone; a cut one carried is owed again
  live record   put_back_due = 1, due now; delivered and exported
                version, sizes, has_checkpoint, compact_due, applied_seq
                cleared - unless it owes a fetch
  deleted here  applied_seq, unapplied_seq cleared: its delete names 0
  quarantine,   gone: keyed by seqs of the lost log
  waiting
  marks, flags  awaiting_reread, push_unanswered cleared
  memory        own_sequences emptied
a sync          pull from 0 in the same pass; seal after the drain:
                a record owing its put-back seals a checkpoint (a delta
                from nothing while a row of it is held or waits)
an exit flush   ends Completed, nothing more sent; until a pull drains,
                its seal leaves every put-back owed
either          PassMoved.drained back to false: a drain of the lost
                log does not count, so the shell records no successful
                sync for a flush that ends here
a second one    in the same pass: SyncError::UnexpectedStatus { 409 }
```

**Read once, in `record_answer_of`.** Every call site would read a 409
its own way: a push holds its whole batch as refused for good, a delete
reads `record_changed`, a pull or a fetch answers an unexpected status.
The variant `Exchange::LogRestarted` makes each of them hand the answer
to `log_restarted` (`restart.rs`), which no site can misread.

**Seen is not the cursor.** A device whose own rows were stored above
its cursor, acked out of order, heard positions its cursor never
reached; a rejoin sets the cursor to 0 and keeps Seen. So Seen is raised
in the transaction that saves a page's cursor and in the ack's, and only
the restart lowers it.

**The put-back waits for a drained pull.** It is a checkpoint, and a
checkpoint names the cursor it pulled through. A restart cut off
part-way resumes from the saved cursor like any pull, and the put-back
marks are rows, so the next pass that drains seals them. A record owing
its put-back is sealed as a checkpoint whatever the policy says; frozen
by a row held or waiting, it goes as a delta from nothing, which carries
everything as well.

**Nothing is judged by absence.** A rejoin under way when the restart
comes loses its marks: after a restore, a note the log no longer names
is one the restore lost. A record deleted here names 0 in its delete, so
a log that still holds it refuses the delete and the record is fetched
back once.

**What it does not reach.** A device whose identity still matches and
whose positions are all within the log has no evidence: devices that
joined after the restore wrote past them first. Pictures added after the
backup are not uploaded again (B231).

## A write that cuts its record's history

`purge_label`, `rename_label`, `rename_device`, `trash_label`,
`restore_label`, and `create_label` when it brings a trashed label back,
go through `write_records_cutting`, which marks every record its edit
actually changed `cut_due` in the transaction that stores the edit — a
column on `sync_records`, so a crash between the write and the next pass
still owes the cut, and a rename to the name already in force owes none.
The first three remove a name, which a CRDT cannot drop from a history.
The other three remove none: they cut so that a rename made at once on
another device meets them in the rebuild below, where a label's name and
state merge one by one, rather than in the map's merge of two whole
entries (ADR-0040 r14).

```text
SD  a label deleted for good, and what every other device does

 purging device                server                    other device
   purge_label ──▶ cut_due, name gone from the state
   pass: pull ────────────────▶|
   seal: drop the record's queued rows
         export a shallow snapshot at the record's own frontier F
         replace the local document by it; keep the document from
         before it as uncut_document
   push (checkpoint, cuts_history, pulled_through_seq = cursor)
                              ─▶| keep this checkpoint alone of the
                                 | record; delete its deltas <= position
   ack: drop uncut_document ◀───|  (history gone here)
                                 |───── pull ──────────────▶|
                                                            | root F != its own
                                                            | rebuild: blank ⊕
                                                            | checkpoint, then
                                                            | replay the changes
                                                            | the cut lacks
```

A sync that has not pulled may write no checkpoint at all
(`Checkpoints::Forbidden`), so an exit flush seals nothing of a record
owing a cut: the record stays owing, `cut_due`, and the next pass that
pulls sends the edit as the cut. Sent as a delta, a label's rename, trash
or restore would meet another device's change of that label in the map's
merge of whole entries, where a peer id decides, and not in the rebuild
below (ADR-0040 r14). The rest of the flush is unchanged. The outbox
row carries the flag too, so a cut
sealed before a push that failed still cuts when it lands, and the
`pulled_through_seq_behind_checkpoint` retry and the full-account fold
reseal a cut as a cut.

**The rebuild** (`rebuild.rs`) answers `DocumentError::BehindCut` on an
account record in the pull's transaction: the record's outbox and
quarantine rows go, the document becomes blank ⊕ the checkpoint on this
device's peer, and this device's own value is written back — through the
record's view, so its rules hold — for every key whose changes the cut
does not hold. The keys come from the changes, never from comparing the
two states: a value another device wrote and this one only read has no
change here, so the cut's value for it stands. Beside each value the
rebuild hands the view the one this device held at the newest version it
shares with the cut (`Rebuild::started_from`), and `records::replay`
passes it to the labels' view alone: a label changed on both sides takes
its state from the side that changed the state and its name from the
side that changed the name (`Labels::replay`), so a rename here and a
trash in the cut write `trashed:<typed name>`, an entry neither device
wrote. The adopted-record merge below has no common version and passes
none.

The record owes a cut of its own exactly when that replay wrote — a
combined label entry always does — and is due now so this pass sends
it; a replay that wrote nothing leaves the rebuilt record byte-identical
to the cut, and a cut owed then would make every other device rebuild on
a checkpoint saying nothing new, for ever.

### A device's own unstored cut keeps the history it dropped

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/rebuild.rs
    - core/crates/keepclone-sync/src/apply.rs
```

A device's cut can be overtaken: another device's cut reaches the server
between this device's pull and its push, or while its push fails. The
server refuses this device's checkpoint
([above](#pulled_through_seq_behind_checkpoint-is-a-retry-not-a-refusal)),
and the next pull brings the other cut, which has another root, so this
device rebuilds on it. But its own change now sits at or below its own
cut's root. `MapRecord::rebuild` reads changes only from the record's
root up, so the rebuild works from the wrong history:

- **A key changed before the newest change of the cut is not replayed
  at all.** Loro keeps only the change at the frontier above the root
  (document.md, "A cut keeps every change a peer holds at the record's
  frontier"). A purge followed by a rename of another label, or two
  devices named in one pass, loses the first.
- **The newest change is replayed with the wrong starting point.** The
  state at the root already holds it, so `Rebuild::started_from` says
  this device held its own value where it last agreed with the cut.
  `Labels::replay` then reads the label as one this device never
  changed and takes the cut's entry. A rename against a trash ends
  trashed under the old name.

Both were probed through the application, and both lost the change on
both devices, silently.

So the seal keeps the record's document as it stood before the cut, in
`sync_records.uncut_document`, beside the cut it stores as `document`.
`rebuild::on_cut` joins that copy to what the record holds now: the
changes since the cut, exported from the copy's version, which is the
cut's root. It rebuilds from the joined history, so its rule is the
ordinary one: the keys come from the changes the other cut lacks, and
the starting value is the one at the newest version both hold. Nothing
else reads the copy, and the record's `document`, its root and its
exports are as they were without it.

A second cut sealed before the first is stored keeps the first copy,
with the changes written since: the server holds neither cut, so the
rebuild needs everything since the last cut it did store. The copy goes
when the server stores a cutting row of the record (`retire`, both on
the push's ack and on a pull that brings the row back), and with the
row when a rebuild, a fork or a delete rewrites it. A cut the server
stored while its answer was lost loses the copy on the next pull too:
the pull brings the row back, which retires it, or another device's cut
first, which rebuilds the record. Only a cutting row dropped from the
outbox before that pull, and not carried into a row that is stored,
leaves the copy for the next stored cut. Where another device cut in
between, that is harmless: it rebuilt on the stored cut before it cut
again, so its cut holds this device's change, and the join replays
nothing twice.

Until the cut is stored, a name the cut removed is still in the
device's database, as it is still on the server. That is normally the
same pass ([`history.md`](../../../doc/architecture/history.md),
"A removed name leaves the account").

### A row an account record cannot reach back to is let go, whatever its kind

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/rebuild.rs
```

A record that has cut refuses a whole-history checkpoint from a device
that never saw the cut exactly as it refuses a delta reaching behind its
own root: Loro answers
`ImportUpdatesThatDependsOnOutdatedVersion` — `BehindCheckpoint` — and
applies none of it. So the drop is keyed on the record being an account
record, never on `kind`. Quarantining such a row would freeze the record
for good, because that writer's next checkpoint carries the same history
over again and is refused as well. The receiver lets the row go and owes a
cut,
which takes the row off the server; the writer rebuilds on the cut and
replays what the row carried, so the edit comes back one pass later.

What it costs is named once and not worked around: a device that pushed an
edit concurrent with a cut and never syncs again has nobody to replay it.

## A fresh device reads the account records first

`bootstrap` on a device with no cursor and no records fetches the settings
record by its derived id (`records:fetch`), then the labels and devices
records it points at, applies them, and runs a pass. A fetch that finds
nothing is a new account and writes nothing; a bound device goes straight
to its pass.

**Adopt and republish.** The labels and devices records keep random ids
behind the settings pointer (`doc/encryption.md`). Two devices creating
one at the same moment each write a pointer, and the settings map keeps
one. After each pull, a device merges every labels or devices record the
settings do not point at into the one they do, by replaying its entries
rather than importing its changes, and marks the adopted record `cut_due`
when that wrote. A record it created it then deletes from the account —
forgotten outright if it never left the device, tombstoned otherwise so
the next pass sends the DELETE; one another device created it leaves
standing, because only that device's reading of the pointer race is final
(`doc/architecture/account-records.md`). A tombstone arriving for such a
record is merged before the record is forgotten. **One active label per
name**: after the same pull, two active labels whose names fold equal
(case, and `ß` as `ss`) are collapsed onto the lowest id, the other
written `merged:<id>`, by whichever device reads them first — and before
that, a name found under a purged id is written back to `purged`, one more
write that removes a name and so one more cut. The losing record's
entries are replayed whole: two records share no version to start from.

## An unreadable settings record is set aside and fetched again

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/fetch.rs
    - core/crates/keepclone-sync/src/apply.rs
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-sync/src/checked.rs
```

The settings record is read by almost everything: the cadence every
write reads, the labels behind every view and the editor, a command's
check, and the pass's step 6. If each decoded the stored document and
failed on bytes that do not decode, one damaged page would stop every
edit and every pass for good. Nothing would replace the bytes either: a
pulled row merges into them, which needs them decoded first, and a
pulled row that cannot be applied is held (ADR-0024), so the stored
document is always one this device wrote or merged.

**Every read of the settings goes through `readable_settings`**
(`fetch.rs`), which answers bytes that do not decode as no record: the
defaults, no labels pointer, no devices pointer. `SyncEngine::read_map`
and `CheckedWrite::map` call it for the settings id, so the facade
needs no case of its own. Only the decode is caught; a storage error
reading the row propagates (ADR-0024 §5).

**A write gets no fallback.** `merge_edit` still decodes the stored
document, so a settings write is refused, and so is a label or device
write that points the settings at its record in the same transaction.
Writing onto a blank stand-in instead would let this device's peer
mint change ids the account already holds of it
([`document.md`](document.md#a-peer-id-is-minted-once-per-device-and-never-leaves-it)),
and another device would drop the write as a change it already has.

**The repair is the fetch.** Every record pass and exit flush starts by
setting such a record aside (`set_aside_unreadable_settings`):
`refetch_due` on the live record, its `due_at` cleared, its outbox,
held and waiting rows dropped, its bytes kept. A pulled row of it is
left to the fetch, and the cursor moves past it: the stored
`refetch_due` is what brings it back (ADR-0024 r1). The fetch (step 5)
forgets the record in its transaction and applies what the account
holds onto nothing, as a fresh device's bootstrap does; with no row on
the account the record stays forgotten, and the next settings write
creates it. The account's copy holds every change this device's peer
stored there, so the next write here continues after them.

What it costs: a settings change this device had not stored on the
account goes, whether still in the bytes or sealed and queued, as a
fork reset drops a note's queued rows; the person's log says so once,
after the pass that set the record aside
([`application-api.md`](application-api.md#the-logs-lines)). Until the
fetch, the settings read as the defaults — the recovery kit is offered
again, the cadence is the host's — the labels and device names read as
none, and a tombstone of a labels or devices record the settings do not
point at is forgotten without its merge, since which record they point
at cannot be read. A labels or devices record whose own bytes do not
decode is not covered by this, and still refuses its readers.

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
reactor running". The runtime needs its timer as well, because each
phase of a request is bounded by `tokio::time::timeout`: one built
without `enable_time` (or `enable_all`) panics at the first request
with "A Tokio 1.x context was found, but timers are disabled". The
phone's actor and `#[tokio::test]` enable both; a native shell or an
example that builds its own runtime has to. A transfer's call is
spawned beside the actor's loop with `spawn_local`, so that loop runs
inside a `LocalSet` on the runtime (`bindings.md`): a call spawned
outside one panics, and one spawned in a set nobody drives is never
polled, its bound expiring with no one reading it. The engine itself needs no
runtime — its tests poll the
future by hand against `FakeServer` — so the requirement is the adapter's
and every native shell's. The live tests use `#[tokio::test]`. What
`reqwest` buys is HTTP/1.1 and TLS without writing either; what it costs
is tokio, hyper and `ring` in every native build, the Flutter binding's
included.

## Every request is bounded by phase, or a silent server holds its pass

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http/native.rs
    - core/crates/keepclone-sync/src/ports.rs
```

Neither `reqwest` nor `fetch` bounds a request's time by default.
Without a bound a dead route waits out the OS's connect give-up (about
30 s on the host), and a server that accepts the connection and never
answers holds the request for as long as it likes. Every pass waits
at the network while commands are served
([ADR-0038](../../../doc/adr/0038-one-rust-core-and-a-shell-per-platform.md),
"One writer, and what it serialises"), so a request that never ends
freezes no command; it holds its pass's one-in-flight guard for ever,
every later pass of that kind is coalesced into it, and the status goes
on saying a pass is out. So every adapter bounds every phase of every
request, and the native one also bounds the connection itself:

```yaml
connect:  10 s   on the client, so a new connection to a route that
                 swallows it fails in 10 s even under an upload's long
                 headers phase
headers:  10 s   sending to the status: connect, TLS, the request, the
                 server thinking. Nothing in it grows with the answer
body:     20 s   once the headers are in; a large pull page is slow, not
                 broken
picture:  2 min  instead, on the headers phase of a blob PUT (its bytes
                 go out before the status can come back): the floor
upload:   max(picture, bytes / 16 KiB/s)
                 the headers phase of a blob PUT grows with its body past
                 the picture bound: 10 MiB is waited for about 11 min
no_progress: 30 s
                 instead, on the body phase of a blob GET: each read
                 within this of the last, and no bound on the whole
unacknowledged: 30 s
                 bytes sent that the server's machine has not
                 acknowledged, in any phase: the kernel closes the
                 connection. Android, Linux and Fuchsia only (below)
```

**By phase, not one total per request** (`RequestBuilder::timeout`): a
single figure cannot tell a silent server from an upload still sending,
so either a silent server holds for two minutes or a 10 MiB picture on
a phone link is cut. **The adapter enforces them, not the engine**,
because only the adapter sees where the headers end; `unacknowledged`
is the kernel's, set by the native adapter alone. The figures live
once, in `RequestBounds::default()` beside the port, and the request
says which phase carries a picture (`Request::carries`), since a blob
`GET` and a record `GET` look the same without reading the path. The
browser's adapter reads the same two: `fetch()` resolving ends the
headers phase, the `arrayBuffer()` read is the body — a blob `GET`'s
read piece by piece from the body's `reader.read()`, each piece under
the window — and an `AbortController` is the timer.

**An expired bound is `Unreachable` and keeps nothing.** The pass ends
offline, as it does for no route (below). The request is dropped and
its connection closed; an upload's row stays pending and the whole
picture goes again, and the backend refuses bytes that do not hash to
their address, so a cut `PUT` stores nothing partial. `Unreachable`
says which side of the headers it failed on: `AfterHeaders` is a server
that answered, which is why a download whose body stalled puts its
address off and ends no transfer as offline. An upload's lost body
ends the transfer's uploads, and the transfer ends unreachable unless a
download after it ends the transfer with an outcome of its own
([`attachments.md`](attachments.md#a-failed-upload-ends-the-uploads-not-the-pass-and-the-pass-keeps-its-failure)),
and a blob delete's ends the record pass the same way
([`attachments.md`](attachments.md#the-transfer-runs-beside-the-flush-and-the-deletes-do-not)).
Before the headers it also says whether a connection was made at all:
`NotConnected` ends a pass exactly as `BeforeHeaders` does, and only a
push reads the difference
([above](#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains)).

**An upload's bound grows with its bytes.** A fixed 2 minutes is 10 MiB
at about 85 kB/s: on a slower link such a picture never finishes, and
since it is always the oldest one owed, every transfer pass spends its
bound on it and nothing behind it goes up. So the headers phase of an
upload is the larger of the picture bound and its body at the floor
rate, `RequestBounds::slowest_upload_bytes_per_second` (16 KiB/s,
chosen, not measured): a link faster than the floor finishes, and one
slower is `Unreachable` within the grown bound, not held for ever. The
rule lives in `RequestBounds::headers_for`, beside the figures, so the
browser's adapter reads the same one. It can be long because the
transfer pass waits at the network without holding the core: a long
bound holds the one transfer in flight and costs no command.

**A download's body is bounded by its progress, not its size.** A
fixed bound on the whole body cuts every picture larger than the link
carries in that time and throws its bytes away, every try: under a
fixed 2 minutes, a 10 MiB picture below about 85 kB/s, and at a server
cap of 50 MiB anything below about 440 kB/s. So a blob `GET`'s body has
no whole bound: the native adapter reads it piece by piece
(`Response::chunk`), each read within `RequestBounds::no_progress`
(30 s, chosen, not measured) of the one before, and a body that stops
is `Unreachable` after its headers one window after its last byte,
however long it had been coming. No figure grows with the picture, so
a picture at any cap the server publishes is covered, and neither the
answer's `Content-Length` nor the cap is read; the buffer grows by what
arrived, never by what the answer states. The rule lives in
`RequestBounds::body_for`, which says `EachRead` for a download and
`Whole` for every other body; a record call's body and an upload's
answer keep `body`, since they are small and a stall there is the
route's. What a stall costs is then up to the picture: a put-off sized
from it keeps the picture from holding the transfer
([`attachments.md`](attachments.md#a-stalled-downloads-put-off-has-to-outlast-the-stall)).

**A dead pooled connection is ended by the kernel's limit, not by a
phase bound.** `reqwest` keeps an idle connection pooled for 90 s and
sends the next request to the same server on it. One whose route died
under it (a VPN dropping, a router forgetting it, a network that stays
up and stops carrying it) has no connect phase to bound, and an
upload's headers bound grows with its bytes. A network the phone turns
off is not this case: Android closes the sockets on it itself, and on
the emulator an upload in flight ended at once when Wi-Fi went off and
went up over mobile data on the next transfer. What ends the silent
one is `RequestBounds::unacknowledged`, which the native adapter
sets on every new socket as `TCP_USER_TIMEOUT`: once bytes sent have
gone 30 s without an acknowledgement from the server's machine, the
kernel closes the connection, and the request is `Unreachable` before
its headers, whatever its size. On the emulator, a 4 MB upload whose
connection was silenced mid-body ended about 30 s later and went up
whole on the next transfer (`B164`). An upload that keeps moving,
however slowly, is acknowledged and never reaches the limit; only the
grown bound cuts that one. It judges what the server's machine
acknowledged, not what the local socket accepted, so it also ends a
picture small enough to sit whole in the socket's buffers; a bound on
what the socket accepts would leave that one to wait out the grown
bound. A download whose connection dies once its body is coming has
nothing left to send, so the kernel's limit does not see it; the
window without a byte ends it in 30 s, on every platform.

`reqwest` offers the option on Android, Linux and Fuchsia only, and
there its own default is the same 30 s; the adapter sets it so the
figure is the core's, tested, and does not move with a `reqwest`
release. Elsewhere natively — iOS, macOS, Windows — nothing sets it,
and an upload on a dead pooled connection waits out its whole headers
bound, under the growing rule about 11 minutes for 10 MiB, in which
that transfer and every picture behind it waits (the record pass is
unaffected).

The fixed figures are the old client's (`api_timeouts.dart`),
themselves chosen without measurement. The browser cannot bound the
connection apart from the headers: `fetch` exposes neither, so an
upload there to a dead route waits the full upload bound.

**An order carries these figures to the shell's mover.** Under the
shell's mover
([`attachments.md`](attachments.md#two-movers-the-core-sends-an-upload-or-hands-it-to-the-shell))
an upload is sent by the shell, and its order names the bounds this
adapter would hold it to, from `RequestBounds::default()`: the connect
bound, the headers bound grown for the order's length, and the body
bound, in milliseconds. The unacknowledged limit has no field: only the
platform's own stack can say whether it sets one. The shell's sender
enforces them and answers a bound that expired as the matching kind of
no answer.

## `rustls-no-provider` panics while a client is *built*

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http/native.rs
```

`reqwest` is on `rustls-no-provider` (ADR-0042), which means exactly
what it says: the process has no default crypto provider and has to
install one. The failure is not a compile error and not a failure at the
first request — `reqwest` panics with *"No rustls crypto provider is
configured"* while **building** the client, so a constructor that looks
infallible takes the whole caller down. It did: switching the feature
took both `keepclone-core --test account` tests red, because
`Account::open` builds a `NativeHttp` eagerly.

The install therefore lives in `NativeHttp::default()`, beside the
client it is for, and not in each shell's start-up. `new()` is
`default()`, so one implementation covers both call sites; installing
twice is not an error — the second call returns `Err` and is discarded —
and a shell that forgot would find out on a phone, at the first request.

## reqwest follows a redirect from `https://` to `http://` unless told not to

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/http/native.rs
```

`reqwest`'s default redirect policy follows up to ten redirects, and a
move from `https://` to `http://` is one of them. On the move it drops
the `Authorization` header, but on a 307 or 308 it sends the body again,
and `POST /auth/enrol` carries the API key in its body. So whoever
answers the first request to an `https://` address could have the key
sent to them in clear, though the person typed `https://` and confirmed
nothing (ADR-0044).

`client_with` therefore sets `redirect::Policy::none()`. The API never
redirects, so a redirect comes back as the answer it is, and the caller
reads it as one it did not expect: a proxy that moves `http://` to
`https://` shows at Test connection as "that address did not answer as
a keepclone server". A rule that followed only safe moves would need a
TLS server to test; `tests/redirects.rs` shows the whole rule over two
plain listeners. The fallback, `reqwest::Client::new()`, has the default
policy, and is safe only because it panics where the builder fails and
never returns. The browser's `fetch` follows redirects by default; that
adapter is F099's to settle.

A shell's mover follows none either: an order's contract says so
(RFC028), and the shell brings back a redirect's status as the answer
it is. The core reads it as `blob_answer` reads every status it does not
name: refused, the picture still owed and named `rejected`.

## `dart:io` does not use the platform's trust store

```yaml
trap:
  binds:
    - mobile/lib/**
    - core/crates/keepclone-sync/src/ports.rs
```

`package:http` on Android and iOS is `dart:io`'s `HttpClient`, which
links its own BoringSSL with its own root bundle. It reads neither the
Android system or user store nor `android:networkSecurityConfig`, and
neither the iOS trust store nor a profile-installed CA. A self-hosted
server behind a private CA therefore fails with
`CERTIFICATE_VERIFY_FAILED: unable to get local issuer certificate`
however the phone is configured.

This is why the `Http` port is *not* filled from Dart on a phone
(ADR-0042): reaching the person's own trust decision from Dart means
reaching the platform's own HTTP client through a method channel, on
every request, written once per platform. The shell opens no sockets;
the core does, with its own TLS. On the web the shape is the other way
round — `fetch` really does inherit the browser's trust — and the
browser's adapter fills the same port.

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

`core/crates/keepclone-core/tests/live_sync.rs` (the settings record: the
wire's own cases), `live_convergence.rs` (every record as a document:
the convergence table, labels, device names, bootstrap, the horizon, an
exit flush refused `record_deleted` coming back as a copy, a delete
refused `record_changed` over a restore, and a rejoin after a purge whose
tombstone was collected), `live_attachments.rs` (the blob store's three
calls) and `live_restore.rs` (two devices across a server restored from
a `pg_dump`), over the shared `tests/live_support/`. Every test is `#[ignore]`, reads
`KEEPCLONE_SERVER_URL` and fails when it is unset or the server does not
answer. Each creates an account (`POST /accounts`), enrols its devices
(`POST /auth/enrol`) and generates a keyring locally; nothing uploads key
material. Run them against a stack of your own (`backend/README.md`),
never the shared one: `doc/toolbox.md` has the row.

**The collected purge needs the backend's maintenance to run while the
test waits**, and by default it runs at 04:00. So the stack of your own
is started with `KEEPCLONE_SYNC_MAINTENANCECRON` set in the shell, which
the compose file passes on to the backend;
[`backend/README.md`](../../../backend/README.md#when-the-nightly-clean-up-runs)
says what the value means:

```sh
KEEPCLONE_SYNC_MAINTENANCECRON="*/2 * * * * *" \
    WEB_PORT=9091 BACKEND_PORT=8091 \
    docker compose -p keepclone-mine up --build -d
```

The backend's log then says `collected N delivered tombstone(s)` every
time it collects, which is how to tell the variable took: the test waits
a minute for its two tombstones to go and fails if they do not.

**The restore puts back the whole database**, so `live_restore.rs` is a
binary of its own — cargo runs one test binary at a time, and a test
beside it on the same server would lose what it wrote. It runs
`pg_dump` and `pg_restore --clean --single-transaction` in the stack's
Postgres container through `docker exec`, and reads the container's name
from `KEEPCLONE_DATABASE_CONTAINER`
(`<project>-db-1` for a stack started with `docker compose -p <project>`).

A replayed push is produced without a fault injector: the device's
database is copied while it owes a sealed row, and both copies send it
from an exit flush after a recent pull, which pushes without pulling.
**A device behind the horizon is produced by clocks, not by waiting**:
each device runs on a `TestClock` the test sets, since the server reads
no client time. The laptop seals its edit offline on day zero; the phone
writes on day one and, a hundred days on, keeps writing until the server's
newest checkpoint of the note is its own. The laptop's edit has to be
written before it imports anything newer, because Loro stamps a change no
older than the newest one its document holds.
