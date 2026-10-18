# The sync loop

The order a device does things in, and why each step sits where it does.
What the calls themselves promise is [`wire-contract.md`](wire-contract.md);
how the core's engine is built — its ports, its tables, its traps — is
[`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md).

**The engine described here is the core's**, `core/crates/keepclone-sync`
([ADR-0038](../adr/0038-one-rust-core-and-a-shell-per-platform.md)); a
shell drives it through the core's application API, and decides only
when to ask for a pass
([`mobile/doc/architecture/sync.md`](../../mobile/doc/architecture/sync.md)).

```
SyncEngine::sync_pass()
  1. retry quarantine   -> what earlier passes could not apply, oldest first
  2. send deletes       -> a record deleted here is purged there, naming
                           the newest row of it this device applied; one
                           refused over a newer row is owed a refetch
  3. pull to drain      -> apply each row or hold it; the cursor persisted
                           with each page's effects; a note behind the
                           horizon forks; a row of a record deleted here
                           is dropped; once drained, a row still waiting
                           on its history is held
  4. refetch            -> the rows of every note a fork reset, and of
                           every record whose delete was refused
  5. account records    -> a losing labels or devices record merged into
                           the one the settings point at; one active
                           label per name
  6. seal what is due   -> each owed edit as one checkpoint or one delta
  7. gate               -> hold rows that must not go, with a reason
  8. push queued        -> one batch in the order sealed; the ack returns
                           the seq range the push occupied
  9. echo               -> advance the cursor past own rows if
                           first_seq == cursor + 1
 10. compact            -> an idle note's local history cut to the horizon
```

A fresh device runs `bootstrap` instead of its first pass: it fetches the
settings record by its derived id, then the labels and devices records
those point at, and then passes
([`account-records.md`](account-records.md)).

**Pull before a checkpoint.** A checkpoint names the position its writer
had pulled through, and the server deletes the record's deltas up to it.
Only a pull in the same sync makes "every row of this record up to here is
in me" true, so a checkpoint is sealed only after one. A delta makes no
such claim: it merges wherever it lands, which is what lets it go out
without a pull.

**A checkpoint refused as behind the record's newest** —
`pulled_through_seq_behind_checkpoint`, another device checkpointed after
this one pulled — is not a hold. The push pulls again, drops what the
record had queued, seals one row from what the server last stored, and
sends it once more in the same pass.

**A record refused as deleted** — `record_deleted`, another device
deleted it for good since this one last pulled — is not a hold either.
Its rows stay queued, and a push that may pull pulls once in the same
pass, one pull for this and a behind checkpoint alike; the tombstone it
brings ends the record, keeping an edit a note owed as a copy (below).
The exit flush that pushes without a pull leaves that to the next pass,
which pulls before it pushes. A record the pull does not end — its
tombstone was already behind this device's cursor — is held
`rejected-permanently` under that code, since the server refuses the
same rows for as long as the tombstone lives.

**A delete refused as `record_changed`** — the record holds a row this
device never applied, a restore made elsewhere since it last pulled — is
never sent again as it was. The record, already gone from this device
with its document, owes a refetch instead: step 4 fetches its rows and
applies them as for a record never held, so it comes back as the account
has it, counted as received, with no notice. Each state on the way is a
row of the record and not a place in this order, so a pass cut off
anywhere resumes from it, and a row pulled meanwhile for the record is
dropped: the delete's answer decides
([`deletion.md`](deletion.md), [`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md#a-notes-delete-is-stored-state-not-a-step-of-the-pass)).

## When an edit is sealed

**An edit is scheduled, not sent.** A local edit is merged into the
record's stored document and given a due time: the cadence after the last
edit (the account's `snapshot_cadence_seconds`, 5 seconds unless chosen),
or now when the record is closed. The due time is a
column, so a killed process resumes owing the edit. A pass seals what is
due; nothing is sealed while the user is still typing inside the cadence.

**The exit flush seals everything owed, due or not, except a record
owing a cut while it has not pulled.** Whether it pulls first depends on
how recently this device read the log:

```yaml
last completed pull inside HORIZON - margin (90 - 30 = 60 days):
  seal every owed edit as a delta and push, without pulling;
  a record owing a cut is held back, still owing, for the next pass
otherwise, or never pulled:
  pull first; then seal (a checkpoint where one is owed) and push
the pull does not complete:
  seal every owed edit as a delta and keep it queued for the next start;
  a record owing a cut is held back the same way
never:
  a checkpoint without a pull in the same flush, and never a cutting
  write as a delta while it has not pulled (history.md, "An exit flush
  that has not pulled")
```

A device back after the horizon would otherwise push a delta built on
history the account has let go of; pulling first lets it find that out and
fork (below) before anything of its goes out.

## A record that cannot be applied is held, not skipped

**Nothing pulled is skipped**
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)). The
cursor only moves forward, so a row passed over is a row lost. A row this
device cannot open — no key for its epoch, a suite it does not implement —
and one it opens but cannot read — a `type` it does not know, a `min_read`
above its generation, bytes its document refuses — are kept sealed in a
quarantine keyed by `seq`. So is a row whose import still waits on its
history once a pull has drained the log: no row the server holds will
carry it. A later row of the same record is held behind any other held
row, so rows apply in the order they were written, and every pass retries
the quarantine before it pulls, which is what makes a keyring arriving or
an upgrade repair the account with nothing to press. A failure that is not
a row — a database that refuses a write — ends the pass as an error
instead.

