---
id: ADR-0018
kind: decision
title: Records on the wire; notes, labels and settings are all records
area: system
status: accepted
built: partial
built_note: >-
  every record is a document synced by the core — settings, labels and
  device names as maps, the note as its document (F101, F098); the
  Android shell syncs through the core (F100), the browser's shell is
  not built (F099)
decided: 2026-08-01
revised: [2026-09-16, 2026-09-17, 2026-09-23, 2026-10-07, 2026-10-18]
rationale:
  - id: r1
    kind: logical
    claim: >-
      A label can exist before any note carries it, and renaming one must
      not rewrite every note. Neither is expressible with labels as
      strings, so labels need a home on the wire and notes must reference
      them by id.
  - id: r2
    kind: logical
    claim: >-
      Every additional table is a permanent leak. A server storing labels
      in a `label` table knows how much label data each account has and
      which rows to look at first, and that property is not recoverable
      once given away.
  - id: r3
    kind: logical
    claim: >-
      One table forces append-only anyway: a blind server cannot know
      which rows to mutate rather than append without a discriminator on
      the row, and that discriminator is exactly the thing that must not
      exist.
  - id: r4
    kind: logical
    claim: >-
      Deriving the settings record id keeps "no record id is special"
      true as an invariant. A constant is a landmark, and landmarks
      accrete: the next feature copies the pattern until the server holds
      a map of the data model.
  - id: r5
    kind: logical
    claim: >-
      The labels record is a map document merged per key, one register
      per entry, because two devices creating labels concurrently produce
      different ids and both must survive — which a single
      last-write-wins blob would clobber.
  - id: r6
    kind: preference
    owner: user
    claim: >-
      A label renamed on one device and moved to the trash on another
      before either syncs ends in the trash under the typed name on both.
      Every race between two of a rename, a trash and a restore keeps each
      action the person took, and whether the label ends active or
      trashed depends neither on the sync order nor on a peer number;
      which of two typed names survives follows the later sync.
  - id: r7
    kind: logical
    claim: >-
      That outcome needs three entries where a rebuild meets a label: this
      device's own, the cut's, and the one this device started from. With
      two, a rename here against a trash there and a rename-then-trash
      here against a cut that left the label as it was look the same, and
      need opposite names.
alternatives:
  - name: Semantic tables per kind
    rejected_because: >-
      They read better in psql and hand the server a permanent map of the
      data model. The ergonomics loss is confined to ad-hoc sessions; the
      privacy loss is not recoverable.
  - name: A mutable row per kind with optimistic concurrency
    rejected_because: >-
      Two write paths, two failure modes and a pull that merges sequences
      across tables — to detect a conflict the merge already resolves for
      the kinds it was true of.
  - name: A well-known constant settings record id
    rejected_because: >-
      A landmark by value, and landmarks accrete. The derivation costs
      one HKDF and keeps the invariant intact.
  - name: Dropping a label entry outright on delete
    rejected_because: >-
      The merge function would resurrect it from any device holding an
      older copy, and an interrupted run would leave notes pointing at
      nothing.
  - name: Normalising a note's label ids when it is saved
    rejected_because: >-
      It would inject changes the user did not make into retained
      history, and alias resolution is mandatory regardless — so it only
      buys fewer map lookups.
  - name: A rebuild that merges a label from its own entry and the cut's alone
    rejected_because: >-
      It cannot tell a change the cut made at once from a cut that holds
      the label as this device found it, so it undoes a device's own
      rename-then-delete, or its own restore, whenever another device
      cuts the record for any reason.
  - name: The typed name kept in the trash for a rename against a trash only
    rejected_because: >-
      A restore against a rename, and a trash-then-restore against a
      trash, would still end by the peer numbers, and the merge would
      carry two rules side by side for one mechanism.
supersedes: [ADR-0017]
refines: [ADR-0012]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0018
binds:
  - core/crates/keepclone-crypto/src/record_ids.rs
  - core/crates/keepclone-sync/src/records.rs
  - core/crates/keepclone-sync/src/account_records.rs
  - core/crates/keepclone-document/src/account/labels.rs
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - doc/architecture/records.md
  - doc/architecture/account-records.md
