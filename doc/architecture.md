# Architecture

How keepclone works as a system: the data model, the sync protocol, and the
properties that hold them together. Described **once, here**, because every
one of these decisions spans both sides of the wire.

Component-local detail lives next to the code:

- [`frontend/doc/architecture.md`](../frontend/doc/architecture.md) — Flutter
  layering, the editor, state management
- [`backend/doc/architecture.md`](../backend/doc/architecture.md) — Spring
  layering, persistence styles, deployment
- [`doc/adr/`](adr/) — the decisions, and why they were made
- [`doc/prototype.md`](prototype.md) — product scope and what is out of it
- [`doc/security.md`](security.md) — what the server can and cannot learn

> **Implementation status.** Both sides implement this, end to end: a note
> edited on one device reaches another and is applied there.
> [What is not built yet](#what-is-not-built-yet) lists what remains.

## The shape of the thing

A note is **one row per version**, and the server cannot read any of them.

```
device A  --push-->  [ append, assign seq ]  --ack(seq range)-->  device A
device B  --pull(cursor)-->  [ rows after cursor ]  ------------>  device B
```

That is the entire protocol. Everything below is a consequence.

### One note, one snapshot

A note syncs as a single snapshot carrying both its metadata (title,
pinned, archived, labels, rank, `trashed_at`) and its document content
([ADR-0011](adr/0011-one-snapshot-per-note.md)).

The client still separates Note from Document as a UI and state boundary —
the notes list reads note state without touching document blobs, and
`EditorSession` owns the document. **That split is local and does not exist
on the wire.** Anyone tempted to "fix" the inconsistency should read
ADR-0011 first; it is deliberate.

Snapshots, not editor operations: an operation only means something against
the exact document state that produced it, and reconciling two devices'
operations is OT or a CRDT — deferred
([ADR-0002](adr/0002-notes-sync-as-whole-snapshots.md)). AppFlowy
transactions stay local, driving undo/redo and telling the repository *when*
to queue.

### Everything is a record

A note is a record. The account's labels are a record. Its settings are a
record, and so are its device names. The server has **one** concept — an
opaque id and an opaque blob — and the *kind lives inside the encrypted
payload*, so it cannot tell them apart
([ADR-0018](adr/0018-records-on-the-wire.md)).

Opaque, but not shapeless: a record id is a lowercase v4 UUID, so that no id
stands out from the rest. The client rejects anything else where records
enter the sync queue, in every build mode, and the server rejects a
non-conforming id on push — reads and purges stay permissive, so nothing
already stored can become unreachable. It is a tripwire against our own bugs
rather than a defence against a hostile client;
[`doc/security.md`](security.md) says why.

Inside the ciphertext, every payload carries a small envelope beside its
content: `kind` (which domain owns it), `format` with `min_read`/`min_write`
(which payload generation wrote it and how an older reader may treat it,
[ADR-0026](adr/0026-payload-format-versioning.md)), and `parent_change_id`
(the version this edit was based on,
[ADR-0027](adr/0027-fork-detection-and-resolution.md)). **The format
generation is one project-wide integer, currently 1**; it bumps only on a
change that breaks decoding, additive changes ride the round-trip rule
instead, and the bump is recorded here and in ADR-0026. The server sees
none of these fields, deliberately. The client–server contract is versioned
separately: a `Keepclone-Api-Version` header on every request, with the floor
on `/server/info` ([ADR-0029](adr/0029-api-version-negotiation.md)).

**That floor is enforced per request, before authentication.** A client
below it — or one declaring nothing, which is every build that predates the
header — gets **426** naming `min_api_version` and `api_version`, so it can
say *update the app* rather than *something went wrong*. Two paths are
exempt: `/server/info`, because enforcing the floor on the endpoint that
carries the explanation would lock out the client that needs it, and
`/actuator/health`, because a liveness probe is the operator's business and
not a client's. The floor is `keepclone.server.api.min-version`, default 1,
and raising it is how a self-hosted operator retires a broken build without
touching devices. The client checks it once before enrolment and stops its
sync loop if one arrives mid-session — below-floor is a stop, never a retry,
and it blames no queued row.

The three format fields are **required on every payload**, from the first
release, so that "absent" never has to be given a meaning: a payload without
them is malformed and is held rather than guessed at. A reader compares them
against the generation its decoders for *that kind* were written for and
lands on one of four rungs — apply natively, apply and carry the writer's
unknown fields through the next edit, apply read-only with the record's
outbox frozen, or hold and wait for the app upgrade. What each rung costs and
why is [ADR-0026](adr/0026-payload-format-versioning.md); how the client does
it is in [`frontend/doc/architecture.md`](../frontend/doc/architecture.md).
**The hold is the only warning** — devices do not announce their generations
to each other, for the reason recorded in that ADR's revisions — so a held
record names itself and its remedy, and the sync-status surface presents it.

The client is not so abstract: it keeps real `notes`, `documents`, `labels`,
`note_labels` and `settings` tables, with a note's labels as an ordinary
relation. The record view exists only at the wire boundary, which is the only
place that must not understand anything — a note's labels are an array inside
its payload there, and nowhere else.

### The log

```sql
seq, account_id, record_id, content_json, deleted, client_change_id
```

Six columns, and the server's knowledge of a record is exhausted by its
identity and its approximate size
([ADR-0012](adr/0012-blind-append-only-log.md)).

- **`seq` is per-account**, allocated by a counter on `accounts` under the
  account's advisory lock. Per-account because a server-wide sequence leaks
  total activity; a counter rather than a Postgres sequence because a
  counter rolls back with its transaction, so no committed row's `seq` is
  ever reused and allocation stays contiguous.
- **No device id.** Echo suppression is the client's job (see below), and
  `client_change_id` is a client-generated UUID, so idempotency does not
  need to be qualified per device.
- **No timestamps.** Order comes from `seq`. A per-write timestamp is a
  precise activity timeline and buys nothing the design needs. Times the UI
  wants travel inside the payload.

### Content is opaque

Everything leaves the device in an envelope — `{"v":1,"enc":"aead-1",…}`,
written by `SyncCodec` — and the server stores it without opening it
([ADR-0001](adr/0001-server-never-reads-note-content.md)). Every account is
encrypted, with no switch and no per-note choice
([ADR-0005](adr/0005-end-to-end-encryption-is-always-on.md)); the format and
the key hierarchy are specified in [`doc/encryption.md`](encryption.md).

That the codec is the *only* thing that changed to get here is the point of
the envelope: the server stores the same opaque string it always did, and the
one interface change on the client was passing the record id in, because it is
bound as additional authenticated data.

`enc: "none"` remains a legal value and older records still open, but nothing
writes them. Readable server-side data therefore comes from a **decrypting
replica** — which is just another device — rather than from a mode in the app.

### Finding records without reading everything

`pull` is a cursor scan, so a fresh device would otherwise decrypt a whole
account before rendering anything. `POST /sync/records:fetch` takes a list of
ids, and the settings record's id is **derived** — `HKDF(id_key, "settings")`,
rendered as a version-4 UUID — so any client computes it without a lookup, and
it is shaped like every other id in the account.

Bootstrap: derive the settings id → fetch it → read the labels record id from
inside it → fetch that → render the shell → stream the rest. The labels
record id is random per account and appears only inside encrypted settings,
which is the id actually worth hiding.

The `id_key` is generated once per account and **never rotates**
([ADR-0020](adr/0020-key-management.md)) — deriving from a key that could
change would move the account's entry point. It comes from the account's
keyring, so two accounts derive different settings ids. What that does and
does not expose is in [`doc/security.md`](security.md).

### Kinds

Every payload names its own kind — `note`, `labels`, `settings`, `devices` —
and that is the only thing that says what a record is. A payload with no kind,
or one this build does not recognise, is **held** rather than guessed at, so a
record type added later waits on an older client instead of being applied as
the wrong thing.

Held, not skipped, because the cursor is forward-only: a record passed over is
a record lost, and the upgrade that would understand it never sees it again
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)). The kind also
selects the feature that owns the record — in both directions, through one
gateway — rather than a branch in the sync layer
([ADR-0023](adr/0023-records-route-to-their-domain.md)). Both are built.

