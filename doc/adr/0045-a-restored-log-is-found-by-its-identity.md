---
id: ADR-0045
kind: decision
title: A server restored from an older backup is found by its log's identity, and every device puts back what it holds
area: system
status: accepted
built: partial
built_note: >-
  A device does not send again the pictures it holds; a picture added
  after the backup stays lost (B231).
decided: 2026-10-17
rationale:
  - id: r1
    kind: logical
    claim: >-
      Only a device can find a restore. Everything the server could
      remember is in the database the restore replaced. A device holds a
      position the server handed out, and `accounts.last_seq` only falls
      when the database goes back, so a position above it is a restore.
  - id: r2
    kind: logical
    claim: >-
      An identity per account's log tells every device, not only the
      first. The first device to show a position above the end makes the
      server replace the identity; its put-back then grows the log past
      every other device's place, and from there only the changed
      identity tells them.
  - id: r3
    kind: preference
    owner: user
    claim: >-
      Nothing a device holds is lost and nothing is asked. After a
      restore a device reads the log again from the start and puts back a
      checkpoint of every record it holds; it does not drop what the log
      no longer names. A note deleted for good after the backup comes
      back once, as the backup had it.
  - id: r4
    kind: preference
    owner: user
    claim: >-
      Restoring the server from a backup is a supported operation, written
      down for operators, rather than a limit to avoid.
  - id: r5
    kind: logical
    claim: >-
      A refused call carries nothing out. A pull's cursor written above
      the log never comes down and lets tombstone collection pass rows the
      device has not read; a checkpoint compacts, and a delete purges, by
      the position it names. None of them may run on a position from a log
      the server lost.
  - id: r6
    kind: logical
    claim: >-
      The new identity is committed in a transaction of its own, before
      the call's. Thrown out of the call's transaction with the refusal,
      it would roll back, and the next device holding the old identity
      would be let in: the mechanism would quietly become the device
      checking alone.
  - id: r7
    kind: logical
    claim: >-
      The identity is random, one per account, in a table of the sync
      slice's own. A counter restored with the backup would hand out again
      a value devices already hold. One per account, so an account that
      lost nothing never reads its log again. Not a column on `accounts`,
      so `last_seq` stays the only write sync makes into a table it does
      not own.
alternatives:
  - name: The device checks alone (no server state)
    rejected_because: >-
      Only a device whose old place is still above the log's end finds
      the restore. The first device's put-back grows the log past the
      second's place in the usual case, and the second then misses rows
      silently and may lose notes only it held.
  - name: An operator step - revoke every device after a restore
    rejected_because: >-
      A device signed in again forgets every note the log does not name,
      so every note written between the backup and the restore is lost on
      every device, and every device must be signed in again with an API
      key and the recovery code.
  - name: Drop what the re-read does not name, as a rejoin does
    rejected_because: >-
      It loses every note written between the backup and the restore, on
      every device that held it.
  - name: Put back only the records touched above the restored end
    rejected_because: >-
      `applied_seq` rises on an echo, so an own row acked out of order and
      not yet echoed when the restore came is missed; and the restored end
      would have to be stored.
  - name: An epoch per server start
    rejected_because: >-
      Every upgrade would make every device read its log again, and a
      restore under a running server would be missed.
  - name: A hash chain over the log
    rejected_because: >-
      It needs a stored value per seq that compaction cannot delete; that
      is the ground of a dishonest host (U005), not of an honest
      operator's restore.
  - name: The identity and Seen in each request body, or in a response header
    rejected_because: >-
      Two request headers sit in one place in the core's request builder,
      as the API version does (ADR-0029); a response header would change
      the HTTP port's response, both adapters and every fake.
  - name: A new identity on any mismatch
    rejected_because: >-
      A mismatch means the identity was replaced already; replacing it
      again would send every device round a second time.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0045
binds:
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - backend/src/main/resources/db/migration/V6__sync_log_identities.sql
  - core/crates/keepclone-sync/src/restart.rs
  - core/crates/keepclone-sync/src/http.rs
  - core/crates/keepclone-sync/src/rejoin.rs
  - doc/architecture/wire-contract.md
  - doc/recovery.md
refines: [ADR-0012, ADR-0013]
detail:
  - doc/architecture/sync-loop.md
  - doc/architecture/wire-contract.md
  - doc/recovery.md
  - core/doc/architecture/sync.md
  - backend/doc/slices/sync/sync.md
---

# ADR-0045: A server restored from an older backup is found by its log's identity, and every device puts back what it holds

An operator restores the server from last night's backup. Every account's
log goes back to where it ended then. A phone and a tablet that stayed
signed in hold positions in a log that no longer reaches them.

Without anything more, neither device notices. The tablet stops receiving
the phone's new notes, with no message; once enough is written it receives
the later ones, and the ones in between never arrive. The notes written
yesterday stay on the two devices and are gone from the server, so a device
signed in afterwards never sees them. Edits made after the restore to
notes edited yesterday cannot be applied elsewhere, and once the log has
grown past the phone's old place, a checkpoint from the phone deletes the
tablet's newer edits of that note from the server.

