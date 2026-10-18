# History and retention

How many rows of a record survive, when a new one is sealed, and what
removes an old one.

**A record's rows are deltas and checkpoints**
([ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)),
and every record type uses both. A delta is a change since the version its
writer last sealed; a checkpoint is the record's whole state, sealed by a
device that has pulled the log to its end in the same sync. What survives
is decided by checkpoints and nothing else
([ADR-0016](../adr/0016-snapshot-cadence-and-retention.md)):

```yaml
compaction:  in the push that stores a new checkpoint of a record, and
             in its transaction; a replay stores none and deletes nothing
deletes:     the record's deltas with seq <= the checkpoint's
             pulled_through_seq; every checkpoint but the three newest
             (keepclone.sync.checkpoints-kept)
keeps:       tombstones; deltas above the position, which the checkpoint
             does not hold; the three newest checkpoints
reads:       a record's newest checkpoint and the deltas still stored;
             the older checkpoints kept are history and are not sent
```

The server decides none of it by reading a row. It compares `kind`, `seq`
and the position a checkpoint push names, and the position is used by that
push and never stored ([`wire-contract.md`](wire-contract.md)). When a
record gets a checkpoint is the client's call: in the core a record's first
row sealed in a sync that pulled is one, and so is a later row once the
deltas this device pushed since the newest checkpoint it knows of weigh
what that checkpoint weighs — one rule for every record, so a fresh device
reads at most about twice a checkpoint and a record nobody edits is never
rewritten ([`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md)).

## A note keeps ninety days of history

**What a checkpoint holds differs by type.** An account record's checkpoint
carries its history back to the last cut: the maps are small, so all of it
is kept until a write cuts it — one that removes a name (deleting a label
for good, renaming a label, renaming a device) or one that moves a label
into or out of the trash ("A removed name leaves the account", below) —
and the checkpoint that follows such a write carries the state alone. A
note's is cut at the
**horizon**, ninety days before its writer's clock, a constant in the core
rather than a setting: it holds the note's state and every change made
since the newest point before the horizon, so a delta from a device up to
ninety days behind still merges into a device that opened it. A device
further behind forks the note ([`sync-loop.md`](sync-loop.md#forks-a-device-back-after-the-horizon-keeps-its-edit-as-a-copy)).
The cut bounds a checkpoint's size where a full history would grow with
every edit ever made
([state size](../adr/0039-a-note-is-a-crdt-document-of-our-own/state-size.md)).

**A device keeps no more than the account does.** Once a note's checkpoint
is stored, the device replaces its own copy of the note by the same cut,
so text deleted more than ninety days ago is gone from the device as well
as the server. A note open in the editor keeps its history, and its undo,
until it is closed.

**"Gone from the device" means gone one pass later, from both of the
device's files.** SQLite hands a freed page back zeroed, but the
write-ahead log beside the database goes on carrying what that page held
until the log is emptied — so the cut takes the old bytes out of the
database at once and out of the log at the end of the next sync pass,
five seconds later or at the next start if the process ended first.
That is a property of how the core opens its database, and
[`core/doc/architecture/storage.md`](../../core/doc/architecture/storage.md#a-freed-page-is-given-back-zeroed-and-the-log-is-emptied-after-it)
is where the mechanism and its window are.

An edit is sealed after 5 seconds of quiet — the default cadence, which the
account's `snapshot_cadence_seconds` overrides — and at once when its
record is closed. The schedule is written to the device's
database with the edit, so a process the system kills inside the quiet
window resumes owing the row rather than losing it. When the process ends,
the exit flush seals every owed edit whatever its schedule and sends it
([`sync-loop.md`](sync-loop.md)), except an edit of a record owing a cut
while the flush has not pulled, which waits for the next pass (below).

## A removed name leaves the account

A CRDT cannot take one change out of a history, so the write that removes
a name cuts the history instead. The checkpoint sealed after it holds the
record's state and nothing behind it, and its push carries `cuts_history`
([`wire-contract.md`](wire-contract.md)): the compaction inside that push
keeps **that record's new checkpoint alone**, beside the deltas it deletes
at or below `pulled_through_seq` as any checkpoint's push does. Every
older checkpoint goes with them, and they are what held the name.

**Every other device rebuilds the record from the cut.** A checkpoint
whose history starts where this device's does not is refused rather than
merged — merging it would leave the device holding exactly the changes the
cut exists to drop. So the record is built again from the cut alone, and
this device's own value is written back for every key whose changes the
cut does not hold: an offline rename survives its device's rebuild, and a
value another device wrote and this one only read comes out of the rebuild
as the cut has it. The keys come from the changes, never from comparing
the two states.

**A label written back merges its name and state one by one.** Beside
this device's own value, the rebuild hands the labels record the value
this device held where it last agreed with the cut. Where both sides
changed one label, the state takes this device's value if this device
changed it, the cut's otherwise, and the name does the same: a rename
here against a trash there ends trashed under the typed name
([ADR-0018](../adr/0018-records-on-the-wire.md), "The labels record").
The settings and devices records write their own values back whole.

**A trash and a restore cut although they remove no name.** So do a
create that brings a trashed label back. The cut is what makes two
changes of one label meet in the rebuild above, in either sync order; as
deltas they would meet in the map's own merge, which keeps one whole
entry and lets a peer id choose it
([ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
r14). Each one costs every other device a rebuild and one more pass.

**An exit flush that has not pulled sends no cut, and no cutting write
as a delta either.** A checkpoint needs a pull in the same sync, so the
flush seals nothing of a record owing a cut. The edit waits on the
device, owing, and the next pass that pulls sends it as the cut: a
label trashed just before the app is left reaches the other devices
one pass later, and still meets their changes in a rebuild.

**A device keeps the history its own cut dropped until the server has
stored that cut.** Another device's cut can reach the server first, and
this device then rebuilds on it; its own change is in the history before
its cut, so the rebuild reads that history, or the change would be lost
on both devices (`core/doc/architecture/sync.md`, "A device's own
unstored cut keeps the history it dropped"). So the name is out of the
device's own files once the cut is stored: the database when the
server's answer is written, which is normally the pass that sends the
cut, and the log at the end of that pass (`storage.md`, above). Until
then the server still holds the name too.

**A row written before the cut is let go, not held.** Its writer is behind
the cut and no row the server holds can supply what it depends on, so
quarantining it would freeze the record on every receiver for good
([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md), as
[ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
refines it). The receiver drops it and owes a cut of its own, which is
what takes the row off the server; the writer still holds the history that
row was written against and replays it once it has rebuilt on the cut. So
the edit comes back, one pass later.

The price, and it is the same trade the horizon makes for a note: *a
device that pushed an edit concurrent with a cut and never syncs again has
nobody to replay it.*

| Endpoint | Purpose |
|---|---|
| `DELETE /sync/records/{recordId}?applied_seq=n` | whole record: all rows plus tombstone, refused `record_changed` over a live row above `n` |
| `POST /sync/snapshots:purge` | specific rows: `{"seqs": [...]}` |

Both are atomic server-side, so a client crash cannot leave a half-deleted
record. `seq` is unique within an authenticated account, so the purge body
carries no record id. The server refuses to delete the highest `seq` for any
record, which makes "a buggy client deletes a record's only content"
structurally impossible. The core's engine sends only the first: a row it
does not need is let go by the checkpoint that holds it.
