---
id: ADR-0030
kind: decision
title: A version arriving under a live editor is held, not applied
area: system
status: superseded
built: full
decided: 2026-08-12
revised: [2026-09-16]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A session is a continuous writer: everything it types goes into the
      same two rows an apply would overwrite. So applying underneath it
      is undone by the next keystroke, and reloading the editor over a
      live cursor is the interruption fork resolution forbids. That
      leaves one shape — the arriving version waits.
  - id: r2
    kind: logical
    claim: >-
      The gate cannot reach this. Assembly is deferred, so until the
      flush the edit exists only in the domain tables and in the editor's
      memory; the gate inspects queued rows, and the window before the
      flush is nobody's.
  - id: r3
    kind: logical
    claim: >-
      The hold must be durable and must hold the payload. The cursor
      advances as each page is applied, so a memory-only hold is a
      permanent loss the moment the process dies — and re-fetching by id
      returns the record's newest version, which by then is this device's
      own text.
  - id: r4
    kind: preference
    claim: >-
      Keep updates a note you are looking at, and being worse than Keep
      at reading in order to be simpler at writing is the wrong trade. So
      a session with nothing unassembled reloads rather than holding.
    owner: user
  - id: r5
    kind: logical
    claim: >-
      One row per record, superseded by the next version of the same
      note, because a note is a whole snapshot and the newest held
      version says everything the ones before it said.
alternatives:
  - name: Apply and reload, always
    rejected_because: >-
      One rule and almost no code, and it deletes a sentence out from
      under a cursor mid-word.
  - name: Apply always, and let the session's own flushes fork at the gate
    rejected_because: >-
      The session keeps writing, so the device never converges to the
      arrived version while the editor is open and the record only
      settles once the screen closes anyway — having diverged from its
      own push meanwhile.
  - name: Hold while the editor is open, regardless of unassembled edits
    rejected_because: >-
      A note open and idle would sit stale with no hint while every other
      device disagreed with it.
  - name: Hold a re-fetch marker rather than the payload
    rejected_because: >-
      It returns the record's newest version — this device's own text by
      then — and only when online.
  - name: Re-point the session at the copy
    rejected_because: >-
      The record id under a live cursor would change mid-edit, and every
      screen and controller holding that id would have to follow. The
      wait costs nothing.
  - name: Keep the local text as the note and make the arriving version the copy
    rejected_because: >-
      Every other device already shows the arriving version, so it would
      flip their note to this device's text and re-parent a fork nobody
      else was part of.
refines: [ADR-0027, ADR-0016, ADR-0024]
depends_on: [ADR-0028, ADR-0011]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0030
binds:
  - frontend/lib/notes/data/held_note_version_repository.dart
  - frontend/lib/notes/domain/held_note_version.dart
  - frontend/lib/notes/domain/editor_session.dart
  - frontend/doc/architecture/editor.md
detail:
  - doc/architecture.md
  - frontend/doc/architecture.md
---

# ADR-0030: A version arriving under a live editor is held, not applied

[ADR-0027](0027-fork-detection-and-resolution.md) resolves a fork between
two edits that have been *committed*. It named one case it did not settle:
what an editor open on the note does while the other side arrives. This is
that decision.

## The defect this closes

`EditorSession` holds an `EditorState` built by `open()`;
`NoteService.applyRemote` writes the `notes` and `documents` rows underneath
it. Which side survives is decided by whether the user happens to type
again:

- **They type.** The next transaction writes the in-memory document back
  over the version that just arrived. The arriving edit is gone from this
  device, and the local text later pushes as the record's newest version.
- **They stop.** The note's pending snapshot assembles from the domain
  tables, which now hold the arrived version, and the user's unsaved text is
  gone.

Both are silent, and neither is a choice anybody made.

