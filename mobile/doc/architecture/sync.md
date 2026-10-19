# Sync, as the shell sees it

`mobile/lib/sync/` is everything the app says about sync, and the one
half of the sync loop that is a shell's at all: the timer.
[`doc/slices/sync/sync.md`](../slices/sync/sync.md) says what the slice
owns. The model itself — the pass, the outbox, the quarantine, the
horizon — spans both sides of the wire and is described once, in
`doc/architecture.md` at the repository root; `ADR-0032` is what the
surfaces here are built from.

## The core owns the rule and the shell owns the timer

```text
SD  a pass, from the app opening to the next one being due

 SyncRunning        SyncClock            SyncPresence        core
 ──────────────────────────────────────────────────────────────────────
  initState ───────────────────────────▶ status()  ────────▶ Status
                                         notices() ────────▶ [Notice]
            ─────▶ reArm() ─────────────────────────────────▶ Schedule
                   arm one Timer at the
                   earliest instant on it

                   ⏰ fires  ──────────────────────────────▶ SyncPass
                                         status()  ────────▶ Status
                   reArm() ─────────────────────────────────▶ Schedule

  resumed ───────────────────────────────────────────────▶ Lifecycle
            ─────▶ passNow() ──────────────────────────────▶ SyncPass
                                         status()  ────────▶ Status
                   reArm() ─────────────────────────────────▶ Schedule

  Sync now tapped on the sync screen ──▶ syncNow()
                   syncNow() ◀────────────────┘
                             ──────────────────────────────▶ SyncNow
                                         status()  ────────▶ Status
                   reArm() ─────────────────────────────────▶ Schedule
                   (a transfer due now: armed at zero)
                   ⏰ fires  ──────────────────────────────▶ TransferPass
                                         status()  ────────▶ Status
                   reArm() ─────────────────────────────────▶ Schedule

  hidden ────────▶ cancel() ─────────────────────────────▶ Lifecycle
  detached ──────▶ cancel() ─────────────────────────────▶ Lifecycle

            ◀───────────────── StatusChanged ────────────────
                   reArm();                status()
```

Coming to the front cancels nothing: a pass may be in flight, and the
timer that would have been thrown away is the one the clock re-arms
anyway when the pass it asked for lands. Going behind and going away
both cancel, because nothing is due until the app is back (`ADR-0021`).

**The tap and the return to the front send different commands.** Both
are passes somebody asked for and go through the same guard, but only
*Sync now* is a person asking: it sends `SyncNow`, which on a full
account reads the account's storage on that pass, so room freed on
another device is used at once, and which tries every picture now: the
core ends each picture's wait and makes a transfer due at once, and the
schedule read after the tap names it, so the clock sends `TransferPass`
through the same guard with no code of its own for it. Coming back to
the front sends `SyncPass`, as a due pass does: a full account's storage
is read on the core's once-a-minute floor — unless the pass sends a
delete the server takes, such as an emptied trash's, which makes the
read due at once in the core — and no picture's wait ends.

`Schedule` carries four absolute instants and no duration:
`next_pass_at`, `next_transfer_at`, `next_status_change_at` and
`next_trash_due_at`, each Unix millis or absent — and `pass_in_flight`,
which the return to the front and *Sync now* both wait on (below). One
`Timer` is armed at the earliest of them. When it fires, the matching
command is sent, the status is re-read, and the schedule is asked for
again — so the interval, the backoff and the activity floor all stay in
one place, which is the core.

`next_status_change_at` sends nothing. It is the instant the core's own
answer moves although nothing happened — the one-second activity floor
lapsing, or the stale or stuck boundary — so what it costs is one
`Status` read.

`next_trash_due_at` sends `EmptyDueTrash` (`DueWork.emptyTrash`): a
note's seven days in the trash are up, and the core deletes it from this
device whether or not a pass can run. The core names it on an account
told to upgrade and while offline too; only the background, where this
clock arms nothing (ADR-0021), puts it off, and the app empties at once
when it comes back. A refusal is logged; the core names the next try a
pass's interval later.

## What the core answers, and what it does not

```yaml
answers:
  Status:    both of ADR-0032's axes, already classified: activity,
             health, loudness, severity, remedy, systemic_remedy,
             account_state, the counts and the facts, and the notes
             holding a picture the server refused as too large, each
             with how many (a trashed note is left out), the notes
             holding a picture not uploaded yet, by id alone (a trashed
             note is listed), and the notes holding a picture not on
             this device yet, by id alone, with the pictures whose
             download stalled and when the latest did (an instant,
             never an age)
  TryPictureAgain: Done; one picture's wait ended, so the tile's next
             AttachmentBytes asks the account at once
  Schedule:  five absolute instants, the last try among them, and
             whether a record pass is in flight
  HeldRows:  the rows this device is not sending and the versions it
             could not apply, neither carrying a payload; a held row's
             three reasons, and what is not a hold, are the root's gate
             section (doc/architecture/sync-loop.md#the-outbox-gate)
  Notices:   a copy the core kept, by note id, copy id and cause
does not answer:
  a storage figure:   ADR-0035's bytes-used is in no Reply, so the sync
                      screen draws no bar — only the account state, what
                      a full one costs, and how many notes wait for room
  both sides at once: there is no copy-comparison reply, so the review
                      screen opens and reads the two notes itself
```

