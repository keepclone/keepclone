---
id: ADR-0013
kind: decision
title: Deletion converges through trashed state; purge is a separate act
area: system
status: accepted
built: full
decided: 2026-08-01
revised: [2026-08-13, 2026-08-19, 2026-09-14, 2026-09-24, 2026-09-25, 2026-09-26, 2026-10-07, 2026-10-09, 2026-10-13, 2026-10-18]
rationale:
  - id: r1
    kind: logical
    claim: >-
      Convergence must not depend on the purge. A purge leaves nothing to
      pull, so a sibling that already synced the note would never learn
      it was gone; trashing syncs as an ordinary snapshot, so every
      device concludes the same thing on its own and the purge is pure
      garbage collection.
  - id: r2
    kind: logical
    claim: >-
      The retention clock runs from `trashed_at` rather than
      `updated_at`, because every device must reach the same due date out
      of the same snapshot without comparing clocks. Any later write to a
      trashed note would otherwise grant it another window.
  - id: r3
    kind: logical
    claim: >-
      A blanked final row expresses the deletion with one less table and
      no union in pull, and the leak is identical either way: a
      client-generated v4 UUID existed and is now gone.
  - id: r4
    kind: preference
    claim: >-
      Neither silently discarding a returning device's edits nor silently
      undoing a delete is acceptable, so an edit for a purged note is
      re-created as a note of its own and the user is told.
    owner: user
  - id: r5
    kind: preference
    claim: >-
      A note this device holds in its trash gets no copy when its
      tombstone arrives, whatever edit it owes: the person here put it
      there or saw it there, and the account agrees it is gone.
    owner: user
alternatives:
  - name: A separate deletion table
    rejected_because: >-
      A note is its rows, so a blanked final row says the same thing with
      one less table and no union in pull, and it flows through the
      existing cursor for free.
  - name: A tombstone that is never collected
    rejected_because: >-
      It would prevent resurrection outright, at the cost of a permanent
      trail of every deletion the account ever made.
  - name: updated_at as the retention clock
    rejected_because: >-
      It answers a different question. Any later write to a trashed note
      grants it another window, and a snapshot whose last edit predates
      its trashing comes due before anyone could see it.
  - name: No copy only where the owed change is the trashing alone
    rejected_because: >-
      It needs a document query for what changed apart from `trashed_at`,
      and brings back as a live copy a note the person trashed here after
      editing it.
  - name: Keystrokes that reach the core after the tombstone continue in the copy
    rejected_because: >-
      It needs the purged id resolved to the copy by every command and an
      editor moved onto another note, for what one round trip holds; and
      for a note that owed nothing when the tombstone came it makes a
      copy out of a keystroke, which undoes a delete forever.
  - name: A trash window the account chooses
    rejected_because: >-
      Devices disagree about it while it propagates, and the one behind
      deletes for good what the account still keeps; a device offline
      when another lengthens it cannot learn of it before it purges.
  - name: The setting kept, an owed delete re-checked against the window a pull brings
    rejected_because: >-
      It still loses a lengthening made while the deleting device is
      offline, and leaves a gate in the delete path for good.
  - name: Emptying only at the end of a completed pass
    rejected_because: >-
      A device without the network, or told to upgrade, never empties;
      the pull it waited for is replaced by the refused delete.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0013