**The gate cannot reach this**, which is the part worth writing down.
Assembly is deferred ([ADR-0016](0016-snapshot-cadence-and-retention.md)):
`markDirty` writes a dirty-set row, and the payload is read from the domain
tables at flush — five seconds of quiet, editor close, app background. Until
that flush, the edit exists only in those tables and in the editor's memory.
[ADR-0028](0028-outbox-gate.md)'s gate inspects *queued rows*, so its
guarantee begins at the flush; the window before it is nobody's, and it is
exactly where an open editor lives.

## What is decided

**1. A record with a live writer is not settled on this device.** A session
is a continuous writer: everything it types goes into the same two rows an
apply would overwrite. So applying underneath it is undone by the next
keystroke, and reloading the editor over a live cursor is the interruption
[ADR-0027](0027-fork-detection-and-resolution.md) §5 forbids. That leaves
one shape — the arriving version waits for the writer to stop — and it is
the reason "apply and let it settle" is not among the options.

**2. The rule has three branches**, by what the note owes, not by what the
screen is doing:

- **No session.** The note's pending snapshot is **flushed before the
  version is applied**. That turns an edit which existed only in the domain
  tables into a queued row, which is a thing the gate can see and resolve.
  This branch is not about editors at all — a note pinned two seconds before
  a pull is the same defect — and it is stated here because it is the same
  window.
- **A session with nothing unassembled.** Applied as usual, and the session
  reloads the note and its document. A note you are reading stays live, as
  it does in Keep. Nothing is lost: what the editor holds is what was
  already committed.
- **A session with an unassembled edit.** **Held**: not applied, kept until
  the session ends.

"Unassembled edit" means the note has a row in the dirty set
(`scheduled_snapshots`) — the fact the queue already keeps, not a second
notion of dirtiness beside it. Two notions would eventually disagree, and
the disagreement would be a lost edit.

**A note already holding a version holds the next one too**, whether or not
it is still open: decision 3 keeps one row per note, and a version applied
beside a hold would be written over by the older one when that hold is
released.

**3. The hold is durable, and it holds the payload.** The pull cursor
advances as each page is applied, so a hold that lives only in memory is a
permanent loss the moment the process dies — the version would never be
offered again.

It stores the payload rather than a "re-fetch this record" marker, which is
what [ADR-0027](0027-fork-detection-and-resolution.md) §5 suggested in
passing. `records:fetch` ([ADR-0018](0018-records-on-the-wire.md)) returns a
record's *newest* version, and by the time the session ends this device has
pushed its own text; the fetch would hand back the local branch, and the
held version would be unreachable exactly where it was needed. Storing it
also works offline, which is a normal state here and not an error.

**One row per record, superseded by the next version of the same note.**
[ADR-0024](0024-unapplicable-records-are-quarantined.md) §4 keeps the whole
chain because a merged kind's intermediate version can carry entries the
newest does not. A note is a whole snapshot
([ADR-0011](0011-one-snapshot-per-note.md)), so the newest held version says
everything the ones before it said.

**4. The hold clears when the session ends, and the divergence resolves
exactly once.** The held version becomes the note; the text that was on
screen becomes the conflict copy —
[ADR-0027](0027-fork-detection-and-resolution.md) §4's keep-both,
unchanged, reached from a second trigger. Nothing is
interrupted, because by then there is no cursor to interrupt.

**The note's queued rows leave with the copy.** Rows frozen during the
session hold the local branch, and pushing any of them would overwrite the
version just applied. The copy is materialized from the newest of them —
the text the user actually last had — and the branch leaves the outbox with
it. The intermediate rows are not kept: they were never delivered, so they
are nobody's history, and
[ADR-0027](0027-fork-detection-and-resolution.md) §4 already has the copy's
own history starting at the fork.

**5. An open editor is the one fork a device can see without causal
metadata.** The session opened on version X, version Y arrived, and the text
on screen descends from X: a fork by construction, with no `parentChangeId`
and no head tracking involved. This does not replace the gate — a fork
between two committed edits is still invisible without parents — but it is
why this rule can be stated, and tested, in its own terms.

