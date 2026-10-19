---
id: ADR-0021
kind: decision
title: Sync runs in the foreground; delivery is best-effort on the way out
area: system
status: accepted
built: partial
built_note: >-
  platform-scheduled delivery of records is deferred, not rejected; a
  picture upload started again after a kill, with no screen, is not
  built (F158)
decided: 2026-08-03
revised: [2026-08-05, 2026-08-10, 2026-09-15, 2026-10-19]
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
  - id: r5
    kind: empirical
    claim: >-
      A picture cannot go up in the foreground alone on a slow link.
      Android blocks a backgrounded app's network 5 to 10 seconds after
      it leaves the front and freezes the process about 70 seconds
      later, and a stalled upload goes up whole again at the next
      visit; a 4 MB photo on a 320 kbit/s uplink needs about two minutes
      in front, so a person who uses the phone in short visits never
      gets it to another device. Measured on Android 16 in `B167`.
  - id: r6
    kind: logical
    claim: >-
      A picture is sealed when it is attached, and sending its sealed
      bytes needs the device token and no key. So a job that carries the
      upload after the app leaves, while the process lives, reads no
      key, and r4's trade with the biometric gate does not arise for it.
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
  - name: The shell holding the process while the core's own pass sends the picture
    rejected_because: >-
      The core's client would have to be driven from a process the app
      may have left, on Android, and iOS's background sender is the
      operating system's whatever the core does; the core handing the
      upload out as an order serves both phones (RFC011 c, not chosen;
      d chosen).
  - name: A package moving the picture's bytes on both phones
    rejected_because: >-
      It keeps each order, the device token in it, in its own on-disk
      database, which ADR-0008 forbids, and the shell's half written by
      hand costs no dependency (RFC011 e, not chosen).
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0021
binds:
  - core/crates/keepclone-core/src/application/sync.rs
  - core/crates/keepclone-core/src/application/lifecycle.rs
  - mobile/lib/sync/sync_clock.dart
  - mobile/lib/sync/sync_running.dart
  - mobile/lib/sync/picture_uploads.dart
  - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/PictureUploadJob.kt
  - mobile/doc/architecture/sync.md
detail:
  - mobile/doc/architecture/sync.md
---

# ADR-0021: Sync runs in the foreground; delivery is best-effort on the way out

The app syncs while it is open and online. There is no background sync. An
edit is delivered by a best-effort push as the app leaves the foreground,
and by the ordinary loop the next time it is opened.

One thing goes on after the app leaves: a picture's upload. The core
hands it to a job of the platform's own, which keeps sending once the
person has switched away ("A picture's upload outlives the app",
below).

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

## A picture's upload outlives the app

A note is small and goes out in the grace a departure gets. A picture is
not: on a slow uplink a photo needs minutes, Android cuts a backgrounded
app's network within seconds, and a cut upload starts again from its
first byte (r5). Someone who uses the phone in short visits would never
get the picture to another device, where Google Keep finishes the upload
on its own.

So a picture's upload is carried by the platform after the app leaves.
The core hands each owed picture to the shell as an order — the request
as it builds it, the sealed bytes in a file — and reads the answer the
shell brings back exactly as it reads its own
([ADR-0014](0014-attachments-as-content-addressed-blobs.md) §7). On
Android the order goes to a user-initiated data transfer job of the
app's own (a data-sync foreground service below Android 14), started
while the app is visible, with the notice the platform requires; on iOS
it will be a background `URLSession`. The job retries nothing: an order
that fails is answered, and the core sends it again at its next hand-out.
While the process lives the orders are held in memory and the device
token rides in them, written nowhere
([ADR-0008](0008-auth-token-in-secure-storage.md)). After a kill,
Android starts the job again, and the job starts the core with no
screen, which hands every owed picture out again (RFC029 c).

While the process lives this is not the trade "Pull and push are not
symmetric" describes: the picture was sealed when it was attached, and
sending its sealed bytes needs the device token and no key (r6). It is
not background sync either. Only a picture already sealed goes, and only
its bytes; no record is pulled or pushed, and edits still wait for the
departure push or the next open.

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

- **2026-10-19** — **A picture's upload outlives the app** (`F157`,
  RFC011 d, RFC029 c). The foreground rule left a large picture on a
  slow link to visits long enough to send it whole, which short visits
  never are (r5). The core now hands each picture's upload to a job of
  the platform's, which keeps sending after the app leaves; while the
  process lives the job reads no key, so the biometric trade does not
  arise for it (r6). After a kill the job starts the core with no
  screen (RFC029 c). Records are untouched: the outbox still drains in
  the foreground and on the way out.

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