detail:
  - doc/architecture.md
  - doc/security.md
---

# ADR-0018: Records on the wire; notes, labels and settings are all records

The sync log stores **records**: an opaque id and an opaque blob. A note is a
record. The account's labels are a record. The account's settings are a
record. The server has exactly one concept and cannot tell them apart.

The **type lives inside the encrypted payload**, as `type` in the header
sealed in front of the document's bytes. Nothing on the row says what a
record is; the row's `kind` says only whether it is a checkpoint or a delta,
and every record writes both
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)).

```sql
seq, account_id, record_id, content_json, deleted, client_change_id
```

That is the whole server-side change from [ADR-0012](0012-blind-append-only-log.md):
`note_id` becomes `record_id`. The server never knew what a note was, so the
rename costs nothing and stops the schema claiming knowledge it does not
have.

## Why labels needed somewhere to live

[ADR-0017](0017-labels-are-entities.md) made labels entities on the client
and left them off the wire entirely, so a label with no notes stayed on the
device that made it. That was a placeholder, not a design.

Two things had to be true, and neither works with labels-as-strings:

- **A label can exist before any note carries it.** Keep allows it; a list
  derived from notes cannot express it.
- **Renaming must not rewrite every note.** That means notes reference a
  label by **id**, not by name, so a rename is one small write.

## Why one table and not semantic tables per kind

Semantic tables (`note`, `label`, `settings`) read better in psql — genuinely,
`select * from label where blob.id = :id` beats carrying a record-id
predicate everywhere. That was weighed and rejected for one reason:

**Every additional table is a permanent leak.** A server that stores labels
in a `label` table knows how much label data each account has, and knows
which rows to look at first. A server that stores records knows only that
there are records. The privacy property is not recoverable once given away,
and the ergonomics loss is confined to ad-hoc psql sessions.

The counterweight that makes this affordable: **the record abstraction lives
only at the wire boundary.** The client keeps real semantic tables — `notes`,
`documents`, `labels`, `settings` — with real columns. Day-to-day feature
work never sees a record. And if direct SQL over decrypted data is ever
wanted, the honest path is a self-hosted replica that pulls, decrypts with
the user's key, and projects into whatever schema suits — which this design
already supports, because such a replica is just another device.

## Why uniform append-only, and not a mutable row per kind

A mutable row is more legible than append-plus-purge for something like
settings, and optimistic concurrency (reject a write whose base `seq` is
stale, client pulls, merges, retries) is a sound design. It was rejected:

- **One table forces append-only anyway.** A blind server cannot know which
  rows to mutate rather than append without a discriminator on the row — and
  that discriminator is exactly the thing that must not exist.
- **A second concurrency model is a permanent tax**: two write paths, two
  failure modes, two sets of tests, and a `pull` that merges sequences across
  tables. The cursor is the load-bearing mechanism in this system and it
  currently reads from one place.
- **It would detect a conflict the merge already resolves.** With
  pull-before-push and a mergeable payload, a stale write converges without
  anyone being told it happened. *True for every record: each is a CRDT
  document, so a stale write merges
  ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)),
  and no type is a whole snapshot a stale push could blindly overwrite.
  Server-side optimistic concurrency stays rejected for the reasons above.*

The legibility cost is paid down by compaction: a checkpoint push lets go
of the record's deltas its writer had pulled, so a small record's steady
state is a checkpoint and a short tail
([ADR-0016](0016-snapshot-cadence-and-retention.md)).

## Finding records without downloading everything

`pull` is a cursor scan, so a fresh device would otherwise decrypt the whole
account before it could render anything. Two pieces fix that:

- **`POST /sync/records:fetch`** takes a list of ids. Blind, and it is what
  makes prioritised bootstrap possible at all — a well-known id is useless
  without random access.
