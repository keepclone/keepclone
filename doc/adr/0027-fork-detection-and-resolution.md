---
id: ADR-0027
kind: decision
title: Concurrent edits fork and are kept — never silently lost
area: system
status: accepted
built: partial
built_note: >-
  the Dart client's gate and keep-both are built, and in the core the
  copy a device behind the horizon makes (F098); the web shell's copy
  notice is not built (F099)
decided: 2026-08-09
revised: [2026-09-16, 2026-09-17, 2026-09-23, 2026-09-24, 2026-09-25]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      Pull-before-push does not protect the outbox. A queued snapshot is
      frozen at flush time, so a device that edits offline, reconnects,
      pulls and then pushes makes its stale row the newest version
      everywhere else — and skips its own write, so the pushing device
      disagrees with its own push.
  - id: r2
    kind: logical
    claim: >-
      The parent is never a `seq`, because a device editing offline
      chains rows whose predecessors have no seq yet. It is the
      document's own version, which the device holds before any push and
      which stays inside the ciphertext.
  - id: r3
    kind: logical
    claim: >-
      A fork is resolved on the device, so a row nobody can import is
      never pushed: a device whose edit depends on history behind the
      horizon makes it a copy rather than a delta.
  - id: r5
    kind: preference
    claim: >-
      Losing one side of a concurrent edit silently is not acceptable
      whatever the recovery story. The text is the user's own, and a
      labelled copy in the notes list is the smaller cost.
    owner: user
alternatives:
  - name: A fork-tolerant wire such as CouchDB rev-trees or git
    rejected_because: >-
      Parents live inside the ciphertext, so a blind server could no
      longer answer "current version of record X" — fetch and prioritized
      bootstrap would degrade to paging history and reconstructing, head
      selection would become a byte-precise cross-client contract, and
      every future client would pay DAG logic forever.
  - name: Pushing the loser into the record's own history
    rejected_because: >-
      Durable without a copy, but invisible until a history browser
      exists, applied twice on every sibling, and it buries fresh
      divergence where nobody looks.
  - name: Holding the forked row until the user picks
    rejected_because: >-
      Not durable, device-local until resolved, a mandatory decision
      debt, and it piles up under chained forks.
