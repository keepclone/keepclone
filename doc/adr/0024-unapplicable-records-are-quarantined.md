---
id: ADR-0024
kind: decision
title: A record that cannot be applied is quarantined, not skipped
area: system
status: accepted
built: full
decided: 2026-08-05
revised: [2026-09-17, 2026-10-09]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The cursor is forward-only, so a skipped record is not lost for
      now, it is lost permanently. That is wrong for a device only
      temporarily unable to read — a locked keyring, an epoch key not yet
      fetched, a build that predates the record type.
  - id: r2
    kind: logical
    claim: >-
      Failing the flush is no better. The cursor is persisted after the
      page is applied, so the page replays and throws forever, and
      because pull runs before push the outbox never drains either. One
      bad record wedges sync in both directions while the UI goes on
      accepting edits.
  - id: r3
    kind: logical
    claim: >-
      A quarantined record must be frozen outbound too. This device's
      state of it provably excludes the held row, and a checkpoint sealed
      from that state would name a position past the row; the server
      deletes the deltas at or below that position, so the held row would
      be gone from the account while the checkpoint lacks it.
  - id: r4
    kind: logical
    claim: >-
      Order is per record, not global. Nothing in apply reads across
      records, so a hold on one record does not require holding anything
      else and replay never needs a global reset.
  - id: r5
    kind: logical
    claim: >-
      Not every failure is a poison record. A full disk or a corrupt
      database is a broken device, where retrying is right and
      quarantining would turn a transient local fault into permanent
      per-record damage, so the owning domain declares the difference and
      the catch never widens.
  - id: r6
    kind: logical
    claim: >-
      A row whose history no row the server holds will carry may never
      apply, so freezing its record would hold the person's edits and the
      record's later rows for good. The only freeze it needs is the
      checkpoint's: a checkpoint sealed without it would let the server
      delete it, and a delta lets the server delete nothing.
alternatives:
  - name: Skipping an unreadable record and advancing the cursor
    rejected_because: >-
      Forward-only means the record is lost permanently, including for
      the upgrade that would have understood it.
  - name: Letting the failure abort the flush
    rejected_because: >-
      The page replays forever and the outbox never drains behind it —
      one bad record wedges sync in both directions.
  - name: A reset-all-local-state recovery
    rejected_because: >-
      Per-record atomicity makes it unnecessary rather than merely
      unpleasant: a throw mid-apply leaves nothing behind to reset.
  - name: Freezing a record whose row misses its history in both directions
    rejected_because: >-
      The person's edits to the note would stay on one device for as long
      as the gap lasts, which may be for ever, to protect a row no delta
      can delete (RFC003, option A).
  - name: Leaving a row whose history never comes waiting, unreported
    rejected_because: >-
      The note lacks the change, every Delete forever is refused by the
      server and the note comes back, and the sync screen says everything
      is synced (RFC003, option C).
refines: [ADR-0021, ADR-0018]
depends_on: [ADR-0023]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0024
binds:
  - core/doc/architecture/sync.md
  - core/crates/keepclone-sync/src/apply.rs
  - core/crates/keepclone-sync/src/seal.rs
  - core/crates/keepclone-sync/src/store.rs
  - core/crates/keepclone-core/src/application/rows.rs
  - core/crates/keepclone-core/src/account/notes.rs
detail:
  - core/doc/architecture/sync.md
  - doc/encryption.md
---

# ADR-0024: A record that cannot be applied is quarantined, not skipped

A record this device cannot apply is **held**, and the record it belongs to
is **frozen in both directions** until the hold clears. The cursor keeps
meaning "how far I have read" and stays monotone.

## The two behaviours this replaces, and why both are wrong

**Skip.** A payload that will not decode is logged and passed over while the
cursor advances. Correct for a genuinely foreign format; wrong for a device
that is only temporarily unable to read — a locked keyring, an epoch key not
yet fetched, a build that predates the record type. The cursor is
forward-only, so the record is not lost for now, it is lost permanently.
This is what `HttpSyncTransport` does at the decode boundary and what
`SyncEngine._applyAll` does for a `FormatException` at the apply boundary.

**Fail the flush.** Any *other* exception out of an apply propagates. Because
the cursor is persisted after the page is applied, the page replays on the
next tick and throws again, forever; and because pull runs before push
([ADR-0021](0021-foreground-sync-and-best-effort-delivery.md)), the outbox
never drains either. One bad record wedges sync in both directions while the
UI goes on accepting edits. This is not a designed behaviour, it is what
falls out of catching one exception type.

So the choice is not "lose the record" versus "stop the app". Both are
already shipping, in different branches of the same `try`.