## The outbox gate

**The gate** ([ADR-0028](../adr/0028-outbox-gate.md)) releases a queued row
or holds it with one of three reasons. "Held" is said of this device's
outbox rows only; a row from the account that this device cannot apply is
quarantined (above). Each name below is the `hold_reason` column's value
and a variant of `HoldReason` in the core and in a shell's binding:

```yaml
frozen-by-quarantine:
  means:   a row of the record from the account is quarantined, so this
           device's state of the record lacks something the account has
  set:     by the gate, on every pass, while the quarantine holds a row of
           the record that is not missing its history; a row quarantined
           as missing its history freezes no outbox row (ADR-0024's
           2026-10-09 revision)
  cleared: by the gate, on the first pass after no such row is left.
           The quarantine's retry takes a row out when it applies (a
           keyring arrived, the app was upgraded), when it now waits on
           its history and moves to the waiting rows, when it is an
           account record's row a cut dropped and is let go, or when its
           record is reset by a fork or a rebuild. A row also goes with
           its record.
needs-a-newer-writer:
  means:   the record's newest applied row asks for a newer writer
           (min_write above this build's generation, ADR-0026)
  set:     by the gate, on every pass, from the record's newest_min_write
  cleared: by the gate, on the first pass after the app is upgraded to a
           generation that reaches it, or after a newer row of the record
           applies with a lower min_write
rejected-permanently:
  means:   the server refused the row for good; one such row does not
           stop the rest
  set:
    - a push's answer refuses the record with any code but account_full,
      pulled_through_seq_behind_checkpoint and record_deleted: every row
      of the record in the batch, the row at fault under its code and
      the others as record_group_refused
    - the server refuses the whole push request (400, 409, 413, 422):
      every row in the batch, as refused-whole-request
    - a record refused as record_deleted that the pull it asked for does
      not end, because its tombstone was already behind this device's
      cursor: every row of the record, as record_deleted
  cleared:
    - the record's next edit: the record's outbox rows are dropped, and
      the edit is sealed as one row that carries everything they did. It
      is a delta from the last version the server stored, or a
      checkpoint when the record has no stored checkpoint (a new note
      whose first row was refused), owes a cut, or the policy asks
    - the person's retry, of every such row (retry_rejected) or of one
      record's (retry_rejected_record): the next pass sends them once
      more
any reason:
  gone:    with the record's outbox, when the record is deleted here,
           ended by a tombstone, reset by a fork, rebuilt on a cut,
           merged away as a losing account record, forgotten for a
           refetch, or sealed as a cutting checkpoint
```

