# What this design costs, and what is not built yet

## The cost of all this, stated plainly

- **No server-side search.** Every device holds a full replica, so search is
  client-side anyway.
- **No server-rendered views**, and no hosted feature that needs plaintext.
- **Nothing is human-readable in the log** once encryption is on, and there
  is no arrival time to debug with.
- **Merging is the clients' work, and a long absence costs a copy.** The
  blind server cannot merge, so every record is a CRDT document whose
  encrypted deltas each device merges itself
  ([ADR-0040](../adr/0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)):
  concurrent edits lose neither side. A device back after the horizon holds
  edits built on history the account has compacted away, and its note is
  kept as a labelled copy the user reconciles at leisure
  ([ADR-0027](../adr/0027-fork-detection-and-resolution.md)).

These were accepted deliberately. The alternative — a server that
understands notes — forecloses the untrusted-server option permanently, and
it closes quietly.

## What is not built yet

- **The app syncing through the core.** The core's engine syncs every
  record — notes, labels, device names and settings — as deltas and
  checkpoints, proven live through the facade
  ([`core/doc/architecture/sync.md`](../../core/doc/architecture/sync.md));
  the Dart client under `frontend/lib/sync/` writes whole snapshots, which
  the server's wire does not accept, so the app does not sync until the
  Flutter shell is re-plumbed onto the core (`F100`).
- **Reviewing a copy.** The Dart client's screen compares the two sides and
  keeps both or one; merging by hand is declined rather than missing. The
  core makes a copy only at the horizon, and tells the shell with a notice
  no screen shows yet.
- **Reconciling a signed-out device.** ADR-0003 and ADR-0013 specify what a
  client must do when it re-logs-in holding stale edits; the core's engine
  does not do it ([`sync-loop.md`](sync-loop.md)).
- **History and search in the UI.** A note's document keeps its history
  back to the horizon, but no screen surfaces version history or search.
  Search in particular needs a local index, since the server never sees
  plaintext.
- **Rebalancing the ranks.** Manual order is built end to end — every note
  is minted with a rank, a drag on the notes list writes one, and the list
  orders by it — but the rank strings grow, and the rewrite that shortens
  them again is designed and unbuilt
  ([ADR-0015](../adr/0015-ordering-via-rank-strings.md)).
- **Saying what storage costs, on the client.** The server half is built:
  `GET /account/storage` and the per-record figures on `records:fetch`
  answer blindly, and an account can be held to a limit
  ([ADR-0035](../adr/0035-an-accounts-storage-is-bounded.md)). The client
  answers a full account and shows the account's total on the sync screen,
  but nothing reads the per-record figures, so the label maintenance list
  can offer restore and delete and cannot say what anything costs (`F041`).
- **Key rotation.** The format keeps epochs so it stays possible, and
  [ADR-0020](../adr/0020-key-management.md) records why re-encrypting an account
  is not built: rotation cannot un-expose ciphertext someone already holds.
- **A biometric lock.** The keyring and the token are stored independently,
  and the prerequisite is now met: a device that cannot open a payload holds
  it and reads it on the pass after the keys arrive
  ([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)), so the
  cursor never runs past what a locked device could have read. What is
  left is the lock itself — the app still treats a session without a keyring
  as not enrolled and sends the user to the gate.
- **Encryption at rest on the device**, per [`doc/security.md`](../security.md).
- **Capturing audio and a drawing.** Pictures are attachable and the blob
  pipeline behind them is whole, per ADR-0014 — what is missing is the two
  other things a note can hold, which are `F073`, `F074` and `F075`.
- **The storage UI.** The server keeps a record's three newest
  checkpoints and the deltas after the newest checkpoint's pulled position
  ([ADR-0016](../adr/0016-snapshot-cadence-and-retention.md)), and a device
  writes a checkpoint once a record's deltas weigh what its last checkpoint
  does ([`history.md`](history.md)); no screen shows what history costs.
- **Live delivery.** Clients pull on every pass, and an edit is sealed
  after five seconds of quiet. WebSocket/SSE for
  foregrounded clients and FCM/APNs to wake backgrounded ones is the known
  path; "sync must not depend on a persistent connection" is a correctness
  constraint, not a ban on using one when it exists.
- **Scheduled background delivery.** The outgoing queue is an outbox, but
  nothing drains it once the process is gone, so an edit written just before
  the app closes waits for the next launch beyond what the exit push
  catches. Deferred deliberately, with the cost of adopting it recorded in
  [ADR-0021](../adr/0021-foreground-sync-and-best-effort-delivery.md): it rules
  out the platform-enforced form of the biometric lock.
- **Sharing.** The key format accommodates it
  ([`doc/encryption.md`](../encryption.md)); nothing is implemented.
- **Multi-user collaboration** and a hosted multi-tenant mode.

The client half of this work is tracked with the rest of the backlog in
[`doc/roadmap/`](../../../keepclone-roadmap/ROADMAP.md).