**Device names are a record** for the same reason everything else is: a name
like "work laptop" is personal data, so the server never sees one. The devices
screen joins what the server knows (identity, last seen, which row is this
device) to what only the account can read (the names). Like labels, the record
is a map merged per entry, because two devices renaming while offline must not
clobber each other.

### Settings

The pointer record, and the account's own two settings: where the label set
lives, where device names live, whether the recovery kit has been saved, how
long a trashed note is kept (`trash_window_days`, 7 by default) and how long
a record stays quiet before its snapshot is taken
(`snapshot_cadence_seconds`, 5 by default). Each pointer is **absent until
the thing it points at exists**, and each setting is absent until somebody
changes it; a snapshot that omits a field leaves this device's own alone
rather than clearing it — so a build predating one cannot delete the
account's pointers or reset its settings.

**The record is still not written until something changes it.** Reading a
setting returns the default over a missing row and writes nothing, and
choosing the value already in force writes nothing either — an account that
has only ever looked at the settings screen still has no settings record. A
record every account holds from its first moment would be its lowest
surviving sequence, and the easiest one on the server to point at
([`doc/security.md`](security.md)).

**The theme is deliberately not here.** Light, dark or follow-the-system is a
property of the device, as Keep has it: a phone can be dark while a desktop
is light, and forcing one device into the other's theme is the wrong
behaviour. It lives in the client's local key/value storage, appears in no
payload, and survives signing out — this record is scoped to *the account's*
settings ([ADR-0018](adr/0018-records-on-the-wire.md)).

