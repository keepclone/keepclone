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
row sealed in a sync that pulled is one, and a policy seam is asked about
every later row — the tail-size rule that fills it is F098's
([`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md)).

An edit is sealed after 5 seconds of quiet — the default cadence — and at
once when its record is closed. The schedule is written to the device's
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