binds:
  - mobile/lib/notes/list/notes_list_screen.dart
  - mobile/lib/notes/list/trash_actions.dart
  - mobile/lib/notes/editor/widgets/confirm_delete_forever.dart
  - mobile/lib/notes/list/widgets/confirm_empty_trash.dart
  - core/crates/keepclone-core/src/application/**
  - core/crates/keepclone-sync/src/apply.rs
  - core/crates/keepclone-sync/src/fork.rs
  - core/crates/keepclone-sync/src/pass.rs
  - core/crates/keepclone-sync/src/push.rs
  - core/crates/keepclone-sync/src/rejoin.rs
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - doc/architecture/deletion.md
detail:
  - doc/architecture.md
---

# ADR-0013: Deletion converges through trashed state; purge is a separate act

Deleting a note has two stages that are easy to confuse:

1. **Trashing** is an ordinary snapshot. `trashed_at` — *when* the note was
   trashed, not merely that it was — lives inside the encrypted payload; the
   server learns nothing special. Every device picks it up through normal
   sync, and restoring during the trash window clears the stamp and keeps
   the note's full history.
2. **Purging** happens when a client observes the trash period has elapsed.
   `DELETE /sync/records/{recordId}` drops every row for that note and writes a
   tombstone — one row, `deleted = true`, no content — in one transaction.
   The tombstone itself is dropped once every active device's cursor is past
   its `seq`, and an account with no device left satisfies that over an empty
   set: nobody is waiting, so its tombstones go too.

The trash period is client-side — the server never learns when a note
is due to be purged — and it is **Keep's seven days, fixed**: no
device can be told another figure, so no two devices can disagree
about when a note comes due. Each device empties its own trash when a
note's days are up, on its own clock and whether or not it can reach
the server, and owes the server the `DELETE`. It lives with the notes
domain rather than with sync, because *when a note has outlived its
trash* is a notes rule, and the emptying runs on the core's clock
rather than inside a pass.

It runs **from `trashed_at`**, which is why the payload carries a stamp
rather than a flag. The clock has to be a property of the note that every
device reads out of the same snapshot: each one runs its own timer, and they
must reach the same conclusion without comparing clocks or asking the server.
`updated_at` cannot serve, because it answers a different question — *last
edited* — and the two only coincide by accident. Any later write to a
trashed note moves it: a label unlinked, or the rewrite this ADR's sibling
[ADR-0018](0018-records-on-the-wire.md) requires when a label is deleted for
good, would silently grant every trashed note carrying it another seven days.
In the other direction, a snapshot whose last edit predates its trashing
would come due before anyone had a chance to see it in a trash view.

## Why convergence must not depend on the purge

A purge leaves nothing to pull. If deletion were *only* a server-side row
removal, a sibling device that had already synced the note would never learn
it was gone, and would keep it forever. Because the trashed state syncs as
an ordinary snapshot, every device reaches the same conclusion on its own
and the purge is pure garbage collection: correctness does not depend on it
running at all. Worst case, rows linger.

## Why a tombstone row rather than a deletion table

A separate table was considered and rejected. Under
[ADR-0011](0011-one-snapshot-per-note.md) a note *is* its rows, so a
blanked final row expresses the same fact with one less table and no union
in `pull` — it flows through the existing cursor for free. The leak is
identical either way: a note with this UUID existed and is now gone. That is
strictly less than its own rows leaked while it lived, and a
client-generated v4 UUID carries no information.

`deleted` is a boolean, not a timestamp, per
[ADR-0012](0012-blind-append-only-log.md). The GC condition is
sequence-based, so no clock is needed.

## Why history goes at purge time, not later

Keeping history past the purge would only help a device returning *after*
the trash window but *before* all-device GC — which is precisely the device
being signed out for inactivity and bootstrapping fresh
([ADR-0003](0003-opaque-per-device-tokens.md)). The trash window is already
the review window, and it preserves everything.

After a purge, a returning device with local edits **restores them as new
notes**, under new UUIDs, and says so. Their content is intact; only the
server-side version history is gone, which is what the user asked to delete.

## Resurrection, and why "keep my edits" must be filtered

A device offline past the trash window with an unpushed edit will otherwise
re-push and bring the note back. Merely holding the note is not enough — a
device that pulled the trashed state purges on its own timer. The fix is at
the client: on reconnect, push edits for notes the fresh pull still knows
about, and re-create the rest under new UUIDs rather than resurrecting them.
Silently discarding them is not acceptable; neither is silently undoing a
delete.

**The fresh pull is the only evidence there is.** A purged note leaves
nothing behind once its tombstone is collected, so no local bookkeeping can
answer "is this note gone" — only a complete re-read of the log can, and only
one that actually reached the end. What that leaves is a rule per record,
which the client can state as a set difference: the records it knows the
account had, minus the records the re-read delivered. A record it has never
seen on the server is a note made here and not yet pushed, and is not in that
subtraction at all; a record the re-read delivered is live; what remains is
deleted, and goes — carrying any edit this device never delivered into a note
of its own.

A tombstone that lived forever would prevent resurrection outright, at the
cost of a permanent trail. That trade was rejected.

## Revisions

- **2026-08-01** — Record-scoped rather than note-scoped
  ([ADR-0018](0018-records-on-the-wire.md)): the purge endpoint is
  `DELETE /sync/records/{recordId}` and a tombstone marks any record gone,
  not only a note.

  Worth knowing that **labels do not use this mechanism**, even though they
  are records. Trashing and deleting a label are edits *inside* the labels
  record, because that record is a merged set: removing an entry outright
  would let any device holding an older copy resurrect it on the next union.
  Tombstoning applies to a record as a whole, which for labels would mean
  discarding every label at once.

- **2026-08-03** — Tombstone collection got slower on purpose. A tombstone
  is dropped once every active device's cursor is past its `seq`, and
  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) settled that
  a device advances its cursor only while its app is open — there is no
  background sync to do it unattended. So collection now runs at the pace
  people open the app on their least-used device.

  This costs nothing that matters, for the reason already given above:
  correctness never depended on the purge running. Worst case rows linger,
  and the inactivity sign-out in
  [ADR-0003](0003-opaque-per-device-tokens.md) still bounds the device that
  never comes back. It is recorded because "the tombstone is collected once
  every device has seen it" reads like a promise about days when it is now a
  promise about usage.

- **2026-08-07** — Where the cursors live changed, and with it how collection
  finds its work. They are sync's own table now
  ([ADR-0025](0025-backend-slices-own-their-tables.md)), so the pass no longer
  enumerates accounts to find candidates: it reads them out of the log, where
  an account with no tombstone simply does not appear. Before taking the
  minimum it reconciles the cursor set against the devices auth holds — adding
  one for a device that enrolled and never pulled, dropping one whose device
  is gone. The promise is unchanged; what changed is that keeping it no longer
  requires anything to be announced.

- **2026-08-11** — The trash state became a stamp, and the retention clock
  moved onto it.

  `trashed` was a boolean, and retention was measured from `updated_at`
  because that was the only time a trashed note carried. The reasoning above
  now says why that was wrong; what this entry records is that the payload
  field is **`trashed_at`**, a nullable timestamp, and that the boolean is
  gone rather than kept beside it — two fields for one state would let them
  disagree, and "trashed, with no stamp" is exactly the state with no honest
  retention answer.

  **A payload without `trashed_at` is a live note.** That is the whole
  reading, and it is the only coherent one: absence is how a live note is
  expressed on the wire, so there is nothing else to infer. It can be said
  plainly because nothing has shipped —
  [ADR-0026](0026-payload-format-versioning.md) records that there is no
  legacy generation to grandfather — and it fails towards showing a note
  rather than hiding or purging one. Recognising a payload too old to carry
  a field is the envelope's job once that envelope exists, not this field's.

  The stamp is written once, on the way in: trashing a note already in the
  trash leaves it alone and pushes nothing, since re-stamping would postpone
  a purge that is already due. Restoring clears it.

- **2026-08-12** — The resurrection half was built (task `F012`), and it
  **restores without asking** rather than offering to.

  The reasoning above said "offered". Asking would put a modal in front of
  someone who has just signed back in, and leave the edits in limbo until
  they answered — while the thing being offered is one this decision already
  requires either way, since the alternative is undoing a delete. It is also
  out of step with its sibling: keep-both under
  [ADR-0027](0027-fork-detection-and-resolution.md) §5 is automatic and
  announced, for the same reason, and this reuses that copy path and that
  notice. So the restore happens, and the user is told plainly afterwards —
  once for the pass, with a count, and never as a modal.

  Three things the building settled that the reasoning did not say:

  **An edit that is itself a trashing is dropped, not restored.** The
  account deleted the note and the edit agrees with it; a copy would be a
  note in the trash nobody asked to see again.

  **The filtering is the smaller half of a deletion the device missed.** The
  reasoning above is written about the returning device's *edits*, which is
  where the harm of getting it wrong is worst — but the same absence says
  something about every note it holds. A note the re-read did not mention
  that this device had only read is equally deleted, and keeping it leaves a
  note on screen that exists nowhere else and that nothing will ever correct,
  since the tombstone was collected while the device was away. So the pass is
  a set difference — the records this device knows the account had, minus the
  records the re-read delivered — and an undelivered edit is what one of those
  records may additionally be carrying. **Notes only.** For any other kind an
  absence is not a deletion to act on
  ([ADR-0027](0027-fork-detection-and-resolution.md) §3).

  **What the pass will not act on.** It runs only after a re-read that
  reached the end, and while one is owed nothing is pushed at all: an edit
  released on a half-read log could resurrect a note this device cannot yet
  see is gone. `F012`'s log records the mechanism —
  [ADR-0003](0003-opaque-per-device-tokens.md)'s revision of the same date
  covers the re-read itself.

- **2026-08-13** — The window became a setting (task `F025`), which the
  reasoning above always said it was shaped to be. It defaults to seven days
  and is offered as 7, 14 or 30; the value rides the settings record, so it
  is the account's.

  **Two devices can disagree about it while it propagates**, and that is new.
  The convergence argument above assumes every device runs the same window
  against the same `trashed_at`, and for the minutes between one device
  changing the window and another pulling the settings record, they do not:
  the device that has not pulled purges on the old window. Nothing is lost by
  it — a purge is garbage collection, deletion has already converged through
  the trashed snapshot, and the disagreement ends at the next pull. The
  direction that could cost something is shortening, and that one asks first:
  the screen names how many trashed notes the shorter window has already
  expired, and cancelling writes nothing.

  What the window may be set to is a closed set for the same reason. There is
  no way to type a window so short that choosing it empties the trash before
  the confirmation could be read.

- **2026-08-13** — A purge got a second trigger (task `F011`). The trash
  screen's "delete forever" purges now rather than at the end of the window.
  It is the same act — `DELETE /sync/records/{id}`, the same tombstone, and
  every device drops the note on its next pull — so what the user asked for is
  as shared as a purge has always been.

  What is device-local is only the request, in the gap between the tap and the
  next flush. It is not pushed: the alternative is a snapshot of a note whose
  content says to destroy it, and it buys nothing, since a device too offline
  to issue the `DELETE` is too offline to push anything.

  New, and the reason this is written down: a note can now leave a sibling's
  trash before its timer runs out. The gap between purged and still-listed
  used to be bounded by the window; it is now bounded by when that sibling
  next pulls.

- **2026-08-19** — An account with **no device at all** collects its
  tombstones (task `U003`). The rejected alternative above — a tombstone that
  is never collected — was still in force in exactly one place, and this
  closes it.

  The pass took the minimum of the account's cursors and gave up when there
  were none. That answered two different states with one rule. One is sync's
  own derived state being wrong; the other is an account whose last device
  was signed out after 90 days of silence, where the cursors were dropped
  behind it and nothing is left to advance a minimum. In the second, the
  sign-out inverted its own purpose: it exists so a phone in a drawer cannot
  pin tombstones forever, and signing that phone out made them permanent
  instead.

  **An empty cursor set now reads as delivered everywhere.** The minimum over
  an empty set is +infinity — there is no device whose position could be
  lower — so every tombstone is below it. That is not a weakening of the
  promise this record makes; it is the promise, evaluated where the set of
  devices is empty.

  The numbered list above now says so in a clause. It did not need one to be
  *true* — "once every active device's cursor is past its `seq`" holds
  vacuously over an empty set, which is the whole argument — and that is why
  the clause is worth adding: the sentence was correct, was read by whoever
  wrote the collector, and the empty set was still answered the other way.
  A rule stated only in its general form is one whose degenerate case gets
  decided by whoever implements it.

  **What makes it safe is the client contract, already recorded.** No device
  can arrive at a deviceless account except by enrolling, and the 2026-08-12
  entries here and on [ADR-0003](0003-opaque-per-device-tokens.md) settled
  what enrolment does with a tombstone that went while it was away: a
  database bound to nobody has nothing to reconcile, one bound to another
  account is wiped, and one bound to *this* account rejoins — forgetting its
  cursor, re-reading the log from the start, and finding deletions by absence
  rather than by tombstone. The tombstone was never the evidence for that
  device. Only tombstones go; the account's live snapshots stay, which is
  what `doc/recovery.md` promises someone coming back with the recovery kit.

  **It is confirmed with `auth/`, not inferred from the absence.** The
  deviceless state is read off the slice that owns devices —
  `DeviceDirectory.hasDevices(accountId)`, a third question on the port
  ([ADR-0025](0025-backend-slices-own-their-tables.md)) — and not off sync's
  own cursor table being empty. Where the two disagree, nothing is collected.
  That keeps the fail-safe the early return was written for, now attached to
  the disagreement rather than to the absence: a bug in the orphan sweep, or
  the documented stall in the seeding step, must still collect *less* rather
  than more. What is genuinely given up is the case where `auth_devices` is
  itself wrong rather than merely unreachable — both questions read that one
  table, and there is no cheaper second source.

  It also makes a claim elsewhere true that was not. The 90-day inactivity
  threshold is described in [ADR-0003](0003-opaque-per-device-tokens.md) as
  the ceiling on how long a tombstone can survive; before this it was not one
  for an account that ran out of devices.

- **2026-09-14** — Enrolment **wipes a database bound to nobody**, as it
  wipes one bound to another account (task `B033`). The 2026-08-19 entry
  above says "a database bound to nobody has nothing to reconcile", and that
  sentence stops being true on purpose; it is left as written, because it
  described the client when it was written.

  It rested on unbound meaning empty. Signing out showed it did not: the
  clear emptied the database and removed the binding while a flush could
  still be applying a pulled page, so rows of the old account landed in an
  unbound database, and enrolling into another account read that as a first
  enrolment and kept them. Signing out now stops every writer before it
  clears, which closes that path — and the wipe is the defence for whatever
  else leaves rows with no binding, since nothing can say whose they are. A
  first enrolment has nothing to wipe, so it costs nothing.

  **It holds only because nothing signed in is left unbound.** A restart
  that restores a session over an unbound database binds it to that
  session's account — the state a process killed after a sign-out's clear
  and before its session drop comes back in — and a sign-out that fails
  after the clear binds it again. Without that, such a device would fill
  from the pull unbound, and a revocation followed by enrolling into the same
  account would wipe the undelivered work
  [ADR-0003](0003-opaque-per-device-tokens.md) keeps through a revocation.

  What the 2026-08-19 entry says of the other two cases stands: a database
  bound to another account is wiped, one bound to *this* account rejoins,
  forgets its cursor and re-reads the log, and the tombstone is still never
  the evidence for that device
  (`doc/architecture/sync-loop.md`, "A device that rejoins starts the
  log over").

- **2026-09-24** — **A tombstone that arrives is evidence too**, and the
  owed edit is kept on it (task `B088`). The reasoning above is written
  about the device that finds a purge by absence; a device still in step
  learns of the same purge from its tombstone, and forgetting the record
  there takes whatever it had not delivered — a sealed row, an edit not
  yet sealed, the text of a note held open. r4 is the same promise either
  way: the edit comes back as a note of its own, ranked first, under a
  new id, and the user is told, with a cause of its own so the telling is
  true of what happened.

  **The copy is the note's state and none of its history.** "Only the
  server-side version history is gone, which is what the user asked to
  delete" is taken as written: a copy carrying the purged history would
  return it to the account under another id. So the copy starts where
  this device's document stood, as a checkpoint of its own, and every
  picture it shows is sealed again at an address of its own, because the
  purge deletes each address the note named.

  **A note in this device's trash gets no copy** (r5, a preference as r4
  is).
  The 2026-08-12 entry drops an edit that is itself a trashing; this
  widens it to every note this device holds in its trash. The trash is
  read-only, so what such a note owes is the trashing or an edit made
  before it, and the person here either put it there or saw it there;
  the account agrees it is gone. The alternative — no copy only where the
  owed change is the trashing alone — would bring back as a live copy a
  note the person trashed here after editing it. What this gives up is an
  edit typed here, then a trashing pulled from elsewhere, then a delete
  forever there, all before this device's next push: dropped.
- **2026-09-25** — **An edit pushed after the purge is refused, and comes
  back the same way** (task `B116`). The 2026-09-24 entry reaches an
  edit the device still owes when the tombstone arrives; an edit it
  pushed after the purge and before pulling it was stored under the
  purged id, acknowledged, owed by nobody, and lost when the tombstone
  came. The server refuses a push for a record holding a tombstone,
  reading the tombstone and nothing of the push, so the edit stays owed
  and the tombstone keeps it as a note of its own. A
  tombstone already collected refuses nothing: resurrection, above, is
  unchanged.

- **2026-09-26** — **What the copy keeps is what the core took**
  (task `U016`). The 2026-09-24 entry keeps the text of a note held
  open; the copy is read from the stored document in the step that
  applies the tombstone, and that document holds every edit the core
  answered before the step, each written before its answer. The step
  closes the note's session, so a keystroke that reaches the core after
  it finds no open note and is refused: it is in neither the purged
  note nor the copy, and the editor closes saying so ("What you typed
  last could not be kept."). r4 holds by its telling: nothing is
  discarded silently, and what comes back is what the core took.

  **The loss is what one round trip holds.** It is what the shell sent
  between the step and the refusal that closes the editor — at typing
  speed a character or none — and only where the trash and the delete
  forever were made elsewhere and reach this device in one pass while
  someone types here: a note trashed here first is read-only (r5).
  Google Keep makes no copy of a deleted note at all.

  **No rescue.** Carrying later keystrokes into the copy needs a second
  way into it: the purged id resolved to the copy by every command, an
  editor moved onto another note, its undo cut at the purge. For a note
  that owed nothing when its tombstone came it would make a copy out of
  one keystroke, which undoes a delete forever. Refusing at once and
  opening the copy in the editor's place loses the same characters,
  sooner, and skips the review where keeping both or one is decided.

- **2026-10-07** — **A purge is refused over a change its device has not
  applied** (`B182`). A device deletes a note from itself at once — a
  Delete forever, or the trash's sweep — and sends the `DELETE` with a
  later pass; a restore another device pushes in between would be among
  the rows it drops, with no copy anywhere. The `DELETE` now names the
  newest row its device applied and the server refuses it while the
  record holds a newer one; the device fetches the note back as the
  account has it, and says so (the entry below). A
  retried `DELETE` answered as already deleted ends the note, and so
  does a fetch that finds the account deleted it.

- **2026-10-09** — **The window is a fixed seven days, and a device
  empties its own trash on its own clock** (`B183`). The 2026-08-13
  entry made the window a setting and accepted that two devices
  disagree about it for the minutes it propagates, because a purge was
  garbage collection. The trash's sweep (`F126`) made the purge take
  what the account still kept: a device that had not pulled a
  lengthened window, held it in the quarantine, or was offline when
  another device lengthened it, deleted for good notes every other
  device still kept, with no copy, and no order of pulls closes the
  offline case. A window no device can change leaves nothing to
  disagree about, and it is Keep's, which has no such setting; this one
  was never chosen as a feature, only followed from this record's first
  wording. The setting, its shortening prompt and the disagreement the
  2026-08-13 entry accepted are gone.

  **Emptying is a promise about the device, not a step of sync.** A
  note whose seven days are up leaves the device then, whether or not
  it can reach the server and whether or not a pass may run — an
  account told to upgrade runs none; its `DELETE` goes with the next
  pass that reaches the server. The sweep waited for a completed pull
  so that a restore made elsewhere was seen first; the refused delete
  (2026-10-07, `B182`) carries that now: an emptying that raced a
  restore is refused, and the note comes back. The core names the
  instant the next note is due on the schedule it hands the shell, so
  the trash empties while the app is open, and a device whose app stays
  closed empties when it is next opened
  ([ADR-0021](0021-foreground-sync-and-best-effort-delivery.md)).

- **2026-10-09** — **A note a refused purge brings back is shown on the
  device that asked for the purge** (`RFC001`, `B209`). The person who
  tapped Delete forever, or whose trash emptied a note on its own,
  expected its content gone; a note fetched back with no word breaks
  that expectation, so r4's "never silently undoing a delete" covers a
  delete the person asked for, whether the account took it or not. The
  case against a notice — that one after the emptying names a note the
  person did not touch — was weighed and outweighed. One rule covers
  the tap and the emptying: the core names every note a refused
  `DELETE` brought back, in the step that fetched it, and the device
  shows a short message, with a way to open the note when one came
  back, for this session only; nothing is stored and no other device is
  told. A `DELETE` that
  failed for a while (no network, a server error) is sent again and
  brings nothing back, so it says nothing.
- **2026-10-13** — **A note pushed without an answer is one the account
  may have** (`B162`). "A record it has never seen on the server is a
  note made here and not yet pushed", above, is left as written. The
  records this device knows the account had are those it imported, or
  whose push the server answered as stored. Also included are those
  with a push that got no answer: no status, a gateway's 502 or 504, or
  a process that ended first. A note made here is outside the
  subtraction only if no push of it reached the server, or every push
  that did was answered as not stored. A note inside it that the
  re-read does not deliver ends as a purged note with an owed edit
  does. It becomes a copy under a new id and the user is told (r4),
  unless it is in this device's trash (r5). The cost: a note whose push
  never arrived comes back as a copy whose notice says it was deleted
  elsewhere.
- **2026-10-18** — **After a restore, an absence is not a deletion**
  ([ADR-0045](0045-a-restored-log-is-found-by-its-identity.md), `B163`).
  A server restored from an older backup has lost the notes written
  since, so a note the log no longer names was lost, not deleted. A
  device that learns of the restore reads the log again and puts back
  every note it holds; a rejoin's re-read under way then ends without
  its verdict, and its notes are put back rather than forgotten. A
  delete never runs on a position from the lost log: the record's delete
  names 0 afterwards, so a log that still holds the record refuses it and
  the record is fetched back once. What a restore undoes is a delete
  forever made after the backup: that note comes back, as the backup had
  it, and has to be deleted again.