## What is decided

**1. Apply is atomic per record.** One record, one transaction. Without it a
throw mid-apply leaves materialized rows holding half a version, which is a
state no version ever had and nothing can reconcile.
`NoteRepository.applyRemote` is already
transactional; the merged kinds are not — `LabelRepository.applyRemote`
batches and then calls `_collapseDuplicateNames()` as a second write, and
each adoption path writes settings before delegating. Atomicity is the
prerequisite for everything below, and it is what makes a "reset all
local state" recovery unnecessary rather than merely unpleasant.

**2. A quarantined record is frozen in both directions.** Later versions of
it are held rather than applied, which preserves per-record order. Queued
outbox rows for it are not pushed.

Blocking the outbox is the part that looks over-cautious and is not. This
device's state of the record provably excludes the held row — it could not
read it. A checkpoint sealed from that state names the position this device
has pulled through, which lies past the held row, and the server deletes
the record's deltas at or below that position
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)): the
held row would be gone from the account, and the checkpoint that let it go
does not contain it. So no row of a quarantined record is pushed, and none
is sealed as a checkpoint while the hold stands.

**3. Order is per record, not global.** Nothing in apply reads across
records: every record is a document whose rows are its own deltas and
checkpoints, so order matters only among rows of one record. So a hold on one record does not
require holding anything else, and replay never needs a global reset.

**4. The hold keeps the chain, not just the newest version.** A delta
carries only its own changes, so an intermediate row holds what no later
row repeats. Keeping only the latest would silently drop those changes on
replay.

**5. Not every failure is a poison record.** The owning domain declares it:
a handler that cannot read what it was given throws a typed "unreadable",
and that record is quarantined. Anything else propagates and aborts the
flush. A full disk or a corrupt database is a broken *device*, where
retrying the same record is the right behaviour and quarantining it would
convert a transient local fault into permanent per-record damage. The catch
must never widen to `catch (_)`.

**6. Sync owns the ledger; the domain owns the meaning.** The quarantine sits
*below* the router ([ADR-0023](0023-records-route-to-their-domain.md)),
because at the decode boundary a record has no known kind — the kind is
inside the payload that would not open — so there is no domain to hand it
to. Two more reasons point the same way: the outbox rows that must not be
pushed are sync's to filter, since the dangerous row is one queued *before*
the hold existed and a domain refusing to schedule cannot reach it; and
retry is ordered by `seq`, which no single domain can order and which the
router exists to keep domains from learning.

What the domain owns is everything above that: whether a hold is repairable,
what the feature does while frozen, and **how severe it is**. Severity is not
a sync-layer property — a held devices record may block enrolling a new
device, a held labels record only makes chips stale, a held note affects one
note. The domain declares it; the shell decides how loudly to say so.

**7. Retry on the events that change the answer**, not only on a timer: the
next flush, a keyring or epoch change, and an app version change. The last
one is what makes "ship a fix" work without the user knowing to press
anything, so the held row records the version that failed.

**8. Depth is observable.** A quarantine nobody can see is a skip with extra
steps.

**9. Details are reported without the payload.** A held record is worth
explaining to the user — record id, `seq`, kind, failing app version, error
type — and worth making copyable, because this is a self-hosted app whose
users report their own bugs. The payload must never be in it. Dart's
`FormatException` carries its `source` and prints it, so the obvious
implementation puts note plaintext into a field destined for a bug report.

## What the user sees

A frozen record is shown read-only rather than hidden, and says whose version
it is: what is on screen is this device's own last state, not the version it
could not read. An edit already queued for it is described as waiting, not
silently dropped — dropping it is the one thing that would lose the user's
own work. A retry action is offered with the sanitized detail beside it.

## Cost accepted

- **The quarantine can grow.** An old client meeting a record kind added
  later now holds every version of it instead of ignoring them. Observable
  depth is the mitigation, and a hold that resolves on upgrade is the point.
- **A record type added later stops being inert.**
  [ADR-0018](0018-records-on-the-wire.md)'s revision made an unknown kind
  skip with a warning so it could not be misapplied. It is now held instead,
  which is strictly better on arrival — the upgrade applies it — and strictly
  more state to carry meanwhile.
- **A frozen record means an undelivered edit.** The user's change sits in
  the outbox until the hold clears. That is the correct trade against losing
  a sibling's content, but it is a real cost and the UI has to be honest
  about it rather than looking synced.
- **Every domain pays some quarantine work**, because severity and repair
  cannot be centralised without recreating the coupling
  [ADR-0023](0023-records-route-to-their-domain.md) removes.

## To change