**The first two are recomputed on every pass** from the facts behind them,
so a keyring that arrived or an app that was upgraded releases the rows
without anything having to remember it. **The gate never clears
`rejected-permanently`**: the server would refuse the same bytes again.
The next edit can drop the row because it carries everything the row did.

**A record frozen outbound writes no checkpoint either.** The server lets
go of the deltas a checkpoint says it holds, and a row held here or
quarantined is not in it. The same holds while a pulled change waits
beside the record for one it depends on.

**Held depth and reasons are readable state**: the engine's status names
each held and quarantined row — record, `seq`, type when known, kind,
reason, error type, app version — and never a byte of one
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md) §9).

### A held row has one of three reasons, and nothing else is a hold

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/status.rs
    - core/crates/keepclone-core/src/account.rs
    - core/crates/keepclone-core/src/application/messages.rs
    - core/crates/keepclone-core/src/application/rows.rs
    - core/crates/keepclone-core/src/application/status.rs
    - mobile/lib/sync/sync_words.dart
```

The core sets the three reasons above and no other. The frozen web
client's gate page under `frontend/doc/` lists more; it describes that
client, not the core. A branch written for a state that is not a hold
never fires: the row in that state has no reason on it. A screen learns
none of those states from the held rows. A full account and a needed
upgrade are the status's `account_state`. An unreachable server is its
`is_offline`. A sign-out never reaches a status: the account drops to
`NoAccount { cause: SignedOut }`, and a status is refused there. What is
not a hold, and where the row is meanwhile:

- **An edit not sealed yet**: no row yet; the record owes the edit
  ([When an edit is sealed](#when-an-edit-is-sealed)).
- **An edit made on another device at the same time**: this device's row
  is queued and sent; the two merge
  ([Echo suppression, and convergence](#echo-suppression-and-convergence)).
- **A version arriving while the note is open in an editor**: the editor
  imports it and shows it; nothing is held
  ([ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).
- **A device back after the horizon**: the note's rows are dropped, its
  edit is kept as a copy, and the copy is queued
  ([Forks](#forks-a-device-back-after-the-horizon-keeps-its-edit-as-a-copy)).
- **A full account**: queued; only checkpoints go until there is room
  ([A full account](#a-full-account)).
- **A pass that ends signed out, needing an upgrade, unreachable, or
  answered 5xx or 429**: queued; the next pass that gets through sends it.
- **A rejoin's re-read not drained yet**: queued; nothing is pushed until
  it drains ([A device that rejoins](#a-device-that-rejoins-starts-the-log-over)).
- **A checkpoint refused as behind, or a record refused as deleted**:
  queued until a pull answers it. That pull is in the same pass after the
  pass's first batch, when the pass may pull. It is in the next pass after
  the exit flush that does not pull, and after the batch a behind
  checkpoint is sent again in ([above](#the-sync-loop)).
- **A pulled row waiting on its history**: an inbound row, kept beside
  its record; it freezes no outbox row, and this device's rows of the
  record are queued and sent
  ([A record that cannot be applied](#a-record-that-cannot-be-applied-is-held-not-skipped)).

## A full account

A push refused `account_full` makes the account full: the refused rows stay
queued and hold nothing. While full, the engine reads `GET /account/storage`
at most once a minute, or at once when the person asks or frees room on
this device: a *Sync now* reads on the pass it asks for, so room freed on
another device is used without waiting out the minute, and a pass whose
delete of a note or a picture the server took reads at its push, so
emptying the trash sends what waited on the same pass. A read that shows
room since the baseline ends the state, and one that shows none folds each
record's queued deltas into one checkpoint, the only rows pushed until
then — the server stores a checkpoint whose compaction frees at least what
it adds ([`wire-contract.md`](wire-contract.md)). The client learns there
is room from the figures, never by sending the refused rows again
(ADR-0028 §3), the tap and the delete included.

## Echo suppression, and convergence

**Echo suppression without a device id.** After pushing, a device skips
straight past its own rows when the returned range starts exactly where its
cursor ended — proof that nobody interleaved. When someone did, the next
pull drops the sequences the ack said were its own. Contiguous allocation
is what makes that test exact.

**And a second way, for the ack that never arrived.** A push that stored
and then lost its response leaves no sequence to skip. What the device does
have is the name: a `client_change_id` is minted by the writer, so one
arriving from the server proves the row was stored. The device retires the
queued row on that and does not import it.

**Convergence needs no server-side merge and no claim about what a push
supersedes.** Every row is a CRDT change or state
([ADR-0039](../adr/0039-a-note-is-a-crdt-document-of-our-own.md)); importing
the same rows in any order leaves every device on one value. Two devices
setting different keys of a map both keep theirs, and two setting the same
key converge on one. The engine detects no conflict; the copies left are
a note's, on a device behind the horizon and on one owing an edit of a
note deleted for good elsewhere.

## Forks: a device back after the horizon keeps its edit as a copy

**A note's checkpoint keeps history back to a ninety-day horizon**
([`history.md`](history.md)), so a device a few edits — or a few weeks —
behind merges into it like any other. A device that last pulled a note
before the checkpoint's cut cannot: the checkpoint builds on history it
never had, and no row the server holds will bring it. That device, and
only that device, forks the note when it pulls
([ADR-0027](../adr/0027-fork-detection-and-resolution.md)'s keep-both, for
this one case):

```yaml
1: if it owes an edit of the note, it keeps its own document of the note,
   history included, as a new note: a new random id, `forked_from` naming
   the note, `copy_cause: horizon`, ranked first