## Who can tell

**Only the devices.** Everything the server could remember about its own
past is in the database the restore replaced. A device holds evidence: a
position the server handed out — a pull's next cursor, a push's seqs — that
is above `accounts.last_seq`. That column is a counter that never falls
([ADR-0012](0012-blind-append-only-log.md)), except when the database goes
back.

One device's evidence is not enough for the others. The first device to
find the restore puts back what it holds, and that grows the log, in the
usual case past every other device's place. The second device then holds
no position above the end and would miss rows as before.

## The log's identity

So the server gives each account's log an identity: a random UUID, in a
table of the sync slice's own, created the first time a sync call needs
it. Every sync call names two things, in two request headers:

```yaml
Keepclone-Log-Id:   the identity the device holds; absent until a pull
                    has answered one
Keepclone-Log-Seen: the highest position the device has heard in that
                    log; absent means 0
```

A pull's answer carries `log_id`, which a device holding none takes.

Before a call reads or writes anything, the server checks it:

- **Another identity** is refused `409 {"error": "log_restarted",
  "log_id": <the current one>}`, and nothing changes. It means the identity
  was replaced already; replacing it again would send every device round a
  second time.
- **A position above the log's end** — Seen, a pull's cursor, a
  checkpoint's `pulled_through_seq`, a delete's `applied_seq` — with the
  current identity or none replaces the identity and is refused the same
  way, with the new one. The replacement is made under the account lock,
  and only once the position is found above the end again with the lock
  held: a push committing meanwhile may have grown the log past it, and a
  second call with the same evidence finds the identity already replaced.

**A refused call carries nothing out.** No row is stored, no seq spent,
no record compacted or purged, and no device cursor written. A cursor
written above the log never comes down, and would let tombstone collection
pass rows the device has not read.

**The new identity is committed before the refusal goes out**, in a
transaction of its own that runs ahead of the call's. A refusal thrown out
of the call's own transaction — as `record_changed` is — would roll the new
identity back with it, and the next device holding the old one would be
let in.

Seen is separate from the cursor because a cursor alone is no evidence for
every device: one whose own pushes were stored above its cursor, acked out
of order, holds a low cursor and still lost rows. And a rejoin starts the
cursor over but keeps Seen, so a device the restore signed out — its token
is not in the backup — still finds the restore on its first pull after
enrolling again.

The identity and Seen are never stored per device and never logged. The
server keeps one fact more per account than before: which log its devices
read. Without it a second device could not learn of a restore the first
one found.

## What a device does

A device answered `log_restarted` **reads the log again from the start and
puts back a checkpoint of every record it holds**. In one transaction it
takes the new identity, sets its cursor and Seen to 0, and owes every live
record a checkpoint, its queued rows folded into it; what it knew of the
server's copy goes. The re-read runs in the same pass; once it drains, the
seal sends the put-back. Every device that held a note the restore lost
sends it back, and the CRDT merge (ADR-0040) makes the copies one.

It does not drop what the re-read does not name, as a rejoin does: after a
restore an absence means the restore lost the note, not that the account
deleted it. A rejoin's re-read under way when the restart comes ends
without that verdict, and its notes are put back.

**What comes back that should not.** A note deleted for good after the
backup is in the restored log, so it comes back once, as the backup had it,
and has to be deleted again. A record deleted on this device whose delete
the server had not taken names 0 in its delete afterwards: a log that still
holds the record refuses it, and the record is fetched back once.

Nothing asks the person anything, and nothing is shown: nothing is lost
and nothing waits on them.

## Supported, and written down

Restoring the server from a backup is a supported operation. `doc/security.md`
already tells operators to back up the database whole, and
`doc/recovery.md` and `backend/README.md` say what a restore does to the
devices: those signed in before the backup find it on their next sync and
put back what they hold; one signed in after it is signed out and enrols
again.

## Cost accepted

- **Two request headers and one answer field** every future client sends
  and reads, and one table with a row per account.
- **One checkpoint per record per device, once.** On a large account that
  is the large push B230 is about; on a full account the put-back waits for
  room ([ADR-0035](0035-an-accounts-storage-is-bounded.md)).
- **A hole.** If devices that joined after the restore write more rows than
  the restore lost before any older device syncs, an older device whose
  identity still matches holds no evidence and misses rows as before.
- **Pictures** added after the backup are not sent again; the server
  answers a download of one "not yet" for good (B231).

## Relations

Refines [ADR-0012](0012-blind-append-only-log.md): the server stores a
fact beyond the log — which log an account's devices read — and the reason
is the one ADR-0012 asks for, what would break without it: a second device
could not learn of a restore the first one found. A checkpoint's position
above `last_seq`, which ADR-0012 refuses per record, is now the whole call's
refusal as a restore.

Refines [ADR-0013](0013-deletion-via-tombstone-and-purge.md): an absence
from the log read again is not a deletion when the log restarted, and a
delete never runs on an `applied_seq` from a log the server lost.

[ADR-0003](0003-opaque-per-device-tokens.md) is cited, not revised: a
device enrolled after the backup is signed out by the restore, as by any
lost token, and rejoins.