**6. Keep-both is one resolution with two triggers.**
[ADR-0027](0027-fork-detection-and-resolution.md) §3 puts resolution in the
domain that owns the kind; this makes that concrete. The notes domain owns
keep-both; the outbox gate calls it for a forked queued row, and a closing
session calls it for a held version. Two implementations would be two
answers to "which side is the note".

## What the user sees

- **Reading a note another device edits:** it updates in place, like Keep,
  with no notice. Nothing of theirs was at stake.
- **Typing while another device edits:** nothing at all until they close the
  note; then a notice that a copy was kept. Never a modal, never text
  vanishing under the cursor.
- **While the editor is open**, the note is this device's own text — which
  is what the editor and the notes list were already showing. It is stale
  against the account, and honest about being what the user is typing.

## Considered and rejected

**Apply and reload, always.** One rule and almost no code, and it deletes a
sentence out from under a cursor mid-word.
[ADR-0027](0027-fork-detection-and-resolution.md) §5 already forbids it.

**Apply always; let the session's own flushes fork at the gate.** The
cheapest complete-looking option: flush before applying, apply, and let each
subsequent commit be caught by the gate. Rejected because the session keeps
writing: the device never converges to the arrived version while the editor
is open, and the record only settles once the screen closes anyway — having
diverged from its own push in the meantime. Its one good idea is kept as
branch 1 of decision 2, where there is no writer to fight.

**Hold while the editor is open, regardless of unassembled edits.** One rule
instead of two branches, and no reload path to build. Rejected on product
grounds: a note open and idle would sit there stale with no hint, and every
other device would disagree with it. Keep updates a note you are looking at,
and being worse than Keep at reading in order to be simpler at writing is
the wrong trade.

**Hold a re-fetch marker rather than the payload.** See decision 3: it
returns the wrong version, and only when online.

**Re-point the session at the copy**, so the divergence could resolve
immediately instead of waiting for the close. Rejected: the record id under
a live cursor would change mid-edit, and every screen and controller holding
that id would have to follow. The wait costs nothing — the note is on one
device, unsent, and the account is not waiting for it.

**Keep the local text as the note and make the arriving version the copy.**
It would spare the change of address in decision 4.
[ADR-0027](0027-fork-detection-and-resolution.md) §4 rejected it already and
the reason holds here: every other device already shows the arriving
version, so this flips their note to this device's text and re-parents a
fork nobody else was part of.

## Cost accepted

- **A note with an unsaved edit under an open editor is knowingly stale on
  that device.** Bounded by the session: nobody else is affected, and the
  moment the screen closes the account's version lands.
- **A second inbound hold, beside
  [ADR-0024](0024-unapplicable-records-are-quarantined.md)'s quarantine.**
  That one holds what *cannot* be applied; this one holds what must not be
  applied **yet**. They agree on freezing the record's outbox — a snapshot
  assembled without a version this device has would overwrite it on the way
  out, whichever reason it was withheld for — and differ on everything else:
  what releases them, and whether the hold keeps a chain or a single row.
  Whether they share a table is an implementation question. Sharing their
  release rules is a bug.
- **One more place note plaintext sits at rest.** No new exposure —
  `record_snapshots` already holds assembled payloads — and encrypting the
  local database covers both or neither.
- **Conflict copies acquire two triggers**, so keep-both has to exist as a
  method of the notes domain before either trigger can be built.

## Build order

Recorded because it changed the plan. The milestone builds
[ADR-0027](0027-fork-detection-and-resolution.md) and
[ADR-0028](0028-outbox-gate.md) — parents, head tracking, the gate, and
keep-both — *before* this rule's mechanics. The other order offers only two
outcomes: write keep-both twice, or ship an interim where a closing session
applies the held version locally while pushing the local one, which is a
device disagreeing with its own push — precisely the defect ADR-0027 exists
to remove.

## To change

Client-only: no wire field, no server behaviour, no cursor semantics.
Reverting to apply-always means accepting that an edit still in the domain
tables is destroyed by an arriving version — invisible to the gate, because
it was never assembled — and that which side survives is settled by whether
the user happens to press another key.

