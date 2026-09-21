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
> raises. The editor session: `OpenNote`/`CloseNote`, the note a
> screen edits, every operation an editor runs, undo and redo, the
> carets the core holds, the two attachment operations and the picture's
> bytes — with `NoteChanged` raised for both origins. And, in front of
> all of it, the account's lifecycle as `Session`: the three phases, the
> way onto an account and off it, the passphrase, the recovery kit and
> the API keys — the last section of this page. The status, notices,
> settings, labels and devices as commands are the unit after this one,
> and `StatusChanged` is declared here and raised by nothing yet.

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
  Start                 drops every open view and every editor session
views:
  OpenView(sort,filter) -> ViewOpened { view_id }
  CloseView(view_id)    -> ViewClosed, or NoSuchView
  ViewCount(view_id)    -> Counted { count, pinned_count }
  ViewWindow(id,off,n)  -> Window { cards }
notes:
  CreateNote            -> NoteCreated { note_id }
  SetPinned, SetArchived, SetColour, AddLabel, RemoveLabel,
  Trash, Restore, DeleteForever, MoveNote     -> Done
the editor:
  OpenNote(note_id)     -> Done
  CloseNote(note_id)    -> Done
  Note(note_id)         -> NoteRead { note }
  Edit(note_id, op)     -> Edited { changed, automatic, caret,
                                    can_undo, can_redo }
  Undo(note_id)         -> Edited { .. }
  Redo(note_id)         -> Edited { .. }
  HoldCaret(id, at)     -> CaretHeld { anchor_id }
  ResolveCaret(id, tok) -> CaretAt { at }
  AttachmentBytes(hash) -> Bytes { bytes }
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
session for that reason. **Whether an editor exists is the shell's to
decide**: a session the core opened on its own would hold an undo stack
and carets no screen asked for, and that no screen would ever close —
there is no reaper for a session, as there is none for a view.
`CreateNote` therefore creates and closes; `OpenNote` is a command of
its own and the shell sends it next.

## The editor session

```text
SD  a note being written, and what the shell holds

  OpenNote(id) ───▶ Done          a session: undo stack, typing step,
                                  the carets the core is holding
  Edit(id, op) ───▶ Edited { changed, automatic, caret,
                             can_undo, can_redo }
       │                          stored at once; sealed by the next pass
  HoldCaret(id, 8) ▶ CaretHeld { anchor_id: 1 }
       │            (a pass pulls somebody else's insertion)
       │            NoteChanged { id, Remote }
  ResolveCaret(id, 1) ▶ CaretAt { at: 12 }
  CloseNote(id) ──▶ Done          the stack and every caret go
```

```yaml
Note answers the whole note, unbounded:
  a card's preview is cut and an editor's lines are not, which is why
  the editor's Note is not the Card. It repeats five of the card's facts
  — title, colour, pin, labels, pictures — because two screens read them
  and cut them differently
it is asked of an open note:
  can_undo and can_redo are a session's, so a note no session holds
  answers NoteNotOpen rather than a stack that does not exist
Operation is a sum type, one variant per editor operation:
  never a struct with a `kind` and six nullable fields. U008 priced that
  shape — thirty lines of "this one was required after all" on the way
  in — and U010 found the guard it needs unreachable once it is an enum
a range is two u32 fields, never a Range:
  std::ops::Range is neither serde-plain nor a shape frb carries. The
  facade's own NoteOperation keeps its Range; it is not on the wire
can_undo/can_redo ride on the reply:
  the two buttons change exactly when an edit answers, so a command of
  their own would be a round trip per keystroke
CaretMoved is an Operation and not a command:
  it is what the session calls it, and it ends the typing undo step the
  way every other non-typing operation does. Without it a checklist
  undoes two items at once (U009)
attach is an Operation and remove is too:
  both are edits of the note — they put an entry on the record and take
  an undo step. Neither is a NoteOperation: an operation a shell could
  run with an arbitrary string would put an address on a note with no
  bytes behind it
AttachmentBytes is a command and not an Operation:
  it reads, may download, and changes nothing
Undo and Redo are commands and not Operations:
  they are session-level, and an Operation is what a keystroke maps to
```

**An anchor never leaves the core.** `HoldCaret` answers a number, and a
shell can only hand that number back. The token is spent by resolving:
there is no release command, because a shell would forget to send it and
the anchor would then live as long as the session. `CloseNote` drops
every caret of that note.