- **The settings record id is derived**: `HKDF(id_key, "settings")`, its 16
  bytes rendered as a **version-4 UUID** — version and variant bits pinned
  per RFC 9562 §4.4, exactly as any v4 generator treats its randomness. The
  `id_key` is the account's own, generated once and never rotated
  ([ADR-0020](0020-key-management.md)), so the entry point does not move when
  the encryption key does. Any client holding the keyring computes it;
  nothing is stored and nothing is looked up, so a device joining years later
  derives the same id as the one that created it.

  The v4 shape is load-bearing rather than decorative. Every other record id
  is a random v4, so a derived id of any other form is a landmark by shape
  even though its value is unpredictable — and a landmark by shape defeats
  this decision as thoroughly as the constant it rejected. Because the format
  is a cross-client contract, it is written out in `record_ids.dart` rather
  than delegated to a UUID library, so a client in another language can
  reproduce it byte for byte.

**A record id on the wire is a lowercase v4 UUID.** That is part of the
contract, not an implementation accident, and both sides enforce it: the
client refuses a malformed id at `SnapshotQueue`, the single point every
record passes through, and the server rejects a non-conforming `recordId` on
push. The client half is a plain check rather than an assert, so it survives
into release builds. A v4 carries 122 bits of payload, which is
room for any id scheme this project could later want — including derived or
encrypted ids, which are 16 bytes formatted the same way — so pinning the
shape costs no future flexibility. Changing it later is a versioned wire
change, deliberately.

Enforcement is on **push only**. Reads and purges stay permissive, because a
record already stored under some other id has to remain fetchable and, above
all, removable; validating those paths would strand exactly the rows the rule
exists to keep out.

What this enforcement is *not* is a defence against a hostile client. It is
syntactic, so a client set on marking a record can push a constant that
satisfies it perfectly; and the only client that can write to an account is
one already holding that account's token. It catches the accident — our own
future bug — loudly instead of storing it silently. The guarantee itself is
built client-side, where the ids are generated. See
[`doc/security.md`](../security.md).

Bootstrap becomes: derive the settings id → fetch it → read the labels record
id from inside it → fetch that → render the shell → stream the rest.

**Why derive rather than use a constant.** The concrete confidentiality gain
is small: settings is a near-constant-size pointer record that every account
has, and an observing host identifies it by traffic pattern regardless. The
reason is structural — it keeps **"no record id is special"** true as an
invariant. A constant is a landmark, and landmarks accrete: the next feature
copies the pattern, and eventually the server holds a map of the data model
even though every payload is opaque. See [`doc/security.md`](../security.md)
for what this does and does not defend against.

The **labels record id is random per account** and appears only inside the
encrypted settings payload. That is the id actually worth hiding, because its
size correlates with how many labels the account has.

## The labels record

One record holds every label, rather than one record per label. A label set
is tiny (20 labels ≈ 1 KB), so rewriting it on a rename is free, and one
record means no discovery problem — there is nothing to enumerate.

It is a **map from id to entry**, a CRDT map document, so two devices'
edits **merge** rather than overwrite:

```
merge(a, b) = union by id; per id, one register — the later writer by
              Lamport clock, the peer id breaking a tie
```

Union by id, last-writer-wins per entry. Two devices creating labels
concurrently produce different ids, so **both survive** — which is the
clobbering that a single last-write-wins blob would cause, and the
reason the set is a map rather than one register.

An entry is in exactly one of four states:

| State | Meaning |
|---|---|
| `active(name)` | a normal label |
| `trashed(name)` | in the trash, reversible, no notes touched |
| `merged(id)` | an alias; resolves to another entry |
| `purged` | bare id; the name is gone everywhere |

**An id always resolves.** That is the point of the shape: there is no
"missing label" state to confuse with a bug, ever, so a note may hold a
reference to a label that no longer exists without anything being wrong.

Entries are never dropped merely because they are trashed or merged — the
merge function would resurrect them from any device holding an older copy.
Persistence is a requirement of the algorithm, not a convenience.

**Where a rebuild meets a label, its name and its state merge one by
one.** A rename, a trash and a restore each cut the record, and an exit
flush that may not seal a checkpoint holds such a record back for the
next pass rather than send the edit as a delta
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
r14). So when two devices change one label before either syncs, the
device that syncs later rebuilds on the other's cut and writes its own
entry back.
It writes neither whole entry. Measured against the entry it started
from — the one it held where it last agreed with the cut — the state
takes this device's value if this device changed it, the cut's
otherwise, and the name does the same (r6, r7):