refines: [ADR-0018, ADR-0021]
depends_on: [ADR-0016, ADR-0013, ADR-0023]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0027
binds:
  - doc/architecture/wire-contract.md
  - frontend/lib/sync/domain/fork_outcome.dart
  - frontend/lib/sync/data/record_heads_table.dart
  - frontend/lib/notes/domain/fork_lineage.dart
  - frontend/lib/notes/domain/fork_origin.dart
  - frontend/lib/notes/domain/note_copy_cause.dart
  - frontend/lib/notes/domain/note_copy_mark.dart
  - frontend/lib/notes/domain/note_fork_edge.dart
  - frontend/lib/notes/presentation/conflict_review/**
  - frontend/lib/notes/presentation/trash/widgets/trash_confirmations.dart
  - doc/architecture/sync-loop.md
detail:
  - doc/architecture.md
---

# ADR-0027: Concurrent edits fork and are kept — never silently lost

[ADR-0002](0002-notes-sync-as-whole-snapshots.md) accepted that concurrent
edits to one note lose one side under last-write-wins, recoverably, since
history is retained. This decision retires that acceptance. Whole snapshots
stand; what changes is that a fork is now **detected** and both sides are
**kept**.

## The defect this closes

Pull-before-push does not protect the outbox. A queued snapshot is a
payload frozen at flush time; a pull that lands afterwards updates the
domain tables and leaves the frozen row exactly as it was. Concretely:
device D1 edits offline (t1, queued); device D2 edits later (t2, synced).
D1 reconnects, pulls t2 — its own note now shows t2 — then pushes the
frozen t1, which becomes the record's newest version everywhere else.
Because the push was contiguous with D1's cursor, D1 skips its own write
and never applies it: D1 shows t2, every other device shows t1, and the
divergence persists until the next edit from anywhere. The pushing device
disagrees with its own push.

[ADR-0018](0018-records-on-the-wire.md)'s append-only argument claimed a
stale write "converges without anyone being told". That is true for the
kinds whose apply is a merge (labels, devices) and **false for
whole-snapshot kinds** (notes, settings), where a stale push is a blind
overwrite. This decision bounds that claim to the kinds it was true for.

## What is decided

**1. Every snapshot names the version it was based on.** The payload
carries `parentChangeId`: the `client_change_id` of the version whose state
the edit started from. A record's first version has none — a root, which by
definition cannot conflict.

The parent is a change id, not a `seq`, because a device editing offline
chains snapshots whose predecessors have no seq yet — seq exists only after
the server acks. Change ids are client-minted before push, already unique,
and already a plaintext wire column the server dedupes on. Pull exposes
`client_change_id` per row (an additive DTO field) so any device can map a
parent to a version it has seen. `seq` keeps its one meaning: the server's
total order.

**2. The conflict rule.** A queued row is a fork **iff its parent is
neither an own queued change id nor the record's current head**. A chain of
this device's own queued rows is linear by construction and is not a
conflict. The client tracks each record's current head (seq and change id)
— generalizing the per-record version tracking that already exists for
purge bookkeeping — and the outbox gate
([ADR-0028](0028-outbox-gate.md)) checks the rule before any push. A
forked row is never pushed as the record's newest version: **the conflict
is resolved before it exits the device**.

The symmetric check on pull is defence in depth: an inbound version whose
parent is not the head it supersedes was pushed by a client without the
gate. It is applied (the wire contract stays linear; seq order still
decides) and the anomaly is surfaced. It is **reported and never
repaired** — and since the 2026-08-21 revision below, a compliant client
cannot produce one, because the account enforces the gate rather than
trusting the writer to.

**3. Resolution is per kind, owned by the domain** through the routing
registry ([ADR-0023](0023-records-route-to-their-domain.md)):

- **Notes: keep both.** The pulled version stands as the note; the local
  stale-based edit materializes as a **conflict copy** — see below.
- **Labels, devices: re-assemble.** Their apply already merged the remote
  entries into materialized state, so a payload rebuilt at push time *is*
  the resolution. The frozen row is superseded, not pushed.
- **Settings: proceed.** The pointers are write-once and
  `recovery_kit_saved` merges by OR. The two durations added in 2026-08
  are neither, and proceed anyway — see the revision of that date for why.

**4. Keep-both mechanics.** The copy is a new record: a fresh id, a first
version with no `parentChangeId` (a root — gate-wise it cannot conflict),
carrying `forkedFrom: {recordId, changeId}` naming the version the edit
was based on. The pulled version stays the note; the local edit becomes
the copy. The user who was present is the one notified, every other device
already shows the pulled version, and no re-parenting is needed.

**History is referenced, never copied** — the git branch model. Pre-fork
versions belong to both notes equally and live once, under the original
record id, where retention already keeps them; the copy's own history
starts at the fork, and a history view walking past its root follows
`forkedFrom` into the original's versions. Copying history was rejected as
structurally impossible at the moment it is needed (fork detection happens
offline or at reconnect, and the client retains no version log to copy
from) and as semantically false (duplication fabricates two independent
pasts and destroys the fact that they were one). A snapshot is the whole
note ([ADR-0002](0002-notes-sync-as-whole-snapshots.md)), so the copy
functions fully without its ancestry — the pointer serves the history
view, nothing load-bearing.

Two consequences, accepted. If the original is purged, `forkedFrom`
dangles — the history view ends at the fork root and says so. The pointer
survives that; the versions it named do not, and they exist nowhere else,
so it is a cost the user is told about before the delete rather than a
benign one (the 2026-08-23 revision below). And the original carries no
back-pointer, because pushing a version whose only content is bookkeeping
injects an edit nobody made into retained history; "forks of this note"
is a local index over copies' `forkedFrom`.

**5. One gate, two arrival times.** A fork among committed work is
detected and resolved immediately, in the background. A fork against a
live edit resolves when that edit commits through the outbox — editor
close, debounce flush, app background — because the commit carries a stale
parent and hits the same gate. Nothing interrupts the user: keep-both is
automatic, so the mandatory UX is a notice, never a modal. Cleanup —
compare, merge by hand, keep one (trash the other, undoable for the trash
window) — is optional, works on any device because both sides are ordinary
synced notes, and is F013's surface. What happens to an editor open on the
note at that moment is settled in
[ADR-0030](0030-versions-arriving-under-a-live-editor.md); this ADR supplies
its vocabulary and guarantees the commit is gated.

## Considered and rejected

**A fork-tolerant wire** (CouchDB rev-trees, git): push forks freely,
reconstruct a DAG from parents, select heads client-side, resolve with
resolution records. Rejected on a structural ground: parents live inside
the ciphertext, so a **blind server can no longer answer "current version
of record X"** — `records:fetch` and prioritized bootstrap
([ADR-0018](0018-records-on-the-wire.md)) would degrade from "fetch one
version" to "page history and reconstruct". Head selection would become a
byte-precise cross-client contract, concurrent resolutions a new problem
class (structurally impossible here, since a fork exists only on the one
device holding the unpushed row), and every future client forever pays DAG
logic. Reversibility is asymmetric and favours this decision: parents are
recorded from generation 1, so a DAG remains reachable later by relaxing
the gate under a format bump ([ADR-0026](0026-payload-format-versioning.md));
walking back from a wire where forks were ever legal is not possible.

**Pushing the loser into the record's own history** (then re-asserting the
winner): durable without a copy, but invisible until a history browser
exists, applies twice on every sibling, and buries fresh divergence where
nobody looks. Reachable later from the same recorded parents if the trade
ever inverts.

**Holding the row until the user picks**: not durable (device-local until
resolved), single-device, a mandatory decision debt, and it piles up under
chained forks.

## Cost accepted

- Every payload grows a parent change id, and copies add records.
- Conflict copies appear in the notes list. They are labelled, they are the
  user's own text, and the alternative was losing that text.
- The pull DTO gains a field; `trackServerVersion` runs for every kind.

## To change

The gate is client-side policy over data that is recorded regardless.
Loosening it (toward fork-tolerance) is a format-generation change and a
new ADR; tightening it further has nothing left to tighten. The parent
field itself should outlive any such change — removing it would blind
every future conflict mechanism at once.

## Relations

Refines [ADR-0002](0002-notes-sync-as-whole-snapshots.md) by retiring the
silent loss it accepted, and [ADR-0018](0018-records-on-the-wire.md) by
bounding its claim that the merge resolves staleness to the kinds whose
apply is a merge.

It depends on [ADR-0013](0013-deletion-via-tombstone-and-purge.md) for the
trash as the undo that makes cleanup reversible, and on
[ADR-0023](0023-records-route-to-their-domain.md) for the per-kind owners
§3 hands resolution to.

## Revisions

- **2026-09-25** — A push for a record the account holds a tombstone for is
  refused, against the 2026-08-21 entry's reason for leaving tombstones
  out (task `B116`).

  That entry kept tombstones out of the check because refusing an edit
  from a device that had not pulled the deletion would drop the edit
  when the tombstone arrived, the silent loss r5 forbids; its reason
  rested on no copy being made there. With ADR-0013's 2026-09-24
  revision a tombstone that reaches a device still owing an edit of the
  note keeps the edit as a note of its own, and a refused row is an
  edit still owed, so refusing is what brings the edit back. Storing it
  is what loses it: the ack retires the rows,
  the tombstone then finds a note that owes nothing, and the rows stay
  on the account under the purged id, where every other device imports
  them into a note it cannot read.

  So the server refuses such a record's rows as `record_deleted`, on
  the tombstone row alone — a fact the log already holds in plaintext
  ([ADR-0001](0001-server-never-reads-note-content.md)) — and the
  device answers by pulling, which brings the tombstone and the copy.
  It is still no check of a race: nothing names the version a push
  supersedes, as the 2026-09-17 entry says. A tombstone already
  collected refuses nothing; a push after that is ADR-0013's
  resurrection case.
- **2026-09-24** — The review's marking is the notice this device keeps,
  and every outcome ends it; a keep-one's undo brings the copy back,
  not the marking (`F127`).

  The 2026-08-21 revision derived the marking from the two notes — a
  copy marked while its cause was set and it stood out of the trash —
  so restoring a copy from the trash brought its marking back and the
  undo undid the decision. In the core the marking is a notice the
  device that made the copy keeps beside its records, and the review
  reads the notice, not `copy_cause`. Keep both acknowledges it; keep
  the note trashes the copy and then acknowledges it; keep the copy
  writes the copy's content onto the note, trashes the copy and ends
  the notice in one write. A keep-one's undo is the trash's restore,
  and it brings back the copy as a note of its own, as keep both would
  have left it; after keep the copy it comes back without pictures,
  which are the note's now. Re-raising the notice would need a second
  record, of the decision itself, kept beside the notes, which is the
  second write that revision's derived marking was chosen to avoid.

  Keep-one still resolves onto the original record in both directions,
  and the copy is always the thing that goes.

- **2026-09-23** — A copy is an independent note, and deleting the note
  it was copied from takes nothing from it (`T056`). r4 is removed.

  r4 kept the history from before a fork only under the original's
  record, for two reasons: the client kept no version log to copy from,
  and copying the history would give two notes separate copies of one
  past. Under
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  neither reason holds. The one copy still made is built from the
  device's own document of the note, which contains the note's history,
  and it reaches the account as the first checkpoint of a record of its
  own. A device makes that copy only when its history of the note ends
  before the account's checkpoint of the note, so everything the two
  notes have in common is older than that checkpoint. The account keeps
  that part of the original as content, not as history, so there is no
  shared history to duplicate: what the copy holds of the past is in its
  own document. Every picture the copy shows that the original also
  shows is sealed again for the copy under a new address
  ([ADR-0014](0014-attachments-as-content-addressed-blobs.md) §4).

  Deleting the original for good removes its record and the pictures
  only it shows. The copy keeps its text, its version, its pictures and
  its history. `forked_from` records which note the copy came from, and
  no sync or delete reads it. A history view
  reads a note's own document and its retained checkpoints, and does
  not follow `forked_from` into another note. So the warning the
  2026-08-23 revision added has nothing to count for such a copy, and a
  delete forever asks the same question for every note.

- **2026-09-17** — The horizon copy is built in the core (`F098`): the
  device behind forks on the pull, a note it owes nothing on resets with no
  copy, and a receiver of an unmergeable delta holds it.

- **2026-09-17** — No push names the `seq` it supersedes and the server
  refuses no record for a moved head, because every row merges; keep-both
  is the fork of a device behind the horizon alone, `F098`'s to build. The
  backend push path leaves this record's binds (`F101`).

- **2026-09-16** — The `refines` edge to ADR-0002 is dropped with that record's supersession; the
  prose above still says what this record retired from it, which is the
  record of why, and ADR-0040 now carries the edge to this one.

- **2026-09-16** — [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  narrows this to its fallback. Deltas commute, so a concurrent edit merges
  and nothing forks at the gate. What still forks is a device behind the
  compaction horizon, and for that case everything here stands: the copy,
  `forked_from`, the user told and never asked (r5). The parent change id
  inside the payload becomes the document's own version vector, which
  outlives the gate as the *To change* section asked.

- **2026-08-12** — Built (task `B010`), and the rule needed one more
  sentence than it had.

  §2 says a queued row is a fork iff its parent is neither an own queued
  change id nor the record's head. A device that edited offline leaves a
  *chain* of rows for one record, and under that rule only the chain's first
  row is a fork — the rest follow it and are linear by construction. They
  still must not be pushed: putting the local branch on the account's copy
  of the record is exactly the overwrite this decision exists to prevent.

  So **a fork is resolved per record, not per row.** The whole branch leaves
  the outbox together, and what the domain is handed is its *newest*
  payload — the text the user actually last had. The intermediate versions
  are dropped rather than kept: they were never delivered, so they are
  nobody's history, and §4 already has the copy's own history starting at
  the fork.

  Two implementation notes that are not decisions. The check lives inline in
  the push path, because the gate it belongs in
  ([ADR-0028](0028-outbox-gate.md)) is still unbuilt and has two more reasons
  to hold a row due to join it (task `F043`). And each record's head is
  tracked in a table of its own rather than in the purge ledger: the ledger
  has a row per superseded version for the two kinds that keep only their
  newest, while a head is one row per record for every kind, and conflating
  them would have meant a pruning rule to keep note heads from accumulating.

- **2026-08-12** — §5's open case is closed, and §3's "resolution is the
  domain's" acquired a second caller
  ([ADR-0030](0030-versions-arriving-under-a-live-editor.md)).

  A version arriving for a note with an open editor is **held** while that
  session has an unassembled edit, and keep-both runs when the session ends
  — so the gate is no longer the only trigger for it. Keep-both is therefore
  a method of the notes domain that the gate calls, rather than a branch
  inside the gate, and it has to exist before either caller can be built.

  §4's mechanics are unchanged, including which side becomes the copy. What
  ADR-0030 adds to them is that the note's *queued* rows go with the copy:
  rows frozen during the session hold the local branch, and a note payload
  carries no record id, so they change address rather than being rewritten.

  One suggestion in §5 did not survive contact with the case it was written
  for. Re-fetching a parked version by id returns the record's newest
  version, which after the session's own commit is this device's own text;
  ADR-0030 stores the held payload instead.

- **2026-08-12** — The copy path acquired a third caller, and the notice
  learned to count (task `F012`).

  A device the server signed out comes back with edits for notes the account
  deleted meanwhile ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)).
  That is not a fork — there is no version to be behind, because there is no
  record — but the resolution is the one §4 already specifies: the edit
  becomes a note of its own, a root, with `forked_from` naming what it came
  from. The pointer dangles by construction there, since the original has
  been purged, which §4 already accepts.

  §5's "notice, never a modal" now covers both causes, and the notice
  carries which cause and **how many notes**: a rejoining device settles
  every note it owes in one pass, and one interruption per note would be a
  worse answer than the modal §5 rejected. It offers "open copy" only when
  there is a single one to open.

  What is *not* shared is the deletion case's own rule — an edit that is
  itself a trashing is dropped rather than copied, because the account and
  the edit agree. A fork has no equivalent: both sides of one are content
  somebody still wants.

- **2026-08-13** — §3 asked to be revisited "if settings grows fields where
  it would not be", and it has (task `F025`): the trash window and the
  snapshot cadence are user-editable scalars, last-write-wins, neither
  write-once nor monotonic. Two devices can genuinely change one at the same
  time and one side can genuinely lose.

  **Proceed still holds, for a different reason than before.** The original
  argument was that a stale settings version says the same thing a newer one
  does; that is no longer true. The argument now is about the cost: what a
  lost race costs is one re-selection from a menu of three or four values —
  not a word the user wrote, and not a pointer anything else is derived from.
  Nothing in this record reads either field, so a settings version that loses
  the race cannot corrupt anything beside itself, and the losing device shows
  the winning value at its next pull.

  The alternatives were weighed and are worse. Keep-both would materialise a
  second settings record, which the account cannot have: its address is
  derived, so there is exactly one (
  [ADR-0018](0018-records-on-the-wire.md)). Re-assembling at push time — the
  labels-and-devices resolution — would silently substitute the *other*
  device's value for the one the user just chose here, which is a worse
  surprise than losing the race is. Holding the row is the option §5 already
  rejected: a decision debt for a duration.

  So the conclusion is unchanged and the premise is not. Revisit this again
  if settings ever grows a field whose loss costs something the user cannot
  simply re-enter — content, a key, or anything another record's meaning
  depends on.

- **2026-08-21** — §5's cleanup is built, and building it settled two things
  §4 and §5 had left to whoever built it (task `F013`).

  **A copy says what it is on the record, not in its title.** The copy path
  rewrote the title to `Conflicted copy: …`, which was the only marking there
  was and which edited words the user wrote and never asked to have edited.
  It is retired. A nullable `copy_cause` travels in the payload beside
  `forked_from` — `edited_in_two_places` or `deleted_elsewhere` — so the two
  kinds of copy can be named truthfully: the second is the rejoin case from
  the 2026-08-12 revision, where the record the edit came from is purged and
  **nothing conflicts with the copy at all**. Calling that one a conflict was
  wrong, and it was wrong on every device.

  Two fields rather than one, because their lifetimes differ. `forked_from`
  is provenance and is permanent; the cause says the copy is still waiting to
  be looked at, and resolving clears it. Collapsing them would have made
  settling a conflict destroy the lineage §4 keeps.

  **Everything else about the marking is derived**, from those two notes and
  nothing else: a copy is marked while its cause is set, and the note it
  forked off is marked while that copy is live and out of the trash. So
  keep-one clears both marks by trashing the copy, and the trash's undo
  brings the marking back with the note — the undo undoes the *decision*,
  which a stored flag would have needed a second write to achieve. Only
  keep-both needs a write, because under it nothing else about the two notes
  changes.

  **Keep-one resolves onto the original record.** "Keep theirs" trashes the
  copy; "keep mine" writes the chosen text as a new version of the original
  and then trashes the copy. Both land on the record that owns the shared
  past, so the survivor keeps its whole history, the copy is always the thing
  that goes, and no `forked_from` is left dangling by a user's choice. The
  new version is an ordinary edit and is honest: the user has just made it.

  What the review does *not* do is merge. No diff, no three-way merge, no
  apply-this-change — a diff would have to run over the editor's document
  structure, and a merge nobody can use confidently is worse than three clear
  buttons. And a dangling `forked_from` is no longer only a history view's
  problem: the review meets it too, and shows the copy alone with an
  explanation rather than a comparison against a note that is not there.

  The reasoning is in
  `doc/design-notes/2026-08-20-one-conflict-algorithm.md`, which also retires
  §2's promise that this task recovers the overwritten side of an inbound
  fork — that is `B022`'s to close rather than this one's to build.

- **2026-08-21** — The gate is enforced by the account, not extended by the
  writer, and §2's promise about the side an inbound fork overwrote is
  retired (task `B022`).

  §2's rule reads the record's head, and the push that follows it is a
  second round trip. Between them another device can land a version: the
  gate passes a row whose parent is genuinely stale, the server appends it,
  and it becomes the record's newest version everywhere. Nothing is broken
  and nothing is malicious — two pushes interleaved with a pull, and one
  network round trip is all it takes.

  **A push now names, per record, the `seq` it believes it is superseding,
  and the server refuses that record's group when another writer has moved
  the record since.** `0` names a record the device believes the account
  has no version of, so a root and an existing record go through one
  formula. A refusal routes into the resolution §3 already specifies: the
  next pass pulls, re-gates and keeps both. The claim is over `seq` and
  never over the parent, because `seq` is the server's own plaintext column
  and checking it teaches a blind server nothing it did not already store
  ([ADR-0001](0001-server-never-reads-note-content.md)) — which is why the
  backend push path is now among what this record binds, and the wire
  contract with it.

  It is a **coordination mechanism, not a security control**: a client may
  name any sequence it likes, exactly as it may write a payload claiming a
  parent it never read. What it closes is the race between honest devices.

  So §2's inbound check is no longer a promise about repair. Its sentence
  said the overwritten side was recoverable from retained history and that
  recovering it was `F013`'s job; `F013` built the review surface and does
  not do that, and with the gate enforced no compliant client produces the
  anomaly at all. What remains is what it always did: it reports, and the
  version stays applied because `seq` order is the wire contract.

  Two things deliberately left as they are. **Tombstones stay out of the
  comparison**: a tombstone is not a version of the record's content, and
  counting one would refuse an edit from a device that has not pulled the
  deletion yet — which would then be dropped outright when the tombstone
  arrived, the silent loss r5 forbids
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)). And **a client
  that names nothing is checked against nothing**, so the field is additive
  and the API floor did not move
  ([ADR-0029](0029-api-version-negotiation.md)).

- **2026-08-23** — §4's dangling pointer is a cost the user is told about,
  not a benign one (task `F061`).

  "Benign" was true of the pointer and false of the person holding it.
  Somebody who copies a note assumes the copy is whole and the original is
  now disposable; it is not, because purging it destroys pre-fork versions
  that live once and exist nowhere else, and the app said nothing. §4's
  mechanics are unchanged — history stays referenced rather than copied, and
  nothing new is stored, pushed or held back.

  **What changes is that the delete says so first.** Every deletion a user
  confirms — trashing one note, trashing a selection, delete-forever,
  emptying the trash — names how many live notes hold their past under what
  is going, in their terms rather than as a pointer, and can be cancelled. A
  note nothing forked off asks exactly the question it asked before, word for
  word. The dependency is a local walk over `forked_from_record_id` across
  the notes already on the device, transitive, through trashed links and
  counting only live notes; a dependent going in the same act does not count,
  because afterwards nothing live is left to have lost anything.

  **Two paths are deliberately exempt.** The retention window expiring is
  unattended and there is nobody to ask, so the dependency is stated on the
  trashed note's own card while the clock is still running. And keep-one
  raises nothing: it trashes the copy, which §5 requires to stay free of
  modals, and it lands on the record that owns the shared past anyway.

  This was argued and settled in
  `doc/design-notes/2026-08-20-one-conflict-algorithm.md`, which weighed
  preserving the versions instead and rejected it: moving them is structurally
  impossible, since the record id is authenticated data the ciphertext is
  bound to, and retaining them under a deleted record needs a server concept
  and storage the user can neither see nor reclaim. That note names this task
  as the one that owes the correction, and its last open question — whether
  the trash's own expiry and "empty the trash" raise the warning — is what the
  two exemptions above close.
