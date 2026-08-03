# ADR-0016: Full history is kept; cadence is 5s plus a commit on close

- **Status:** Accepted (retention policy deliberately deferred)
- **Decided:** 2026-08-01

Note history is a product requirement: every retained snapshot stays until
the user or a cleanup job removes it. There is **no supersession
compaction** — the server never decides that one version replaces another.

## Cadence

- A snapshot is queued after **5 seconds** of quiet on a note, not 1 — a
  five-fold cut in rows and API noise for no perceptible loss.
- Closing a note commits immediately if it is dirty. This is what makes
  history meaningful: the close-triggered version is the one a user would
  recognise as "what I wrote", where the debounced ones are backups and the
  vehicle for near-live sync.
- The interval is a future setting, defaulting to 5s.

## Why no compaction

The idea arrived from a fully event-sourced design, where the server would
fold events into snapshots. That model is gone: with
[ADR-0001](0001-server-never-reads-note-content.md) the server cannot read a
version, and with [ADR-0011](0011-one-snapshot-per-note.md) each row is
already a complete note. "Keep the latest, drop the rest" is a decision only
the user can make, because only they know which version mattered.

Retained history is also what makes [ADR-0011](0011-one-snapshot-per-note.md)
acceptable — a stale-body overwrite is recoverable rather than destructive.

## Deferred: the retention policy

Left open on purpose. It needs no schema commitment, since retention is a
policy over rows that exist either way, and marking checkpoint snapshots
later is one nullable column.

The shape it will probably take: a cleanup job flags notes carrying many
dense snapshots, and offers the user a policy (simplest: keep only the
latest). The server can support all of it blindly — `count(*)` and
`sum(length(content_json))` grouped by `note_id` are enough to identify
candidates and to show storage figures without reading anything.

Planned surfaces, not yet built: a storage metric on the profile screen, a
per-note figure in the note details ("latest snapshot 450 B; full history
6 kB"), and the cleanup job triggerable from there.

## The purge APIs

Two, deliberately distinct, both atomic server-side so a client crash cannot
leave a half-deleted note:

| Endpoint | Purpose |
|---|---|
| `DELETE /sync/records/{recordId}` | whole record; drops all rows, writes the tombstone ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)) |
| `POST /sync/snapshots:purge` | specific versions; body is `{"seqs": [...]}` |

`seq` is unique within an authenticated account, so the purge body carries
no note id — sending both would only create requests where the two disagree.

The server **refuses to delete the highest `seq` for any record**. The purge
list is chosen by client-side logic, and that rail makes "a buggy client
deletes a record's only remaining content" structurally impossible.

## Revisions

- **2026-08-01** — Record-scoped, and extended with a second retention rule
  for records that have no history requirement
  ([ADR-0018](0018-records-on-the-wire.md)).

  Notes keep every version until the user removes it, as above. **Settings
  and labels do not**: the client purges the predecessor in the same flush
  that pushes a new version, so the steady state is exactly one row per
  record. That is what makes append-only affordable for data a developer
  would otherwise expect to be a mutable row — it looks like one, because in
  practice it is one.

  The two rules are not in tension. Retention is policy per kind, and the
  kind is only known to the client, which is precisely who decides.

- **2026-08-03** — "Closing a note commits immediately" needed a companion
  rule for closing the *app*. The cadence above says when a snapshot is
  queued; it said nothing about a process that ends before the queue is
  drained, and the debounce window is exactly where a note written seconds
  before the app closes lives.

  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) settles it: a
  lifecycle observer flushes pending edits into queue rows as the app
  backgrounds, then makes a best-effort push inside whatever grace the
  platform gives. The flush is the load-bearing half — it is what makes the
  edit durable — and the push is opportunistic. A process killed outright
  loses the delivery attempt, never the edit.

  This does not change the cadence. Five seconds of quiet, plus a commit on
  close, plus now a flush on the app leaving: three triggers for one rule,
  which is that no edit stays only in memory.
