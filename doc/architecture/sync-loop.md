# The sync loop

The order a device does things in, and why each step sits where it does.
What the calls themselves promise is [`wire-contract.md`](wire-contract.md).

```
SyncEngine.flush()
  1. replay held        -> retry what earlier passes could not apply
  2. pull to drain      -> apply remote snapshots, or hold them, persist cursor
  3. gate the outbox    -> hold rows that must not push, with a reason
  4. push queued        -> naming what each record supersedes; the ack
                           returns the seq range the push occupied
  5. advance cursor     -> if firstSeq == cursor + 1
```

**Pull before push.** A device that has not caught up will otherwise ship a
stale body inside its next metadata write and revert someone else's typing.
This ordering is load-bearing, not tidiness.

**A record that cannot be applied is held, not skipped**
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)). A payload
this device cannot open — no keyring yet, a scheme it does not implement —
and one it can open but cannot read — a kind or a field a later release
added — are both kept in a quarantine keyed by `seq`, with the record frozen
in both directions until the hold clears. Every flush retries them before it
pulls, which is what makes a keyring arriving or a version being installed
repair the account without anyone pressing anything. A failure that is *not*
a poison record — a full disk, a corrupt database — aborts the flush
instead, because retrying the same record is the right behaviour for a
broken device.

## The outbox gate

**The gate** ([ADR-0028](../adr/0028-outbox-gate.md)) releases a record's
queued rows or holds them with a typed reason: `conflict` (its parent is no
longer the record's head — found by this device's own comparison, or
reported by the server when another writer moved the record while the push
was in flight, [ADR-0027](../adr/0027-fork-detection-and-resolution.md)),
`rejected-permanently` (the server said never — one poison row must not
wedge the rest), `frozen-by-quarantine` (the record has a version this
device could not read,
[ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)),
`frozen-by-owning-domain` (its domain is holding a version it read
perfectly well — a note with a live editor and an unassembled edit,
[ADR-0030](../adr/0030-versions-arriving-under-a-live-editor.md)), or
`needs-a-newer-writer`, the read-only rung of the format ladder
([ADR-0026](../adr/0026-payload-format-versioning.md)).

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
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md) §9). What it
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

## Forks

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
the shared base and whose `copy_cause` says why it exists, with its pre-fork
history referenced rather than duplicated. The title is the user's own, left
as they wrote it. Merge-kinds re-assemble instead, and settings proceeds.

**The account enforces the gate, it is not merely extended by the writer.**
Reading the head and pushing are two round trips, and another device can
land a version between them — so a push claims, per record, the `seq` it
believes it is superseding, and the server refuses a record that has moved
past it ([`wire-contract.md`](wire-contract.md)). A refusal is the same fact
the local comparison finds, arriving from the other direction: the row is
held as `conflict`, and the next pass pulls the version that won, recomputes
the fork against it and keeps both.

**Inbound, a version whose parent is not the head it supersedes is applied
anyway** and the anomaly is reported: `seq` order is the wire contract. With
the claim enforced no compliant client produces one, so an occurrence means
a client that pushed without it. It is **reported and never repaired** —
whatever the overwritten side left is in retained history, and nothing goes
looking for it.

## A live editor is a writer

**A record is flushed before an arriving version is applied to it**
([ADR-0030](../adr/0030-versions-arriving-under-a-live-editor.md)). A snapshot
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
normally, so a note being read stays live. **A note already holding a
version holds the next one too**, open or not: the hold outlives its
session — it is released when the session ends or at the next launch, and
nothing that pulls waits for either — and a version applied beside it would
be written over by the older one when it is. Keep-both is one resolution
with two triggers: the gate for a queued row, a closing session for a held
version.

## Echo suppression, and convergence

**Echo suppression without a device id.** After pushing, a client may skip
straight past its own writes when the returned range starts exactly where
its cursor ended — proof that nobody interleaved. When someone did, the
client falls back to pulling normally and drops the sequences the ack told
it were its own. Contiguous allocation is what makes that test exact rather
than merely probable.

**And a second way, for the ack that never arrived.** Both branches above
start from an ack, so a push that stored and then lost its response leaves
the client with no sequence to skip and no sequence to drop: its own version
comes back on the next read looking like anybody else's. What it does have
is the name — a `client_change_id` is minted by the writer and unique to the
account, so one arriving from the server proves that writer pushed it and
the server stored it. The client retires the queued row on that, exactly as
the ack would have, and does not apply the version. Without it the row
survives its own delivery and still names the version before it as its
parent, which the outbox gate reads as a fork against a device that does not
exist.

**Convergence** needs no server-side merge: every device applies the same
rows in the same order, so replicas agree. Concurrent edits to one note
fork, and the fork is caught at the outbox gate before the stale side can
push — both sides are kept
([ADR-0027](../adr/0027-fork-detection-and-resolution.md)). The wire stays
linear per record because the account enforces it, not because writers
cooperate: a push that raced is refused, so a fork never reaches the server,
which is what lets a blind server hand out "newest version" and stay right.

## A device that rejoins starts the log over

**A device that rejoins starts the log over.** Enrolling into the account
the local database is already bound to can only mean the device was signed
out of it — revoked, or idle past the threshold — and while it was gone the
server dropped its cursor, so tombstone collection stopped waiting for it
([ADR-0003](../adr/0003-opaque-per-device-tokens.md)). Its pull position is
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
What is left is gone ([ADR-0013](../adr/0013-deletion-via-tombstone-and-purge.md)).

Most of those are notes it had only read, and they simply go — keeping one
would leave a note on screen that exists nowhere else, which is the whole
reason a rejoining device re-reads at all. The ones it *edited* are the case
with something to rescue: pushing that edit under its old id would quietly
undo the delete, so the edit becomes a note of its own under a new id. An
edit that was itself a trashing agrees with the account and is dropped with
it. Only notes are ever resolved this way — a record of another kind missing
from the log is not a deletion to act on
([ADR-0027](../adr/0027-fork-detection-and-resolution.md) §3).

The pass runs only on a reading that reached the end, and until one does the
device pushes nothing at all: an edit released on a partial reading could
resurrect a note it cannot yet see is gone.

## The loop runs in the foreground only

**The loop runs in the foreground only.** There is no background sync: a
device syncs while its app is open, plus a best-effort push as the app
leaves ([ADR-0021](../adr/0021-foreground-sync-and-best-effort-delivery.md)).
Two things follow that are easy to trip over. A device's cursor advances
only when someone opens it, so tombstone collection runs at the pace people
use their least-used device. And the two directions are not symmetric under
a locked keyring: pulling stores ciphertext and needs no key, while pushing
must seal and therefore needs one.