**`ADR-0032`'s 2026-09-14 revision on a full account asks for what the
account stores — used of its limit over a bar — and it is not drawn.**
No reply carries the bytes, so what the screen says is the account's
state, what a full one costs and how many notes are waiting for room.
The bar arrives with the answer that would fill it, which is `F123`.

**Connectivity is fed nowhere.** `Status.is_offline` is derived from the
pass, the only source that cannot lie about a private server: a device
on wifi with no route to its own server is connected and unreachable. A
shell that notices the network came back asks for a pass, a `SyncPass`
through the clock's guard; *Sync now*'s `SyncNow` is the same pass with
a full account's storage read on it, and a transfer due at once with
every picture's wait ended.

## `Command.Start`'s replay is gone before an open-phase surface exists

```yaml
trap:
  binds:
    - mobile/lib/sync/sync_presence.dart
    - mobile/lib/sync/sync_running.dart
```

`Command.Start` re-announces `StatusChanged` and every unacknowledged
`NoticeRaised`. `main.dart` listens to `core.events` *before* it sends
`Start`, so nothing is dropped — but `PhaseRoute` only draws a
`Phase.open` surface once `Start` has answered, and by then that replay
is over. A surface that subscribed and waited would show a plain cloud
and no banner for ever, on a device with a horizon copy sitting at the
top of its list.

So `SyncPresence` **reads** `status()` and `notices()` when it mounts,
and treats the stream as a refresh signal rather than as the source.
`StatusChanged` carries no payload anyway: it says "what you would read
back has moved", and the shell reads it back.

## The schedule is instants, not a period

```yaml
trap:
  binds:
    - mobile/lib/sync/sync_clock.dart
```

Nothing in this slice repeats on a period of its own — `Timer.periodic`
appears nowhere under `lib/sync/`, the sync screen's own countdown
included — because a period here would be a second copy of a rule the
core owns, which is exactly what `F109` removed. The clock re-asks for
the schedule after every action and arms one timer at the earliest
instant it names; the countdown re-arms a one-shot after each read.

An instant already past is armed at zero and fires at once, which is
right: the core is saying a pass is overdue. What is not right is doing
it twice. The clock therefore remembers the instant it last fired **per
kind**, and skips an instant that is not later than that one — so a core
that keeps naming the same instant is asked once and the timer goes
quiet, rather than spinning a pass per microtask.

The memory has a cost worth knowing. A pass that fails without the core
moving `next_pass_at` leaves the clock with nothing to arm — the one
instant on the schedule is one it has already fired — so the schedule
goes quiet until a lifecycle event or a `StatusChanged` asks again. The
real core stamps `last_pass_at` before it dispatches and derives the
next instant from that, so reaching this needs the device's clock to
step backwards. It is a stop and not a spin, and the status goes on
saying that sync is not happening.

The other half of the same rule is that only one action is sent at a
time. **Every pass goes through that one guard**, including the two
nobody scheduled: the app coming back to the front, and *Sync now*.
One asked for while the guard holds another call waits for that call's
answer and then sends its own. A `SyncPass` sent while a record pass
is already out is coalesced by the core: answered `Accepted`, it sends
nothing of its own, and an edit made meanwhile goes out with the
running pass when its seal has not run yet, else with the next pass
the schedule names. A pass asked for that way throws what the
core refused outright — the surface that asked is the one with
somewhere to say it — where a due pass has nobody to tell and is
answered by the status like any other.

**A pass holds the guard for its call, not for its network.** The
core answers `SyncPass` and `TransferPass` with `Accepted` at once and
pulls, pushes and moves the pictures itself, one pass of each kind in
flight at a time, serving every other command meanwhile; so the clock
is free the moment the answer lands, and a record pass due during a
long upload goes out on time. The guard keeps two calls from
overlapping; the core keeps two passes of one kind from overlapping,
and answers a second `Accepted` with nothing sent. While a pass is in
flight the schedule names none of its kind; its end raises
`StatusChanged` and then `PassFinished`, and the schedule read on the
`StatusChanged` — which `SyncRunning` makes anyway — names the next
one. Nothing here stores how a pass ended: a killed app finds both due
on its first read. The shell does not read `PassFinished`: the event
is a wake-up, and the status and the schedule are the truth.

**A pass somebody asked for resolves on the schedule, not on the
event.** The return to the front and *Sync now* wait the same way, in
one method: `passNow` sends its `SyncPass` and `syncNow` its `SyncNow`
through the guard, and each then waits for the first schedule read
that says `pass_in_flight` is false — the one `SyncRunning` makes on
the pass's `StatusChanged` — after the surfaces have read the status it
left. One asked for while a pass is already running is coalesced into
it by the core and gets no `PassFinished` of its own, and a sink that
resubscribed may have missed one, so the flag is what both wait on. For
the front nothing acts on the end: `SyncRunning` awaits `passNow` and
does nothing after it. The tap is the one whose end shows: on a full
account the running pass reads the storage for it when it has not
pushed yet, else the next pass does. So a tap after room was freed
elsewhere usually stops spinning with the headline off "out of
storage"; one that joined a pass past its push stops first, and the
next pass, within the interval, reads. A pass that ended refused is said by
the sync screen's status line; the snackbar is kept for a `SyncNow`
the core refused outright and a core that is gone.

**The spinner waits for the record pass, not for the pictures.** The
transfer the tap made due is sent as the tap's schedule read lands, and
goes on after the button settles; a large picture on a slow link can
hold it for minutes while it keeps arriving, and one that stops holds
it 30 s past its last byte.
The status read after the transfer ends is what says how the pictures
went, as for any transfer, and a transfer that ends refused is said
there and not in the snackbar.

