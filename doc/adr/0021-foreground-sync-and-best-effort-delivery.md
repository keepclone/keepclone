---
id: ADR-0021
kind: decision
title: Sync runs in the foreground; delivery is best-effort on the way out
area: system
status: accepted
built: partial
built_note: >-
  platform-scheduled background delivery is deferred, not rejected
decided: 2026-08-03
rationale:
  - id: r1
    kind: logical
    claim: >-
      Mobile operating systems and browsers do not run this app
      continuously, so "sync all the time" was never on offer — only
      "sync sometimes, through a platform scheduler, under rules the
      platform sets".
  - id: r2
    kind: logical
    claim: >-
      Inbound freshness is not a reason to build that. Notes are read
      when the app is opened, and sync-on-open makes them fresh at
      exactly that moment; a device that pulled while nobody was looking
      spent battery to be ready for a moment that had not arrived.
  - id: r3
    kind: logical
    claim: >-
      Outbound delivery is a reason. A note can be correct on the device
      that wrote it and invisible everywhere else until that same device
      is next opened, possibly days later.
  - id: r4
    kind: logical
    claim: >-
      Receiving needs no key and sending does, so an unattended push
      needs the account's keys readable with no user present. That makes
      scheduled background delivery mutually exclusive with the
      platform-enforced form of a biometric gate, and the pair has to be
      decided together.
alternatives:
  - name: A platform-scheduled job draining the outbox
    rejected_because: >-
      Deferred rather than rejected. It is the one thing that helps when
      the process is killed outright, and adopting it costs the strong
      form of the biometric lock permanently.
  - name: Background sync to propagate deletions
    rejected_because: >-
      A device that never comes back online never hears anything, so no
      amount of background work makes it a guarantee. The answer to a
      lost device is revoking it, not racing it.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0021
binds:
  - core/crates/keepclone-core/src/application/sync.rs
  - core/crates/keepclone-core/src/application/lifecycle.rs
  - mobile/lib/sync/sync_clock.dart
  - mobile/lib/sync/sync_running.dart
  - mobile/doc/architecture/sync.md
detail:
  - mobile/doc/architecture/sync.md
---

# ADR-0021: Sync runs in the foreground; delivery is best-effort on the way out

The app syncs while it is open and online. There is no background sync. An
edit is delivered by a best-effort push as the app leaves the foreground,
and by the ordinary loop the next time it is opened.

## Why not background sync

Mobile operating systems and web browsers do not run this app continuously,
so "sync all the time" was never on offer — only "sync sometimes, through a
platform scheduler, under rules the platform sets". That machinery is worth
building only for a need it uniquely serves, and there are two candidates.

**Inbound freshness is not one.** Notes are read when the app is opened, and
sync-on-open makes them fresh at exactly that moment. A device that pulled
while nobody was looking would have spent battery to be ready for a moment
that had not arrived.

**Outbound delivery is.** The case is ordinary: write a note, close the app.
Or be interrupted mid-note by a phone call. The edit is debounced before it
becomes a queue row ([ADR-0016](0016-snapshot-cadence-and-retention.md)) and
the push that carries it out runs on a foreground timer, so a note can be
correct on the device that wrote it and invisible everywhere else until that
same device is next opened — possibly days.

Deletion propagation was considered as a third and rejected as a reason. A
note deleted on one device does not stop existing on another until that
other device syncs, and no amount of background work makes that a guarantee:
a device that never comes back online never hears anything. The answer to a
lost device is revoking it ([ADR-0003](0003-opaque-per-device-tokens.md)),
not racing it.

## What is built instead

The outgoing queue is already an **outbox**. Two delivery attempts sit on
top of it:

- **On the way out.** A lifecycle observer flushes pending edits into queue
  rows and asks the scheduler to push, inside whatever grace the platform
  gives a backgrounding app — seconds on iOS, varying on Android. It is
  best-effort by construction: when the window closes first, the rows stay
  queued and intact. The order within it is not optional — the flush makes
  rows, the push carries rows, so a push that ran first would carry the
  previous version and leave the edit that prompted it behind.
- **On the way in.** The ordinary foreground loop, which is what actually
  guarantees delivery.

Reliable delivery independent of the app being opened — a platform-scheduled
job draining the outbox — is deferred, not rejected. It is the one thing
that helps when the process is killed outright.

## Pull and push are not symmetric

This is the part that surprises, and it is why deferring the scheduled job
is cheap while adopting it is not.