**A shell that never sends `CloseNote` keeps that session, its undo
stack and its carets for the process's life**, and the note is sealed by
every pass for as long. There is no reaper, exactly as there is none for
a view.

### What `Start` does to a session

`Start` closes every editor session as it drops every view: the shell
that restarted knows none of them. **Closing seals**, so nothing a
person wrote is lost — every operation was already stored — and what
goes is the undo stack and the held carets. A command naming a note
closed this way answers `NoteNotOpen`, and the shell opens it again.

**`OpenNote` on a note that is already open answers `Done` and keeps the
session it has.** There is no reference count under it: one `CloseNote`
closes the session, and a second screen still holding the note gets
`NoteNotOpen` and opens it again.

### Offsets are Unicode scalar values, and the shell converts

Every `at`, `end`, `line` and `gap` counts Unicode scalar values from
the start of the body, `\n`s included — the unit `NoteOperation` and the
document already count in. **The UTF-16 mapping stays in the shell**,
which is where the text field is: U009 wrote and unit-tested it on the
Dart side and the web playground carries the same pair, so the rule is
written twice on the side that owns the text, and `F113` carries it onto
a device.

A shell whose mapping is wrong meets `OffsetOutOfRange`, `NoSuchLine` or
`NoSuchGap` — each carrying what the note actually has — with nothing
written. Three variants rather than one, and none of them `Internal`: an
off-by-one is a state `F113` recovers from by re-reading the note, not a
defect report, and `Internal` carries a string a shell must not branch
on.

### Every pass seals the note an editor holds open

```yaml
trap:
  binds:
    - core/crates/keepclone-sync/src/pass.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-core/src/application/editor.rs
```

An edit is sealed once the cadence has passed **without another edit**
(ADR-0016). Read that rule against a person typing and it says: never.
Each keystroke pushes the record's `due_at` further out, so no pass ever
found the note due, and only `close()` brought the date back. A note
somebody was writing reached no other device until they closed it —
which two spikes hit independently, `U010` natively and `U009` on a
device, where the scenario had to close and reopen the note around every
push.

So `sync_pass` now brings every record in `open_records` due before it
seals, and an open note goes out like any other. A note nobody has
edited owes nothing — its `due_at` is `NULL` — so a pass over open notes
queues nothing for them.

**No second timer and no idle flush.** A pass is the one thing that
decides when an edit goes out; one mechanism is less machinery to carry
through the shell migration, and a CRDT document makes sending a
half-written sentence harmless. An idle flush stays possible later if
the uploads prove too chatty.

**A seal never touches the live session.** `Sealer::seal_as` builds a
separate document from the stored record, exports a checkpoint or a
delta from it, and writes the record back only when it owes a cut; the
shell's `Session` — its undo stack, its typing step, its carets — is
structurally out of the way. That is what makes this safe against *An
undo stack may not outlive the history it stands on*
([`document.md`](document.md)), and it is why compaction, which does
reopen a document, still skips every record held open.

Do not add a debounce, a second schedule or a "seal only deltas while
open" rule here. An open note seals as whatever `kind_for` already
chooses: forcing deltas would mean a note open for hours never got its
first checkpoint.

## The events

```yaml
ViewChanged { view_id, from, to, origin }:
  at most one per open view per command or pass
NoteChanged { note_id, origin }:
  one per open note a pass moved, after the ViewChanged events, in id
  order; and one for a command naming a note an editor holds open
StatusChanged:
  declared, and the next unit's
```

**A pass that changed no open note raises no `NoteChanged`**, so a shell
is never told to redraw an editor that did not move. A note the pass
deleted is reported as changed once and then answers `NoSuchNote` to a
read: one event, one refusal, and no second event type.

**A list command on a note an editor holds open raises `NoteChanged
{ Local }` as well as `ViewChanged`.** Otherwise a second screen open on
one note draws a stale colour, which is the exact hole `origin` exists
to close.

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
note created through the API reaches the second device, that a pass's
events carry `Remote`, that an edit elsewhere which moves no card is
still inside the range the event names, and that clearing a register
converges against a concurrent write — a restore against a re-trashing,
a cleared colour against one set elsewhere. That a created note was left
*closed* is a separate claim, and the anchor refusal is what makes it:
every pass seals an open note too, so arriving at the other device says
nothing about it either way.

`tests/application_editor.rs` carries the editor session's own claims
over the same fixture: the seal, every operation reaching the session,
the refusals, the note a screen draws, the undo step, the carets, the
pictures, the events and a session's lifetime.

