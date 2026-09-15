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

## The third exit: a closing tab

A browser reaches neither of the two above usefully. `hidden` fires on a
tab going away with nothing waiting on it, `beforeunload` — the one event a
closing tab does raise — is **synchronous**, so no push started inside it
ever finishes, and Flutter's web engine never reports `didRequestAppExit`
there at all. What is left is to ask, and asking is what
`HoldTheClosingTab` in `core/lifecycle/` does
([ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md) r5): while
this device holds an edit the server has not got, the tab asks before it
closes. The wording is the browser's own, fixed since about 2016 and taking
no message from us; what makes the block fair rather than mysterious is the
sync indicator beside it ([`sync-status.md`](sync-status.md)).

**The question has two sources, because an edit is undelivered before it is
a row.** `SyncModule.hasUndeliveredWork()` is the whole answer and it is
either of them:

- `SnapshotQueue.hasUnqueuedEdits` — an edit still inside the debounce
  window, or the snapshot it became still being written. A tab closed
  seconds after typing is almost always here, and there is no row yet for
  anything else to see.
- `SyncStatus.hasUndeliveredWork` — a queued row no fault is holding, bytes
  already on their way up, or a picture whose bytes have not gone at all.
  Which rows those are, and why a download and a row held for a fault are
  not among them, is on the getter.

Both are read at the instant of the event, through a `bool Function()` the
composition root hands down: `core` reaches no feature slice, and a
listener would rebuild the tree on every status tick for a value nothing
draws.

**A picture is asked about for as long as this device is its only copy.**
The outbox holds no row for one — a note goes out as soon as it is written
and its bytes follow on a pass of their own
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§7) — so the status carries a fact of its own for them,
`SyncStatus.undeliveredAttachmentBytes`: some record names a pending blob
the server has not refused as too large. It is the tracker's read, beside
the outbox count, which is why it is true with no picture on screen and
why it does not depend on a pass reporting anything. A too-large picture
is out of it, as a permanently rejected row is; so is one no record names,
which the pass would not send either.

**A bool, not a count**, so three pictures and two are the same status
value and delivering one of several republishes nothing — the rule
[ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md) §7 draws
for everything that would move under a surface. And the tab can therefore
ask over a **settled icon with no badge**: the badge counts edits, the note
is delivered, and the only mark on screen is the picture's own, which is
there only if that note is open. The question is still honest — the bytes
really are only here — but the reason for it is not always in view, which
is the price of asking about them at all.

**The last byte can be up to one loop tick behind.** Nothing re-reads on an
upload finishing, so the next outcome is what clears the fact: a tab closed
in that window is asked once more and the answer is "wait". The same class
as the activity latch's one-second overshoot below.

**Two places it does not fire, and neither is a defect.**

- **Before the page has sticky activation.** A tab opened and closed
  without the user touching anything is never asked. A by-hand check that
  types nothing first sees no confirmation and has found nothing.
- **On a mobile browser.** A discarded tab, an app switch or the
  back-forward cache skip the event. This is a desktop-browser answer and
  the record says so.

**The other way round, the tab can ask for up to a second too long.**
`SyncActivityLatch` holds `uploading` visible for a one-second floor, so a
sub-second flush is something a user can see; a tab closed immediately
after the last byte went up is still asked. Harmless — the answer is
"wait" — and worth knowing before it reads as a defect.

**Nothing is delivered while the confirmation is up.** The five-second loop
does not go on working behind it: the browser blocks the page's main thread
for as long as the dialog shows, and delivery picks up the moment the user
chooses to stay. What that was measured on, and how, is ADR-0037's
2026-09-15 revision. What the question buys is the chance to stay, not a
window in which anything is sent.

And it is only ever a question. The edit was durable before the tab was
asked anything, so a user who leaves anyway comes back to it still queued
and it goes out on the next visit — the flush is the optimization and the
stored schedule the guarantee, here as everywhere else on this page.

### `.toJS` hands back a new JavaScript function every call

```yaml
trap:
  binds:
    - frontend/lib/core/lifecycle/hold_the_closing_tab_web.dart
```

`dart:js_interop` says it outright — "calling this on the same function
again will always result in a new JavaScript function" — and the failure it
causes is silent in both directions. A listener added as
`onBeforeUnload.toJS` and removed as `onBeforeUnload.toJS` is removed by
nothing: the second conversion is a different object, `removeEventListener`
matches none, and the handler outlives whatever installed it while holding
a reference to everything that closure captured. Convert once, and let the
remover close over that one object.