**`recovery_kit_saved` only ever goes false → true**, and is the one field in
any record that does not last-write-wins. It records an *answer* — nothing can
verify that a kit reached a safe place — so it belongs to the account rather
than to a device, which is why it rides here instead of in local state:
answering on one device stops the prompt on all of them. Making it monotonic
is what stops an older snapshot, arriving after a device answered but before
it pushed, from reopening a question the user already settled. Nothing in the
app un-saves a kit, so there is no case the OR gets wrong.

### Labels

One record holds the whole label set, as a map from id to entry, and clients
**merge** rather than overwrite it: union by id, last-write-wins per entry.
Two devices creating labels concurrently produce different ids, so both
survive.

An entry is `active(name)`, `trashed(name)`, `merged(<id>)` or `purged`, so
**an id always resolves** — there is no missing-label state to mistake for a
bug. Notes reference labels by id, which is what makes renaming one small
write rather than a rewrite of every note carrying it.

Deleting a label is two steps. **Trashing** hides it from the drawer, the
label list and every note without rewriting a single one — the ids they hold
simply stop resolving to a name, which is exactly what makes it reversible.
**Deleting it for good** turns the entry into a bare `purged` marker and
strips the id from every note carrying it, aliases included; that is the
expensive rewrite, done once, because the user asked for it.

## The sync loop

```
SyncEngine.flush()
  1. replay held        -> retry what earlier passes could not apply
  2. pull to drain      -> apply remote snapshots, or hold them, persist cursor
  3. gate the outbox    -> hold rows that must not push, with a reason
  4. push queued        -> ack returns the seq range the push occupied
  5. advance cursor     -> if firstSeq == cursor + 1
```

**Pull before push.** A device that has not caught up will otherwise ship a
stale body inside its next metadata write and revert someone else's typing.
This ordering is load-bearing, not tidiness.

**A record that cannot be applied is held, not skipped**
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)). A payload
this device cannot open — no keyring yet, a scheme it does not implement —
and one it can open but cannot read — a kind or a field a later release
added — are both kept in a quarantine keyed by `seq`, with the record frozen
in both directions until the hold clears. Every flush retries them before it
pulls, which is what makes a keyring arriving or a version being installed
repair the account without anyone pressing anything. A failure that is *not*
a poison record — a full disk, a corrupt database — aborts the flush
instead, because retrying the same record is the right behaviour for a
broken device.

