# Sync off the command path: a network wait holds no command

- **Area**: client
- **Date**: 2026-09-26
- **Occasion**: a core whose `Command::SyncPass` holds the account across
  every network wait, measured against the product's baseline: what a
  person does is on screen and in the database at once, and sync is a
  separate concern that runs beside it and survives kills and interrupts

## The question

Is holding the account across a network wait a flaw of the design or
of how three decisions were composed; which structure takes the wait
off the command path, at what cost; and what of the old client carries?

## What is there now

```text
SD  a keystroke while a pass is out, on the phone

 field   client (Dart)   actor thread   Session/Engine        server
  | 'a'    |               |              |                     |
  +------->| Edit a ------>| dispatch --->| merge_edit (one tx) |
  | drawn  |<-- Edited ----|<-------------|                     |
  |        | SyncPass ---->| block_on --->| pull page --------->|
  | 'b'    |               |              |   (no timeout: a    |
  +------->| Edit b held   |              |    silent server    |
  | drawn  |   in Dart     |              |    holds it for     |
  | Enter  |               |              |    as long as it    |
  +------->| Edit Enter    |              |    likes)           |
  | no row |   held        |              |<------- page -------|
  |        |               |              | apply tx; seal;     |
  |        |               |              | push -------------->|
  |        |               |              |<------- ack --------|
  |        |               |              | refresh open notes  |
  |        |<- PassFinished|<-------------|                     |
  |        | Edit b ------>| dispatch --->| rebased by view log |
  | row    |<-- Edited ----|              |                     |
```

Three settled decisions compose into the hold, and none of them chose
it:

```yaml
ADR-0038 r2/r5: one core reached by messages; on the phone an actor
                thread, because the session is !Send; in the browser
                a worker, which is one thread
ADR-0038 r4:    when to sync is rule state of the core, so the pass
                runs inside the core rather than beside it
the actor loop: recv, then block_on(session.dispatch(cmd)); the pass
                is an async fn over &mut self, so the borrow spans
                every await in it
```

The third line is where the hold comes from, and no document gives a
reason for it. The serialisation was relied on afterwards, though.
Two invariants are argued from it: `DeleteForever`'s stamp read and
`MoveNote`'s read of its neighbours after a refusal both rest on "one
command at a time, a pull only inside `SyncPass`"
(`core/doc/architecture/application-api.md`). And the trap "The
activity is reported after the pass, not during it" records a
behavioural regression from the Dart client as the price of "a
serialized command API". Each argument is true of the mechanism and of
no decision; each holds just as well on "one transaction at a time".

Two facts make the hold unnecessary. **Every write a pass makes is
already one short transaction**: a pull page and its cursor commit
together, an ack and its cursor together, the seal, the gate and
compaction each their own. The awaits sit between transactions, never
inside one, so the store is consistent at every network wait. And
**the CRDT already takes a keystroke landing between a pull and the
refresh**: `merge_edit` merges into the stored row rather than
replacing it, and the view log rebases an offset sent against an older
view. What spans the waits is the borrow, not any unit of work.

## The forces, from the person's side

```yaml
typing:        the character shows at once, the field is optimistic;
               what waits is everything drawn from an answer: a
               checklist line's new row, a marker converting, undo
               lighting, a pin from the list, a note opening
hung_server:   no HTTP timeout on the native adapter; a server that
               accepts and never answers freezes every command, for a
               time measured as unbounded. The app is not offline, it
               is stuck, and the status cannot say so mid-pass
pictures:      the transfer pass uploads every owed picture under the
               same hold: 10 MiB on a phone link is seconds, per picture
killed_queue:  a command queued in Dart behind a pass dies with the
               isolate; back at the root on Android 11 and older, a
               pin tapped during a pass is lost. A local command lost
               is worse than ADR-0021 allows: "a killed process loses
               the delivery attempt, never the edit"
purged_note:   characters typed while a pass purges their note are
               lost, and said to be (U016); the window is one pass
keep:          never blocks a tap on sync; pulses its icon meanwhile
```