**The button is busy while something moves, too** (ADR-0032's
2026-10-06 revision): while the status is healthy and reports an
activity — `isMoving` in `sync_words.dart`, the one rule the app bar's
pulse reads as well — it is the same spinner, and from a tap until its
record pass ends, as above. Never because a scheduled pass is in
flight: an idle pass every five seconds would flicker it. So a picture
landing holds the spinner for the core's one-second floor, and on a
fast link a run of downloads can hold it longer; a tap then is not
offered, which is the decision — a tap would only join the pass that
is moving them. A picture's own retry is on its tile, not here.

## Health is rendered before activity

```yaml
trap:
  binds:
    - mobile/lib/sync/sync_words.dart
    - mobile/lib/sync/widgets/sync_status_action.dart
```

The core holds an activity for one second so that a whole pass against a
nearby server can be seen at all (`ADR-0032` §5). That floor can keep
`downloading` on the status for a beat *after* the pass it belonged to
has already failed.

So the glyph and the sentence are chosen by `health` first, and only a
healthy status is described by its activity. A pass that pulled a page
and then failed says it cannot reach the server — not that it is
downloading. The floor may delay good news settling; it may not delay
bad news arriving, and rendering health first is the whole of what
enforces that.

The colour is `loudness` and nothing else. Deriving red from `broken`
would be a second ladder beside the core's, and the two would disagree
the first time the core's changed.

## A sync that keeps failing says what is at risk

```yaml
trap:
  binds:
    - mobile/lib/sync/sync_words.dart
    - mobile/lib/sync/sync_screen.dart
```

`RFC013` and `ADR-0032`'s 2026-10-10 revision. The colour climbs on
time from the last successful sync — when a sync last ended with
nothing left to send — and not from the last drained pull, which moves
on every pass whose push the server then refuses. Past a day, online,
the headline says what is at risk. **The core picks it**
(`Status.at_risk`); the shell words it, and compares no two instants.

A blocked status, in this order (a broken one whose remedy only tries
again reads the same; any other broken remedy is its own sentence):

```yaml
remedy FreeDeviceStorage:  "This phone is out of storage. Free some
                           space on it." From the first pass that
                           meets SQLite's full-disk error; coloured by
                           the ladder, so calm before a day
at_risk Outbound:          "Changes made here have not reached the
                           server since 1 day ago. If this goes on,
                           report it to whoever runs your server."
at_risk Inbound:           "Nothing has come in from the server since
                           1 day ago. If this goes on, report it to
                           whoever runs your server."
at_risk ThisDevice:        "Sync has not finished on this phone since
                           1 day ago. If this goes on, report it to
                           whoever runs your server."
stale (offline, or no      "Not synced since 1 day ago. Check the
  attempt failed):         connection and sync again."
offline:                   "Offline. Your changes are saved on this
                           device."
otherwise:                 "The last sync failed. Trying again
                           shortly."
```

"Since" is the last successful sync, in the at-risk sentences and the
stale one alike, so the date and the colour agree. A phone that has
never had one says "yet" in its place, as "This device has not synced
yet" does. **"Report it" is said only where the person cannot fix the
cause**: the server failing, limiting requests or answering what this
build does not read, and a fault on this phone that is not a full
disk. Offline never says it, however long it lasts. Its details are
the log `F154` adds; until then the sentence names no log.

**Under the headline, the times that answer it.** A healthy phone
shows "Last synced …", the last drained pull, alone. Any other shows
"Last successful sync …" (or "No successful sync on this device yet")
and "Last tried …", the start of the last pass of either kind, which
tells a sync that keeps failing from one that stopped trying. The last
try is on the `Schedule`, not the status, because it moves at every
pass; the screen reads the schedule once a second for its countdown
anyway, through one reader for both.

**The line on what has not come in** shows only when the download
failed (`Status.last_pull_failed`) and the headline is not the inbound
sentence, which already says it. A pass whose pull drained brought
everything in, whatever failed after it.

## The systemic banner reads `systemicRemedy` alone

```yaml
trap:
  binds:
    - mobile/lib/sync/widgets/systemic_hold_banner.dart
```

`Status` carries two remedies. `remedy` speaks for everything
outstanding and is ranked — a full account outranks a report, and a
stale device turns "try again" into "not synced since". `systemicRemedy`
is the same ladder over the systemic rows alone.

The banner is about one thing: a record the whole account depends on is
held. Worded from the whole-status remedy it would name something that
does not release that record, and it would read as the cause of the
hold — "Something this account itself depends on is held. Your account
is out of storage." is two true sentences that make one false one. The
sync screen, one tap away, says both.

## Where each surface is, and who hosts it

```text
main.dart  Phase.open
  └─ SyncRunning                          the timer, the observer, the
       └─ NotesListScreen                 presence
            ├─ AppBar action  SyncStatusAction   → SyncScreen
            │     first sliver  CopyNoticeBanner   → CopyReviewScreen
            │     "Open note" on a too-large card  → NoteEditorScreen
            │     "Open note" on a not-uploaded card → NoteEditorScreen
            │     "Open note" on a not-downloaded card → NoteEditorScreen
            └─ first sliver   SyncBanners
                                UpdateRequiredBanner
                                SystemicHoldBanner
                                CopyNoticeBanner  → CopyReviewScreen
```