Client-only; the wire, the schema and the cursor protocol are untouched.
Reverting to skip means accepting permanent loss of anything unreadable at
the moment it arrived, which is also what forecloses the strong biometric
lock — a device that syncs while locked reads nothing it cannot yet decrypt
([ADR-0020](0020-key-management.md), [`doc/encryption.md`](../encryption.md)).

## Revisions

- **2026-08-09** — The outward mirror exists, and the hold gained a
  deliberate trigger.

  Decision 2's freeze of queued outbox rows now has its mechanism: the
  outbox gate ([ADR-0028](0028-outbox-gate.md)) holds them under a typed
  reason of their own — `frozen-by-quarantine`, named `frozen-by-inbound-hold`
  until the 2026-08-13 revision below split it — alongside the two
  outbound-only reasons that gate adds. And a record from a newer payload
  generation is held by
  the compatibility ladder ([ADR-0026](0026-payload-format-versioning.md))
  rather than by a decode failure, which lets the surface distinguish
  "update this device" from "report a bug" — the severity split this
  decision's §6 wanted but could not name.

- **2026-08-12** — There is now a second inbound hold, and it is not this
  one ([ADR-0030](0030-versions-arriving-under-a-live-editor.md)).

  A version arriving for a note whose editor is open with an unassembled
  edit is held until the session ends. It looks like a quarantine and obeys
  opposite rules, so the two must not be collapsed into one meaning while
  building either:

  - This one holds what **cannot** be applied; that one holds what must not
    be applied **yet**.
  - **§2's outbox freeze is common to both**, and for the same reason: a
    queued row assembled without a version this device has provably excludes
    it, so pushing it overwrites content the device knows about. Which of
    the two withheld it makes no difference to *whether* the row goes out —
    and every difference to what is said about it, which is why the reason
    recorded on the row is not shared either (the 2026-08-13 revision
    below).
  - What releases them differs completely — a repair here, an editor closing
    there.
  - This one keeps the whole chain (§4). That one keeps one row per record,
    because a note is a whole snapshot and the newest held version says
    everything the earlier ones said.

  Sharing a table is an implementation choice. Sharing a reason code, or a
  release rule, is a bug.

- **2026-08-11** — Decision 1's prerequisite is met.

  "Apply is atomic per record" described two kinds that were not: the merged
  ones wrote a batch and then collapsed duplicates, and each adoption path
  wrote settings before delegating. `RecordGateway.receive`
  ([ADR-0023](0023-records-route-to-their-domain.md), task `T015`) now runs
  the whole apply — the adoption, the payload, and any republish the move of
  an address implies — inside one transaction, so a throw mid-apply leaves
  nothing behind. Nothing about the decision changes; what was a prerequisite
  to build is now one to keep.

- **2026-08-12** — Built (task `B003`), and two rules the decision left to
  the builder are now written down.

  The ledger is `quarantined_records`, keyed by `seq`, holding the envelope
  exactly as it arrived — for both boundaries, so decode and apply share one
  replay path and nothing new lands plaintext at rest. `SyncEngine` replays
  it at the head of every flush, before the pull, and a record's chain stops
  at its first failure. The freeze on the way out joins the one
  [ADR-0030](0030-versions-arriving-under-a-live-editor.md) already had, in
  `_frozenRecords`, which asks the ledger and the domains and does not care
  which answered. Depth and a payload-free detail list are readable state on
  `SyncModule`; no screen was built, because the reason vocabulary is
  [ADR-0028](0028-outbox-gate.md)'s and the indicator is `F001`'s.

  **Nothing is dropped.** §5 asked for a rule distinguishing a genuinely
  foreign format from a temporarily unreadable device, and there is none
  worth having: a record type this build has never heard of is
  indistinguishable from one next month's release understands. So the rule
  is that a hold is retried forever, the growth this decision already
  accepted is the price, and observable depth is the mitigation.

  **The line between "cannot read" and "cannot write" is drawn inside the
  handler.** `RecordHandler.readPayload` wraps `jsonToPayload`, so a
  `FormatException` or `TypeError` out of a decoder becomes
  `UnreadableRecord` and the record is held, while anything the bound apply
  raises propagates and aborts the flush. That is §5's split made
  mechanical: the read seam is the only place a payload is parsed, so the
  catch never had to widen.

