# What sync says about itself

One value, read by every surface that shows any of sync. Where the facts it
is built from come from: [`outbox-gate.md`](outbox-gate.md) for the held
rows, [`sync-engine.md`](sync-engine.md) for the quarantined versions.

`SyncStatusTracker` holds one `SyncStatus`, `SyncModule.status` publishes
it, and every surface that shows any of sync reads that one value. Before
this there were two counts of the same thing — the notes list's and the
account screen's — each refreshed by hand after a different set of actions,
and a device that was syncing fine looked exactly like one that had been
broken for a week.

**The tracker only keeps it true; the derivation is a pure function.**
`SyncStatus.from` takes the facts read together — the persisted last
success, the pending count, the held rows, the quarantined versions,
whether the build is below the API floor, whether the account is full and
which records wait for room, whether the last attempt was unreachable or
failed, and what sync is doing right now — and returns the
activity, the health, the loudness, the severity, the remedy and the
systemic rows' own remedy. It can
therefore be tested exhaustively without a clock, a database or a stream,
and the tracker is left with subscribing, persisting and re-reading.

## Two axes, because there are two questions

[ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md). *What is
it doing* and *can it* are independent, and every sentence the app wants to
say is a cell in that grid:

```
SyncActivity   idle | downloading | uploading      -- what it is doing
SyncHealth     healthy | blocked | broken          -- whether it can
```

`F001` had one enum — `synced | waiting | attention` — and it could not say
either thing. A checkmark was shown for the whole of an attempt, because
nothing could say an attempt was running; and being offline rendered as the
same upload glyph as having edits queued, because both reached `waiting`.
Adding values would not have fixed it: the axes multiply, so one enum would
need their product and then double again on the next fact.

**Health is about capability, not about how much is outstanding.** Three
changes queued on a working connection are `healthy` — what says they are
waiting is the activity and the count on the badge. `blocked` is the server
not reached, an attempt failed, or nothing synced for longer than the
staleness window. `broken` is a record set aside in either direction, a
build below the API floor, or a full account. That last cut is the one
`SyncRemedy` already drew between "try again" and "update the app" or
"report", which is why the health axis cost almost nothing to add.

## How loud, and the two windows

`SyncLoudness` is derived beside the other two and is the **only** thing the
colour comes from:

```
healthy                                    -> calm
blocked, recent                            -> calm   (offline is normal)
blocked, past 24 hours   (isStale)         -> warn
blocked, past 7 days     (isStuck)         -> alarm
broken, severity local                     -> warn
broken, severity systemic                  -> alarm
broken, the account full                   -> alarm  (whatever severity says)
```

Being offline is quiet while it is recent, because it is the expected state
of an offline-first app and a warning that is usually correct is one people
learn to ignore. It escalates on **time alone**, never on what the user did:
the first window says the notes on screen may be out of date, the second
that this is not a connection which comes back on its own.

Loudness is derived in the domain and not in the icon, so the glyph, the
tooltip, the account tile and the sync screen cannot disagree — which is
`F001`'s own defect one layer up.

**A blocked state that has just failed is calm.** That is a deliberate
change: it used to be amber at once. The next attempt is five seconds away
and a refusal that clears on the next tick is not worth a warning, so it
escalates on the same clock as being offline. The screen says it in words
immediately, and the glyph already says sync is not happening.

## The activity floor

A whole flush against a nearby server finishes well under a second, against
a five-second loop, so an activity published straight through would be built
and never seen. `SyncActivityLatch` (`sync/domain/`) enters a state the
moment it is reported and will not leave it before one second has passed.

- **It is in the domain, not the widget.** Two surfaces latching their own
  copies would disagree about what sync is doing.
- **It never latches health.** The floor may delay good news settling; bad
  news travels on the other axis and goes straight through.
- **Only the last report during a floor survives it.** Two phases that both
  complete inside one second show as the first, then whatever is true when
  the floor lifts. Nothing false is shown, and a flush with one phase — which
  is nearly all of them — is unaffected.