**The gate** ([ADR-0028](adr/0028-outbox-gate.md)) releases a record's
queued rows or holds them with a typed reason: `conflict` (its parent is no
longer the record's head,
[ADR-0027](adr/0027-fork-detection-and-resolution.md)),
`rejected-permanently` (the server said never — one poison row must not
wedge the rest), `frozen-by-quarantine` (the record has a version this
device could not read,
[ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)),
`frozen-by-owning-domain` (its domain is holding a version it read
perfectly well — a note with a live editor and an unassembled edit,
[ADR-0030](adr/0030-versions-arriving-under-a-live-editor.md)), or
`needs-a-newer-writer`, the read-only rung of the format ladder
([ADR-0026](adr/0026-payload-format-versioning.md)).

**Four of the five are recomputed on every pass** from the facts that
cause them, so a keyring that arrived or an app that was upgraded releases
the rows without anything having to remember it.
`rejected-permanently` is the exception: nothing this device can observe
changes the server's answer, so the row waits until a newer version of the
same record is delivered — which supersedes it, since a snapshot is the
whole record — or until a retry re-assembles that record from the domain
tables. Held depth and reasons are readable state, because a gate nobody
can see is a silent drop with extra steps — read as an aggregate by the app
bar's icon, and per record by the screen behind it, which names each held
row and each quarantined version, offers the retry where one can work, and
carries a copyable detail with no payload in it
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md) §9). What it
never offers is a discard: the engine already drops a held row the moment a
newer version of the same record is delivered, and the retry is the safe
superset of doing it by hand — it drops every held row for the record and
re-assembles it from the domain tables, where a manual discard could only
cancel an undelivered edit while the icon went green over a stale server
copy.

**The last two freeze the record identically and mean opposite things**,
which is why they are two words. Everything else the gate withholds a row
for is something gone wrong; a record its owning domain is holding is the
user typing. So that row alone is not an attention state — it is an edit
waiting, counted as one, and reported in the editor of the note it belongs
to and nowhere else. Where a record is both, the quarantine is what the row
records: the remedy outranks the reassurance.

**Every payload names the version its edit started from**, as
`parent_change_id` in the envelope beside the kind, and every device
remembers each record's current head — the `seq` and the change id of the
newest version it knows the server holds. A queued row whose parent is
neither one of this device's own queued change ids nor that head is a fork,
and it does not go out as it stands.

**A fork is resolved per record, not per row.** A device that edited offline
leaves a chain of versions for one record, and only the chain's first row is
a fork by that rule — but pushing the rest would put the local branch on the
account's record all the same. So the whole branch leaves the outbox
together and the domain is handed its newest payload. A forked note keeps
both sides: the pulled version stays the note, and that newest payload
becomes a conflict copy — a new record, a root, whose `forkedFrom` points at
the shared base, with its pre-fork history referenced rather than
duplicated. Merge-kinds re-assemble instead, and settings proceeds.

**Inbound, a version whose parent is not the head it supersedes is applied
anyway** and the anomaly is reported: `seq` order is the wire contract, the
pusher was a client without the gate, and the overwritten side is in
retained history.

**A record is flushed before an arriving version is applied to it**
([ADR-0030](adr/0030-versions-arriving-under-a-live-editor.md)). A snapshot
is assembled from the domain tables when the edits stop, so between a change
and its flush the edit exists only in those tables — and applying over them
would destroy it where no outbox rule can see it. Flushing first turns it
into a queued row, which the gate can resolve.

**A note with a live editor is the exception, because a live editor is a
writer.** While its session holds an unassembled edit the arriving version
is *held* — kept durably, not applied — since applying it would only be
overwritten by the next keystroke, and reloading the editor would delete
text under a cursor. **A held note is frozen in both directions**: its
queued rows stay put too, because a snapshot assembled without the version
this device is waiting on would overwrite that version on the way out. When
the session ends, the held version becomes the note and the text that was on
screen becomes the conflict copy, taking the note's queued rows out of the
outbox with it. A session with nothing unassembled applies and reloads
normally, so a note being read stays live. Keep-both is one resolution with
two triggers: the gate for a queued row, a closing session for a held
version.

