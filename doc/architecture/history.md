# History and retention

How many versions of a record survive, when a new one is taken, and what
removes an old one.

Every retained snapshot of a *note* stays until the user removes it. Records
with no history requirement — settings, labels — are different: the client
purges the predecessor in the same flush that pushes a new version, so their
steady state is one row. There is no supersession compaction: the server cannot read a version, and "which one
mattered" is a judgement only the user can make
([ADR-0016](../adr/0016-snapshot-cadence-and-retention.md)).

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
