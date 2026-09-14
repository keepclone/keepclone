# When sync runs, and what happens when it fails

Two components own the loop and `app.dart` owns neither. What a single flush
*does* is [`sync-engine.md`](sync-engine.md).

**When the loop runs is a decision, not an accident**
([ADR-0021](../../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md)).
There is no background sync: the client syncs while it is open, plus one
best-effort push as it leaves the foreground, so a note written just before
the app closes usually reaches the server rather than waiting for the next
launch. Best-effort means exactly that — when the platform's grace window
closes first, the queue rows stay intact and go out next time.

Both halves of that exit are built, and both are one method:
`SyncModule.deliverOnTheWayOut` flushes the queue and then asks the
scheduler for a flush (`flushNow`) — and **no transfer pass**: the window is
for the edit, and an upload the platform cuts off stays pending for the next
launch. The order is load-bearing rather than incidental — the
flush makes queue rows and the push reads them, so a push that ran first
would carry the previous version. The flush happens even with nobody signed
in, because durability does not depend on there being a session; only the
push is skipped. A schedule the process never got to take is still resumed
at the next launch, which is what covers the exits nothing is told about
([`outbox.md`](outbox.md)).

**One of the two exits actually waits.** `hidden` is the platform telling
the app it is going, so the attempt is started and never awaited — nothing
may delay the app leaving. `didRequestAppExit`, the desktop close button, is
the platform *asking*, and `OnLeavingForeground` awaits it. So the exit push
is bounded by a two-second timeout there. `ApiClient` bounds every request it
makes, but generously enough for a working server on a slow connection, and a
close button is not willing to wait that long to find out — so this bound is
on the *window*, not on the request, and stays two seconds. A
timed-out attempt reports `SyncSkipReason.timedOut` rather than a failure —
the flush it started may still be running, and a queue row is forgotten only
on the server's acknowledgement, so nothing is lost either way.

**Two components own the loop, and `app.dart` owns neither.**

- **`SyncScheduler`** (`sync/domain/`) says *when* a flush and a transfer
  pass run, next to the engine and the transfers that say what each does. It
  holds the interval, the timer, the two in-flight guards, the preconditions
  and the policy for a failed sync, and builds nothing: every dependency
  arrives through its constructor, which is what lets it be tested without a
  widget tree or a network.
- **`SyncModule`** (`sync/`) is the feature's module. It is the only place
  the per-session stack is assembled — `ApiClient` → `SyncApiClient` →
  `Aead1SyncCodec` → `HttpSyncTransport` → `SyncEngine`, and beside it
  `BlobService` → `AttachmentTransfers` — and the only place sync names what
  it needs from elsewhere. It publishes `syncNow()` and a stream of outcomes;
  `SyncEngine` is deliberately *not* on the provider context, because a
  caller reaching it directly walks around the in-flight guard.