**A push is atomic per record, and preserves the batch's order.** The server
groups a batch by record and rejects a group whole if any snapshot in it is
invalid, storing the rest and naming what it refused — a 200 carrying
`rejected: [{client_change_id, field, reason}]`, since part of the request
succeeded ([ADR-0012](adr/0012-blind-append-only-log.md)). So a record the
server will never accept — one over the size ceiling — costs that record its
delivery and costs no other record anything. Per record rather than per
snapshot, so a version chain is never half stored. The batch is walked once
in the order it arrived and refused records are stepped over, so request
order becomes `seq` order exactly, interleaved records included. The client
deletes only the rows the ack named: on this contract "the push succeeded"
is no longer a single fact.

**Echo suppression without a device id.** After pushing, a client may skip
straight past its own writes when the returned range starts exactly where
its cursor ended — proof that nobody interleaved. When someone did, the
client falls back to pulling normally and drops the sequences the ack told
it were its own. Contiguous allocation is what makes that test exact rather
than merely probable.

**Convergence** needs no server-side merge: every device applies the same
rows in the same order, so replicas agree. Concurrent edits to one note
fork, and the fork is caught at the outbox gate before the stale side can
push — both sides are kept
([ADR-0027](adr/0027-fork-detection-and-resolution.md)). The wire stays
linear per record: a fork never reaches the server, which is what lets a
blind server hand out "newest version" and stay right.

**A device that rejoins starts the log over.** Enrolling into the account
the local database is already bound to can only mean the device was signed
out of it — revoked, or idle past the threshold — and while it was gone the
server dropped its cursor, so tombstone collection stopped waiting for it
([ADR-0003](adr/0003-opaque-per-device-tokens.md)). Its pull position is
therefore worth nothing: tombstones above it may already be collected, and
no later pull would mention the notes they deleted. It forgets the position
and re-reads from the start, which is idempotent.

**The re-read applies nothing it has applied before.** A version at or below
a record's head is where the local tables came from, so re-applying it says
nothing new — and it would overwrite an edit this device has not delivered
yet, which lives in exactly those tables. That overwrite is why a device
with work outstanding used to keep its position instead. Everything the
re-read exists for is above the head by definition, tombstones included.

**And what the re-read did not mention, the account has deleted.** A purge
takes every version of a record, and the tombstone that announced it is
collected once every device has passed it — which for a device that was gone
means without it. So absence is the only evidence there is, and a device that
rejoined subtracts one set from another between the pull and the push: the
records it knows the account had, minus the records the re-read delivered.
What is left is gone ([ADR-0013](adr/0013-deletion-via-tombstone-and-purge.md)).

Most of those are notes it had only read, and they simply go — keeping one
would leave a note on screen that exists nowhere else, which is the whole
reason a rejoining device re-reads at all. The ones it *edited* are the case
with something to rescue: pushing that edit under its old id would quietly
undo the delete, so the edit becomes a note of its own under a new id. An
edit that was itself a trashing agrees with the account and is dropped with
it. Only notes are ever resolved this way — a record of another kind missing
from the log is not a deletion to act on
([ADR-0027](adr/0027-fork-detection-and-resolution.md) §3).

The pass runs only on a reading that reached the end, and until one does the
device pushes nothing at all: an edit released on a partial reading could
resurrect a note it cannot yet see is gone.

**The loop runs in the foreground only.** There is no background sync: a
device syncs while its app is open, plus a best-effort push as the app
leaves ([ADR-0021](adr/0021-foreground-sync-and-best-effort-delivery.md)).
Two things follow that are easy to trip over. A device's cursor advances
only when someone opens it, so tombstone collection runs at the pace people
use their least-used device. And the two directions are not symmetric under
a locked keyring: pulling stores ciphertext and needs no key, while pushing
must seal and therefore needs one.

## Deletion

Two stages, easy to confuse
([ADR-0013](adr/0013-deletion-via-tombstone-and-purge.md)):

**Trashing** is an ordinary snapshot with `trashed_at` inside the payload —
*when* the note was trashed, not merely that it was. The server learns
nothing special, every device picks it up through normal sync, and restoring
during the trash window (7 days by default, a setting in the settings record)
clears the stamp and keeps the note's full history.

Trashing is also what **discarding** an empty note is. Backing out of a note
that was just created and never written in puts it in the trash and says so,
the way Keep does; it is a client behaviour with no mechanism of its own,
because the snapshot it produces is an ordinary trashed one that converges
and is purged like any other.