| Started from | This device | The cut | Written |
|---|---|---|---|
| `active(errands)` | `active(chores)` | `trashed(errands)` | `trashed(chores)` |
| `active(errands)` | `trashed(errands)` | `active(chores)` | `trashed(chores)` |
| `active(errands)` | `active(chores)` | `active(tasks)` | `active(chores)` |
| `active(errands)` | `trashed(chores)` | `active(errands)` | `trashed(chores)` |
| `trashed(errands)` | `active(errands)` | `trashed(errands)` | `active(errands)` |
| `trashed(errands)` | `active(errands)` | `active(tasks)` | `active(tasks)` |

So a label renamed on one device and trashed on another ends in the
trash under the typed name in either sync order, and a restore brings
that name back. A device's own change survives a cut that left the label
as the device found it. Which of two typed names survives a rename
against a rename follows the later sync, as in Keep. Anything but an
active or trashed entry on all three sides — a `merged` or `purged` one,
an entry created since — is written back whole, and a purge stays final.

## Deleting a label

Three tiers, mirroring how notes already work:

1. **Trash** — `trashed(name)`. Instant, reversible, no note touched. It
   cuts the record as a rename does, so a rename made at once on another
   device meets it in a rebuild (above).
2. **Delete** — the entry becomes `purged`: the name is gone from the server,
   from every device and from history — the record's history is cut by that
   write
   ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)), so
   no stored row of it holds the name — and the purge is final: a marker
   nothing clears keeps a concurrent rename from bringing the label back.
   The id is stripped from every note
   carrying it, including a note another device put it on before that
   device had pulled the purge: whichever device holds both takes it off
   after its pull, and a device that knows the purge puts it on no note.
   This is the expensive rewrite, done because the user asked for it: once
   where the purge is made, and again only where a pull brings a key that
   strip never saw.
3. *(vestigial)* dropping the bare marker too, gated on every active device
   having synced past it. At ~16 bytes per dead label this is unlikely ever
   to be worth building.

Delete is called *delete* and it deletes: what survives is an opaque id
meaning "something was here". Fully removing the entry at step 2 was
considered and rejected — it would require gating on all-devices-synced, and
an interrupted run would leave notes pointing at nothing, which is the
bug-shaped state the four-state design exists to prevent.

## Same-named labels merge by alias, not by rewriting notes

Two offline devices both creating "work" produce two ids with one visible
name. The loser becomes `merged(<winner id>)`; notes are **not** rewritten.
Resolution follows the chain transitively and path-compresses.

Rewriting every note referencing the loser would be an n+1 write for a
cosmetic gain, so the labels domain absorbs it instead.

## No cleanup-on-write hook

Normalising a note's label ids when it is saved was considered — amortising
the rewrite into a write that is happening anyway — and rejected:

- **Resolution is mandatory regardless.** Filtering by label compares ids, so
  either side skipping alias resolution silently misses notes. Normalising
  would only mean fewer ids need resolving: an optimisation on a map lookup.
- **It would inject changes the user did not make into retained history.**
  Edit a title, and the stored label ids change too; a history diff would
  show label edits nobody performed. Against
  [ADR-0016](0016-snapshot-cadence-and-retention.md)'s premise that every
  retained version is one a user could meaningfully look at, that is a cost.
- **Merges are rare**, arising only from concurrent offline creation.

Intake stays dumb for the same family of reasons: `applyRemote` stores what
arrived and normalises nothing, so local state never silently diverges from
the record it came from.

**Stripping a purged id after a pull is not that hook.** It rides on no
save of the user's and resolves no alias; it finishes a deletion the user
asked for, on a note that carries an id ending at a purge and on no other.
Nor does it make intake clever: it is a write of its own, made after what
arrived is stored and sent like any edit, so every device converges on the
same note rather than each holding a private correction.

**The principle, with its counterweight**, since this will come up again for
attachment GC: *amortise batch mutation into writes that are already
happening — unless doing so injects invisible changes into retained history.*

## Cost accepted

- `select` in psql carries a record-id predicate; the schema no longer
  documents the domain.