2: drops the note's queued and quarantined rows (they are in the copy)
3: resets the note to the account's state: the checkpoint, then its rows
   fetched again
4: queues the copy, whose first row is a checkpoint
5: records a notice the shell shows; nothing asks the user
```

One transaction for the lot. A note the device owed nothing on resets with
no copy and no notice, since nothing of the user's is lost.

**The copy is an independent note.** It owns its text, its history and
its pictures — every one the note also shows is sealed again at an
address of its own, save one this device cannot read, which is left off
the copy — so deleting the note for good takes none of what the copy
holds, and a delete forever says nothing about copies
([the core's trap](../../core/doc/architecture/sync.md#a-note-deleted-for-good-takes-nothing-from-its-copy),
which says what the picture left off costs).

**The receiver of an unmergeable delta does not fork**: a delta another
device pushed without pulling, built on history before a checkpoint, is
held in quarantine. The writer is the one behind, and it forks when it pulls;
were every receiver to fork, each would make its own copy of one edit.

## A note deleted elsewhere keeps the edit this device owed, as a copy

**A tombstone wins for the note, and an edit this device still owed of
it comes back as a note of its own**
([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)): the same
copy as a fork's — a new random id, `forked_from` naming the note,
ranked first, a notice the shell shows — with `copy_cause:
deleted_elsewhere`, made in the pull page's transaction before the note
is forgotten. It holds the note's state and none of its history, which
is what the purge deleted, and every picture it shows sealed again,
since the purge deletes each address the note named.

**An edit pushed after the purge comes back the same way.** The server
refuses a push for a record it holds a tombstone for
([`wire-contract.md`](wire-contract.md)), so an edit sent between the
purge and this device's pull of it — the exit flush's push without a
pull, or a purge landing between a pass's pull and its push — is still
owed when the tombstone arrives, and the tombstone keeps it.

No copy of a note owing nothing, nor of one in this device's trash: the
person here put it there or saw it there, and an edit that is only a
trashing is dropped with it. The core's trap
([`sync.md`](../../core/doc/architecture/sync.md#a-tombstone-forgets-an-owed-edit-unless-the-copy-comes-first))
has the sequence. A device that finds a purge by absence, after a
rejoin, is the next section's.

## A device that rejoins starts the log over

**A device that rejoins starts the log over**
([ADR-0003](../adr/0003-opaque-per-device-tokens.md)). Enrolling into the
account the local database is already bound to means the device was signed
out, and while it was gone the server dropped its cursor, so tombstones
above its position may be collected and no later pull would mention the
records they deleted. So the rejoin puts the position back to zero and
marks every note the account had, in one transaction; each page of the
re-read clears the mark of every record it names, whatever became of the
row; and the pull that drains the log ends each note still marked as its
tombstone would have, keeping an owed edit as a note of its own
([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)). Nothing is
pushed while a note is marked, so an owed edit never reaches the server
under an id the account deleted. A re-read cut off part-way resumes from
its saved position like any pull; only an account's notes are judged, and
only those the account may hold: those it is known to have stored, and
those this device sent in a push no answer ever spoke for, which it may
have stored without this device hearing. A note this device made and
never sent, or sent and was answered for, is its own to push. The
core's trap
([`sync.md`](../../core/doc/architecture/sync.md#a-rejoin-finds-a-purge-by-absence-and-only-once-the-re-read-drains))
has the sequence.

A rejoin keeps the log's identity and Seen
([the wire contract](wire-contract.md#every-sync-call-names-the-log-it-reads)):
they say what this device heard from the server, which a new token does
not change. A device the server signed out because it was restored from
an older backup finds the restore on its first pull, and the next
section's restart replaces the rejoin's verdict.

## A restored server is read again and refilled

**A device that learns its server was restored from an older backup reads
the log again and puts back everything it holds**
([ADR-0045](../adr/0045-a-restored-log-is-found-by-its-identity.md)). It
learns it from a sync call refused `log_restarted`: a position it names is
above the restored log's end, or the identity it names was replaced
because another device showed one. In one transaction it takes the new
identity, starts its cursor and Seen at 0, and owes every live record a
checkpoint, its queued rows folded in; what it knew of the server's copy
goes, and so do its held and waiting rows, which are keyed by seqs of the
lost log. The same pass reads the log from 0; once that read drains, the
seal sends a checkpoint of every record, and the merge makes every
device's copy of a note the restore lost one again.

```text
SD  a restore found, and put right