Two of them are `#[ignore]`d in `tests/live_convergence.rs`, because
they are about the wire and not about a fake: that an edit made with the
note still open reaches the other device, and that somebody else's edit
lands in a note this device still holds. Running them is a by-hand check
belonging to no test task (`doc/toolbox.md`):

```sh
cd core && KEEPCLONE_SERVER_URL=<url> \
    cargo test -p keepclone-core --test live_convergence -- --ignored
```

## The session in front of the application

`Application` exists only once there is an open `Account`, and every act
of the account's lifecycle happens before that. A second vocabulary for
the time before would give a shell two APIs and a bridge two entry
points, which is the thing the message-shaped rule exists to prevent. So
the lifecycle is not beside the application: `Session<S, H, C>` sits in
front of it, owns what the device holds, and hands what belongs to the
open account through unchanged.

```text
SC  the phases, what each takes, and what moves between them

  Session::new(storage, secrets)          the ports are given once, here
        │                                 (NativeHttp + SystemClock by
        ▼                                  default; new_with names them)
  ┌─────────────────────────────────────────────────────────────────┐
  │ NoAccount                                                        │
  │   no keyring, or no token, or a database bound to no account     │
  │   takes  Start · Phase · ServerInfo · CreateAccount · Enrol ·    │
  │          RestoreKeysAndEnrol · SignOut (a no-op that succeeds)   │
  │   every other command -> Failure::NoAccount                      │
  └───────────────┬──────────────────────────────────▲───────────────┘
                  │ Enrol | RestoreKeysAndEnrol      │ SignOut
                  │   -> Reply::Enrolled             │   (entries gone,
                  ▼                                  │    tables emptied)
  ┌─────────────────────────────────────────────────────────────────┐ │
  │ Enrolled                                                         │ │
  │   keyring + token held, database bound; the Account is not open  │ │
  │   takes  Start · Phase · ServerInfo · Open · SignOut · Enrol     │ │
  │   an account command   -> Failure::AccountNotOpen                │ │
  └───────────────┬──────────────────────────────────────────────────┘ │
                  │ Open { app_version }   (opens AND bootstraps)      │
                  ▼    -> Reply::Opened { bootstrap }                  │
  ┌─────────────────────────────────────────────────────────────────┐ │
  │ Open                                                             │ │
  │   Application<H, C> owns the Account                             │ │
  │   takes  every list, note and pass command, delegated unchanged  │ │
  │     plus Passphrase · SetPassphrase · RemovePassphrase ·         │ │
  │          RestoreKeys · RecoveryKit · ApiKeys · MintApiKey ·      │ │
  │          RevokeApiKey · SignOut                                  │ │
  │   Open | Enrol         -> Failure::AccountAlreadyOpen            │ │
  └───────────────┬──────────────────────────────────────────────────┘ │
                  ├─ SignOut ──────────────────────────────────────────┘
                  └─ the server said SignedOut  (a refusal, or a pass
                     that ended there)
                       the token entry alone is removed; the keyring and
                       every record stay
                       -> NoAccount, announced by PhaseChanged
```

**Every transition raises exactly one `CoreEvent::PhaseChanged`, and a
command that moved nothing raises none.** The event carries its phase,
where `StatusChanged` carries nothing: a status is something a shell was
going to redraw anyway, and a phase is what a shell *routes* on — a
payload-free event would cost a round trip on every route change.

### The routing rule, whole

```yaml
NoAccount:  Start, Phase, ServerInfo, CreateAccount, Enrol,
            RestoreKeysAndEnrol, SignOut        -> run
            everything else                     -> Failure::NoAccount
Enrolled:   Start, Phase, ServerInfo, Open, SignOut, Enrol,
            RestoreKeysAndEnrol                 -> run
            everything else                     -> Failure::AccountNotOpen
Open:       everything but Open, Enrol and RestoreKeysAndEnrol
                                                -> run or delegate
            Open, Enrol, RestoreKeysAndEnrol    -> Failure::AccountAlreadyOpen
```

A command that does not fit is **refused rather than attempted**, so
nothing it would have written is written — on disk or in the secret
store.

`Enrol` while merely `Enrolled` is allowed on purpose: it is how a
device moves to another account, and `Enrolment::bind` already decides
what that does to the database — a rejoin keeps the records, a move
clears them (`account.md`).

`SignOut` on a device with no account succeeds and changes nothing:
removing an entry that is not there is not an error, so a sign-out run
twice is a sign-out.

