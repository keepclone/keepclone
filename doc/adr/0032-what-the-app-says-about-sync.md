---
id: ADR-0032
kind: decision
title: Sync is reported on two axes — what it is doing, and whether it can
area: client
status: accepted
built: partial
built_note: >-
  the 2026-09-14 revision's figure of what a full account stores is not
  drawn on the sync screen, since no reply carries it (F123)
decided: 2026-08-19
revised: [2026-09-14, 2026-09-16, 2026-09-24, 2026-09-26, 2026-10-06, 2026-10-07, 2026-10-10]
rationale:
  - id: r1
    kind: logical
    claim: >-
      "What is it doing" — idle, downloading, uploading — and "can it" —
      fine, blocked for now, blocked for good — are independent questions.
      Every sentence the app wants to say is a cell in that grid, so one
      enum cannot carry them: the axes multiply where values would only
      concatenate, and each new fact doubles the enum again.
  - id: r2
    kind: empirical
    claim: >-
      A checkmark was shown for the whole of an attempt, because the model
      had no way to say an attempt was running. A user who edits a note and
      looks up saw a state claiming a delivery that had not happened, which
      is the reverse of what the icon is for.
  - id: r3
    kind: preference
    claim: >-
      Being offline is normal in an offline-first app, so it stays quiet
      while it is recent and escalates on time alone. An amber that is
      usually correct is one people learn to ignore, and time is what
      separates "on a train" from "the server address moved last week".
    owner: user
  - id: r4
    kind: preference
    claim: >-
      An activity is shown the moment it starts, for at least one second,
      gently animated. Seeing a short sync after every edit is what builds
      trust that the app is doing its job, so a delay-before-showing would
      hide exactly the sync the user just caused.
    owner: user
  - id: r5
    kind: empirical
    claim: >-
      Without that floor the activity states would be unobservable on a
      healthy connection: the loop is a fixed five seconds and a whole
      flush against a nearby server finishes well under one. The floor is
      not polish, it is what makes the state visible at all.
    evidence: ../../core/crates/keepclone-core/src/application/sync.rs
  - id: r6
    kind: logical
    claim: >-
      An idle poll is not activity. Publishing every attempt's phases would
      strobe the icon for one second in every five, forever, and a settled
      icon is worth more than that literalism — so a phase is published
      only when it has work: rows to push, records actually received.
  - id: r7
    kind: logical
    claim: >-
      How loud to be is derived once, in the domain, from health, severity
      and time. Two surfaces deriving it from the same value independently
      is how a glyph and its tooltip come to disagree, which is the defect
      F001 removed one layer down.
  - id: r8
    kind: logical
    claim: >-
      A live countdown belongs to the screen that shows it, never to the
      status. The status is one value compared by value so that a
      five-second republish does not rebuild the tree; a field that moves
      with the clock would defeat that for every surface at once.
  - id: r9
    kind: preference
    claim: >-
      A person asks two questions of sync, in this order: is what I made
      here on the server, and does this device have everything. Nothing
      says "synced" unless both are yes, because a missing picture under
      "Everything is synced" leaves the person with no reason and nothing
      to do.
    owner: user
  - id: r10
    kind: preference
    claim: >-
      Sync now is the person's own try, and it is never refused or
      delayed: it tries everything now, a picture the schedule is waiting
      on included. The waits that protect a slow link are the schedule's,
      not the person's.
    owner: user