The two the list hosts read the presence out of the tree, so the list's
own constructor carries nothing of sync and the list is still a screen
that can be pumped on its own — where they draw nothing, because no
account is open under it.

That is also why nothing below the wrap can notice it is missing: both
ports answer an absent presence by drawing nothing, so an app with the
wrap deleted looks exactly like this one and syncs nothing. What holds
it in place is one test of the composition root's own,
`test/phase_route_test.dart`'s *the open phase syncs on its own, with
nothing tapped*: it walks the real route to `Phase.open` over a fake
core and fails if no pass is ever sent.

What each takes from its host is a `RunCovered`
(`widgets/run_covered.dart`): how the host runs a route over itself.
Every push they make — the sync screen from the indicator and from the
systemic-hold banner, the copy review from the copy notice — goes
through it, and the notes list pauses its view around it, as it does
under an editor it pushed itself
(`mobile/doc/architecture/notes-list.md`). It is required, so a host
cannot forget it and get a push with no pause; the surfaces decide
nothing about what the host does with it, and a route that could not be
opened is the host's to say.

The sync screen is handed the same run by whichever of the two pushed
it, and draws the list's `CopyNoticeBanner` at its top, whenever a
notice stands. An editor opened from one of its cards closes back onto
it when the note is deleted for good elsewhere, and the editor knows
nothing of sync; the banner here is what leads to the copy. Its review
goes through the run the screen was handed, so the list stays paused
beneath both.

A pushed route is **not** under `SyncRunning`: the navigator that pushes
it is `MaterialApp`'s, above the phase. So the sync screen and the copy
review are handed the presence as a constructor argument rather than
reading it from their context. Such a route still ends with the phase:
the phase leaving `open` pops every route over the list
(`mobile/doc/slices/app/app.md`), so the sync screen's countdown, which
asks for the schedule every second, stops with its route.

## The copy the core kept

A device away for longer than the compaction horizon cannot have its
edit merged, and one that owed an edit of a note deleted for good on
another device has no note to merge it into; either way the core keeps
the edit as an ordinary note ranked above every other (`ADR-0027`,
`ADR-0013`). Nothing in that note's document that a screen draws says
it is a copy. What says so is the notice, and only on the device that
kept the copy: while it stands, the core marks the copy's card "Kept
copy" and its note's "Has a kept copy", and the copy's editor says why
under its title (`notes-list.md`, `editor.md`). The marks end with the
notice, so every outcome below takes them away, and *Not now* leaves
them.

The banner is what explains it, where it appears. **What it says is the
notice's cause** (`copy_words.dart`): "away too long" is false of a note
deleted elsewhere, so the banner, the review's lead and the copy's
subheading each have a sentence per `NoticeCause`. A copy of a deleted
note always stands alone in the review: its note answers `NoSuchNote`.
*Not now* hides it for this run and acknowledges nothing, so the next
`Start` raises it again:
`AcknowledgeNotice` destroys the only record that the note is a copy,
and a dismissal must not do that.

Beside two notes the review offers **three** outcomes, in the order the
Dart client drew them; beside the copy alone it offers one, and beside
a note in the trash a restore under it. Each is one core command:

```yaml
Keep both:        AcknowledgeNotice{copy_id}
                  then "Both notes kept", with no undo
Keep the copy:    KeepCopyContent{copy_id}
                  then "Copy moved to trash", Undo = Restore{copy_id}
Keep the note:    KeepNote{copy_id}
                  then "Copy moved to trash", Undo = Restore{copy_id}
Got it:           AcknowledgeNotice{copy_id}, the copy alone only
                  then nothing said, and nothing to undo
Restore the note: Restore{note_id}, the note in the trash only
                  then the screen stays, reads both notes again and
                  draws the comparison; nothing said, no undo
```

Both keep-ones land on the note, never on the copy (`ADR-0027`'s
2026-08-21 revision): the note carries every other device's edits and
the account's history, so the copy is always what goes. *Keep the copy*
is one command — the core writes the copy's content onto the note,
moves the copy's pictures onto it, trashes the copy and ends the notice
in one write — sent while the review still holds both notes open, and
no Dart composes one note onto the other. *Keep the note* is one
command too — the core trashes the copy and ends the notice in one
write, and leaves the note — so the core checks both notes in the
write that trashes: a `Trash` sent from here would read only the copy,
and beside a note another device had trashed meanwhile would leave both
notes in the trash. The copy goes to the trash and is not deleted for
good, because `ADR-0013`'s window is the undo.