**Two passes, two guards, one tick.** Each tick starts a flush unless one is
in flight and a transfer pass unless one is in flight
([`attachments.md`](attachments.md#transfers-beside-the-flush)), so a tick
during a long upload still pushes the edit typed meanwhile, and a tick during
a slow flush still starts the next pass. `syncNow` starts both, first making
every wanted picture due at once, and answers with the flush's outcome; a
pass publishes no outcome, because what a transfer did is not what the shell
reports as sync's health. A second timer was not added: it would duplicate
the activation handling, the suspension and the teardown for nothing.

**"Sync now" tries once what waits on its own.** Before the flush and the
pass start it leaves a full account for this attempt
(`AccountStorage.tryOnce`) and lets the next pass to start send every picture
the server refused as too large once more
(`AttachmentTransfers.retryTooLargeOnce`). Whatever is refused again waits
as it did — a full account takes a new baseline, a picture is marked again —
so it is one refusal per tap and never a loop, and a tick does neither. Once
the flush is over it reads the account's storage, so the figure on the sync
screen is fresh.

### A request sent beside the flush can sign the device out before the flush says why

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/sync_scheduler.dart
    - frontend/lib/sync/domain/account_storage.dart
```

A refused token is reported by the `ApiClient` that met it, whichever call
that was, and the sign-out it starts suspends sync and releases the stack.
When "Sync now" read the account's storage beside its flush, a 401 on the
read released the stack while the flush was still out, the flush's own 401
then belonged to a stack that was gone, and the tap answered `SyncSkipped`
instead of `SyncSessionRejected` — the outcome that tells the user why
nothing happened. So the read goes after the flush, and not at all when the
flush met a refused session or the stack is no longer the one it read for.
Anything else "Sync now" adds belongs in the same place.

**A pass is short even when the work is not.** The pass that keeps every
picture on the device downloads its backlog for a slice
(`AttachmentTransfers.backlogSlice`) and ends, and the next tick's pass reads
what the notes name again; an hour-long first sync is many passes rather than
one. So the transfer guard is free again every minute or so, and nothing
about the loop has to know how much is left. The backlog also waits for this
stack's engine to have pulled the log to its end (`SyncEngine.reachedEndOfLog`,
handed to the pass by the module), which is the one thing the two passes of a
tick share.

**A release cancels the pass and waits for the flush.** `_release` tells the
pass to stop and forgets it at once, then waits for a flush in flight as it
always did, then closes the client. The pass writes nothing once it has seen
the cancel, the closing client aborts its request, and the next stack starts
a pass of its own without waiting for that request to end. A session change
therefore never waits for a ten-megabyte upload; the blob stays pending.

**Signing out cuts off instead, and the order is the difference.**
`cutOff` stops the timer, forgets the stack, cancels the pass while keeping
hold of it, closes the client — and only then waits for the flush in flight
and the pass to finish. With the client closed both unwind without the
network, so what is waited for is local work: a page being applied and its
position saved, a fetched blob being stored. A download a drawing started
belongs to neither, so the cut-off also closes the stack's `BlobService`
(`SyncActive.closeBlobs`): it keeps nothing more, and a store already under
way is waited for with the rest. That work lands before
`AuthService` empties the database rather than after it, which a release
cannot promise — it forgets the pass, and it waits for the flush with the
client still open, so as long as the server takes
([`auth.md`](auth.md#signing-out)). It runs in the activation chain, after
every activation already received. A suspension — a revocation among them —
a re-enrolment and `dispose` keep the release.

**The preconditions arrive as a value, not a poll.** The module derives a
`SyncActivation` from `AuthService.session`: a session *and* a keyring
produce `SyncActive`, carrying the engine, the transfers and the hook that
releases them;
either one going produces `SyncSuspended`. The scheduler subscribes, so a
suspension stops the loop entirely rather than leaving it to discover a
missing session per tick. **The module follows the session only once the
launch drop has finished** (`UnnamedBlobDrop`, handed to it as a future): a
stack builds a `BlobService`, which can seal, and a picture sealed while the
drop runs would be pending and unnamed — what the drop removes
([`attachments.md`](attachments.md#a-picture-no-note-row-names-can-still-be-the-only-copy-a-queued-branch-needs)). The preconditions are then explicit — a session, a
keyring, no flush in flight, not disposed, and this build not being below
the server's API floor — and a tick that fails one is skipped, never queued.

`SyncActivation` is also the seam `F031` widens: a biometric lock drops the
keyring while keeping the session, and pulling stays safe without it, so
that becomes a third activation permitting pull and not push. Nothing
outside these two components may assume one keyring answer covers a whole
flush.

**The failure policy is in one place, and nothing is swallowed.** An
unreachable server is quiet — `ApiClient` turns every transport failure
into an `ApiException` with no status code, which is what makes "offline"
distinguishable from "broken". Everything else — a `SyncCodecException`
from encode, a `StateError` from deriving a record id with no keyring,
anything out of the purge loop — is logged at severe with its stack.
Before this, the widget that owned the timer caught only `ApiException`, so
all of that became an unhandled async error with no handler and no log,
every five seconds.

### A dropped route hangs for over two minutes unless the request is bounded

```yaml
trap:
  binds:
    - frontend/lib/core/network/**
```

A server whose address stops being routable — the ordinary case for a
self-hosted backend reached over a VPN — does not refuse the connection, it
swallows it. The attempt then runs until the platform exhausts its SYN
retries: measured at **2 m 10 s** on Linux and Android, six retries being the
default on both. Neither Dart nor `package:http` bounds that on its own, so
for as long as `ApiClient` set no timeout the whole chain below could not
fire — the loop went on ticking every five seconds, each tick finding a flush
in flight and publishing `SyncSkipped(alreadyRunning)`, and the app bar went
on saying everything was synced.

**Two bounds, not one** (`core/network/api_timeouts.dart`). A request has two
phases and they fail for different reasons: `Client.send` completes when the
response *headers* arrive, `Response.fromStream` when the body has been read.
A route that is gone can only ever hang in the first, and only the second
gets slower with a larger answer — so the first is 10 s and the second 20 s.
One number would have to be either too tight for a big first pull page or too
loose to notice a dead link in seconds.

**Both phases exist on the web too.** `BrowserClient.send` completes when
`fetch` resolves, which is when the headers are in; the body is a stream read
afterwards, exactly as `IOClient`'s is. A `kIsWeb` widening of the headers
bound was written into this task's plan on the belief that web buffered the
whole response before completing `send`, and reading `package:http` 1.6.0
disproved it.

`.timeout` abandons the future rather than aborting the transport, so the
socket stays open until the platform gives up on it. That is the trade:
closing the shared `http.Client` would abort every other call in flight, and
what has to stop waiting is the app, not the kernel.

### An upload spends its bytes before the headers, not after them

```yaml
trap:
  binds:
    - frontend/lib/core/network/**
    - frontend/lib/sync/data/attachment_api_client.dart
```

The two bounds above split a request by *when* it fails, and the obvious
reading of that split — headers are small, bodies are large — is wrong for
anything that sends a large body. `Client.send` completes when the response
headers arrive, and the request body has to be written before a server can
answer at all: **a 10 MiB upload is spent inside the 10 s headers bound**,
while the body it then reads is a one-line ack.

So a blob call takes the generous bound on the phase that carries the bytes
and the default on the other, and which phase that is depends on the verb — a
`PUT` takes it on the headers, a `GET` on the body
(`core/network/api_timeouts.dart`, `blobBodyTimeout`). Putting it on the body
for both would have cut every large upload off at 20 s while leaving the
transfer nobody was waiting for unbounded; putting it on both phases of both
verbs would have thrown away the seconds-not-minutes answer to a dead route
that the whole trap above is about.

A bound that expires must arrive as an `ApiException` with a null status,
like every other transport failure — that is what `classifySyncFailure` reads
as unreachable. Given a type of its own it would classify as a defect and
turn the app bar amber over an unplugged cable. **Which bound it was rides
beside the null status** (`ApiException.timedOutIn`), for the one caller that
tells them apart: the transfer pass puts off a download whose body stalled —
that server answered — and puts off nothing for one that never saw its
headers ([`attachments.md`](attachments.md#fetching-one-back)).

**What a failure *is* lives apart from what is reported about it.**
`classifySyncFailure` answers the first — unreachable, temporary,
permanent, update-required, a refused session, or a defect — and both
`SyncEngine` and `SyncScheduler` ask it: the engine to decide whether to
hold the rows a push carried, the scheduler to decide what to publish. Two
classifiers would have drifted, and the drift would be an outbox replaying
a batch the user was told was refused
([ADR-0028](../../../doc/adr/0028-outbox-gate.md) §3).

**A 401 is the one that cannot be read off a status code.** What it means
depends on which kind of client sent it, and only the API boundary knows
that ([`auth.md`](auth.md)): it raises `SessionRejected`, which the
classifier reports as `SyncSessionRejected` and does not act on — the
session has already ended, and the scheduler stops because the session went
null. The outcome exists so the status does not record a revocation as a
failure: the tracker branches on it and marks neither offline nor failed,
and what the user sees is the login screen the auth gate swapped in
([`auth.md`](auth.md)). It is named for the *session* because two other
refusals
share this classifier and neither is this one: content the server will never
accept is `SyncRejected`, with the rows it named already held, and a client
below the API floor is `SyncUpdateRequired`, which blames no row. The
permanent class is listed rather than taken as "any 4xx", because the rest
of that class says something else entirely: a 404 is the wrong address and a
429 is "not now".

**Below the floor, the loop stops rather than retrying.**
`ApiClient` puts `Keepclone-Api-Version` on every request, and a server that
answers **426** has said something no later tick can change
([ADR-0029](../../../doc/adr/0029-api-version-negotiation.md) §4). So
publishing `SyncUpdateRequired` cancels the timer and raises
`SyncModule.updateRequired`, a fifth precondition every subsequent attempt —
including a pressed "Sync now" and the exit push — reports as
`SyncSkipReason.updateRequired`. One refusal per launch, not one every five
seconds. The next `SyncActive` clears it, because a re-enrolment may be
pointed at a server with a different floor.

Only the server half stops. Notes are still written, snapshots still queue,
and the queue drains once the build is new enough — so the prompt is a
standing `MaterialBanner` above the notes list
(`sync/presentation/update_required_banner.dart`) rather than a gate or a
dialog, and it carries no action, because every remedy is outside the app.
Before enrolment the same fact arrives from `/server/info` instead: the
login screen compares `apiVersion` against `minApiVersion` and renders the
explanation in place of the key field, naming both numbers. A server that
sends neither field is read as speaking version 1, which is exactly what a
server predating them speaks.

**On teardown the loop stops before its stack goes.** A flush already in
flight finishes, its outcome is dropped rather than reported — a failure
from a session the user has already left is not one anyone can act on — and
only then is the `ApiClient` closed. `Module.dispose()` is `void`, so the
module starts that without blocking the widget tree.

The exit push lives here too, as another caller of `syncNow()`
(`deliverOnTheWayOut`, above), and `SyncStatusTracker` as a listener on
`outcomes` ([`sync-status.md`](sync-status.md)). The module holds the
`SnapshotQueue` for the first of those and for signing out, which settles
and then stops it, and it is the one dependency it has that is not
per-session: the queue outlives every session, because what it holds has to
survive a session ending — a revocation keeps it — and one beginning.

`HttpSyncTransport` talks to the real backend; `MockSyncTransport` remains
for tests. Swapping the real one in required no change to `SyncEngine` or
the repositories, which is what the abstraction was for.
