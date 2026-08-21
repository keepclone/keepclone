# The outbox, and what owes a snapshot

Two tables and one buffer stand between an edit and the network: what this
device owes *itself* a snapshot of, and what it owes the *server* a delivery
of. The tables themselves are listed in [`persistence.md`](persistence.md);
what a flush does with them is [`sync-engine.md`](sync-engine.md).

One queue, not several: a note syncs as a single snapshot, so queueing it in
halves would only invite the halves to disagree — and the label set and
settings ride the same queue, tagged with their kind. That tag is local
only; nothing on the wire says what a record holds.

## What this device owes itself

`scheduled_snapshots` is the one of that family that is not about the server
at all: it is what this device still owes *itself* a snapshot of.
`SnapshotQueue` buffers a record marked dirty in memory until
the debounce window closes, and a process the system kills takes that buffer
with it — so the dirty record is written down (id and kind, no content) and
deleted in the same transaction that writes the queue row. Whatever is left
there at the next launch is exactly what the last process never got to take,
and `resumeScheduled()` takes it, which is the only reason a note typed
seconds before the app died reaches the server at all
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).

The row is written **in the caller's transaction**, which is why
`RecordGateway.markDirty` returns a future the services await inside their
own `Transactor.run` block: a change and the promise to sync it commit
together, or neither does. Drift resolves a statement through the current
zone, so nothing is handed to the queue to make that work — the service only
has to open the transaction. It is a rail rather than a convention:
`markDirty` reads `Transactor.inTransaction` and refuses outside one, because
the failure it prevents is silent.

### You cannot reconcile against the outbox, because a delivered row is gone

```yaml
trap:
  binds:
    - frontend/lib/sync/**
```

"Re-queue any note newer than its newest queue row" reads like the obvious
recovery for an edit lost to a process kill, and it re-queues the entire
account: an online device's steady state is *no* queue rows at all, so every
note qualifies, and every launch would deposit a duplicate retained version
of each one. What is durable enough to compare against is the *schedule*,
not the result — `scheduled_snapshots`, above.

## What this device owes the server

`record_snapshots` is an **outbox**: a row is deleted once the server has
acked it, so every row still there is one this device owes the server. It is
not a local copy of the account's history — nothing reads a delivered row,
and a local mirror could not converge anyway, because a version-level purge
writes no tombstone and pull is a forward-only scan
([ADR-0021](../../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md)).
The history that matters lives on the server
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)), and the
mirror that matters locally is the domain tables.

Deleting *after* the ack rather than before is what makes that safe: a lost
ack leaves the row queued, and the change is not dropped until the account
has named it back. Only the rows the ack **named** are deleted: a push is
atomic per record, so part of one can come back refused
([ADR-0028](../../../doc/adr/0028-outbox-gate.md)).

The ack is the ordinary proof and not the only one. A row's
`client_change_id` is minted here and unique to the account, so that id
arriving **from** the server is the same proof by another route: the device
retires the row on the version's arrival, exactly as the ack would have.
Both read paths do it — the cursor scan, and the fetch-by-id a restarted
device reaches first.

The table carries the row's status as `hold_reason`, null while the row may
go out. It is one nullable column rather than a status beside a reason
because the two could disagree, and a held row's whole status is which fact
holds it; `error_type` beside it keeps the server's code for a refusal, and
nothing else — never a message, which could quote the payload. What writes
that column is [`outbox-gate.md`](outbox-gate.md).

One deliberate performance detail: the queue coalesces rapid keystrokes on
the same note into a single row (debounced 5s, flushed immediately when a
dirty note is closed, and flushed again as the app leaves the foreground),
while the domain tables still update on *every* transaction. In testing, 44
keystrokes queued as exactly 1 sync row.
Coalescing is simply "keep the newest snapshot", since that's what gets
queued. The close-triggered flush is what makes a retained version
meaningful rather than arbitrary
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).

### An ack you never heard still has to retire the row

```yaml
trap:
  binds:
    - frontend/lib/sync/**
```

"The outbox deletes on ack" reads as though a lost one costs a single extra
push, and it did until a gate was put in front of the resend. Two things
have to stay true together, and the second is the one that gets forgotten:

- **A row survives until the account is known to hold it.** A push that
  stored nothing leaves its change nowhere else, so nothing may drop it on
  a guess.
- **A row must not survive its own delivery.** The device that never heard
  the ack does not know which sequence its write took, so its own version
  comes back on the next pull like anybody else's — and the queued row that
  produced it still names the version *before* it as its parent. The gate
  compares the two, finds them different, and mints a conflict copy of the
  user's own text, on behalf of a second device that does not exist
  ([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)).

Retiring on the change id rather than on the record's head is what makes it
hold for a chain: a batch of two whose ack was lost has both versions on the
server, and only the newer of them is the head.

## Leaving the foreground

That coalescing buffer is also the one place an edit exists nowhere else,
which is what `scheduled_snapshots` and `SnapshotQueue.resumeScheduled()`
answer for. The lifecycle half is `OnLeavingForeground` in
`core/lifecycle/`: a small widget that turns the app leaving the screen into
a callback, so `app.dart` wires the exit in one line rather than growing a
`WidgetsBindingObserver` of its own
([ADR-0022](../../../doc/adr/0022-features-are-modules.md)). It sits inside
`App` because what it calls is `SyncModule.deliverOnTheWayOut`, and the sync
module is only reachable there.

### `AppLifecycleState.paused` does not exist outside iOS and Android

```yaml
trap:
  binds:
    - frontend/lib/core/lifecycle/**
```

**So `OnLeavingForeground` listens on `hidden`.** `detached` is only ever
entered on those two platforms and the web, so an observer built on either
of the others is silently dead on desktop. `hidden` is the state every
platform reaches — an app about to be paused on mobile, a minimized window
on desktop, a hidden tab on the web — and Flutter synthesizes it on the way
to the others so that a cross-platform handler can be written once. A
desktop window closing passes through none of them, so `didRequestAppExit`
covers that separately; it is the only exit the app can *await* rather than
merely start, and it never answers `cancel`, because a window that will not
shut is worse than a lost edit. Everywhere else the callback is started and
not awaited, and it can fire more than once for one exit, so what hangs off
it has to be safe to call again.

None of that is load-bearing. **The flush is the optimization; the stored
schedule is the guarantee.** A killed process reports nothing on any
platform, and a closing browser tab may report nothing at all — so where a
trigger is missing, the next launch is what makes the edit whole.
`resumeScheduled()` runs from a post-frame callback in `App.initState`, not
before `runApp`: nothing on screen reads a queue row, and how fast the app
opens is what a user notices. It **fails one row at a time**: a record whose
payload cannot be assembled — an id an older build wrote that today's rules
refuse — is logged and stepped over, because one such row must not abort the
recovery of every edit behind it
([ADR-0028](../../../doc/adr/0028-outbox-gate.md) §7).