- Every record pays append-plus-compaction, including ones with no history
  requirement.
- Bootstrap needs two round trips before the first render.
- A note may reference a label id that resolves through an alias chain, so
  every label comparison must go through `resolve()`.

## To change

Splitting back into semantic tables is a one-way privacy decision — the
server would learn the shape of the data model permanently. Do not reach for
it to make ad-hoc SQL nicer; build the decrypting replica instead.

## Revisions

- **2026-10-18** — A label renamed on one device and trashed on another
  ends trashed under the typed name (`B235`; the maintainer's calls in
  `RFC016` and `RFC024`, r6). One register per entry cannot give that: it
  keeps one device's whole entry, and where the two writes carry the
  same Lamport count the peer id picks which. So a trash, a restore and a
  create that brings a trashed label back cut the labels record, as a
  rename does, an exit flush holds a record owing a cut back rather than
  send it as a delta
  ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  r14), and where the rebuild meets a label its name and state merge one by one
  against the entry this device started from (r7), as "The labels
  record" says. The merge of an adopted record has no common version to
  start from and writes each entry whole.

- **2026-10-07** — A record's delete names the `seq` its device applied,
  and is refused over a newer row (`B182`). `DELETE /sync/records/{recordId}`
  carries `applied_seq`, the newest row of the record its device holds
  with nothing unread below it, and is refused `record_changed` while
  the record has a live row above it; the device then fetches the
  record back. It is the one write that names a position, and the
  reasoning in "Why uniform append-only" does not reach it: every other
  write merges, so a stale one converges and refusing it would detect a
  conflict the merge resolves; a delete merges nothing and destroys
  every row, so a stale one destroys a change its device never saw — a
  restore made on another device. The server compares sequence numbers
  it already holds and reads nothing of the record (ADR-0001); the
  number is used by the call and stored nowhere (ADR-0012). No push
  names a `seq` it supersedes (ADR-0027).

- **2026-09-23** — The strip reaches a key put on concurrently (`B090`).
  A note's labels are an add-wins set whose every add is a fresh key
  ([ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md)), and a purge
  strips the keys its device has seen. An add, or an undo restoring one,
  made on a device that had not pulled the purge carries a key that strip
  never saw, so it survived the merge and the deletion the user asked for
  was left unfinished on that note — an id resolving to nothing, on the
  wire indefinitely. The strip therefore also runs after a pull, on
  whichever device holds both the purge and the key, keyed on the labels
  record's purges (an alias whose chain ends at one included), and a
  device that knows the purge refuses to put the id on. The reasoning for
  a dumb intake and against a cleanup-on-write hook still holds and is
  said under that heading: the strip is a write of its own, on no save of
  the user's.

- **2026-09-17** — Deleting a label for good keeps its promise (`B037`):
  the write that purges it cuts the labels record's history
  ([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)), so
  no row the account keeps holds the name, and a marker nothing clears
  makes the purge final against a concurrent rename.

- **2026-09-17** — Labels, device names and the note are built as
  documents in the core (`F098`); the labels and devices records keep
  random ids, and a device whose record lost the settings pointer merges
  its entries into the one adopted.

- **2026-09-17** — Every record is a CRDT document (the maintainer's
  decision, [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)):
  a map document gives labels, settings and device names their per-entry
  merge, compaction behind a checkpoint bounds their rows, and no client
  purges a predecessor. The record's type is `type` in the sealed header;
  the settings record is built in the core (`F101`), labels and devices are
  `F098`'s.

- **2026-09-16** — [ADR-0011](0011-one-snapshot-per-note.md) is superseded by
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md), and
  the edge to it is dropped. What this record rested on there — a note is
  one record among the kinds, with no discriminator the server groups by —
  survives in ADR-0040, which refines this record for the one kind whose
  rows are now deltas.