- **A floor that lifts with nothing else wanted changes nothing.** Settling
  is the engine's to report, in the `finally` around `flush`.

### The floor must never make the icon claim something is fine

```yaml
trap:
  binds:
    - frontend/lib/sync/presentation/sync_status_icon.dart
    - frontend/lib/sync/presentation/sync_status_text.dart
```

An attempt can pull a page and then fail, so a status can carry
`downloading` *and* an unreachable server at the same instant. Both the
glyph and the sentence therefore switch on **health first** and describe the
activity only when health is `healthy`. Reversing that order is what would
turn the floor from a way of making a fast sync visible into a way of
delaying a failure by a second.

## An attempt with no work says nothing

`SyncEngine` takes an `onActivity` callback, defaulted to a no-op, and
reports:

- `downloading` when a pull page carries records this device did not write —
  its own writes coming back are an echo, not news arriving — and when the
  prioritised fetch before the first pull actually returns something;
- `uploading` before a non-empty batch goes out;
- `idle` in a `finally` around `flush`, so it settles on the early return the
  rejoin re-read takes and on the way out of a throw.

**Uploading has a second source: the attachment transfer pass**, which runs
beside the flush rather than inside it
([`attachments.md`](attachments.md#transfers-beside-the-flush)). It reports
`uploading` once it has a named picture to send and `idle` when its uploads
end, and nothing for downloads. It reports into
`SyncStatusTracker.reportTransferActivity`, not into the flush's slot: a
flush ending during a long upload reports `idle`, and with one slot that
would settle the icon over bytes still going up. The tracker hands the latch
`uploading` while either source says so, and otherwise whatever the flush
says ([ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md),
2026-09-14). A transfer never publishes an outcome, so it never changes
health, and the badge still counts edits only.

An attempt that finds nothing reports nothing, which is what keeps the
five-second loop against an idle server from strobing the icon for a second
in every five, forever.

**It travels on its own seam, not on `SyncOutcome`.** An outcome is what one
attempt *did* — a terminal fact — and mixing transient progress into that
sealed class would make every existing `switch` over it wrong in a way the
compiler cannot point at.

**The engine is per-session and the tracker is not.** `SyncModule` builds
the tracker once and assembles an engine per session, so the reporter is
*pushed* into the engine at assembly (`onActivity: _tracker.reportActivity`)
rather than pulled by a tracker that would have to re-find whichever engine
is current.

## The next attempt is read live, never carried on the status

### Nothing that moves with the clock may be a field on `SyncStatus`

```yaml
trap:
  binds:
    - frontend/lib/sync/domain/sync_status.dart
    - frontend/lib/sync/domain/sync_status_tracker.dart
```

`SyncStatus` compares by value so that the tracker republishing every five
seconds does not rebuild the tree. `SyncScheduler.nextAttemptAt` moves
forward on every tick, so putting it on the status would make every
republish a change — and the notes grid, the app bar and every note card
would rebuild once per tick. It is forwarded as `SyncModule.nextAttemptAt`
instead, and the one widget that counts down subtracts from `now` itself.

`nextAttemptAt` is an instant and not a duration, and it is null whenever
there is no loop — suspended, disposed, or stopped by the API floor. A flush
the user asked for does not move it: `Timer.periodic` keeps its own
schedule, and saying otherwise would be a countdown that lied.

## The rows ride on the value, not beside it

`SyncStatus` carries the `OutboxHoldDetail`s and `QuarantineDetail`s
themselves, not their lengths, so the screen that names a record and the
icon that counts them are one fact rendered twice. A screen that loaded its
own list would be the `F001` defect again, one layer up. That makes **value
equality load-bearing**: `SyncStatus`, `OutboxHoldDetail` and
`QuarantineDetail` all compare by value — with `listEquals` from Flutter's
foundation rather than `package:collection`, which is a transitive
dependency only and would trip `depend_on_referenced_packages`.

**`SyncStatus.needingAttention` is the filter everything derives from.**
It is `held` minus the rows held under `frozen-by-owning-domain`, because
that one is not a fault: it is a version waiting on the note's own editor
([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)),
and it clears when the user closes the note. Health, severity and remedy all
read the filter, so such a row makes nothing amber — while
`pendingChangeCount` still counts it, so the shell says an edit is waiting
rather than looking synced.

**`RecordAttention` is the same facts keyed by record instead of by
direction** (`sync/domain/record_attention.dart`). A record can be held
outbound *and* quarantined inbound, and what the user is told depends on
both: `isFrozen` (this device may not write it — a quarantined version, or
the ladder's read-only rung), `hasWaitingEdit`, `isHeldByItsDomain`,
`canRetry` and `isSuperseded`. `canRetry` is the one worth reading twice:
retrying a record whose inbound side is held only re-queues a row the next
gate pass holds again, so the button is a lie there. `recordsNeedingAttention`
groups the filtered list; `attentionFor` groups the whole of it, because a
note's editor is the one surface that reports the note's own domain holding
a version.

**The last successful sync is durable**, in `key_value` beside the pull
cursor (`last_successful_sync`, ISO-8601 UTC). A timestamp that reset every
launch could only say "not since this app opened", which every healthy
device is true of for its first five seconds. A value that will not parse
reads as "never": a status is not worth failing a launch over. It is also
what answers **"when did this device last hear from the server"**, because a
flush is pull-then-push — so the inbound impact sentence is new and the fact
behind it is not.

**Before the first read, `observed` is false.** That is not a fourth health
value: it says the facts have not been looked at, which is not a claim about
any of them. It matters for the frame or two before the read that replaces
it — the read starts when the modules are built, long before the tree renders
— and it exists so those frames draw a plain cloud and say "Checking…"
rather than a checkmark over an account nobody has looked at.

**Severity is the domain's and loudness is the shell's**
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md) §6,
[ADR-0028](../../../doc/adr/0028-outbox-gate.md) §6). `RecordHandler` declares
`holdSeverity` — abstract with no default, like `fetchedWhen` and
`resolveFork`, so a kind added later cannot inherit an answer nobody thought
about. Notes and labels are `local`, settings and devices `systemic`. The
gateway routes the question (`severityOf`), the status takes the worst
outstanding, and it decides red from amber **inside** a broken state: the
warning token for `local`, `colorScheme.error` for `systemic`. A quarantined
version with no kind at all counts as systemic — it failed before anything
could say what it was, so it cannot be ruled out as the account's own state.

**Colour is never the only carrier.** Amber is this app's seed colour, so
`colorScheme.tertiary` and its neighbours are all in that family and a
warning drawn from one would read as decoration; the warning is an explicit
token per brightness, in the `StatusColors` theme extension. The same
sentence the colour stands for is on the tooltip and on the button's
semantics **value** — beside the label `Sync status`, which is the half that
does not move and so the half a lookup by name can ask for. Both are
annotated inside the button's `icon` slot: a `Semantics` wrapped *around* an
`IconButton` becomes a node of its own and leaves the button nameless.

**Every broken state names exactly one remedy** — update the app, free
space, report, or sync now, in that order — derived from the typed hold and
quarantine reasons and the account's state, worst first.
`undecryptableEnvelope` sits under "sync now" deliberately: a key that has
not arrived yet does arrive, and the retry is what applies the record then.

**A systemic hold has a remedy of its own beside it.** `remedy` speaks for
everything outstanding, so beside a full account it is free space and
beside a held note it can be the note's. `systemicRemedy` is the same
ladder asked over the held rows and quarantined versions whose kind is
systemic, and over being below the API floor, with the account's fullness
left out — so it is never free space, and it is `none` exactly when
severity is `local`. Which rows are systemic is picked out once, in
`from`, and both severity and the systemic remedy read that one answer: a
second copy of the rule that a version with no kind counts would be two
answers to one question. The icon and the sync screen name `remedy`; the
systemic banner names `systemicRemedy`.

## A full account is a state of the account, and says so

[ADR-0028](../../../doc/adr/0028-outbox-gate.md) §3,
[ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md)
2026-09-14. A write refused `account_full` holds no row
([`outbox-gate.md`](outbox-gate.md)); the session's `AccountStorage` is
full instead, and `SyncModule.accountFull` publishes it. The tracker listens
to that notifier the way it listens to `updateRequired` — a standing state
rather than an outcome — and the status carries `accountFull` beside it.

- **Broken, alarm, `SyncRemedy.freeSpace`.** Nothing retrying clears it and
  the user is the one who can, so it is broken and loud whatever severity
  says. Severity does not move, because nothing is set aside: the systemic
  banner stays down, and the icon and the sync screen are where it is said.
  Nor does the systemic remedy, so a banner a held settings record raises
  beside a full account names that record's remedy and not free space.
  The remedy ranks after "update the app" and before "report", because
  freeing space moves everything that waits.
- **`waitingRecordIds` only while full.** The records with a queued row no
  hold claims (`SyncRepository.unheldRecordIds`) are read and carried while
  the account is full, and the value derives none otherwise. On an account
  with room a queued edit is on its way, and carrying the ids anyway would
  republish the status, and rebuild the notes grid, on every edit.
- **The inbound sentence stays quiet** when a full account is the only thing
  wrong (`SyncStatus.isOnlyTheAccountFull`): pulls go on, so "nothing has
  come in since" would be false.
- **What the account stores is not on the status.** It moves with every
  write anywhere on the account, for the reason the next attempt moves with
  the clock, so it is `SyncModule.accountStorage`, read when the sync screen
  opens (and at the moments `sync-engine.md` lists) and never republished
  with the status.

## What each surface says

- **`SyncStatusIcon`** (`sync/presentation/`) is the app bar's glance. The
  glyph comes from health first and activity second; the colour from
  loudness and nothing else; the badge from `pendingChanges`. A settled
  cloud-with-a-check is reachable only with nothing running and nothing
  queued. While sync is working the icon pulses — an `AnimationController`
  on a leaf widget, started and stopped in `didUpdateWidget` so nothing
  drives an animation from a build. Tapping it opens `SyncScreen`.
- **`SyncScreen`** is where "why, and what does that cost me" is answered:
  the state sentence, when this device last synced, the impact **in both
  directions**, a live countdown to the next attempt with `Sync now`, and
  then the held and quarantined records. `outboundImpact` is always sayable
  and `inboundImpact` is null while sync is healthy, so "nothing is waiting
  to go out" beside "this device may not be showing the latest" is a real
  pair of sentences — which is the case an empty outbox used to hide. Each
  record card names its kind, the head of its id, the reason in the user's
  terms and, where the server named one, its code; it offers `Retry` where
  `canRetry` says one can work and `Copy detail` always. While the account
  is full it says how to free space under the headline, and under the last
  sync it shows what the account stores — "412 MB of 1 GB used" over a bar
  in the error colour while full, or "412 MB used" and no bar when nothing
  bounds the account, and nothing before a read has come back. A record
  holding a picture the server refused as too large gets a card beside the
  held ones, which opens the record through `SyncModule.openRecord`: the
  composition root pushes the note's editor, because sync imports no
  feature ([`attachments.md`](attachments.md#a-full-account-and-a-picture-too-large)).
- **`SystemicHoldBanner`** is the escalation ADR-0026's "Escalation, not
  lockdown" asks for: a held note is a marker on one note, a held settings
  record is systemic and raises an app-level banner. It sits between
  `UpdateRequiredBanner` and `RecoveryKitBanner` in the notes list, and
  stays down while the first of those is up — a client below the API floor
  is systemic by definition, and two banners for one fact is one too many.
  What it says is `systemicHoldSentenceFor`: that the account's own state
  is held, and `systemicRemedy`'s sentence — never the headline the icon
  and the screen share, for the reason the trap below gives. "See what is
  held" opens the sync screen, which says both.
- **The account screen says nothing about sync**, and that is the decision
  rather than an omission. It carried a Sync tile and a way in to the held
  records while `SyncScreen` was the only place either lived; once the icon
  opened a screen that answers the same questions in full, the tile was the
  same facts on a second page, refreshed on its own schedule — which is the
  shape of the defect this page opens with. The one status it still reads is
  the pending count in the sign-out dialog, and that is not a report: it is
  what tells the user they are about to lose work.
- **The note itself.** `NoteCard` takes an `attentionMessage` — a plain
  sentence, resolved by the list from `attentionMessagesFor`, so notes'
  presentation never imports sync's domain types — and marks the card with
  the reason on the marker rather than only in its colour. It takes a
  `waitingMessage` too, from `waitingMessagesFor`, while the account is
  full: a grey mark in the same slot, yielding to a held record's and to an
  unreviewed copy's ([`notes-list.md`](notes-list.md)). The editor
  resolves `attentionFor` once and, for a record this device may not write,
  refuses the edit everywhere at once: title, body, labels, pin and
  archive. They all assemble the same snapshot, so a pin that quietly
  queued a row the gate would hold makes "read-only" a lie. Above the title
  it says why, and that what is on screen is this device's own last
  version.

- **A closing browser tab**, which is a reader rather than a surface: it
  draws nothing and asks one question. `SyncStatus.hasUndeliveredWork` — a
  queued row no fault is holding, bytes on their way up, or a picture whose
  bytes have not gone (`undeliveredAttachmentBytes`) — is read at the
  instant the tab tries to go, and while it is true the tab asks before it
  closes, in the browser's own wording. It is half the answer: an edit
  still inside the debounce window is not a row yet, and
  `SyncModule.hasUndeliveredWork()` is what puts the two together
  ([`outbox.md`](outbox.md),
  [ADR-0037](../../../doc/adr/0037-web-is-a-supported-target.md) r5). It is
  the one reader for which the icon above may say nothing: a picture's note
  is delivered, so the glyph is settled and the badge is empty while the
  tab still asks. [`outbox.md`](outbox.md) is where that is argued.

**There is no discard action, and that is a decision.** ADR-0028 §5's
"discard when superseded" is the engine's: the gate lets a newer row past a
permanently rejected one, and delivery drops the rows it supersedes
(`SyncRepository.discardSuperseded`). Retry is the safe superset — it drops
every held row for the record and re-assembles from the domain tables — so
a discard the user could press could only cancel an undelivered edit while
the shell went quiet over a stale copy on the server, which is the loss
ADR-0024's "What the user sees" exists to prevent. Where a newer row is
waiting behind a held one, the list says so in words instead.

**Nothing on that screen is note content.** It names records, and both
reportable types are constructed so that they have no field which could
carry a payload — which is what makes `Copy detail` safe to hand a user for
a bug report ([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§9). "Which note is this?" is answered by the marker on the note's own
card, not by putting a title on the list.

### A sentence about the systemic rows must not read the whole status

```yaml
trap:
  binds:
    - frontend/lib/sync/presentation/systemic_hold_banner.dart
    - frontend/lib/sync/presentation/sync_status_text.dart
```

`sentenceFor` looks like the banner's natural second half: one sentence
per remedy, already written, and the icon reads it. But it is a sentence
about the whole status, twice over. `status.remedy` ranks every
outstanding fact, so beside a full account it is "out of storage" and
beside a held note it can be the note's remedy; and the "sync now"
sentence branches on `status.isStale`, so on a stale device it says "Not
synced since …". After "Something this account itself depends on is
held", any of those reads as the reason the record is held — none of them
releases it, and once the other fact clears the sentence changes, so the
same hold looks like a new problem.

The banner reads `systemicHoldSentenceFor`, which takes `systemicRemedy`
and nothing else of the status, through the per-remedy sentence with no
status-wide branch in front of it. A surface about some of the rows goes
through a remedy the domain derived over those rows. Not through a
whole-status field, and not through a `RecordKind` switch in presentation,
because which kinds are systemic is the owning domain's answer
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§6).

## A fact this rests on has to reach it within one tick

The model has been honest since `F001`; twice it was told too late, and both
times the surface was confidently wrong rather than merely behind. The third
entry is the same lesson applied before the fact rather than after it.

- **That the server cannot be reached** arrives from a `SyncUnreachable`
  outcome, and nothing else sets it. That outcome needs an attempt to have
  *failed*, so it could not arrive before the platform gave up on a dropped
  route — over two minutes, during which the app bar showed the checkmark.
  The bound that fixes it is on the request, in `ApiClient`, and the reasoning
  is on [`sync-scheduler.md`](sync-scheduler.md).
- **That an edit is queued** arrives from `SnapshotQueue.onQueuedWith`, which
  `SyncModule` installs as `refreshStatus`. The tracker re-reads on an
  outcome and on nothing else, so before the hook a debounced edit was
  uncounted for the five-second window and then until the next tick published
  something — a checkmark over an undelivered change for up to ten seconds.
- **That a picture's bytes are still only here** is read in `_read` beside
  the outbox count, and deliberately not on a listener of its own. The
  instant that clears the row — the flush that delivered the note — is an
  outcome, and an outcome is a read, so the closing tab's question passes
  from the row to its picture inside one reading rather than across two
  clocks. `SyncModule.pendingUploads` is the other shape and is not this
  one: it runs only while a picture tile listens, so its value at
  `beforeunload` is whatever the last tile saw.

Neither of the first two was about how the status is rendered, and neither
needed a new state. The status was right about what it knew; it was told
late. What
`F058` changed is the opposite half: the model itself could not express
"an attempt is running" or "this device cannot reach its server", so being
told in time would not have helped.

## The tracker's clock, and its one timer

**It owns no clock.** The scheduler ticks while a session is active and
publishes an outcome each time, so staleness is re-evaluated at least that
often; while suspended there is no session and the login screen is what is
on screen. The cost is that staleness rides somebody else's loop — a change
that stopped that loop with a session live would freeze the icon.

**It re-derives without re-reading.** The last database reading is kept, so
an activity change or a floor expiring republishes from it rather than
taking four more queries to change one enum. `now` is read again on each
publish, which is what lets an escalation land on a tick that read nothing
new.

**The one timer is the activity floor**, and it runs only while a flush is
reporting phases. `SyncStatusTracker.dispose` cancels it first, before
anything is awaited: a pending timer is what a widget test's binding reports
as a leak the moment the body returns.

**Teardown order: tracker first, then scheduler.** The scheduler owns the
`updateRequired` notifier the tracker listens to, and disposing a notifier
that still has listeners surfaces as a flake somewhere else entirely. The
module's `accountFull` notifier is disposed last of all, after the release
that resets it.

### A live countdown and a pulsing icon both defeat `pumpAndSettle`

```yaml
trap:
  binds:
    - frontend/test/sync/**
    - frontend/lib/sync/presentation/sync_screen.dart
    - frontend/lib/sync/presentation/sync_status_icon.dart
```

`pumpAndSettle` pumps until no frame is scheduled, so anything that repeats
keeps it going until it times out ten minutes of fake clock later. Two
things here repeat: the icon's pulse while sync is working, and the sync
screen's one-second countdown. A test that puts the shell into an activity —
`SyncModule.reportActivity`, which exists for exactly that — must `pump`
fixed frames instead.

The countdown is safe by construction in today's suite: `TestHarness` gives
`SyncModule` a permanently null session, so the loop never runs,
`nextAttemptAt` is null and no timer is started. A test that hands the
harness a real session brings it back.