alternatives:
  - name: More values on the one state enum — syncing, offline, broken
    rejected_because: >-
      The two questions are orthogonal, so the enum would need the product
      and not the sum: six values to say what two axes say, and twelve the
      next time a fact is added. It is also how the current enum came to
      render "your edits are on their way" and "this device cannot reach
      its server" as the same glyph.
  - name: Amber the moment the server cannot be reached
    rejected_because: >-
      Offline is the expected state of an offline-first app, not a fault.
      A warning that is usually correct is one people stop reading, and it
      would fire on every lift and every tunnel.
  - name: Wait a few hundred milliseconds before showing an activity
    rejected_because: >-
      It hides exactly the sync the user just caused. The short visible
      sync after an edit is the point of the state, not an artefact of it.
  - name: Publish every attempt's phases literally
    rejected_because: >-
      A five-second loop against an idle server would strobe the icon
      forever and say nothing. The phases carry work or they are not
      published.
  - name: Carry the progress on SyncOutcome
    rejected_because: >-
      It is documented as what one attempt did — a terminal fact — and
      mixing transient progress into a sealed class would make every
      existing switch over it wrong in a way the compiler cannot point at.
  - name: A bottom sheet for the detail surface
    rejected_because: >-
      A phone idiom worn in the wrong place on desktop and web, cramped at
      raised font scale, and awkward for content that changes underneath
      the reader. The glance-level answer is already free on the tooltip,
      so the tapped surface should be optimised for detail.
  - name: Replace SyncSeverity with the new axes
    rejected_because: >-
      What a hold costs the account is the owning domain's answer, and
      neither axis asks that question. Severity becomes the input that
      decides red from amber inside a broken state.
  - name: Carry the next attempt as a Duration on the status
    rejected_because: >-
      The status is republished on outcomes, so a stored duration is stale
      between them — and a duration refreshed to stay true would rebuild
      the notes grid behind the app bar once a second.
  - name: The headline and the glyph on queued rows alone
    rejected_because: >-
      An edit is a row only once a pass seals it, so for up to a cadence
      after typing, and offline while the app stays in front, rows alone
      call the account up to date over work it does not have — the
      claimed delivery this record exists to remove.
  - name: A count of the edits not sealed yet
    rejected_because: >-
      The core counts none, and a number moving with each note's first
      edit would republish a status compared by value (section 7).
      Whether anything waits is the fact the person reads.
  - name: An upload-now button and a download-now button
    rejected_because: >-
      The person's two use cases differ only in which comes first, and
      the core already uploads before it downloads and fetches the
      picture on screen first; a second button adds a choice the order
      already makes.
  - name: A tap that leaves a stalled picture's wait standing
    rejected_because: >-
      The person who taps wants to try anyway; a wait they cannot end,
      on a screen that offers Sync now, is the app overruling them.
  - name: A change of network ends the picture waits
    rejected_because: >-
      The core is told nothing about connectivity and reads offline from
      the passes alone; this would add a signal for one purpose.
  - name: A tap during a running sync runs one more sync after it
    rejected_because: >-
      The button shows busy while something moves, so a tap joins only
      a pass with nothing to move; an edit typed in that window goes on
      the next pass, 5 seconds on, and the screen says it waits.
  - name: The badge on queued rows alone
    rejected_because: >-
      Offline, with the app in front, no pass seals, so rows alone leave
      the badge empty over every edit made there and fill it only once
      the app has been left: the same edits counted or not by whether
      the person went away.