- **2026-08-01** — Built on the client, which settled four things this
  decision left open.

  **The master key is a named constant, and the derivation is real.**
  `HKDF(master_key, "settings")`, as this decision then specified, is
  implemented (`core/crypto/hkdf.dart`, checked against RFC 5869's
  vectors); what does not exist is the key.
  `RecordIds.withPlaceholderMasterKey()` supplies a constant in its place, so
  **every account derives the same settings record id today**. The
  alternative — a well-known constant id, with the
  derivation deferred — was rejected: it would have left "no record id is
  special" broken in a way that later work would have to notice and undo.
  This way the invariant holds in the code and the only thing outstanding is
  the key input, which key management replaces in one line. The exposure is
  recorded in [`doc/security.md`](../security.md).

  **The kind is an enum, not a string.** Every payload carries `kind`, read
  through `RecordKind.fromWire`; an absent or unknown kind raises rather
  than defaulting to "note". A record this build cannot classify is skipped
  with a warning by the same rail that skips an unreadable payload, so a
  future record type is inert on an old client rather than misapplied.

  **Deleting a label goes through the trash tier, and says so.** The UI's
  "Delete" moves an entry to `trashed`, which hides it from the drawer, from
  the label list and from every note — no note is rewritten, and the ids
  they carry simply stop resolving to a name. The confirmation says what
  actually happens ("this hides it from all your notes... you can put it
  back") rather than borrowing Keep's wording for an operation this is not.
  Deleting for good is a second, separate step from a "Deleted labels"
  section, and *that* is where the irreversible warning belongs. The
  maintenance screen ADR-0018 imagined is that section; storage figures wait
  on the metrics endpoint ADR-0016 needs.

  **Two places where applying a record does queue a push**, against the
  general rule that intake never does. Both are conditional on a divergence
  and remove it, so they settle in one round instead of ping-ponging:

  - Two entries left sharing a visible name are collapsed into an alias.
    That duplicate is precisely what the alias mechanism exists to remove,
    and every device picks the same winner (older entry, ties by id) without
    talking to any other.
  - A settings record naming a *different* labels record id than this device
    was writing to causes the local label set to be pushed to the adopted
    id. Two devices creating their first label while both offline is the
    case; without this, whichever lost the settings race would strand every
    label it had created under an id nobody reads.

  Resolution is not memoised across changes: `LabelIndex` is an immutable
  snapshot that caches terminal entries within itself — which is the path
  compression this decision asked for — and is rebuilt whenever the label
  set changes.

  **A note's labels are a relation locally, not an array.** They first landed
  as a JSON column mirroring the payload, which was the wire format leaking
  one step inland and contradicted this decision's own counterweight — that
  the client keeps real semantic tables with real columns. `note_labels`
  replaced it, indexed by label, so "every note carrying this" is a query
  costing what it changes rather than a pass over every note in the account.

  SQLite *can* query a JSON array — `json_each` is a table-valued function —
  but it cannot index one; there is no `jsonb`/GIN equivalent, and an
  expression index only covers a fixed path, never array membership. So the
  column version was a scan with no way out of it.

  Note what normalising does **not** buy, since it is the obvious
  expectation: you still cannot join on `label_id = ?`. Stored ids are raw by
  design, so a filter is resolved to its alias set first and the query asks
  for `label_id in (…)`. The gain is an indexed lookup, not queryability.

  No order column. Labels are shown sorted by name, so a note's labels are a
  set; what a snapshot encodes is sorted by id, so a note whose labels did not
  change encodes identically every time rather than showing up as an edit
  nobody made.

- **2026-08-02** — Key management settled the derivation's input, and device
  names became a fourth kind.

  **The derivation keys off a dedicated `id_key`, not the encryption key.**
  `HKDF(master_key, "settings")` as originally specified would have coupled
  record identity to the encryption key, so rotating that key would move the
  account's entry point — the one id a fresh device can compute without asking
  the server. The keyring carries an `id_key` generated once and never rotated
  ([ADR-0020](0020-key-management.md)). The derivation and the v4 shaping are
  unchanged; only the input is, which is the single line
  `RecordIds.withPlaceholderMasterKey` always anticipated.

  **`devices` is a record kind.** A device's human-readable name is real
  personal data, so it is not a server column: it lives in a record, keyed by
  device id, and is therefore encrypted and synced by the mechanism that
  already exists ([ADR-0019](0019-api-keys-not-passwords.md)). It takes the
  labels record's shape exactly — a map merged by union with last-write-wins
  per entry — because it has the labels record's problem exactly: two devices
  renaming while offline must not clobber each other. Its id is random per
  account and reached through a second pointer in settings.

  The device list is then a join across the trust boundary: the server supplies
  identity, last-seen and which row is current, the record supplies names. An
  entry orphaned by a revocation is harmless, since the list is driven by
  server rows; the revoking device drops it opportunistically.

- **2026-08-02** — Built, and the placeholder is gone.

  `RecordIds` now takes the account's `id_key` from its keyring, so two
  accounts derive different settings record ids and the exposure the previous
  two entries recorded is closed. `RecordIds.withPlaceholderMasterKey` and the
  named constant behind it are deleted rather than left as a fallback: a
  stand-in that still compiles is a stand-in something will quietly use.

- **2026-08-05** — Two things this decision left in the sync layer move out
  of it, and an unknown kind stops being skipped.

  **The kind selects a domain, not a branch.**
  [ADR-0023](0023-records-route-to-their-domain.md) makes the payload's kind
  route the record to the feature that owns it, rather than to a case in
  `SyncRepository`. The wire is unchanged — the kind is still an enum inside
  the encrypted payload, read through `RecordKind.fromWire` — and so is
  everything about record ids. What changes is who applies the result.

  With it, the second of the *two places where applying a record does queue a
  push*, recorded in the 2026-08-01 revision, moves to where it belongs. A
  settings record naming a different labels record id still causes the local
  label set to be republished; that recovery is now the labels handler's,
  reached through the gateway when the address it owns is seen to have
  moved, rather than `_applySettings` reaching into labels. The rule
  and its reason are unchanged — the device that lost the settings race must
  not strand its labels under an id nobody reads — only its owner is. Device
  names merge by union for the same reason and had no such recovery at all;
  they get the identical one, from the same report. The first place, collapsing two entries that share a
  visible name, was already inside the labels domain.

  **The settings pointer map stays**, and it was reconsidered rather than
  assumed: encoding each record's id in its own payload would have removed
  the last reason for sync to consult settings, but prioritised bootstrap is
  built on those pointers, so a fresh device would have had to scan the log
  to find its label set. They are the enrolment entry point, and explicitly
  not a routing table.

  **An unknown kind is held, not skipped.** This revision made a record an
  older build cannot classify skip with a warning, so a later record type is
  inert rather than misapplied. Inert turned out to mean *lost*: the cursor
  is forward-only, so the upgrade that would understand the record never sees
  it. [ADR-0024](0024-unapplicable-records-are-quarantined.md) holds it
  instead, and the upgrade applies it. Not being misapplied — the property
  this revision actually wanted — is unaffected.

  The v4 shaping, the HKDF and the "no record id is special" invariant are
  untouched — which was the whole point of implementing the derivation before
  the key existed. The one-line replacement it anticipated turned out to be
  one line in `record_ids.dart` and one design decision elsewhere:
  `SettingsRepository` now takes a `RecordIds Function()` rather than a value,
  because the repositories are built at startup and the keys arrive at
  sign-in.

- **2026-08-09** — The payload envelope grew, and "a versioned wire change"
  stopped being a phrase without a mechanism.

  **The envelope carries its format and compatibility bounds.** Beside
  `kind`, every payload declares `format`, `minRead` and `minWrite`
  ([ADR-0026](0026-payload-format-versioning.md)), so a reader from another
  generation degrades deliberately instead of guessing. Inside the
  ciphertext, like `kind`, and for the same reason: the server must not
  learn it.

  **Every payload names its causal parent.** `parentChangeId` — the
  `client_change_id` of the version the edit was based on — travels in the
  payload, and conflict copies carry `forkedFrom`
  ([ADR-0027](0027-fork-detection-and-resolution.md)). To let a device map
  parents to versions, pull now exposes `client_change_id` per row: an
  additive DTO field, already a plaintext wire column the server dedupes
  on, so nothing new is revealed.

  **The API contract has a version of its own.** A `Keepclone-Api-Version`
  header on every request and a floor on `/server/info`
  ([ADR-0029](0029-api-version-negotiation.md)) — the client–server axis,
  distinct from the payload generation the server never sees.

- **2026-08-10** — A payload's *shape* went to the domain that owns it, and
  the 2026-08-05 entry above named the wrong owner for the republish.

  **A record's payload type lives in its own feature**, not in `sync/`
  ([ADR-0023](0023-records-route-to-their-domain.md)). The tell was
  `sync/domain/labels_snapshot.dart` importing `notes/domain/label_entry.dart`:
  the sync layer was carrying the shape of a label. It keeps the envelope —
  id, kind, opaque payload — which is all this decision ever gave it.

  **The republish is the labels handler's, not the labels domain's.** The
  entry above says the local set is republished by "the labels domain,
  observing the pointer it cares about". It is not: a domain that observes a
  settings pointer is a domain that knows record ids exist, which is the
  coupling being removed. The gateway sees that the address moved, tells
  the handler that owns it, and the labels handler decides it means
  republish. Same rule, same reason —
  whichever device lost the settings race must not strand its labels under
  an id nobody reads — and the observation never reaches the labels domain
  at all.

  **Device names get the same recovery.** A moved `devicesRecordId` strands
  this device's names exactly as a moved `labelsRecordId` strands its
  labels, and nothing handled that. It was an asymmetry of where the rule
  happened to be written, not a decision.

- **2026-08-11** — Prioritised bootstrap stops being sync's, and each domain
  says whether it is in it.

  "Fetch settings, then what it names" was a private method in `SyncEngine`.
  Two things were wrong with that. It is a **startup** sequence, not a
  property of syncing, and burying it below the record layer meant that the
  one fact worth reading — that the order exists because the second address
  is inside the first record — was reconstructed rather than stated. And the
  set of records it fetched was a list in the sync layer, which a domain
  added later would have to be remembered into.

  The sequence is now `AccountBootstrap`, at the composition layer, and it is
  two statements in order. **Sync keeps only the *when*:** it is the only
  layer that knows there is connectivity, so it runs the step before its
  first pull and again if it failed, through an interface (`BeforeFirstPull`)
  whose single method is handed a fetch-and-apply function and can do nothing
  else.

  **Membership is declared per kind, and cannot be skipped.** Each
  `RecordHandler` answers `RecordFetch` — `accountEntryPoint`,
  `afterEntryPoint`, or `withTheCursorScan` — as an abstract member with no
  default, so joining record-based sync means answering. Composition asserts
  exactly one kind claims the entry point, which is what makes the two-step
  order well defined rather than conventional.

  Two shapes were rejected on the way. A **fixpoint** — fetch every known
  address, repeat until nothing new appears — is correct and shorter, and it
  hides a dependency that is static, documented and one level deep, which is
  the opposite of what this decision is for. **`RecordKind` carrying the
  attribute** is the obvious chokepoint, and was rejected because the enum is
  the wire's vocabulary — its values are serialised — while whether a
  domain's state is wanted before the shell renders is that domain's
  property, for the same reason `keepsOnlyNewestVersion` sits on the handler
  ([ADR-0023](0023-records-route-to-their-domain.md)). The handler is the
  same chokepoint one step later and in the right layer.

  **Device names are now bootstrapped too.** They answer `afterEntryPoint`
  like the label set, which the old hard-coded pair omitted.

- **2026-08-11** — The note payload's trash field changed shape.

  `trashed: true` became `trashed_at`, an ISO-8601 stamp present only while
  the note is in the trash, because the retention period has to be measured
  from when it was trashed rather than from its last edit
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md), which carries the
  reasoning and the rule that **an absent `trashed_at` is a live note**).

  Recorded here because this decision owns what crosses the wire, and
  because of what the change is *not*: no envelope field moved, no kind was
  added, and nothing about record ids or the log changed. It is one field
  inside one kind's payload — the kind of change that
  [ADR-0026](0026-payload-format-versioning.md) will make a versioned event
  once the envelope it specifies is built and there is data written before
  it. Until then a payload shape can still change outright, and this is the
  last comfortable moment to do it.

  Note that the labels record's `trashed(name)` state is a different thing
  that shares a word: it is an entry state inside a merged set, not a note's,
  and it is untouched.
