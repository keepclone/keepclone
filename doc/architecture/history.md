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
carries its whole history: the maps are small. A note's is cut at the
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

An edit is sealed after 5 seconds of quiet — the default cadence, which the
account's `snapshot_cadence_seconds` overrides — and at once when its
record is closed. The schedule is written to the device's
database with the edit, so a process the system kills inside the quiet
window resumes owing the row rather than losing it. When the process ends,
the exit flush seals every owed edit whatever its schedule and sends it
([`sync-loop.md`](sync-loop.md)).

| Endpoint | Purpose |
|---|---|
| `DELETE /sync/records/{recordId}` | whole record: all rows plus tombstone |
| `POST /sync/snapshots:purge` | specific rows: `{"seqs": [...]}` |

Both are atomic server-side, so a client crash cannot leave a half-deleted
record. `seq` is unique within an authenticated account, so the purge body
carries no record id. The server refuses to delete the highest `seq` for any
record, which makes "a buggy client deletes a record's only content"
structurally impossible. The core's engine sends only the first: a row it
does not need is let go by the checkpoint that holds it.