The window runs from that stamp, and this is a place to be careful: every
device runs its own timer, so the clock has to be a property of the note that
they all read out of the same snapshot. `updated_at` looks like it would do
and does not — it means *last edited*, so unlinking a label from a trashed
note, or the rewrite that deleting a label for good forces, would quietly
grant it another seven days. **A payload with no `trashed_at` is a live
note**; absence is the only way a live note is expressed, so nothing else is
read into it.

**Purging** happens when a client observes the window has elapsed.
`DELETE /sync/records/{recordId}` drops every row and writes a tombstone —
`deleted = true`, no content — in one transaction. The tombstone goes once
every active device's cursor is past it, which is why an inactive device is
eventually signed out ([ADR-0003](adr/0003-opaque-per-device-tokens.md)):
otherwise a phone in a drawer pins every tombstone forever.

Correctness never depends on the purge running. Deletion converges through
the trashed snapshot; the purge is garbage collection. That is also what
makes the window safe to change: between one device shortening it and another
pulling the settings record, the two disagree about when a note comes due,
and nothing rests on their agreeing. Shortening asks first, naming how many
trashed notes the new window has already expired.

**Resurrection.** A device offline past the trash window with an unpushed
edit will otherwise bring the note back. On reconnect the client pushes
edits for notes the fresh pull still knows about and re-creates the rest
under new UUIDs — never silently discarding them, never silently undoing a
delete. It restores rather than asking, and says afterwards how many notes
it affected: what it would be asking about is a choice this decision has
already made either way, and a modal in front of someone who has just signed
back in would leave the edits in limbo until they answered. See the rejoin
paragraphs under Sync for how the pass decides which is which.

## History

Every retained snapshot of a *note* stays until the user removes it. Records
with no history requirement — settings, labels — are different: the client
purges the predecessor in the same flush that pushes a new version, so their
steady state is one row. There is no supersession compaction: the server cannot read a version, and "which one
mattered" is a judgement only the user can make
([ADR-0016](adr/0016-snapshot-cadence-and-retention.md)).

A snapshot is queued after 5 seconds of quiet — the account's cadence
setting, and its default — and immediately when a dirty
note is closed — the close-triggered version is the one a user would
recognise as "what I wrote"; the debounced ones are backups and the vehicle
for near-live sync. A third trigger covers the app leaving the foreground,
and the schedule itself is stored client-side so a process the system kills
inside the debounce window resumes owing that version rather than losing it.

| Endpoint | Purpose |
|---|---|
| `DELETE /sync/records/{recordId}` | whole record: all rows plus tombstone |
| `POST /sync/snapshots:purge` | specific versions: `{"seqs": [...]}` |

Both are atomic server-side, so a client crash cannot leave a half-deleted
note. `seq` is unique within an authenticated account, so the purge body
carries no note id. The server refuses to delete the highest `seq` for any
note, which makes "a buggy client deletes a note's only content"
structurally impossible.

## Ordering and attachments

**Order** is a lexicographic rank string in the note's metadata, so the
server never learns it, and inserting between two notes rewrites one note
rather than the tail — which matters because every reorder rewrites a whole
snapshot ([ADR-0015](adr/0015-ordering-via-rank-strings.md)). Bootstrap
pulls the latest snapshot per note by `seq` as a best-effort order and sorts
locally once decrypted.

**Attachments** are encrypted blobs addressed by the hash of their
*ciphertext*, keyed `(account_id, ciphertext_hash)`, in their own table with
their own endpoint — never inlined into a snapshot, which would multiply
every size in the system
([ADR-0014](adr/0014-attachments-as-content-addressed-blobs.md)). Designed,
not built.

## The cost of all this, stated plainly

- **No server-side search.** Every device holds a full replica, so search is
  client-side anyway.
- **No server-rendered views**, and no hosted feature that needs plaintext.
- **Nothing is human-readable in the log** once encryption is on, and there
  is no arrival time to debug with.
- **A conflict costs a copy.** A genuinely concurrent edit no longer loses
  one side silently ([ADR-0027](adr/0027-fork-detection-and-resolution.md));
  it materialises as a labelled conflict-copy note the user reconciles at
  leisure. The blind server cannot merge, so the price of losing nothing is
  an extra note rather than nothing at all.

