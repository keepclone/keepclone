# The application API

What a shell says to the core, what comes back, and what arrives
unasked. One `Command` vocabulary in, one `Reply` out, one `CoreEvent`
enum for everything the shell did not ask for — and a list drawn from
cards the core builds, never from notes the shell parses.

It lives on `keepclone-core` as `src/application.rs` and the module
beside it, and `Application<H, C>` is the type a binding owns. This page
is the specification; [`slices/application/application.md`](../slices/application/application.md)
is the file map.

> **What is built.** The list side: the session, the four filters and
> four orders, the card a shell sizes from, every note command a list
> offers, the trash window, the pass, and the events a command or a pass
> raises. The editor session (`OpenNote`, the per-keystroke write) and
> the status, notices, settings, labels and devices as commands are the
> two units after this one. `NoteChanged` and `StatusChanged` are
> declared here and raised by nothing yet.

## The rule the shape is held to

**Nothing in this API is anything but data.** The same enums cross
`flutter_rust_bridge` on a phone and `postMessage` into a browser
worker; a shape that will not survive that crossing does not belong
here.

```yaml
plain data in and out:  ids, never a handle per note or per view
a view:                 opened, sized and answered for a range; its id
                        is a string a message carries
one event enum:         a StreamSink on frb, messages in a worker
every command:          asynchronous — the shell never blocks on the core
a refusal:              a typed variant of the reply, never a string with
                        a message in it
every count and offset: u32 or i64. A usize crosses frb as a BigInt, so
                        messages.rs holds none
```

`messages.rs` is also free of every `cfg` and imports no document type,
which is what makes `cargo clippy --target wasm32-unknown-unknown -p
keepclone-wasm` a real check on it rather than one that passes
vacuously. The conversions — a `Note` into a `Card`, the facade's
`PassOutcome` into the vocabulary's — live in the native half beside
`Application`, which carries the same `cfg` as `Account` until the
browser shell lands a clock and a fetch adapter.

## The vocabulary

```text
CD  what crosses

   shell ──── Command ────▶ Application ──── Reply ─────▶ shell
                                │
                                └──── Vec<CoreEvent> ───▶ shell
                                        (with the reply; who owns the
                                         sink is the binding's answer)
```

```yaml
the session:
  Start                 drops every open view and refuses nothing
views:
  OpenView(sort,filter) -> ViewOpened { view_id }
  CloseView(view_id)    -> ViewClosed, or NoSuchView
  ViewCount(view_id)    -> Counted { count, pinned_count }
  ViewWindow(id,off,n)  -> Window { cards }
notes:
  CreateNote            -> NoteCreated { note_id }
  SetPinned, SetArchived, SetColour, AddLabel, RemoveLabel,
  Trash, Restore, DeleteForever, MoveNote     -> Done
the account:
  SyncPass              -> PassFinished { outcome }
  TrashWindow           -> TrashWindow { days }
anything refused:       -> Refused { failure }
```

Why each shape is the shape it is:

```yaml
SetPinned/SetArchived carry the value rather than toggling:
  two screens open on one note must not disagree about what a toggle
  meant. SetArchived(false) writes false rather than clearing the
  register, and an absent register reads as false, so both spellings
  read alike
SetColour(None) clears the register:
  that is the palette's "Default". Whatever hex is set is kept verbatim
  (ADR-0033); the core writes none of its own
MoveNote names its neighbours by id, never a rank:
  the shell holds no rank. The core reads what those two notes carry and
  computes a rank between them (ADR-0015)
ViewSort carries its own direction:
  one variant per thing the sort sheet offers, so "manual, descending" —
  which the Dart list silently ignored — cannot be sent at all
Reply::Done answers every command that has nothing to say:
  the envelope the binding carries already names which command it
  answered, and a reply per mutating command would be ten variants
  carrying nothing
Failure names the states a list can actually meet and stops:
  NoSuchView, NoSuchNote, Offline, ServerUnavailable, UpgradeRequired,
  SignedOut, AccountFull, and Internal for a record that would not read
  or write. Internal is not a state a shell branches on — it is a defect,
  and the message is what a bug report needs. The held rows, the
  quarantine and the notices arrive as further variants, which an
  internally tagged enum takes additively
```

## What `Start` drops, and why a view has to be closed

**A second `Start` drops every open view.** The shell that restarted
holds none of their ids any more, so a projection it could not name
would be a leak nothing could reach. A command naming one of them
afterwards is `NoSuchView`, which is the same answer a view closed by
hand gives — the shell has one case to handle, not two. `Start` itself
refuses nothing and raises nothing: there is no view left to reproject.

The other half of a restart is the binding's: re-subscribing its event
sink around the `Start`. Without it a Dart-only hot restart ends in an
unhandled exception on the old sink, which is not obvious from a phone.