**The durability half already holds.** Under ADR-0016 every edit
writes its row and sets `due_at` in the same transaction, before the
editor answers; `due_at` is the dirty set, and the schedule is read
from it. A killed process owes what it never sealed and loses nothing
it committed. What the baseline asks and the cut does not give is the
other half: a local command must not queue behind a network wait.

## The candidates

The invariant every candidate keeps: one record pass in flight per
device, since the cursor and the ack's echo rule assume only this pass
moves the cursor; and every step of a pass one transaction.

```yaml
A_outbox_two_tasks:
  shape:   the textbook transactional outbox; the command task and a
           sync task each hold a connection, the database between them
  person:  everything immediate; the icon pulses during the download;
           a silent server stops only sync; nothing waits in Dart
  for:     the pattern's own shape, and the old client's; the relay
           is a job the writer never waits on
  against: two connections to one file do not exist in the browser;
           the kept copy of the open note sits on the command side and
           the seal on the other, so a pass decodes the row again
           (B117's regression back); the engine must become Send; the
           largest change, and two writers to reason about
B_parked_pass:
  shape:   one actor, an async loop that selects over its inbox and
           the pending network futures; a pass runs its storage steps
           on the actor and parks at each wait; commands are served
           meanwhile
  person:  as A, on the phone and in the browser alike
  for:     one connection, one kept copy, per-pass state unchanged;
           the worker takes the same shape; the refresh moves into the
           page's step, so U016's window shrinks to one round trip
  against: a borrow held across an await is a runtime panic when a
           command lands, unless the pass is a state machine; the
           refresh's move is a real restructuring; the invariants
           argued from serialisation are re-founded one by one
C_sync_thread:
  shape:   a second thread with its own connection; as A, phone only
  for:     CPU-heavy work, a fork's picture re-seal, leaves the actor
  against: A's blocks, plus a thread; keeping the seal on the kept copy
           sends "seal" back to the session thread, which is B with
           the futures elsewhere
D_bound_the_hold:
  shape:   the structure stays; request timeouts by phase, a transfer
           budget per pass
  person:  a silent server freezes the app for ten seconds, not for
           ever; answer-driven changes still wait for each pass; a
           picture upload still holds everything for its own length;
           the Android pin is still lost, in a shorter window
  for:     small, touches no API; and every line of it is needed under
           B, since a parked pass with no timeout holds the one-pass
           guard for ever
  against: bounds the wait, cannot remove it
```

## Why B

**The browser keeps one exclusive OPFS handle, so any design must work
with one writer.** The core's wasm storage runs on the `opfs-sahpool`
VFS, which holds each file through a `FileSystemSyncAccessHandle` and
sets `locking_mode = EXCLUSIVE`; a second `Storage::open` on the file
fails with `database is locked` (`core/doc/architecture/storage.md`).
That is a choice of the fast driver, not a law of the browser:

```yaml
sqlite_opfs_vfs:      several connections through an async proxy;
                      needs cross-origin isolation for its shared
                      memory, and pays a proxy hop per I/O, where the
                      pool's commit is measured at 0.075 ms
readwrite_unsafe:     a sync access handle mode that admits several
                      handles; Chromium only, and the locking becomes
                      the core's own to write
a_second_worker:      a second writer in another worker, reaching the
                      file through the first by messages: B across a
                      thread boundary, with the latency of a hop
```

Each costs a keystroke's commit speed, one browser's support, or a
second path into storage, for no gain a person sees over B. **B is what
A becomes with one connection**: the relay still reads the dirty set
the writer left; its transactions take turns with the commands' on one
connection instead of on the file's lock.

**Why not two database files.** Splitting sync's tables into a file of
their own would give each task its own writer. But sync's data is the
core's rows: a note's document, its `due_at` and its outbox entry are
one row set, and ADR-0016's guarantee is that the edit and the dirty
mark commit in one transaction. Across two files that is two commits
and a window between them; the durability half that already holds is
what the split would lose.

## What the old Dart client did

```yaml
carries:
  - one in-flight guard per pass kind; both passes share one tick
  - request bounds split by phase, the generous bound on the phase
    that carries an upload's bytes
  - a transfer that takes a budget and ends; the next tick continues
  - activity reported during the pass, latched once in the domain
does_not:
  - sync waiting for the editor (ADR-0030): a live session was a
    writer with no merge; the CRDT removed the reason (ADR-0040)
```