### `Start` settles the phase; `Phase` only reads it

Reading the secret store is asynchronous, so the phase cannot be
computed in a synchronous constructor — and an asynchronous constructor
would make a binding's actor thread answer a failure before it has
anything to dispatch to. `Start` already means "the shell is
(re)starting", and what a restart has to re-learn is exactly this:

```yaml
Session::new / new_with:  synchronous, Result. The phase starts
                          NoAccount and is not announced
Command::Start:           re-reads KEYRING_ENTRY, DEVICE_TOKEN_ENTRY and
                          account_settings_id, settles the phase, drops
                          every open view when the account is open, and
                          answers Started. PhaseChanged only if it moved
Enrol / Open / SignOut / the revocation drop:
                          set the phase from what they did
Command::Phase:           a read of the settled value, and no store read
```

That is **two secret-store reads per launch and no more**. A phase read
per command would be two per command, which on a phone is a keychain
call on every screen transition.

### Why a secret is a type here too

Three things travel through this vocabulary that must never reach a log
line, a panic or a `Debug`: a passphrase, a recovery code and an API
key. The device token never enters it at all — it goes from `Enrolment`
into the secret store and is never handed out.

```yaml
every secret-bearing field in messages.rs is SecretString:
  its Debug prints SecretString(redacted) and its bytes are wiped on
  drop, so a Command or a Reply carrying one is safe to print wherever
  it is printed — today's `{:?}` and every one written later. The
  alternative, auditing each print site, closes today's leak and not
  tomorrow's
not_a_write names the variant only:
  the derived Debug cut at its first space or brace. Belt and braces
  over the rule above, and a variant added later owes it nothing
the Failure mappings carry no secret:
  every refusal a shell can meet has a variant of its own; what is left
  carries the Display of an AccountError or an EnrolmentError, and no
  variant of either interpolates a secret — the closest, `Refused`,
  carries what the *server* said
the secret store's message is the platform's:
  SecureStoreUnavailable and SecureStoreRefused rather than Internal,
  because a locked keychain is a state a person can act on. A shell must
  not put a value it was asked to store into that message
```

`SecretString` gains a hand-written `Serialize` beside its hand-written
`Deserialize`, because a secret has to cross the wire to be useful. That
is the one place a secret deliberately becomes bytes, it is kept to the
wire, and it is a line a reviewer can find; `Debug` still redacts.

`tests/session.rs` pins the claim: no secret handed to a command, and no
secret a reply carries, appears in any string this API produces.

### What each shape carries, and why

```yaml
Phase has no payload:
  a shell routes on it. Anything else it wants — which server, how many
  devices — is a command, and putting it on the phase would make a route
  change a reason to redraw
ServerDescription carries the derived verdict AND both numbers:
  `too_old` is the branch; the numbers are the sentence ("needs version
  N; this build speaks M"). Two surfaces deriving the floor
  independently is how they come to disagree
Enrol carries one `secret`, as an Option:
  the keyring opens on either the passphrase or the recovery code, and
  the screen has one field. A shell that had to choose would be guessing
  which the account has. `None` is a new account or a device expecting
  to adopt one; a missing one where the account has keys is
  SecretRequired, and a wrong one is WrongSecret with nothing more said
RestoreKeysAndEnrol and RestoreKeys are two commands:
  they run in different phases and take different things. The first
  joins an account whose server lost its keys, from a device still
  holding the keyring, and needs an API key; the second is the account
  screen's repair on a device already signed in, and needs nothing
Passphrase answers `set` and refuses NoKeyMaterial:
  one round trip serves the passphrase screen and the keys-missing
  banner, because they are one round trip
Open bootstraps:
  a freshly enrolled device has to, and `Reply::Opened { bootstrap }`
  carries how it went. Offline is one of those outcomes, not a failure
NoSuchApiKey rather than a silent success:
  revoking a key that is gone is what a key revoked from another device
  looks like, and a shell refreshing its list wants to be told
```

### Where the code is

```text
src/application/session.rs    Session, the phase read, the transitions,
                              the routing table, the pre-open commands,
                              EnrolmentError -> Failure
src/application/lifecycle.rs  the open account's lifecycle commands, and
                              the four AccountError kinds only they meet
tests/session.rs              the phases, the routing, the refusals, the
                              enrolment commands, the secrets claim
tests/live_session.rs         #[ignore]d: the defaulted constructor
                              against a real server, naming no crate but
                              keepclone-core
```