depends_on: [ADR-0024, ADR-0028]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0032
binds:
  - core/crates/keepclone-core/src/application/status.rs
  - mobile/lib/sync/**
  - mobile/doc/architecture/sync.md
detail:
  - mobile/doc/architecture/sync.md
---

# ADR-0032: Sync is reported on two axes — what it is doing, and whether it can

`F001` built one enum — `synced | waiting | attention` — and argued that
"syncing now" was deliberately absent and that being offline was quiet.
Both are reopened here, on evidence from use. This record is what the
shell decides with the freedom
[ADR-0028](0028-outbox-gate.md) §6 and
[ADR-0024](0024-unapplicable-records-are-quarantined.md) §6 hand it when
they say severity is the domain's and loudness is the shell's.

## The defect this closes

**The checkmark lied.** `cloud_done_outlined` was shown for the whole time
an attempt was running, because the model had no way to say an attempt was
running. Editing a note and looking up showed a state that claimed a
delivery which had not happened.

**Offline and sending were the same glyph.** `waiting` was reached from
`pendingChanges > 0` *or* `lastAttemptUnreachable`, and both rendered as
`cloud_upload_outlined` in `onSurfaceVariant`. "Your edits are on their
way" and "this device cannot reach its server" are not the same news.

**One enum was carrying two questions.** *What is it doing* and *can it*
are independent, and every sentence the app wants to say is a cell in that
grid. That is why no amount of adding values produced them: the axes
multiply, they do not concatenate.

## What is decided

**1. Two axes, and the single state enum is gone.**

```dart
enum SyncActivity { idle, downloading, uploading }
enum SyncHealth   { healthy, blocked, broken }
```

`SyncActivity` is what sync is doing *now*. `SyncHealth` is whether it can:
`healthy` is nothing in the way, `blocked` is something a retry may clear —
the server was not reached, an attempt failed, nothing has synced in a while
— and `broken` is a record set aside, or a build below the API floor. The
cut between blocked and broken is the one `SyncRemedy` already drew between
"try again" and "update the app" or "report", which is why the health axis
cost almost nothing to add. One remedy belongs to neither side: this
phone's own storage is full, which the person can free and a retry does
not clear; it is named from the first pass that meets it, whatever the
health, and the health and its colour stay as the attempt left them (the
2026-10-10 revision).

Queued work is not a health question. Three changes waiting on a working
connection are `healthy`; what says they are waiting is the glyph and the
sentence, and the badge, which marks it and counts it where rows are
queued.

**2. How loud to be is a third value, derived from the first two and from
time.**

```
healthy                                    -> calm
blocked, recent                            -> calm   (offline is normal)
blocked, past 24 hours                     -> warn
blocked, past 7 days                       -> alarm
broken, severity local                     -> warn
broken, severity systemic, or a kind nobody could read -> alarm
```

`SyncLoudness` lives in the domain beside the derivation, not in the icon.
The glyph, the colour, the tooltip and the screen all read the same
answer, so they cannot disagree — which is `F001`'s own defect one layer
up.

**The two windows are 24 hours and 7 days.** The first reuses the
staleness window `F001` already argued for, counted from the last
successful sync — when a sync last ended with nothing left to send — and
not from the last pull (the 2026-10-10 revision): a device that has not
completed a sync in a day is showing stale notes, or holding edits the
server does not have. The second is new, and it is what makes a
retryable state eventually as loud as an unretryable one — a week
unreachable is not a connection that comes back on its own.

**3. Severity keeps its meaning and becomes an input.** What a hold costs
the account stays the owning domain's answer
([ADR-0024](0024-unapplicable-records-are-quarantined.md) §6,
[ADR-0028](0028-outbox-gate.md) §6). It decides red from amber *within* a
broken state; it is not replaced by either new axis, and neither axis
answers what it answers.

**4. An activity is published only when it has work.** Downloading is
reported when a page actually delivers records this device did not write,
and uploading before a non-empty batch goes out. An attempt that finds
nothing reports nothing, so the five-second loop against an idle server
leaves the icon settled.

**5. An activity is entered at once and held for one second.** A whole
flush against a nearby server finishes well under a second against a
five-second loop, so without a floor the states would be built and never
seen. The floor is a latch in the domain rather than in the widget,
because two surfaces reading the same value must not latch independently.

**Health is never latched.** The floor may delay good news settling; it
may not delay bad news arriving. That is enforced by rendering health
first: a glyph or a sentence is chosen by health, and only a `healthy`
status is described by its activity. So an attempt that pulled a page and
then failed says it cannot reach the server, not that it is downloading.

**6. The tapped surface is a page, and the icon opens it.** The app bar
icon led to the account screen, where the answer to "why" was one tile
deeper and listed *records*. It now opens a sync screen that says, in the
user's terms: what is happening, why it cannot happen if it cannot, when
the next attempt is, and the impact in both directions — how many changes
have not gone out, and since when this device may not be seeing other
devices' changes. The record-level list `F046` built is kept as its last
section, not replaced.

A page rather than a bottom sheet: it survives raised font scale, is
neutral on desktop and web where a modal sheet is a phone idiom worn in
the wrong place, and handles content that changes underneath the reader.
It is a plain `Navigator` push like every other screen here
([ADR-0009](0009-no-router-until-needed.md)).

**7. The countdown belongs to that page.** The next attempt is a `DateTime`
the scheduler exposes and the page subtracts from `now` itself, once a
second. It is deliberately **not** carried on the status: the status is
compared by value precisely so that republishing it every five seconds does
not rebuild the notes grid, and a field that moves with the clock would
make every surface rebuild on somebody else's timer.

## What the user sees

| Health | Activity | Glyph | Sentence |
| --- | --- | --- | --- |
| healthy | idle, nothing owed, every picture here | cloud with a check | Everything is synced |
| healthy | idle, nothing owed, pictures not here yet | not the check | says pictures are not here yet, and why |
| healthy | idle, changes queued | cloud with an up arrow | *n* change(s) waiting to be sent |
| healthy | idle, no row queued, work owed | cloud with an up arrow | Changes waiting to be sent |
| healthy | downloading | cloud with a down arrow, pulsing | Downloading new data from the server |
| healthy | uploading | cloud with an up arrow, pulsing | Uploading your changes to the server |
| blocked | any | crossed-out cloud | Offline …, the last sync failed …, not synced since …; past a day online, what is at risk and "report it"; this phone out of storage |
| broken | any | sync-problem | update the app, free space, report it, or try again |

Work owed is `has_undelivered_work`: an edit no pass has sealed yet, or
a picture not uploaded yet. The badge is shown while work is owed, with
the number of queued rows where there are any and no number where none
is.

Colour is never the only carrier: every cell's sentence is on the tooltip
and on the button's semantics value, beside the stable name `Sync status`
that a lookup can ask for, as `F001` established and `B012` refined, and the
loudness ladder above decides only the colour.

## Cost accepted

- **A failed attempt is calm until the first window.** The retry is five
  seconds away and a transient refusal that clears on the next tick is not
  worth a warning, so it escalates on the same clock as being offline. The
  screen says it immediately, and the glyph says sync is not happening.
- **Offline is one sentence, whether or not anything waits.** "Offline.
  Your changes are saved on this device." is the headline, the tooltip
  and the semantics value alike, before the first edit as after it,
  because it says what holds for anything done on the device. Whether
  something waits is the badge's mark and the sync screen's outbound
  line. So someone who changed nothing reads of changes, and a screen
  reader hears the sentence without the mark.
- **The icon can lag the truth by up to a second.** That is the floor, and
  it is what the floor is for. It cannot lag a *failure*, because health is
  rendered first.
- **Downloading will rarely be seen.** Most pulls deliver nothing. The
  state earns its place at first enrolment and on a slow link, which is
  exactly where the checkmark was least trustworthy.
- **The account screen answers none of this.** Sync is said by the icon
  and on the page it opens, not on the account screen, because the same
  facts on two pages, refreshed on two schedules, is the defect §2
  exists to prevent one layer up. Its sign-out dialog says that changes
  not on the server yet are lost; that is the price of signing out, not
  a report of sync.
- **A picture on its way keeps the icon off the check.** An owed
  picture is work the account does not have, so the arrow stands until
  it is up — longer on a slow link. The sync screen lists it under
  *Pictures waiting to go out*, so the icon and that section agree.

## To change

Client-only. Nothing here crosses the wire, no schema moves, and the
outbox, the gate, the quarantine and the scheduler's interval are
untouched. Reverting means going back to one enum and accepting that a
running attempt is indistinguishable from a finished one.

## Revisions

- **2026-09-14** — Uploading has a second source: the attachment transfers.

  §4 says uploading is reported before a non-empty batch goes out, and the
  batch it meant was the record flush's. Pictures now move beside that flush
  rather than inside it
  ([ADR-0014](0014-attachments-as-content-addressed-blobs.md) §7), so a pass
  of transfers reports uploading too — once it has a picture to send, by the
  same rule of work — and idle when its uploads end. The two are kept apart:
  a flush ending during a long upload reports idle, and with one slot that
  would settle the icon over bytes still going up. So the icon shows
  uploading while either says so. Nothing else moves: the badge counts edits,
  and a transfer that fails never changes health, because being offline is
  already said, a picture too large is the tile's to say, and a full account
  is its own state.

- **2026-09-14** — A full account is broken, loud, and has a remedy of its
  own: free space (task `F077`).

  [ADR-0028](0028-outbox-gate.md) §3 makes a full account a state of the
  account rather than a hold on a row, so it reaches the status as a fact of
  its own beside `updateRequired`, and §1's cut needed a third thing on the
  broken side: nothing retrying clears it, and the user is the one who can.
  `SyncRemedy` gains `freeSpace`, ranked after "update the app" and before
  "report it" — a build too old to write is worth saying first, and freeing
  space moves everything that waits where a report moves one record.

  **Loud, and not systemic.** §2's ladder takes the colour from severity
  inside a broken state; a full account is `alarm` whatever severity says,
  because it is the account's own state and every edit waits on it. Severity
  itself does not move, since nothing is set aside, so the banner a systemic
  hold raises stays down: the icon and this record's sync screen say it,
  and nothing shouts over the notes.

  **What else the user sees.** The screen says how to free space under the
  headline, and what the account stores — used of its limit over a bar, or
  used alone — read when it opens and never carried on the status, for the
  reason §7 keeps the countdown off it. The inbound sentence stays quiet when
  a full account is the only thing wrong, because pulls go on. A note with
  an edit waiting for room wears a grey mark in the card's one marker slot,
  yielding to a held record's; the ids ride on the status only while the
  account is full, so an edit on an account with room republishes nothing it
  did not already. A picture too large for the server stays off this axis
  altogether, as the revision above says: its note synced, so it is said on
  the picture, in its viewer and on the sync screen.

- **2026-09-16** — The exit question reads a picture's bytes too (task
  `F094`).

  §4's rule of work says an activity is published only when there is some,
  so an idle transfer pass reports nothing — and a picture attached online
  and cut off mid-upload leaves exactly that: the note row delivered, the
  pass idle, and the only copy of the bytes on this device. A closing
  browser tab asking `SyncStatus.hasUndeliveredWork`
  ([ADR-0037](0037-web-is-a-supported-target.md) r5) therefore asked
  nothing, indefinitely.

  The status now carries `undeliveredAttachmentBytes`: some record names a
  pending blob the server has not refused as too large, read by the tracker
  beside the outbox count. It feeds that one predicate and nothing else —
  not health, not the ladder in §2, not the badge, which goes on counting
  edits — so the icon still settles over a picture that has not gone up, as
  the first entry above decided for a picture too large.

  **A bool and not a count**, which is what §7 asks of anything that would
  otherwise republish a value compared by value: a number falling once per
  picture would republish the status once per picture. Two pictures and
  three are the same value. What is excluded is what staying would not
  deliver — a blob refused as too large, and one no record names — which is
  the rule a permanently rejected row already followed.

- **2026-09-24** — A picture that cannot go up is a failed attempt
  (task `B100`).

  The first 2026-09-14 revision kept every failed transfer off health,
  because whatever stopped it was said elsewhere: offline by the record
  pass, a picture too large on its tile, a full account by its own state.
  That holds while the record pass fails the same way, and not when only
  the transfer does — a fault on this device while pictures go up, a server
  that answers the record calls and ends the blob calls with a 5xx, or
  refuses an upload with a status no blob answer reads. The notes then read
  synced, the icon settles, and a photo never reaches the account.

  So the transfer is an attempt too, beside the record pass rather than in
  its place: each keeps its own ending, and the last attempt failed, or the
  device is offline, while either says so. A completed record pass does not
  clear a transfer's failure; only a transfer that completes does. The two
  exclusions stand for the reasons first given: a picture refused as too
  large is its tile's to say, and permanent, so a status failing over it
  would offer a sync that moves nothing; and a full account is its own
  broken state.

- **2026-09-26** — The headline, the tooltip and the glyph read the
  undelivered flag too (task `U018`).

  An edit becomes a row only when a pass seals it, so for up to a
  cadence after typing, and offline for as long as the app stays in
  front, `queued` is 0 while the edit is on this device alone. Read
  from rows, the healthy idle cell said "Everything is synced" under
  the check over it — the delivery r2 says the icon must never claim —
  while the sync screen's outbound line, reading the core's
  `has_undelivered_work`, said beneath it that changes made here had
  not reached the server.

  So with no row queued and the flag set, the healthy idle cell is the
  cloud with an up arrow and "Changes waiting to be sent", on the glyph,
  the tooltip, the semantics value and the headline alike. The flag
  feeds those and the exit question; it still feeds nothing of health,
  of the ladder in §2 or of the badge, which goes on counting rows.

  The 2026-09-16 entry kept the flag off every surface for two reasons,
  and neither reaches this. It was about a picture's bytes, not an edit;
  and it refused a count, which would republish a status compared by
  value once per picture. The flag is already a bool on the status and
  already republished when it moves, so reading it republishes nothing,
  and no number is said.

  **What it reverses.** The flag cannot tell an edit from a picture, so
  a picture on its way keeps the icon off the check, where the
  2026-09-16 entry, and the first 2026-09-14 entry before it, let it
  settle. A picture refused as too large is not owed and still lets it
  settle, as that entry decided.

- **2026-10-06** — "Synced" means both ways, and Sync now tries
  everything (tasks `U020`, `U022`; built by `B114`, `B149`, `F153`).

  The healthy idle cell said "Everything is synced" whenever this device
  owed the server nothing, whatever it still lacked. Online, with 19
  pictures not downloaded, the screen read "Everything is synced" over
  "19 pictures are not on this device yet", and the note showed a grey
  box with no reason. The sync screen offered Sync now, which tried no
  picture, and a stalled picture waited up to an hour whatever the
  person did.

  So the screen answers two questions, in this order (r9): is what I
  made here on the server, and does this device have everything. No
  surface says or shows "synced" unless both are yes. Where pictures
  are missing, the screen says how many, why in plain words, and what
  helps, and names the notes that hold them; a picture whose download
  failed can be retried from its note. A picture that can never arrive
  stays the tile's to say, as a picture too large is.

  Sync now tries everything now (r10): notes, then pictures up, then
  pictures down, every picture's wait ended. The doubling wait after a
  stall still governs the retries the schedule makes. The button shows
  busy while the status reports activity, by §4's rule of work, so it
  does not flicker with every empty pass; a tap in an empty pass joins
  it, as built.

  **What it reverses.** The healthy idle cell no longer depends on
  outbound work alone. A picture not on this device moves the headline
  and the glyph off the check; until now only the screen's picture line
  said it.

- **2026-10-07** — The badge marks work owed, and counts it where rows
  hold it (task `B148`).

  Offline, with the app in front, a pass that cannot reach the server
  seals nothing, so an edit typed there is in no row and `queued`
  stays 0. The badge counted rows, so it stayed empty over those edits
  under the crossed-out cloud, which says sync is not happening and
  nothing of what waits; only the flush on leaving the foreground
  sealed them and let a number appear.

  So the badge is shown while `has_undelivered_work` is set: with the
  number of queued rows where there are any, and with no number where
  none is. The flag feeds the badge too; it still feeds nothing of
  health or of the ladder in §2. No number is said for what no row
  holds, for the reason the 2026-09-26 entry gives.

  **What it reverses.** The 2026-09-26 entry left the badge on rows.
  The flag cannot tell an edit from a picture, so a picture on its way
  wears the mark too, as it already keeps the glyph off the check.
  Online the mark stands beside the arrow for up to a cadence after
  typing, saying the same thing twice; one rule for every health is
  the price of the mark saying it where the glyph cannot.

- **2026-10-10** — A sync that keeps failing climbs from the last
  successful sync, and says what is at risk (`RFC013`, option a; task
  `U015`).

  The windows in §2 counted from the last pull that drained, and a
  record pass pulls before it pushes. So a push the server refused on
  every pass — a 5xx, a 429, a status this build does not read — still
  drained its pull, and the status stayed grey for good over "The last
  sync failed. Trying again shortly." beside "Last synced just now". A
  fault on this phone after its pull did the same, and a picture
  refused on every pass never counted at all. Edits sat on one phone
  unnoticed, and losing the phone lost them. The client this one
  replaces counted from its last completed sync, and went amber after a
  day and red after a week.

  So both windows count from one instant, the last successful sync:
  when a sync last ended with nothing left to send — the record pass
  and the transfer pass both completed, the transfer with no upload
  refused. It is kept on disk, so a restart does not reset the ladder.
  The last drained pull keeps its own meaning, §6's inbound question,
  and is the line under a healthy headline.

  Past the first window, online, the headline says what is at risk,
  and the core says which, so a shell compares no two instants: changes
  made here not on the server (a picture refused on every pass is one);
  with nothing owed, nothing coming in from the server; or, with
  nothing owed, sync not finishing on this phone. Each ends "If this
  goes on, report it to whoever runs your server.", said only where
  the person cannot fix the cause: the server failing, limiting
  requests or answering what this build does not read, and a damaged
  database. Offline and a slow link keep "Not synced since … Check the
  connection and sync again.", counted from the same instant, and never
  ask for a report.

  A phone out of storage is named apart from a damaged database, from
  the first pass that meets SQLite's full-disk error: "This phone is
  out of storage. Free some space on it." It is a remedy of its own,
  ranked after "update the app" and "free space" on the account and
  before "report", and its colour is the ladder's.

  Below the headline a healthy phone says "Last synced …" alone, and
  "Nothing is waiting to go out" is no longer said. Any other says
  "Last successful sync …" and "Last tried …", the start of the last
  pass, carried on the schedule and not the status, for r8's reason.
  The line on what has not come in shows only when the download failed
  and the headline does not already say so.

  **What it reverses.** §2's windows no longer count from the last
  pull, so a phone whose pull works and whose push does not now turns
  amber after a day. §6's outbound line is no longer always drawn.

  **Cost accepted.** "Report it" sends the person to whoever runs the
  server with no details to give until `F154`'s log on the phone lands;
  the sentence names no log, so it is true without one. A server that
  refuses for a day and then accepts turns amber for a moment before
  the next successful sync brings it back, which is the promise
  working.

## Relations

It settles what [ADR-0028](0028-outbox-gate.md) §6 and
[ADR-0024](0024-unapplicable-records-are-quarantined.md) §6 left to the
shell, and its loudness ladder takes their severity as an input — so
reversing either would leave the broken half of the ladder with nothing to
read. It leaves [ADR-0009](0009-no-router-until-needed.md) standing rather than
reopening it: a second screen reached from an app bar icon is still not a
navigation need.