The screen closes on each of the first four, and what it says is said
on the page beneath, through the messenger it read before the command
went — also where the person pressed back while the command was on its
way, since the outcome landed all the same. The undo does not persist,
as the list's does not: one still on screen long after would take back
a decision long since made. It restores the copy as a note of its own
and does not bring the notice back (`ADR-0027`'s 2026-09-24 revision);
after *Keep the copy* the note keeps the copy's content and the
pictures. A refused undo is said. *Keep both* is drawn only where two
notes are on screen, and says "Both notes kept" only where two notes
were on screen when it was pressed; the copy alone has its own button,
which says nothing after it.

A refusal of either keep-one that names either note — `NoSuchNote` or
`NoteInTrash`, one of them moved since it was read — reads both again
and draws what the reads now answer, the copy alone or the notice
alone, with nothing said over it: the redrawn explanation is the
sentence. Neither keep-one wrote anything.

`NoSuchNotice` from any way out — the notice answered on another
device, or forgotten with a copy deleted for good — closes the review,
since what it exists to end has already ended. The page beneath says
"This copy has already been dealt with.", also after back: the choice
pressed did not happen, and a silent close would let the person think
it did. The presence reads the notices again whatever
`AcknowledgeNotice`, `KeepCopyContent` or `KeepNote` answered, so the
banner stops offering a notice the core no longer holds. Any other
refusal, and a core that does not answer, is said, and the screen
stays with its ways out live.

**A refusal after back is said on the page beneath**, through the
messenger read before the command went, a re-read one included: there
is no screen left to redraw, and the choice pressed did not happen. That
is the path on which a keep-one's `NoteInTrash` reaches a sentence:
"That note is in the trash." (`sync_words.dart`).

*Restore the note* is the one way out that stays. The comparison it
brings back is what the person came for, so the screen reads both notes
again itself and draws the three outcomes, with nothing said over them;
trashing the note again is its undo. It does not touch the notice, so
`NoSuchNotice` is never its answer. A refusal naming the note — it was
purged since it was read — reads both again too and draws the copy
alone. Any other refusal is said, and the screen stays; where back left
the screen while the command was on its way, the page beneath says it.

The screen reads the two notes itself: `Command.Note` is asked of an
*open* note, so it opens both, reads both and closes both on the way
out. What it draws is decided by what the two reads answered, and the
rows are not the same fact:

```yaml
both read, neither
  in the trash:         the comparison, and the three outcomes, with
                        a line under the lead naming the choice
                        among them (copyReviewChoice)
the note answered
  NoSuchNote:           the copy alone, and Got it
the note is
  in the trash:         the copy alone, Got it, and Restore the note
                        under it, beside a sentence saying the note is
                        in the trash and that restoring it brings the
                        comparison back
the copy answered
  NoSuchNote, or is
  in the trash:         the copy is gone — nothing to compare and
                        nothing to delete, so the one thing offered is
                        acknowledging the notice, which is what stops it
                        being raised at the next launch
anything else:          the core did not answer. The sentence names
                        which of the two reads failed, and offers
                        nothing: an acknowledgement cannot be taken back,
                        and nobody has said the note is gone
```

The two keep-ones are offered only where the note is there to compare:
read, and out of the trash. A trashed note still opens and reads, and
trashing the copy of one would leave both notes in the trash, the note
to expire first; writing the copy onto one would leave it there. A
`DeletedElsewhere` notice never offers them, since its note always
answers `NoSuchNote`. Wherever the copy stands alone, its
acknowledgement is *Got it*, not *Keep both*: there is no second note
on screen for "both" to be. It is the same acknowledgement, which
keeps the copy as the ordinary note it already is, and the sentence
under it says so; the
label only acknowledges what the screen has just said, as the Dart
client's did on the same screen.

The answer does not stay as first drawn. A `NoteChanged` with origin
`Remote` for either id — another device trashed, restored or edited one
— reads both again and redraws the choices; a read that finishes after
a newer one started draws nothing. A `Local` change is not listened
for: the commands this screen sends that change a note are its own —
`KeepNote`, which raises one for the copy, and `KeepCopyContent`, which
raises one for each note it holds open — and each leaves the screen.
The one that stays, `Restore` of the note, reads both again once it is
answered, rather than waiting to hear itself.

As it goes, the screen closes every note it has sent `OpenNote` for,
one whose open has not answered yet included, and it never sends a
`CloseNote` later. Commands are answered in the order they were sent
(ADR-0038), and `BridgeCoreClient` hands the core one command of its
lane at a time, so that close runs after the screen's own open and
before anything another screen sends once it has gone. A close sent
when a late open answered would instead end a session an editor had
opened on the same note in between: the core keeps no count of who
holds a note, and one `CloseNote` ends the session, its undo stack and
its carets with it. A note whose open was refused is closed too; the
core answers `Done` to a close of a note no session holds. Nothing is
opened once the screen has gone, since that open would be one nothing
closes.

A dead or unreachable core reading as "no longer in your notes" is the
whole reason the third row is narrowed to `NoSuchNote` by name.

## A list the core will not give is said, not left blank

The set-aside section draws nothing until its first answer, and an empty
list is said in full — "no record is held, and none arrived that could
not be read". So a read that failed and left the section blank would
have been read as that sentence's quieter twin: nothing is wrong. A
refusal is worded like any other in this slice and put where the list
would have been.

The notes holding a too-large picture are not part of that read. They
come from the `Status` the screen is already drawing, handed to the
section on every build, so a refused read of the rows still draws them
under its sentence, and the one that says nothing is set aside shows
only when the rows and the notes are all empty.

## A picture refused as too large is opened, never retried

`ADR-0032` says the refusal in three places: on the picture, in its
viewer, and here. The server's per-picture limit is its administrator's,
and nothing on this device moves it, so the refusal is for good and a
card for it carries no *Retry*. It carries *Open note*, which pushes the
editor on that note — the `sync → editor` edge, which runs one way —
because which picture it is shows there: the tile wears the mark and the viewer asks before
it deletes. Deleting or replacing the picture takes the note off the
next status, and its card off this screen.

The card is titled as a held row is, `Note · <id head>`, and never with
the note's title: this screen shows records, not content.

The editor is handed this screen's presence, since a route pushed from
here is not under `SyncRunning` either. It takes it as `core`'s
`StatusPresence`, which `SyncPresence` implements, so the editor names
nothing of this slice. The notes list underneath stays paused while it
is open: the sync screen was pushed through the list's run, which lasts
until the sync screen is left, and it cannot be left while the editor
is on top of it.

## An edit typed offline is in no row

```yaml
trap:
  binds:
    - mobile/lib/sync/sync_words.dart
    - mobile/lib/sync/sync_screen.dart
    - mobile/lib/sync/widgets/sync_status_action.dart
```

`Status.queued` counts outbox rows, and an edit becomes a row only when
a pass seals it. A pass seals after its pull, so one that cannot reach
the server stops before sealing anything: offline, in the foreground,
the text typed into a note is in no row, open or closed, and `queued`
stays 0. Only the flush on leaving the foreground seals as it fails.
Online the same gap lasts until the next pass: a note typed into and
closed is in no row for up to the five-second cadence. A picture owed
is in no row at all. A line that read `queued` alone would say nothing
waits over any of these.

So the sync screen's outbound line reads the rows first and
`Status.has_undelivered_work` after them — the core's answer to "has
something made here not reached the account", unsealed edits and owed
pictures alike, pinned after an unreachable pass in the core's
`application_sync.rs`:

```yaml
queued n:                "n change(s) made here have not reached the
                         server yet."
queued 0, the flag set:  "Changes made here have not reached the
                         server yet."
otherwise:               no line
```

**Nothing owed draws no line** (`RFC013`): the headline already says
whether what was made here is on the server, and a line saying nothing
waits, under a failing sync, reads as a reassurance nothing earned.
**No number is said for what no row holds**:
the flag is a bool, the core counts no unsealed edits, and `ADR-0032`'s
2026-09-16 revision prefers a fact to a count. The flag carries the
owed pictures too: every note listed under *Pictures waiting to go out*
is an upload the flag already owes.

**The headline, the tooltip and the glyph read the rows first and the
flag after them**, as the line does (`ADR-0032`'s 2026-09-26
revision). Healthy and idle:

```yaml
queued n:                "n change(s) waiting to be sent", the cloud
                         with an up arrow
queued 0, the flag set:  "Changes waiting to be sent", the same arrow
nothing owed, a picture  "Your changes are on the server. Some pictures
  not on this device:    are not on this device yet.", the cloud with
                         a down arrow, standing still
otherwise:               "Everything is synced" (or "Nothing is
                         waiting to sync" before the first sync), the
                         cloud with a check
```

The picture row is the second question after the first (`ADR-0032`'s
2026-10-06 revision): what waits to go out is said first, and only
with nothing owed does a missing picture hold "synced" off. It reads
`Status.attachments_not_on_device`, which leaves out a picture that can
never arrive, so that one holds nothing off (below).

The glyph reads the flag alone, since the core sets it whenever a row
is queued: two predicates for one fact is how a glyph and its line
drift. The arrow stands still while idle; the pulse is the activity's.
A picture owed keeps the arrow too, until it is up.

**The badge reads the flag, and counts only rows** (`ADR-0032`'s
2026-10-07 revision). It is shown while the flag is set, whatever the
health: with the number of queued rows where there are any, and with
no number where none is, since the flag has no count to give. Offline
in front, that is a mark with no number over the crossed-out cloud
from the first keystroke, which turns into the row count once leaving
the app has sealed the edits. The mark is grey, the scheme's
`onSurfaceVariant` for the dot and the number alike: it is a fact to
look up, not a call for attention.

## A picture not uploaded yet has a section of its own

While a picture made here waits to go up, its tile says "Not uploaded
yet", and the sync screen has to say so too, or it says nothing waits
beside a picture that does. The core names the notes
(`Status.notes_with_pictures_owed`, ids alone, trashed notes included)
and the screen draws them under *Pictures waiting to go out*, between
the summary and *What is set aside*, only while there is one:

```yaml
card:     "Note · <id head>", as every card here
line:     "Not uploaded yet.", and "Not uploaded yet, waiting for
          space." while the account is full — the tile's own words in
          both cases (delivery_mark.dart), so the person finds the
          picture they were told of
action:   "Open note", the editor pushed as the too-large card pushes
          it; no retry, since the picture goes up on its own
summary:  with rows queued, their count; with none and a note listed,
          "Changes made here have not reached the server yet." above
          the section, as for an edit not sealed yet (above); no
          line when nothing is owed
```

**Not in *What is set aside*.** That section is what does not move
without the person; an owed picture moves on its own. Among the set-aside
cards it would ask for an act nobody needs to take, and "nothing is set
aside" would read wrong beside it.

**In the headline, the tooltip, the glyph and the badge as a fact,
never as a number.** Through the flag, a picture on its way keeps them
on "Changes waiting to be sent" and the up arrow (`ADR-0032`'s
2026-09-26 revision), and puts the badge up, with no number where no
row is queued (the 2026-10-07 revision). The core gives no count to
say: a number of pictures would republish the status once per picture
a pass sends. A card says no number either.

The list comes from the status on every build, as the too-large notes
do, so an upload or a picture deleted in the editor takes its card
away with the next status. A trashed note is listed, because its
picture still goes up; its editor opens it read-only, as the trash
does.

## A picture not on this device yet says why, and where it is

The inbound twin of the section above (`ADR-0032`'s 2026-10-06
revision). Online, with nothing to send and pictures not downloaded
yet, the screen answers "does this device have everything" as well as
"is what I made here on the server":

```yaml
headline:  "Your changes are on the server. Some pictures are not on
           this device yet." (the table above)
line:      "N pictures are not on this device yet.", falling as each
           one lands — the proof a tap was honoured while they move
failed:    only while Status.stalled_pictures is not empty and the
           device is not offline, two more lines: "The connection
           stopped while they were downloading. They will download
           when the connection is better." and "Tried just now." /
           "Tried 5 minutes ago." (relativeTime of
           Status.last_stall_at, worked out on every build)
section:   "Pictures not on this device yet", after "Pictures waiting
           to go out" and before "What is set aside": one card per
           note in Status.notes_with_pictures_not_on_device, "Not
           downloaded yet.", "Open note"
not_stored: a card whose note is in
           Status.notes_with_pictures_not_stored says instead "Not on
           the server when this device last asked. If the device that
           added it is gone, delete the picture in the note."
           (RFC008); one in
           Status.trashed_notes_with_pictures_not_stored says "Not on
           the server when this device last asked. The note is in the
           trash: restore it and delete the picture, or delete the
           note forever."
retry:     on the picture's own tile in the note (pictures.md), never
           here; Sync now tries every picture
```

**Offline says nothing more.** The headline already says why nothing
arrives, so the failure lines are left out there; the count still
stands.

**A picture that can never arrive is in none of it.** One the account
answered deleted and this device never held, and one whose bytes did
not hash, are left out by the core: counted nowhere, named on no card,
holding no headline. Their tiles say it, as a picture too large is
said on its own. A picture the account answers "not stored yet" stays
in all of it, because a device cannot tell that from one on its way
(`core/doc/architecture/attachments.md`, "A picture never stored keeps
"synced" off for good").

**A picture the server did not hold says what this device was told,
and the way out.** If the device that added it is lost, nothing brings
it, and the server cannot know which pictures a note names; only the
person can say it is not coming. So its note's card says the picture
was not on the server when this device last asked, and that if the
device that added it is gone, deleting the picture in the note is the
way out: the note's grey tile opens the viewer, whose Delete takes it
off (pictures.md). The card claims nothing about the other device: the
list is the server's last answer, which can be minutes old, and the
picture may have reached the server since. The way out stays safe for
that reason: the tile it passes through asks the server again as the
note opens, before its Delete can be reached, so a picture now stored
is drawn instead
(`core/doc/architecture/attachments.md`, "The not-stored list is the
last answer, not what the account holds now"). A note with a
stalled picture keeps "Not downloaded yet.": the core leaves it out of
the list, as a stall shows the server holds that picture. A trashed
note's editor is read-only, so its picture cannot be deleted there:
its card names the trash's way out instead, restoring the note and
deleting the picture, or deleting the note forever. The core says
which notes are in the trash, since the screen reads no note.

**Notes, not pictures.** The person looks for a note, and the grey box
in it is where one picture is tried again.

**A restart forgets the failure.** The stall and its time are kept in
the core's memory with the wait they set, so a restarted app shows the
count and the section and no failure lines until a download fails
again. The "not stored" answer is memory too: a restarted app says
"Not downloaded yet." on every card until the server answers again.

## Picture uploads after the person leaves

The app starts the core with the shell's mover
(`UploadMover.shell`, F156): the core hands each owed picture out as an
order, and a job of the platform's sends it, so the picture goes up
after the person leaves the app (ADR-0021). Every rule stays the
core's: which picture is owed, what an answer means, when to try again
(`core/doc/architecture/attachments.md`, "Two movers"). The shell
carries bytes and brings back what came, unread.

```text
SD  a picture attached, then Home (Android 14+)

 PhaseRoute  PictureUploads (Dart)    core               Kotlin               server
   | opens -> held() -------------------------------------> []
   |           UploadsHeld [] -----> nothing owed
   |  attach --------------------------> seal; hand out
   |           <- UploadsOrdered [A]  (file copy in no_backup/outgoing)
   |           reveal token; handOut ---------------------> queue A;
   |                                                         schedule the job
   |  Home                                                  onStartJob
   |                                                        (2 s) notice
   |                                                        PUT file ------->
   |                                                        <------- 201 ----
   |           <- answered(A, 201, body) -----------------
   |           UploadAnswered ---------> row confirmed;
   |                                     file gone; status
   |           <- Done
   |           taken(A) ---------------------------------> queue empty: the
   |                                                        job ends, notice off
```

```yaml
lib/sync/picture_uploads.dart:  the relay; one per core client, built in
  main before the first Start and alive for the whole process, so a
  sign-out's cancel, which comes in the command that ends the open phase,
  still reaches the platform
lib/sync/picture_upload_channel.dart: the platform as an interface, and
  its channel to PictureUploadChannel.kt
android/…/PictureUploads.kt:    the queue, in memory, one for the process
android/…/PictureUploadJob.kt:  Android 14+, a user-initiated data
  transfer job; PictureUploadService.kt below 14, a data-sync foreground
  service; PictureUploadSender.kt, one PUT
```

**The report comes first in each opening.** At every move into open
`PhaseRoute` tells the relay (`onOpened`, beside the kit offer), and the
relay sends `UploadsHeld` with what Kotlin holds. Until its reply the core
hands nothing out and writes nothing an answer says, so the relay holds
every answer that came before it; one the report carried is told `taken`
and not sent again. A `Start` over an account already open raises no
`PhaseChanged`, which is why the route tells the relay rather than the
relay reading events.

**When the job starts and ends.** Android lets a user-initiated job, or
a foreground service, start only while the app is visible. Most of the
core's hand-out points run then (the report, a pass in front), but an
attach hands its order out only once the picture is sealed, which can
end after the person pressed Home. So the screens send through the
relay's watched client (`PictureUploads.watching`), which tells Kotlin
`expect` before an attach goes out, and Kotlin starts the job then,
from the visible screen. A loop with nothing queued waits up to 30 s for
an expected order; a loop with nothing queued and nothing expected ends.
An order that reaches Kotlin with no loop running and no start pending
starts the job itself. A start Android refuses answers every queued
order `NotConnected`, so the picture stays owed. The loop sends one
order at a time, in order, and ends when the queue is empty, every
answer was taken and no order is expected, or 30 s after its last send
when Dart took no answer (the activity gone): a loop waiting for ever
would hold the process. A stop from Android (the network
lost, a quota) answers the send in flight by the phase it was in and
every other queued order `NotConnected`, and the job does not ask to run
again: the core decides every retry.

**What the person sees.** While the job runs, a silent notice on a
low-importance channel: "Uploading 1 picture" or "Uploading N pictures",
N the orders held, with a bar over their bytes; a tap opens the app;
it goes when the job ends. It is posted 2 s after the job starts, so a
send that ends at once (a fast link, a server that refuses) shows none.
Its words are Kotlin's (`res/values/strings.xml`), since Dart may be gone
while it runs. When an answer taken while the app is not in front leaves
the account full, or a note newly holding a picture too large, the relay
asks for one notice on a channel of its own, in the sync screen's words:
"Your account is out of storage." or `picturesTooLargeFor(n)`. The
trigger is the core's `Status` read before the answer and after its
`Done`, never the answer itself. Offline, a server error and a refusal
show nothing. No notification permission is asked for: the person can
allow it in Settings, and the job runs either way.

**Nothing of an order is written.** The token rides in the order in
memory (RFC029 c, ADR-0008): no file, preference, job extra, log line or
`toString` holds a header. The file copies are under `noBackupFilesDir`,
which Android never backs up or moves to another device, and the core
removes each at its answer and all of them at sign-out.

**A kill ends the upload.** The queue dies with the process, and the
core, whose report from the next start is empty, hands every owed picture
out again at the next open; the picture goes whole. Task Manager's Stop
does the same. Starting again without the app is F158's.

### `schedule()` stops a running job with the same id

```yaml
trap:
  binds:
    - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/PictureUploads.kt
```

`JobScheduler.schedule()` over a job of the same id that is running
stops it, which would abort the send in flight. So an order that comes
while the loop runs only joins the queue, and the job is scheduled only
when no loop runs. A job scheduled and not started yet is not scheduled
again either: the order joins the queue it will send, because a second
`schedule()` after the person left the app is refused, and the
`expect` of an attach is what puts a job there before Home. The loop's
end is decided under the same lock `handOut` reads, so an order that
joins after it starts a new job rather than waiting in a queue nobody
sends.

### A user-initiated job with no notice is stopped after ten seconds

```yaml
trap:
  binds:
    - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/PictureUploadJob.kt
```

Android stops a user-initiated job as not responding when it has not
called `setNotification` within 10 s of `onStartJob` (AOSP
`JobServiceContext`, `NOTIFICATION_TIMEOUT_MILLIS`). The notice waits
2 s, well under it, and is posted from the main thread: a main thread
busy past the limit stops the job.

### Android starts the job again in a new process after a kill

```yaml
trap:
  binds:
    - mobile/android/app/src/main/kotlin/dev/keepclone/keepclone/PictureUploadJob.kt
```

A job whose process dies while it runs is rescheduled
(`JobServiceContext.onServiceDisconnected`, needsReschedule) and runs
again in a new process, with no visible app needed, but not always at
once. Measured on the API 36 emulator: one `kill -9` during an upload
had a new process started for the job about 30 ms later; another left
the job pending and ready, no longer user-initiated, unstarted after six
minutes. A full backup (`bmgr backupnow`) ends the
app's process too, with the same restart. Task Manager's Stop drops
the job instead, and below Android 14 the `START_NOT_STICKY` service is
not started again (API 33 emulator). That process has no
queue and expects no order, so `onStartJob` returns `false` at once and
posts no notice; without that, it would wait for a notice it never posts
and be stopped as not responding. F158 replaces that one place with
the start of the core without a screen.

## Android may never deliver `detached`

The observer maps `resumed` to `Foreground`, `hidden` to `Background`
and `detached` to `GoingAway`; `inactive` and `paused` send nothing.
`inactive` is a notification shade pulled down, which is not leaving,
and `paused` always follows `hidden`, so acting on both would seal and
send twice for one departure.

A swipe-kill may deliver no `detached` at all. That is accepted rather
than worked around: `Background` has already sealed and sent what was
owed, which is the reason the work is done there.

## Testing it

`fvm flutter test` runs this slice with no core library present, over
`test/support/fake_core_client.dart`. Two things bite:

- **The clock and "now" are injected.** `SyncRunning` takes `now` and
  `armTimer`; `test/sync/fake_timers.dart` is the pair a test moves by
  hand, so proving that a pass runs five seconds later costs no time.
- **`pumpAndSettle` does not return over an activity or a countdown.**
  The indicator pulses while a healthy status is downloading or
  uploading, and the sync screen's countdown re-arms itself every
  second. A test of either pumps a fixed number of frames instead.