**A screen that never sends `CloseView` leaks a projection per
navigation.** There is no reaper and no timeout: a view lives until it
is closed or a `Start` drops it.

## The card

A card is what a list draws *and* what it sizes, before anything is laid
out. `frontend/lib/notes/presentation/notes_list/layout/note_card_metrics.dart`
predicts a card's height from the preview's runs and the attachment
grid's plan, and `masonry_layout.dart` packs on those predictions — so
the card has to carry enough for that prediction, or the shell starts
parsing a body again.

```yaml
id:              what a tap opens, and what an event names
title:           laid out unbounded — a long title makes a tall card, so
                 a cut one cannot be handed over. Empty is empty: the
                 "Untitled note" placeholder is the shell's wording
preview.lines:   the checklist plan measures row by row at a width the
                 indent changes, so lines and their runs both cross
  runs:          bold/italic/underline change a run's measured width
  heading:       a heading row is measured at its own size
  indented:      one indent step off the row's width (ADR-0007)
preview.ticked_count:  adds the "+N checked items" row
preview.truncated:     adds the ellipsis row
pinned:          the list draws Pinned and Others as two sections
colour:          the card's surface as the note carries it, verbatim
                 (ADR-0033); a value a shell cannot read renders
                 uncoloured
labels:          the names, not a count — a chip is measured by its
                 name's width. Already resolved through the alias chain
                 and ordered by the same fold the title sort uses
shows_checkboxes: picks the checklist plan over the one-row text plan
attachments:     is_image/width/height are the grid plan's only inputs;
                 hash and mime are what fetches and decodes the bytes
```

**What the card does not carry**: the body; `updated_at`, which nothing
on a card draws; anything about the trash's remaining time; and the
marker slot, which composes three account-level facts and is joined in
the shell.

**`is_image` is the core's answer, not a prefix test a shell
re-invents.** What counts as a drawable picture is the core's to own.

**The preview follows the view, because it follows the card the view
draws.** A list card holds ten lines and three per checklist item and
shows the extras; a trash card holds three lines and one per item and
shows none, mirroring `NoteCardGeometry.previewBounds` and
`TrashedNoteCard.previewBounds`.

## Filters and orders

```yaml
filters:
  Notes          not archived, not trashed
  Archive        archived, not trashed
  Label(id)      Notes, and carrying the label — through the alias
                 chain on both sides, so a note that picked up an alias
                 of the chosen label is in the view
  Trash          trashed, and still inside the retention window
every order is prefixed by pinned first, except in the trash:
  "pinning overrides the ordering, it does not participate in it"
  Manual            rank asc (a note with no rank leads), id asc
  LastEdited        updated_at axis, id asc
  DateCreated       created_at axis, id asc
  Title             untitled bucket last, folded title axis,
                    updated_at desc, id asc
the axis is the only term a direction flips; the bucketing term, the
  updated_at tail and the closing id never flip
```

**The id closes every order.** Two notes written in one batch carry one
second-resolution stamp, and an order that could not tell them apart
would be free to shuffle them between two answers of the same view.

**The fold the title order and the label strip share** is
`frontend/lib/core/util/name_order.dart`'s, ported: lower-case, `ß` →
`ss`, accents stripped to the base letter (DIN 5007-1), with the
original as the tie-break so the order stays total. It is a hand table
of the Latin-1 Supplement and Latin Extended-A rather than a dependency;
a letter outside it sorts by its own code point, which shows as a name
in the wrong place in a sorted list.

**`pinned_count` exists because a windowed shell cannot find where the
Pinned section ends by scanning.** Which notes are in it is rule state
and the core answers it. It is 0 in the trash, which draws no such
section.

## The trash window

The retention rule is the core's (ADR-0013). `TrashWindow` answers the
days the account's settings record carries under `trash_window_days`,
and the `Trash` filter admits a note whose `trashed_at` is inside it.
Nothing here deletes on a timer: a note past the window is in no view at
all and the purge that takes it off the account is another unit's.

**A setting that will not read falls back to seven days rather than
refusing.** Anything absent, unreadable or not a positive integer is the
shipped week. A note hidden by a bad read is a note the user believes is
gone.

No card carries a countdown. Keep states the window once, in a banner,
and puts no per-note deadline on any card.

## The projection, and how a range is computed

A view holds the cards it last answered. `ViewCount` is their length,
`ViewWindow` clones a range of them, and one private method rebuilds
every open view and says what moved:

```text
reproject(origin) -> Vec<CoreEvent>
  for each open view, in id order:
    cards = project(sort, filter)
    if let Some((from, to)) = moved_range(&view.cards, &cards)
        push ViewChanged { view_id, from, to, origin }
    view.cards = cards
```

