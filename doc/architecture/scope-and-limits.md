# What this design costs, and what is not built yet

## The cost of all this, stated plainly

- **No server-side search.** Every device holds a full replica, so search is
  client-side anyway.
- **No server-rendered views**, and no hosted feature that needs plaintext.
- **Nothing is human-readable in the log** once encryption is on, and there
  is no arrival time to debug with.
- **A conflict costs a copy.** A genuinely concurrent edit no longer loses
  one side silently ([ADR-0027](../adr/0027-fork-detection-and-resolution.md));
  it materialises as a labelled conflict-copy note the user reconciles at
  leisure. The blind server cannot merge, so the price of losing nothing is
  an extra note rather than nothing at all.

These were accepted deliberately. The alternative — a server that
understands notes — forecloses the untrusted-server option permanently, and
it closes quietly.

## What is not built yet

- **Recovering the overwritten side of an inbound fork.** It is reported
  today and nothing more, and it stays that way: the gap that lets a
  compliant client produce one is closed at the server rather than repaired
  at the client (`B022`). Reviewing a *conflict copy* is built — compare the
  two sides, keep both or keep one — and merging by hand is declined rather
  than missing.
- **Reconciling a signed-out device.** ADR-0003 and ADR-0013 specify what a
  client must do when it re-logs-in holding stale edits; that half is not
  built.
- **History and search in the UI.** The model retains versions and the sync
  layer honours them, but no screen surfaces version history or search.
  Search in particular needs a local index, since the server never sees
  plaintext.
- **Rebalancing the ranks.** Manual order is built end to end — every note
  is minted with a rank, a drag on the notes list writes one, and the list
  orders by it — but the rank strings grow, and the rewrite that shortens
  them again is designed and unbuilt
  ([ADR-0015](../adr/0015-ordering-via-rank-strings.md)).
- **Saying what storage costs, and answering a full account, on the
  client.** The server half is built: `GET /account/storage` and the
  per-record figures on `records:fetch` answer blindly, and an account can
  be held to a limit ([ADR-0035](../adr/0035-an-accounts-storage-is-bounded.md)).
  No screen reads the figures yet, so the label maintenance list can offer
  restore and delete but cannot say what anything costs (`F041`); and the
  client does not tell a full account from content refused for good
  (`F077`).
- **Key rotation.** The format keeps epochs so it stays possible, and
  [ADR-0020](../adr/0020-key-management.md) records why re-encrypting an account
  is not built: rotation cannot un-expose ciphertext someone already holds.
- **A biometric lock.** The keyring and the token are stored independently,
  and the prerequisite is now met: a device that cannot open a payload holds
  it and reads it on the pass after the keys arrive
  ([ADR-0024](../adr/0024-unapplicable-records-are-quarantined.md)), so the
  cursor no longer runs past what a locked device could have read. What is
  left is the lock itself — the app still treats a session without a keyring
  as not enrolled and sends the user to the gate.
- **Encryption at rest on the device**, per [`doc/security.md`](../security.md).
- **Capturing audio and a drawing.** Pictures are attachable and the blob
  pipeline behind them is whole, per ADR-0014 — what is missing is the two
  other things a note can hold, which are `F073`, `F074` and `F075`.
- **Retention policy and the storage UI**, per ADR-0016.
- **Live delivery.** Clients poll every five seconds. WebSocket/SSE for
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