phone (id E0, seen 120)   server (restored: id E0, end 100)   tablet (id E0, seen 118)
  pull, cursor 120 ------>  120 > 100: new id E1, committed
  <---- 409 log_restarted E1
  restart; pull from 0 -->  rows 1..100, log_id E1
  drained: a checkpoint of every record
  push, id E1 ----------->  stored at 101..
                                                      pull, id E0, seen 118
                            E0 is not E1: refused
                                                      <---- 409 log_restarted E1
                                                      restart; read again; put back
```

**Nothing is dropped for being absent.** After a restore an absence
means the restore lost the note, not that the account deleted it, so a
rejoin's re-read under way when the restart comes ends without its
verdict. A record deleted here names 0 in its delete from then on, so a
log that still holds it refuses the delete and the record comes back
once; a note deleted for good after the backup comes back the same way.
An exit flush that meets the restart restarts and sends nothing more: the
put-back is a checkpoint, and waits for a pull that drains. The core's
`restart.rs` has the parts and why each goes.

**What it does not reach.** Devices that joined after the restore could
write more rows than the restore lost before any older device syncs; an
older device whose identity still matches then holds no evidence, and
misses rows as before. Pictures added after the backup are not sent again
(B231).

## The loop runs in the foreground only

**The loop runs in the foreground only.** There is no background sync: a
device syncs while its app is open, plus the exit flush as the app leaves
([ADR-0021](../adr/0021-foreground-sync-and-best-effort-delivery.md)).
Two things follow that are easy to trip over. A device's cursor advances
only when someone opens it, so tombstone collection runs at the pace people
use their least-used device. And the two directions are not symmetric under
a locked keyring: pulling stores ciphertext and needs no key, while sealing
needs one.