These were accepted deliberately. The alternative — a server that
understands notes — forecloses the untrusted-server option permanently, and
it closes quietly.

## What is not built yet

- **Reviewing a conflict copy.** The copy is created, titled and synced, and
  the user is told it exists. Comparing the two sides, merging by hand, or
  collapsing back to one note is F013 — as is recovering the overwritten
  side of an *inbound* fork, which is reported today and nothing more.
- **Reconciling a signed-out device.** ADR-0003 and ADR-0013 specify what a
  client must do when it re-logs-in holding stale edits; that half is not
  built.
- **Trash, ordering, history and search in the UI.** The model carries
  `trashedAt` and `rank` and the sync layer honours them, but no screen
  surfaces a trash view, drag-to-reorder, version history or search. Search
  in particular needs a local index, since the server never sees plaintext.
- **The blind storage-metrics endpoint** the history UI and cleanup job need.
  Until it exists the label maintenance list can offer restore and delete,
  but cannot say what anything costs.
- **Key rotation.** The format keeps epochs so it stays possible, and
  [ADR-0020](adr/0020-key-management.md) records why re-encrypting an account
  is not built: rotation cannot un-expose ciphertext someone already holds.
- **A biometric lock.** The keyring and the token are stored independently,
  and the prerequisite is now met: a device that cannot open a payload holds
  it and reads it on the pass after the keys arrive
  ([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)), so the
  cursor no longer runs past what a locked device could have read. What is
  left is the lock itself — the app still treats a session without a keyring
  as not enrolled and sends the user to the gate.
- **Encryption at rest on the device**, per [`doc/security.md`](security.md).
- **Attachments**, per ADR-0014.
- **Retention policy and the storage UI**, per ADR-0016.
- **Live delivery.** Clients poll every five seconds. WebSocket/SSE for
  foregrounded clients and FCM/APNs to wake backgrounded ones is the known
  path; "sync must not depend on a persistent connection" is a correctness
  constraint, not a ban on using one when it exists.
- **Scheduled background delivery.** The outgoing queue is an outbox, but
  nothing drains it once the process is gone, so an edit written just before
  the app closes waits for the next launch beyond what the exit push
  catches. Deferred deliberately, with the cost of adopting it recorded in
  [ADR-0021](adr/0021-foreground-sync-and-best-effort-delivery.md): it rules
  out the platform-enforced form of the biometric lock.
- **Sharing.** The key format accommodates it
  ([`doc/encryption.md`](encryption.md)); nothing is implemented.
- **Multi-user collaboration** and a hosted multi-tenant mode.

The client half of this work is tracked with the rest of the backlog in
[`doc/roadmap/`](roadmap/ROADMAP.md).

## Things that bit us

Cross-cutting only; component-specific traps are in the component
architecture docs.

- **Dart's `DateTime.toIso8601String()` omits the offset for local times**,
  which made a client with a naive `DateTime` unparseable by the server.
  Retired by ADR-0012 — no timestamp crosses the wire any more — but worth
  knowing if one is ever reintroduced.
- **`bigserial` assigns before commit and does not roll back**, so two
  concurrent pushes could commit out of order and a reader that saw the
  higher sequence first would advance its cursor past a change it never
  received. The advisory lock plus a counter column is the fix; both halves
  matter.
- **A nearby timestamp is not the timestamp.** Trash retention was measured
  from `updated_at` because trashing happened to stamp it, so the two agreed
  on the day the code was written and nothing held them together afterwards:
  any later write to a trashed note silently restarted its seven days. Where
  a deadline is derived from a time, the record has to carry *that* time —
  `trashed_at` — rather than one that usually resembles it.
- **An unpredictable id is not an anonymous one.** The derived settings id
  was rendered as bare hex while every other record id was a v4 UUID, so a
  host with a dump could pick it out of any account with `where record_id
  not like '%-%'` — the value gave nothing away, the shape gave everything.
  It now derives into a v4. Any future derived identifier has to be
  indistinguishable in *form* from the ones around it, not just in value.
