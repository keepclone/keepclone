# ADR-0018: Records on the wire; notes, labels and settings are all records

- **Status:** Accepted
- **Decided:** 2026-08-01
- **Supersedes:** [ADR-0017](0017-labels-are-entities.md)
- **Refines:** [ADR-0011](0011-one-snapshot-per-note.md),
  [ADR-0012](0012-blind-append-only-log.md)
- **Detail:** [`doc/architecture.md`](../architecture.md),
  [`doc/security.md`](../security.md)

The sync log stores **records**: an opaque id and an opaque blob. A note is a
record. The account's labels are a record. The account's settings are a
record. The server has exactly one concept and cannot tell them apart.

The **kind lives inside the encrypted payload**. Nothing on the row says what
it is.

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
  anyone being told it happened.

The legibility cost is paid down directly: a client **purges the predecessor
in the same flush that pushes a new version** of a mutable-shaped record, so
the steady state is exactly one row per record. It looks like a mutable
entity because in practice it is one; the append underneath shows only
between push and purge.

## Finding records without downloading everything

`pull` is a cursor scan, so a fresh device would otherwise decrypt the whole
account before it could render anything. Two pieces fix that:

- **`POST /sync/records:fetch`** takes a list of ids. Blind, and it is what
  makes prioritised bootstrap possible at all — a well-known id is useless
  without random access.
- **The settings record id is derived**: `HKDF(master_key, "settings")`. Any
  client with the key computes it; nothing is stored and nothing is looked
  up, so a device joining years later derives the same id as the one that
  created it.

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

It is a **map from id to entry**, and a client **merges** it on apply rather
than overwriting:

```
merge(a, b) = union by id; per id, take the entry with the higher updatedAt
```

Union by id, last-write-wins per entry. Two devices creating labels
concurrently produce different ids, so **both survive** — which is the
clobbering that a single last-write-wins blob would have caused, and the
reason this is not simply an LWW payload like a note.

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

## Deleting a label

Three tiers, mirroring how notes already work:

1. **Trash** — `trashed(name)`. Free, instant, reversible, no note touched.
2. **Delete** — the entry becomes `purged`: the name is gone from the server,
   from every device and from history, and the id is stripped from every note
   carrying it. This is the expensive rewrite, done once, because the user
   asked for it.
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

**The principle, with its counterweight**, since this will come up again for
attachment GC: *amortise batch mutation into writes that are already
happening — unless doing so injects invisible changes into retained history.*

## Cost accepted

- `select` in psql carries a record-id predicate; the schema no longer
  documents the domain.
- Every kind pays append-plus-purge, including ones with no history
  requirement.
- Bootstrap needs two round trips before the first render.
- A note may reference a label id that resolves through an alias chain, so
  every label comparison must go through `resolve()`.

## To change

Splitting back into semantic tables is a one-way privacy decision — the
server would learn the shape of the data model permanently. Do not reach for
it to make ad-hoc SQL nicer; build the decrypting replica instead.