**That is the whole of the back-pressure answer: at most one
`ViewChanged` per open view per command or pass, never one per record.**
A pull of a thousand notes is one diff of each open view.

A write command reprojects with `Origin::Local { command_id }` and a
pass with `Origin::Remote`. A refusal moved nothing, so it reprojects
nothing and raises nothing.

**`origin` is what keeps a shell from counting its commands in
flight.** Without it a screen cannot tell its own keystroke coming back
from another device's edit — which is wrong the moment two screens are
open on one note.

**A view follows a local command without being reopened.** The list a
screen draws is the core's answer, not a copy the shell has to remember
to refresh.

**A view whose projection will not build keeps the cards it last
answered and raises nothing.** There is no channel in a reprojection to
carry a failure, and a list gone blank is worse than one a moment stale;
the next command that reads the account fails in the caller's hands,
where it can be answered.

### A card diff, not an id diff, is what keeps a list fresh

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/views.rs
    - core/crates/keepclone-core/src/application.rs
```

Both spikes upstream of this API diffed the **ids** a view answered, and
both left a stale list behind: under the manual order another device's
edit changes what a card draws without moving it, so an id diff reports
nothing and the shell goes on drawing a preview that is gone. The view
therefore holds `Vec<Card>` and `moved_range` compares cards by
equality. The cost is a card per note per open view and a rebuild per
pass — accepted for a baseline, and not acceptable for an account of ten
thousand notes.

Do not "optimise" the view back to holding ids, and do not exclude a
field from `Card`'s `PartialEq` to make a diff quieter: every field on a
card is a field a shell draws or measures, so a change to any of them is
a change the list has to be told about.

### An insertion at the head reports the whole tail as moved

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/views.rs
```

`moved_range` is a positional scan: it names the first position that
differs and the last, with nothing trimmed from either end. A card
inserted at the head shifts every card behind it, so the range is
`0..len` and a shell redraws the window it is holding.

That is the shape of the claim and not a defect. A narrower diff would
have to decide which card in the new list "is" which card in the old
one, and the two cheap answers are both wrong: matching by id loses the
edit that changed a card in place, and matching by position is what this
already does. Redrawing a window a shell already holds is cheap;
a stale card on the screen is not.

The range runs over both lengths, so a view that shrank names the
positions its cards left behind — `from` may be inside the new cards and
`to` past their end, and the shell drops what is no longer there.

## What a reprojection costs

**A projection reads every note the device holds and builds a card for
each one the filter admits**, once per open view per command or pass. It
is a walk of the account, and it shows as a sync pass taking visibly
longer as notes are added.

Accepted for the baseline: the spikes measured it with a handful of
notes and it was not the cost. An index over the registers a filter and
an order read — pinned, archived, `trashed_at`, rank, the stamps — is
where it stops being acceptable, and **task `T027` is the follow-up that
places one.** It would sit between `Account::notes()` and `project`, so
nothing on this page's surface changes when it lands.

## A list command on an open note is an undo step

A register written to a note an editor holds open goes through that
session — `purge_label` already works this way — so undo and the anchors
stay consistent. The consequence is that pinning from the list while an
editor holds the note open puts the pin one Ctrl-Z away. It is what
`NoteOperation::SetMeta` already does, so it is consistent rather than
new; the alternative, writing the stored note under a live session,
loses the write, because the session goes on writing the whole document
afterwards.

## Why `CreateNote` leaves the note closed

Keep opens the editor on a new note, and `Account::create_note` opens a
session for that reason. **A note a session holds open is pushed by no
pass**, so a note this command left open would never reach the account's
other devices. `CreateNote` therefore creates and closes; opening the
editor is a command of its own and the shell sends it next.

## What this module does not own

The thread, the mailbox, the reply channel, the `StreamSink` and the
runtime are the bindings' — one answer per shell, and the worker spike
showed each of the four is answered there. `dispatch` is `async` because
a pass is; the `Http` port carries no `Send` bound, so a `!Send` future
satisfies it. No executor is linked in: the tests drive it with a bare
`block_on`, the phone's actor thread on a current-thread tokio runtime,
and a worker with `spawn_local`.

## The tests

`core/crates/keepclone-core/tests/application.rs` drives the whole API
through `dispatch`, over the fixture in `tests/support/two_devices.rs` —
two devices of one account over one `FakeServer` and one `ManualClock`,
placed beside `support/mod.rs` rather than in it so the five test files
that say `mod support;` compile exactly what they compiled before.

The claims that need both devices are the ones about the wire: that a
note created through the API reaches the second device (which is what
says it was left closed), that a pass's events carry `Remote`, that an
edit elsewhere which moves no card is still inside the range the event
names, and that clearing a register converges against a concurrent
write — a restore against a re-trashing, a cleared colour against one
set elsewhere.