## Relations

Refines [ADR-0027](0027-fork-detection-and-resolution.md) by settling what
its §5 left open, and [ADR-0016](0016-snapshot-cadence-and-retention.md) by
naming the window deferred assembly opens.

It also refines [ADR-0024](0024-unapplicable-records-are-quarantined.md),
which it mirrors for a different reason — see the cost above: that hold
keeps what *cannot* be applied, this one what must not be applied **yet**.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md). A
  version arriving under a live editor is imported and shown, because it
  merges. The hold was the right answer without a merge, and the defect it
  closed cannot occur once the document is a CRDT: there is no assembly
  window in which two writers overwrite one row.

- **2026-08-13** — This hold has a reason of its own, and it is the one
  that is not a fault (task `F046`).

  [ADR-0028](0028-outbox-gate.md)'s `frozen-by-inbound-hold` covered two
  opposite facts: a version that **could not** be read
  ([ADR-0024](0024-unapplicable-records-are-quarantined.md)) and one this
  decision's rule deliberately holds back, having read it perfectly well.
  It is now `frozen-by-quarantine` and **`frozen-by-owning-domain`**, and
  the second is this one's.

  Nothing here changes: not the hold, not where it lives — the notes slice
  owns the table, the write and the release — and not the question sync
  asks, which is still a yes/no through
  [ADR-0023](0023-records-route-to-their-domain.md)'s routing seam, asked
  at gate time because the gate is about to send bytes. What changes is the
  word the gate writes down, and what the shell does with it.

  That word is load-bearing for "What the user sees" above. Under the
  shared reason, a version arriving beneath an open editor made the app bar
  amber and would have listed the note among things needing attention —
  which is a fault reported about a user who is typing. The row now reads
  as `waiting`: it is an undelivered edit, counted as one, and the editor
  is the one surface that mentions it, saying the edit goes out when the
  note is closed. No marker on the card, no read-only editor, nothing on
  the records screen.

- **2026-08-12** — Built (task `U001`), and the hold turned out to freeze
  the outbox after all.

  The cost above said this hold "deliberately lets the outbox run", on the
  reasoning that the session's own commit is what becomes the copy. That is
  true of the commit and false of everything before it. A session goes on
  flushing every five seconds of quiet, and each of those rows is assembled
  from tables that provably exclude the held version — so releasing one
  overwrites, on the server, the very version this device chose to wait on.
  Nothing about which side is "the note" saves it: the row wins by arriving
  later.

  So a note with a version held is **frozen in both directions**, which is
  [ADR-0024](0024-unapplicable-records-are-quarantined.md) §2's rule and, at
  the time, [ADR-0028](0028-outbox-gate.md)'s single inbound-hold reason,
  reached one task earlier than the seam that would name it — since split,
  and this hold's half is `frozen-by-owning-domain` (see the 2026-08-13
  revision below). The rows are not discarded meanwhile: when the session
  ends they leave with the conflict copy, exactly as decision 4 says.

  The cost above is corrected rather than merely annotated, because a reader
  deciding what an inbound hold implies must not find the wrong answer
  first. Both ADRs carried the same sentence; both are fixed.

- **2026-08-12** — Decision 4's mechanism was wrong, and building the gate
  found it (task `B010`).

  It said the note's queued rows *change address* to the copy: same
  payloads, new record id, no content rewritten. That does not work. Those
  payloads carry the note's own title and no `forkedFrom`, so the copy's
  newest synced version would arrive at every sibling as an unmarked note
  while this device's tables held a marked one — the two would disagree
  about what the copy is. Rewriting them to fix that is the content rewrite
  the paragraph was claiming to avoid.

  What the fork gate does instead, and what this decision now says: the copy
  is materialized from the branch's newest payload and queued fresh, and the
  branch leaves the outbox. Nothing the user wrote is lost — the newest
  payload is the newest text — and the intermediate versions were never
  delivered, so no history goes with them.