Dart's awaits yielded to the UI by construction; the core has the
merge the old client lacked, and lost the yield it had for free.

## The patterns, named

```yaml
transactional_outbox: the dirty set written in the edit's transaction
                      and a relay delivering it; here the relay ran
                      inside the writer's loop
actor_parked:         one owner of the state, several conversations
                      that yield at I/O; it serialises state, not waits
sans_io_machine:      the pass as steps, the request an output and the
                      response an input; no step contains a wait
accepted_plus_event:  a job answers "accepted" and reports its end as
                      an event; an ordered lane never waits behind it
```

## Settled with the maintainer, 2026-09-26

```yaml
1_one_writer:     one database writer everywhere; so B
2_accepted:       SyncPass answers "accepted" at once; a PassFinished
                  event carries the outcome. The shell never stores a
                  pass's outcome: "Sync now" resolves on the next
                  status read that says the pass ended, not on the
                  event alone. Events are wake-ups; the status read is
                  the truth. A killed app reads status on start, and
                  no in-flight flag is durable
3_activity:       reported per step during a pass; ADR-0032 r4 becomes
                  true in the core, and its trap goes
4_one_in_flight:  a second SyncPass while one is parked is coalesced;
                  Background, GoingAway and sign-out cancel a parked
                  pass and run their own flush
5_founding_rule:  an ADR-0038 revision, written before any Phase 1
                  code: the actor serialises storage transactions, not
                  network waits; no guarantee may be argued from "one
                  command at a time, a pull only inside a pass"; every
                  guarantee stands on one transaction
```

```yaml
order:            # core first
  phase_0_now:    HTTP timeouts per phase; a per-pass transfer budget
  then:           B143; T027 (the index, option A, T040 folded into it)
  phase_1:        the transfer pass parked first: blob rows only, no
                  open-note invariant, and the longest hold
  phase_2:        the record pass parked; the open-note refresh in the
                  page's step; events per step; cancellation
  then:           the shell items, and F117
  phase_3:        the worker's lane rule, as F099's first unit
never:
  - two database connections as the mechanism
  - a persistent command queue
  - shell-side batching of edits
  - OS background sync: ADR-0021 stands
```

## Outcome

```yaml
principles: none new; P001 read, not changed (when to sync stays core)
decisions:
  - ADR-0038 revision to write, before Phase 1: the actor serialises
    storage transactions, not network waits; every guarantee stands on
    one transaction; DeleteForever and MoveNote re-argued from it
  - ADR-0032: the trap "The activity is reported after the pass, not
    during it" deleted when events per step land; r4 becomes true
  - ADR-0040: a trap on "one pass in flight", which the cursor echo
    and r12's pulled_through_seq rest on
  - ADR-0042: the request timeouts per phase as a trap under it
tasks:            # filed 2026-09-26
  - B144 bound how long a sync pass can hold the core: request
    timeouts by phase and a transfer budget (first before F117)
  - D022 record that the actor serialises storage transactions, not
    network waits (the ADR-0038 revision, before Phase 1)
  - F150 park the transfer pass at the network, and serve commands
    meanwhile (SyncPass answered as accepted, PassFinished, the shell's
    clock waits for the status it wakes to read, a held-response test)
  - F151 park the record pass: the refresh in the page's step, events
    per step, a second pass coalesced, cancellation on Background,
    GoingAway and sign-out
  - existing: B143 and T027 (option A, T040 folded) ahead of F150;
    U016 re-read against a one-round-trip window; F099 takes the
    worker's lane rule as its first unit; F117 after the shell items
still_open:
  - how the borrow is kept off each await: dropping it at every await
    (runtime-checked, a panic if missed) or a state machine with
    re-entry points (compiler-checked, a rewrite of the pass)
  - the transfer budget's size: one picture, or a byte count
  - the typical hold times, measured on a phone
  - whether U016's rescue into the copy follows once its window is one
    round trip
```