**Receiving needs no key.** A device can pull ciphertext and store it with
no keyring at all; only rendering needs the keys. That is what lets a locked
app go on syncing at all
([ADR-0020](0020-key-management.md), [ADR-0008](0008-auth-token-in-secure-storage.md)).

**Sending does.** A push must seal, which needs the keyring. So an
unattended push requires the account's keys to be readable with no user
present.

Today they are: the keyring sits unwrapped in the platform keychain and is
read on every launch, which is what makes the passphrase an enrolment-time
secret. Nothing here changes that. But it means a **platform-enforced**
biometric gate on the keyring entry — the strong form, where the OS refuses
to hand over the key without the user — is mutually exclusive with scheduled
background push. The weak form, where the app reads the key and puts a lock
screen in front of it, is compatible with everything and protects against
the threat the gate is actually for: someone holding your unlocked phone.

Whoever builds the biometric lock chooses which form, and that choice is
what decides whether scheduled background push stays available.

## Cost accepted

- **A device's cursor advances only when its app is opened**, so tombstone
  collection is slower than it would otherwise be
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)). Correctness does
  not depend on it — worst case rows linger — and the inactivity sign-out
  already bounds the pathological case.
- **A killed process loses the delivery attempt**, not the edit. The queue
  row survives; only its timeliness is lost.
- **Cross-device latency is a function of how often you open the app**, not
  of any interval the app controls.
- **The web has no exit grace at all.** Blocking tab close with a
  confirmation when unsynced work exists is a legitimate answer there rather
  than a consolation prize, and it is the kind of thing a user forgives
  because it is honest.

## To change

Adopting scheduled background delivery is not a schema or protocol change —
the cursor protocol is untouched and the outbox already exists. What it
costs is the strong form of the biometric lock, permanently, because an
unattended push needs the keys the strong form withholds. Decide that pair
together or not at all.

## Revisions

- **2026-09-15** — The web's own question is answered.
  [ADR-0037](0037-web-is-a-supported-target.md) holds a closing tab while
  this device holds an edit the server has not got, in the browser's fixed
  wording.
  Nothing else here changes.

- **2026-08-10** — Not every exit is the same window, and one of them waits.

  The decision above describes a single grace window the app takes what it
  can from. Building it (`F039`) found two, and they differ in kind rather
  than in length.

  When the platform *tells* the app it is going — `AppLifecycleState.hidden`
  — the attempt is started and never awaited, exactly as described. But the
  desktop close button *asks*, through `didRequestAppExit`, and that one the
  app can genuinely wait for. So it does, bounded by a two-second timeout,
  which makes it the only exit here with a real chance of delivering.

  The bound is not a style choice. An unbounded wait would let a server that
  accepts a connection and then says nothing hold the window open
  indefinitely — a lost edit turned into a window that will not close, which
  is a worse trade than the one this decision accepts. `B018` has since given
  every request a bound of its own, and this one survives it unchanged: that
  bound is sized for a working server on a slow connection, and a close
  button is not willing to wait ten seconds to find out. Two seconds is a
  statement about the window. A timed-out attempt is reported as a skip, not
  a failure: the flush it started may well still be running, and nothing is
  lost either way, because a queue row is forgotten only on the server's
  acknowledgement.

  This changes no cost accepted below. The web still has no exit grace, and
  now has a second reason to be its own question: `beforeunload` is
  synchronous, so it cannot await a push at all — it can only ask the user
  to wait. That is `U006`'s to answer.

- **2026-08-05** — Best-effort applies to *delivery*, not to intake.

  This decision's "best-effort" is about when a push gets out, and it was
  read more broadly than intended: the pull side skipped a record it could
  not read, on the same reasoning, and lost it permanently because the
  cursor is forward-only. Worse, only `FormatException` was caught, so any
  other failure inside an apply propagated — leaving the cursor unsaved, the
  page replaying forever, and the outbox undrained behind it, because pull
  runs before push.

  [ADR-0024](0024-unapplicable-records-are-quarantined.md) replaces both:
  an unapplicable record is held and its record frozen in both directions,
  while the rest of the account goes on syncing. Delivery stays best-effort;
  what stops being best-effort is *keeping* what arrived.

  One consequence for the outbox described above: a queued row is no longer
  unconditionally pushable. A row belonging to a frozen record waits, because
  pushing a whole-record snapshot built without a version this device could
  not read would overwrite content it never saw.