- **2026-08-13** — "What the user sees" is built, and the freeze's reason
  is no longer shared (task `F046`).

  The section above this decision's costs asked for four things. All four
  exist now: a record needing attention is listed with its kind, its reason
  in the user's terms and the server's code where there was one; a retry is
  offered where one can work, with the sanitized §9 detail beside it,
  copyable; a frozen note opens **read-only** and says the user is seeing
  this device's own last version; and an edit queued for it is described as
  waiting rather than dropped. The screen names records and never note
  content — neither reportable type has a field that could carry a payload,
  which is §9 held by construction rather than by care.

  The 2026-08-12 revision's warning that sharing a reason code would be a
  bug is now met literally. `frozen-by-inbound-hold` has split into
  `frozen-by-quarantine` — this decision's — and `frozen-by-owning-domain`,
  [ADR-0030](0030-versions-arriving-under-a-live-editor.md)'s
  ([ADR-0028](0028-outbox-gate.md), 2026-08-13). The freeze stays common,
  as that revision decided; what stops being common is the word written on
  the row, because only one of the two is a fault. A record held under this
  decision needs a remedy said about it; one held under ADR-0030 needs
  nothing but the user closing the note.

  Where both are true the gate records this one. A record that is broken
  *and* open in an editor needs the remedy, not the reassurance.

  **§9 is deeper than it looked.** It names `FormatException.source`; the
  same trap is one layer further in, because this app's own
  `parseRecordTime` puts the offending field into its `message`. So the
  ledger stores a constant naming the failure and nothing else, and the
  reportable shape (`QuarantineDetail`) is a separate type from the replay
  shape, with no field that could carry a payload.

- **2026-09-17** — §2's outbound freeze rests on compaction
  ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)): a
  checkpoint sealed without the held row would let the server delete it.
  Built in the core's engine (`F101`) for every record, with the hold
  reasons `frozen-by-quarantine`, `rejected-permanently` and
  `needs-a-newer-writer`.

- **2026-10-09** — **The freeze covers a Delete forever** (`B187`). §2
  keeps every write of a held record off the account, because this
  device's state of it excludes the held row; a delete is the write that
  destroys most. A Delete forever of a note the quarantine holds a row of
  is refused on the device, before anything is written, and the person is
  told another device changed the note in a way this one cannot read
  yet; the trash's sweep leaves such a note alone for the same reason
  (`F126`). The server would refuse the purge anyway — the `DELETE`
  names only rows its device applied
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md), `B182`) — but
  the device would have dropped the note first, and the rows its fetch
  brings back are held again: the note would leave this device until an
  update, for a delete the account never took. Refusing here keeps it
  where the person saw it, as "What the user sees" asks. A row that
  arrives after the tap is the server's to refuse, and the note returns
  once its rows apply.

- **2026-10-09** — **A row whose history no row carries is held, and
  freezes only the checkpoint** (`B147`, RFC003's option B). A pulled
  delta waits beside its record until the row carrying what it builds on
  applies ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  r7). In a well-formed log that row is read in the same drain. One still
  waiting once a pull has drained the log builds on history the server no
  longer has and no row will carry: another client's delta pushed without
  its predecessor, the purge call naming a delta no checkpoint covers, or
  a server restored from an older backup. Such a row is now held, with
  the error type `missing-history`, so it is reported, with a report as
  its remedy, and retried every pass like any held row (r6). Two parts of
  §2's freeze are lifted for it, and only for it:

  - **Outbound: its record's outbox rows are not held.** §2 holds them
    because a checkpoint sealed without the held row would let the server
    delete it (r3). No checkpoint of the record is sealed while this row
    is held, as none was while it waited, and one sealed before the row
    was read names a position below it. A delta lets the server delete
    nothing. So the freeze stays where it protects the row, and the
    person's edits to the note keep reaching their other devices; frozen,
    they would stay on this one for as long as the gap lasts, which may
    be for ever. The note is not shown read-only, since its edits go out.
  - **Inbound: later rows of its record are not held behind it.** §4
    keeps the chain so rows apply in the order they were written. This
    row may never apply, and a chain stopped behind it would hold for
    good the very checkpoint that may carry its history. Later rows apply
    beside it; one that builds on it waits, as any row missing its
    history does. The retry keeps it held while it still waits, and it
    stops no chain.

  **Delete forever stays refused** (the entry above). This device lacks
  the held row, so the delete names a seq below it
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md), `B182`); the
  server refuses it, and the fetch after the refusal brings the row back
  to wait again. Allowed, the note would leave and come back on every
  tap, with no reason given; refused, the person is told why. The trash's
  sweep, what a delete names and the sweep window's settings read also
  read the row as held, since each asks whether this device lacks a row
  the account has.

  Every other error type keeps the whole freeze. One store read,
  `is_frozen_by_quarantine`, leaves this one out, and it is the read the
  gate and the inbound order use; `is_quarantined` reads every held row.
