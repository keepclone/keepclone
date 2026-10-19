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
> raises. The editor session: `OpenNote`/`CloseNote`, the note a screen
> edits, every operation an editor runs, undo and redo, the carets the
> core holds, the two attachment operations and the picture's bytes —
> with `NoteChanged` raised for both origins. The sync surface: the
> schedule and the lifecycle a shell feeds it, the status on ADR-0032's
> two axes with its ladder and its remedies, the held and quarantined
> rows, the copies a fork kept, and typed settings, labels and devices.
> And, in front of all of it, the account's own lifecycle as `Session`:
> the three phases, the way onto an account and off it, the passphrase,
> the recovery kit and the API keys — the last section of this page.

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
every command:          asynchronous — the shell never blocks on the core.
                        The two synchronous calls beside the commands,
                        what a return removes and what a title insert
                        writes, are pure and read no account
                        (bindings.md, "A call is synchronous only
                        because it is pure"). theme(), the app's colours,
                        is pure too and asynchronous, read once before
                        the first frame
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
  ViewCount(view_id)    -> Counted { count, pinned_count, archived_count }
  ViewWindow(id,off,n)  -> Window { cards }
notes:
  CreateNote            -> NoteCreated { note_id }
  SetPinned, SetArchived, SetColour, AddLabel, RemoveLabel
                        -> Done, or NoteInTrash
  Trash, Restore, MoveNote                    -> Done
  DeleteForever         -> Done, or NoteNotInTrash / NoteHasUnreadChange
  ActOnNotes(note_ids, action)
                        -> ActedOnNotes { applied, refused }: the
                           action's single command for each note, each
                           refusal that command's
  EmptyTrash            -> ActedOnNotes { applied, refused }: every
                           note in the trash, one transaction; a kept
                           note NoteHasUnreadChange
the editor:
  OpenNote(note_id)     -> Done
  CloseNote(note_id)    -> Done
  Note(note_id)         -> NoteRead { note }
  Edit(note_id, op)     -> Edited { changed, automatic, caret, anchor_id,
                                    can_undo, can_redo }, or NoteInTrash
  Undo(note_id)         -> Edited { .. }, or NoteInTrash
  Redo(note_id)         -> Edited { .. }, or NoteInTrash
  HoldCaret(id, at)     -> CaretHeld { anchor_id }
  ResolveCaret(id, tok) -> CaretAt { at }
  MarksOn(id, at, end, view)
                        -> MarksOn { bold, italic, underline }
  AttachmentBytes(hash) -> Bytes { bytes }
  TryPictureAgain(hash) -> Done: that picture's waits ended, keeping
                           their length, so the next AttachmentBytes
                           asks without waiting them out, before every
                           drawing asked earlier; every other wait
                           stands
the account:
  SyncPass              -> Accepted, at once; its end is the event
                           PassFinished { command_id, ended }
  SyncNow               -> the same: a SyncPass a person asked for,
                           which also ends every picture's wait and
                           makes a transfer due at once, and on a full
                           account reads the storage on that pass
                           rather than on the minute's floor
  TrashWindow           -> TrashWindow { days }: 7, fixed
  EmptyDueTrash         -> Done: every note past its seven days
                           deleted here, with or without a network
sync:
  Status                -> Status { status }
  Schedule              -> Schedule { schedule }, pass_in_flight
                           among it
  Lifecycle(event)      -> Done, or PassFinished on the way out
  TransferPass          -> Accepted, at once; its end is the event
                           PassFinished { command_id, ended }
picture uploads, under the shell's mover (attachments.md, "Two movers"):
  UploadsHeld(held)     -> Done: the shell's report after each Start or
                           open; until it, no order goes out. Refused
                           with no account open, and for a fault in
                           this device's storage
  UploadAnswered(address, answer)
                        -> Done, once written, and also for an address
                           not out or an answer before the report: the
                           shell forgets it. Refused with no account
                           open, and for a fault in this device's
                           storage; the shell keeps it for its next
                           report
what is not moving:
  HeldRows              -> HeldRows { held, quarantined }
  RetryHeld(record_id)  -> Done, or NoHeldRow
  Notices               -> Notices { notices }
  AcknowledgeNotice(id) -> Done, or NoSuchNotice
  KeepCopyContent(id)   -> Done, or NoSuchNotice, NoSuchNote, NoteInTrash
  KeepNote(id)          -> Done, or NoSuchNotice, NoSuchNote, NoteInTrash
settings:
  Settings              -> Settings { account, device }
  SetSnapshotCadenceSeconds(s)  -> Done, or OutOfRange
  MarkRecoveryKitSaved  -> Done
  SetNoteSort(sort)     -> Done
  SetNoteLayout(layout) -> Done
labels:
  Labels                -> Labels { labels }
  LabelsCarried(note_ids)  -> LabelsCarried { labels }
  LabelsMatching(query) -> Labels { labels }
  CreateLabel(name)     -> LabelCreated { label_id }, or LabelNameInUse
  RenameLabel(id, name) -> Done, or NoSuchLabel / LabelNameInUse
  TrashLabel, RestoreLabel  -> Done, or NoSuchLabel
  PurgeLabel            -> Done, or NoSuchLabel / LabelNotInTrash
devices:
  Devices               -> Devices { devices }
  RenameDevice(dev, n)  -> Done
  RevokeDevice(row_id)  -> Done, or NoSuchDevice /
                           ThisDeviceCannotBeRevoked
anything refused:       -> Refused { failure }
```

Why each shape is the shape it is:

```yaml
SetPinned/SetArchived carry the value rather than toggling:
  two screens open on one note must not disagree about what a toggle
  meant. A note that already reads as the value writes nothing: a flag
  never set reads false, so SetArchived(false) on a note never archived,
  or SetPinned(false) on one never pinned, stores nothing, is no undo
  step and leaves the note's edited time. One that does not stores the
  value, false as false
SetColour(None) takes the colour off:
  that is the palette's "Default". Whatever text is set is kept
  verbatim (ADR-0033); the core writes none of its own and checks no
  #RRGGBB. A colour longer than 64 UTF-8 bytes is refused as Internal,
  its message naming the length and the limit and never the text, and
  nothing is written: a shell sends a #RRGGBB or nothing, so a longer
  one is a shell's defect. ActOnNotes' SetColour is refused per note
  alike. The limit is this device's writes only: a colour another
  device wrote, or one a copy carries, is kept as it arrived
MoveNote names its neighbours by id, never a rank:
  the shell holds no rank. The core reads what those two notes carry and
  computes a rank between them (ADR-0015)
A MoveNote naming neither neighbour answers Done and writes nothing:
  None on either side is the end of the order, so None on both names
  the two ends, and the note already stands between them. Minting a
  rank between the two ends would put the note mid-account. The note
  named is still checked first: one this device does not hold is
  refused NoSuchNote. The phone's list sends one when every other card
  of the section left it during the drag (a redraw in flight at the
  lift)
A move is no edit:
  every rank a MoveNote writes, the moved note's and a re-ranked
  twin's, leaves the note's edited time as it was (Note.updated_at,
  the Last edited sort, the editor's "Edited" line), on this device and
  on every device the move reaches, and is no undo step of a note open
  in an editor (ADR-0039 r22, document.md D8). Keep leaves the edited
  time alone on a drag. Pin, archive, colour, labels, trash and restore
  still move it
A MoveNote whose neighbours do not ascend lands after the previous:
  a pass can reorder the view under a drag, and two devices dropping
  between one pair mint one rank, twins nothing sorts between. Neither
  is refused: the person dropped the card under the previous one, and
  a refusal would cost them the drop for a state they cannot see. Out
  of order, the note lands directly after the previous in the account's
  manual order, before whatever follows it there. Where that note holds
  the previous one's rank, every note holding it is re-ranked in its
  order, with the moved note after the previous among them, between the
  ranks around the tie in the whole account, the checklist's way (D16):
  bounds from the view would pass a note it hides, archived or trashed.
  Where the previous is the last of its twins, only the moved note is
  written, between it and the next rank above. A re-ranked note open in
  an editor is written through its session, in a commit outside undo,
  as the trash stamp is. The rows of the twins and the
  moved note are written in one transaction, so a storage error midway
  stores none of them; a twin open in an editor is changed in its
  session inside that transaction, the session is not rolled back with
  it, and the rank lands with that note's next write — as after any
  write to an open note that failed. Two devices
  that drop, offline, between the same twins naming different twins as
  the previous each spread the tie their own way, and after the merge
  one note can stand a slot off where it was dropped, the same on both
  devices. A re-ranked twin, like the moved note, keeps its edited time
  and its place in the Last edited sort
A refused MoveNote names the note that is missing:
  NoSuchNote carries the moved note's id when it is gone, else the
  previous neighbour's, else the next's, and nothing is written. A
  neighbour deleted for good on another device leaves the card in
  place, so a shell tells that from "your note is gone" by comparing
  the id with the note it moved; the redrawn view names the new
  neighbours, and no variant of its own is needed. The core reads the
  three, the ranks and the twins inside the one transaction that writes
  the move (SyncEngine::checked_write), so a page landing between two
  commands never lands between the check and the write
ViewSort carries its own direction:
  one variant per thing the sort sheet offers, so "manual, descending" —
  which the Dart list silently ignored — cannot be sent at all
Reply::Done answers every command that has nothing to say:
  the envelope the binding carries already names which command it
  answered, and a reply per mutating command would be ten variants
  carrying nothing
SyncPass, SyncNow and TransferPass answer Accepted, and their end is an event:
  either pass waits at the network without holding the core, so the
  answer cannot carry what it moved without keeping every command
  behind it waiting. CoreEvent::PassFinished { command_id, ended }
  names the command and how it ended — Record { outcome }, Transfer
  { transfer }, Refused { failure }, or Cancelled — exactly once per
  accepted pass, and last among its events. It is a wake-up, not the
  truth: a shell resolves on the status and the schedule it reads
  next, and stores no outcome. One pass of each kind is in flight: a
  second sent meanwhile answers Accepted, sends nothing and raises no
  PassFinished of its own, which is why Schedule carries
  pass_in_flight — a "Sync now" coalesced into a running record pass
  waits on it, not on an event it never gets
SyncNow is a SyncPass with the storage read and every picture asked for:
  on a full account the push reads GET /account/storage on the pass it
  asks for, rather than at most once a minute. The figure is judged as
  any read's (ADR-0028 §3): room since the baseline ends the full state
  and what waited goes in the same push; none keeps it full. It forgets
  when the storage was last read, and that belongs to no one pass: a
  tap coalesced into a running pass is served by that pass's push, or
  by the next pass's once it has pushed. It also ends every picture's
  wait — a download told "not yet" (ADR-0014 §6) and one whose body
  stalled — keeping its length, so a picture that fails again waits
  twice what it last waited, up to that wait's longest (four minutes
  for "not yet", an hour after a stall), or, after a stall, twice what
  the stall cost when that is longer; and it forgets when the last
  transfer started, so the schedule read after it names a transfer due
  at once and the shell sends TransferPass as it sends any due one. The
  transfer is made due rather than started inside the command, as
  Lifecycle(Foreground) makes one due: one rule on every shell, and
  still one PassFinished per accepted pass command. A transfer in
  flight is not cut off — an upload half sent would be lost — and asks
  for the pictures whose wait ended that it has not reached yet; the
  next is due the moment it ends. A picture whose bytes did not hash,
  or refused as too large, is no wait and is not tried again. A shell
  sends SyncNow for the tap alone; a due pass, and the pass it sends
  after Lifecycle(Foreground), are SyncPass: coming back to the front
  is not a person asking, waits for the floor, and ends no wait
Failure names the states a list can actually meet and stops:
  NoSuchView, NoSuchNote, Offline, ServerUnavailable, UpgradeRequired,
  SignedOut, AccountFull, and Internal for a record that would not read
  or write. Internal is not a state a shell branches on — it is a defect,
  and the message is what a bug report needs. The editor, the rows, the
  labels, the devices and the settings each add their own variants,
  which an internally tagged enum takes additively
DeleteForever refuses a note that is not in the trash:
  NoteNotInTrash, and nothing written. Keep deletes forever only from
  the trash, so a command that reaches past it is one no screen offers
  — yet a shell asks from a view, and a note restored meanwhile, here
  or on a device whose restore was pulled, is still on that view when
  the command runs. The core reads the stamp inside the transaction
  that tombstones, a BEGIN IMMEDIATE one, so no restore — a page the
  record pass applies between two commands included — lands between
  the two. A note the device does
  not hold is NoSuchNote, as for Trash and Restore. A shell says so for
  one card and passes over it in an emptied trash. A restore made on
  another device and not pulled here yet is the server's to answer: the
  delete is refused over it, and the note comes back to this device's
  views where the account has it, named to this shell in
  DeletedNotesReturned — as the emptying's deletes do (sync.md, "A
  note's delete is stored state, not a step of the pass"; "The
  events" below). One this device pulled and cannot read is refused here
  instead, after the trash check: NoteHasUnreadChange, below
A note in the trash takes no write but its two ways out:
  Edit (every Operation, CaretMoved and the pictures' included), Undo,
  Redo, SetPinned, SetArchived, SetColour, AddLabel and RemoveLabel
  answer NoteInTrash, and nothing is written. Keep offers no editing in
  the trash; a note is restored first. One list in write() names these
  commands and the stamp is read before the command's own checks, so a
  trashed note no session holds is NoteInTrash rather than NoteNotOpen;
  a read that fails decides nothing, and the command answers as it
  would have. A shell that locks a trashed note still meets the
  refusal: a pass pulls a trash from another device before the shell
  hears NoteChanged, and a keystroke sent in that gap reaches a trashed
  note. The step an undo would have taken is not spent, and undoes once
  a restore pulled from another device lands, and equally once a
  Restore sent here lands: the stamp is written through an open session
  in a commit outside undo, a Trash's as well as a Restore's, because
  Keep's undo takes back what was typed and never where the note
  stands. An undo step there would light Undo on a note nobody edited
  and put it back in the trash. MoveNote is not refused: a drop raced by a
  pulled trash would say it failed for a card that has left the view,
  and a rank shows nowhere in the trash. What a pass merges into a
  trashed note is ADR-0013's and not refused: the check is on this
  device's commands
Trash of a note already in the trash writes nothing:
  Done, and the stamp stays the first trash's, so the seven days run
  from it and the next pass has nothing to push (ADR-0013: the stamp is
  written once, on the way in). What was asked for already holds, and a
  refusal would tell the person a note in the trash could not be put
  there
PurgeLabel refuses a label that is not in the label trash:
  LabelNotInTrash, carrying the id as sent, and nothing written — the
  label keeps its name and every note keeps it. Deleting a label for
  good is the second step ADR-0018 takes from the label trash, and a
  labels screen asks from a row a restore, here or pulled from another
  device, has since moved. The core resolves the id in the same command
  that purges, on DeleteForever's argument. The rows the purge strips
  are that one transaction; a note open in an editor loses the ids in
  its session inside it, a failed transaction does not put them back,
  and the strip lands with its next write. An alias answers for the
  label it resolves to; an id resolving to nothing, one already purged
  included, is NoSuchLabel, as for TrashLabel and RestoreLabel
```

### A Delete forever waits for a change this device cannot read

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
```

`DeleteForever` of a note in the trash that the quarantine holds a row
of answers `NoteHasUnreadChange`, and nothing is written (ADR-0024).
The held row was written under a key this device has not fetched, or in
a format this build does not know, and it may be a restore: the trash
stamp this device reads is then not the account's. The check is
`checked.is_quarantined(note_id)`, in the transaction that would write
the tombstone, after the trash check — a note outside the trash
answers `NoteNotInTrash` whatever it holds.

Deleting anyway looks harmless, since the server refuses the purge: the
`DELETE` names only rows this device applied (ADR-0013). But the note
leaves this device at the tap, not at the answer, and the rows the
fetch brings back after the refusal still will not open, so they are
held again and no note exists here until they apply — after a key
arrives or an update. The person would see the note vanish for a
delete the account never took. Refusing keeps it in the trash, as this
device last read it, and the shell says why. The trash's emptying leaves
such a note alone for the same reason ("The trash keeps a note seven
days", below), and a person's `EmptyTrash` keeps it and names it with
the same refusal.

Only the quarantine counts, not a row waiting on history: that history
is fetchable, so the server's refusal and the fetch after it bring the
note back whole. A row still waiting once a pull has drained the log is
held as `missing-history` (`sync.md`), and counts: no fetch brings what
it builds on. A held row that arrives after the tap is the server's to
refuse, as for any restore not yet pulled.

## What `Start` drops, and why a view has to be closed

**A second `Start` drops every open view.** The shell that restarted
holds none of their ids any more, so a projection it could not name
would be a leak nothing could reach. A command naming one of them
afterwards is `NoSuchView`, which is the same answer a view closed by
hand gives — the shell has one case to handle, not two. `Start`
reprojects nothing: there is no view left to reproject. Of what it
drops, only an editor can make it refuse: the store may refuse the
write that seals an open note ("What `Start` does to a session").

**It does announce, though.** A shell that restarted knows nothing, so
`Start` forgets what the last one was told and states it again: one
`StatusChanged`, and one `NoticeRaised` per copy nobody has
acknowledged. Without that a freshly drawn shell shows a blank badge
until the next pass moves something, and a copy review a person
dismissed by closing the app is never offered again. An acknowledged
notice is off the engine's ledger, so nothing already dealt with comes
back. A deleted note a refused delete brought back is not said again:
`DeletedNotesReturned` is in session only, and nothing of it is stored
("The events"). The `Session` in front carries those events out behind its own
`PhaseChanged`, because it is the entry point a shell actually holds.

**It makes no pass due.** Being in front of the user is what
`Lifecycle { Foreground }` says, and a `Start` that quietly made a pass
due would leave two commands claiming the same thing. A shell that has
said nothing at all is taken to be in the foreground anyway, so the
first `Start` of a process needs no lifecycle event before its first
pass.

**It empties the trash** of every note past its seven days, after the
editors are closed — so none is left for being open — and before the
status is restated ("The trash keeps a note seven days", below). An
emptying that fails does not fail the start: the schedule names the
next try.

The other half of a restart is the binding's: re-subscribing its event
sink around the `Start`. Without it a Dart-only hot restart ends in an
unhandled exception on the old sink, which is not obvious from a phone.

**A screen that never sends `CloseView` leaks a projection per
navigation.** There is no reaper and no timeout: a view lives until it
is closed or a `Start` drops it.

## The card

A card is what a list draws *and* what it sizes, before anything is laid
out —
[ADR-0031](../../../doc/adr/0031-a-card-from-the-core-a-layout-per-shell.md)
is the split, and this is the core's half of it. The phone's
`note_card_metrics.dart` predicts a card's height from the preview's runs
and the collage's plan, and `masonry_layout.dart` packs on those
predictions — so the card has to carry enough for that prediction,
or the shell starts parsing a body again. Nothing here is a pixel: what
each shell does with these fields is its own. The one colour on it,
the note's, is a fill to paint and not a measure ("What a shell paints
for a note's colour" below).

```yaml
id:              what a tap opens, and what an event names
title:           laid out unbounded — a long title makes a tall card, so
                 a cut one cannot be handed over. Empty is empty: the
                 "Untitled note" placeholder is the shell's wording.
                 Its length is bounded in the editor instead: typing
                 and a paste stop at 999 scalars, as in Keep
                 (document.md, "Title, registers, sets"), and the card
                 draws those whole
preview.lines:   the checklist plan measures row by row at a width the
                 indent changes, so lines and their runs both cross
  runs:          bold/italic/underline change a run's measured width
  heading:       a heading row is measured at its own size
  indented:      one indent step off the row's width (ADR-0007)
preview.ticked_count:  adds the "+N checked items" row
preview.truncated:     adds the ellipsis row
pinned:          the list draws Pinned and Others as two sections
archived:        what a label view's batch bar offers: that view holds
                 live and archived notes, and a press archives the one
                 and unarchives the other
colour:          what the note's stored colour paints, as NoteColour,
                 in both brightnesses; None is Default (ADR-0033). Not
                 a term in the height (ADR-0031)
labels:          the names, not a count — a chip is measured by its
                 name's width. Already resolved through the alias chain
                 and ordered by the same fold the title sort uses
shows_checkboxes: picks the checklist plan over the one-row text plan
attachments:     is_image/width/height are the grid plan's only inputs;
                 hash and mime are what fetches and decodes the bytes
  delivery:      Delivered | Owed | TooLarge — whether this device still
                 owes the account the picture's bytes, and whether the
                 account refused them; the same field on a Note's
                 attachments
copy_notice:     KeptCopy | HasKeptCopy, while a notice on this device
                 names the note as its copy or as its note; None on every
                 other note and on every other device. A note that is
                 both is KeptCopy. One mark for both causes: the card
                 tells two notes apart, and the editor says why
```

**The copy mark follows the notice, never the copy's document.**
`copy_of` and `copy_cause` are permanent and synced, so a mark built
on them would outlast *Keep both*, and only the device that kept the
copy holds its notice (ADR-0027). The ledger is read once per answer,
as the pictures' standing is, and a view drawn against one set of
notices walks every note when the set moves: ending a notice writes no
note, so re-placing the notes written since would leave the mark up
("The projection, and how a range is computed").

**What the card does not carry**: the body; `updated_at`, which nothing
on a card draws; anything about the trash's remaining time; and the
marker slot, which composes three account-level facts and is joined in
the shell.

**`is_image` is the core's answer, not a prefix test a shell
re-invents.** What counts as a drawable picture is the core's to own.
One function, `cards::attachments_of`, builds a card's attachments and
an editor's alike, so the two cannot come to disagree about it.

**A picture's delivery is read from the blob table on every answer.**
One read of this device's pending rows per projection and per `Note`
answer, never one per attachment: an address among them is `Owed`, or
`TooLarge` when the server refused it with its own 413 (one naming
`blob_too_large`; a proxy's 413 leaves it `Owed`), and any other
address is `Delivered` — the account holds it, a device removed it, or
another device sealed it, and in each case this device owes nothing. A
picture a device removed that this one holds no bytes for is not on
the card or the note at all once this device has learnt the removal —
a transfer's download answered 410, or a drawing's fetch answered
deleted — and until then it is drawn as any other picture. An upload
answered 410 is learnt the same way, but the device that uploads holds
the bytes, so it keeps drawing the picture until the edit arrives
([`attachments.md`](attachments.md#a-picture-the-account-deleted-is-drawn-nowhere)).
Because nothing is cached, a mark a 413 writes reads `TooLarge` on the
very next answer, and stays: nothing clears it. There is no "waiting
for room": a shell joins `Owed` with `Status.account_state` being
`Full`, as the marker slot joins the other account-level facts; a
variant for it would move every open note each time the account's
state did. The words — "Not uploaded yet",
"Too large to upload" — are the shell's.

**The preview follows the view, because it follows the card the view
draws.** A list card holds ten lines and three per checklist item and
shows the extras; a trash card holds three lines and one per item and
shows none, mirroring `NoteCardGeometry.previewBounds` and
`TrashedNoteCard.previewBounds`.

### What a shell paints for a note's colour

A note stores its colour as text, verbatim (ADR-0033). The card and the
note answer what that text paints, worked out in `src/colour.rs`, so
every shell paints the same and none parses a hex:

```yaml
None:                      Default; the scheme's own surface and controls
Swatch { index, light, dark }:  one of Keep's eleven, matched without
                           regard to case; index is its place in
                           theme().palette
Shade { light, dark }:     any other #RRGGBB, moved in lightness until the
                           ink on a control over it reads
Unreadable:                any other text; painted as Default, the text
                           kept as it is
Fill { surface, control }: 0xRRGGBB each; control is the surface stepped
                           0.07 toward on_surface, rounded to 8 bits
```

Both brightnesses travel because which one shows is the shell's: the
person's theme mode or the system's, and a flip must not wait on a
read. The ink on every fill is the scheme's `on_surface`, at 4.5:1 or
more, with one edge `NoteColour`'s doc names: a control over an
imported colour is held to 4.5:1 before it is rounded.

`keepclone_core::theme()` answers the rest: the two schemes, every
Material 3 role at a fixed value (a shell builds its theme from them
and derives none), and the palette the colour sheet offers, each swatch
with its name, its stored value and its fills. It is pure and cannot
fail. Spacing and type stay in each shell (ADR-0031).

**The fills are computed on every answer, with no cache.** A swatch is
a table lookup; the readable search for an imported colour costs about
a microsecond for both brightnesses, measured on the host, and a view
answer already re-projects only the notes that changed.

## Filters and orders

```yaml
filters:
  Notes          not archived, not trashed
  Archive        archived, not trashed
  Label(id)      not trashed, archived or not, and carrying the label —
                 through the alias chain on both sides, so a note that
                 picked up an alias of the chosen label is in the view
  Trash          trashed, and still inside the retention window
in a label view the archived notes stand after every live one, and
  pinning does not lead them: that tail is the view's Archive section
every order is then prefixed by pinned first, except in the trash:
  "pinning overrides the ordering, it does not participate in it"
  Manual            rank asc, id asc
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
original as the tie-break so the order stays total. It folds what the
old client's `diacritic` table folded: Latin-1 through Latin Extended-D
and Latin Extended Additional (Vietnamese), the IPA letters that table
named, circled and full-width letters and the `f` ligatures; an accent
typed as a mark of its own (U+0300–U+036F) is dropped, and a no-break
space reads as a space. Three slips of that table are not followed
(`ſ` under `l`, Cyrillic `ԉ` under `n`, NKo `߀` under `o`), and `ð`,
`ĸ`, `ŋ`, `ĳ`, which it left alone, fold. It is a hand table rather
than a dependency, because Unicode decomposition misses the letters
that do not decompose and its compatibility form folds `²` and `½`
too; a letter outside it sorts by its own code point, which shows as a
name in the wrong place in a sorted list. `name_order.rs` carries the
table and `tests/support/old_client_fold.rs` the old client's answer
for each letter it is held to.

**`pinned_count` exists because a windowed shell cannot find where the
Pinned section ends by scanning.** Which notes are in it is rule state
and the core answers it. It is 0 in the trash, which draws no such
section, and a pinned archived note in a label view is not in it. A
card in either still says `pinned: true`: the card carries the note's
own flags, which a restore or an unarchive brings back, and the
sections come from the counts.

**`archived_count` is the same answer for where a label view's Archive
section starts**: how many trailing cards stand in it, and 0 in every
other view. The Archive view holds nothing but archived notes and draws
no such heading, so it answers 0 there too.

### A label view is not the notes filter narrowed by a label

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/views.rs
    - core/crates/keepclone-core/src/application/messages.rs
    - mobile/lib/notes/list/notes_list_screen.dart
    - mobile/lib/notes/list/selection.dart
```

It holds the archived notes carrying the label too, last, under their
own `Archive` heading, as Keep's label view does. `admits` gives
`Label` its own arm for that reason: folding it back into `Notes`' arm
reads tidier and leaves every archived note out of its label's view,
which then reads "Nothing in" a label a note visibly carries.

Two things follow that the other views never needed. The order's first
term is `in_the_archive_section`, ahead of the pinned term, so a pinned
archived note stands in Archive and not in Pinned; `leads` and
`in_the_archive_section` are the one rule the order and both counts
read, so `pinned_count` and `archived_count` cannot disagree with where
the cards stand. And a selection there can hold live and archived notes
at once: the batch bar reads `Card.archived` to offer `Archive`,
`Unarchive` or both, and each acts on the selected cards it changes.
`Card.archived` answers what a press does; where the section starts is
`archived_count`, never a scan of the flag.

## The trash keeps a note seven days

The retention rule is the core's (ADR-0013), and it is **Keep's seven
days, fixed** (`account/notes.rs`, `TRASH_KEEPS_DAYS`): no setting, so no
two devices can disagree about when a note comes due. `TrashWindow`
answers 7 — the shells ask rather than compile the figure in, so it is
written once — and the `Trash` filter admits a note whose `trashed_at`
is inside the seven days. A note past them is in no view at all. A
settings record that still carries a `trash_window_days` key is read
past.

**The trash empties itself on the core's clock, not in a pass**
(`application/trash.rs`, `Account::sweep_trash`). Every device does it on
its own (ADR-0013: each one runs its own timer), with or without a
network, and on an account told to upgrade, for which no pass runs. The
emptying is `DeleteForever`'s act — a tombstone, its pictures' deletes
held until the note's is taken, `DELETE /sync/records/{id}` owed to the
next pass that reaches the server — for every note whose stamp is older
than the seven days' start. The cutoff is the view's own arithmetic
(`account::trash_window_start`): the emptying deletes exactly what the
trash stops showing, and a note stamped on the boundary stays. A restore
made elsewhere meanwhile is the server's to answer: the delete names the
newest row this device applied, is refused over the restore, and the
note is fetched back (ADR-0013, 2026-10-07).

```text
when it runs   EmptyDueTrash, which the shell's clock sends at
               Schedule::next_trash_due_at; and every Start, once the
               editors are closed
what it names  the first millisecond the earliest-due note is past its
               seven days — the millisecond the view stops showing it —
               among the notes the emptying would take; None while there
               is none
when it reads  one walk of the trashed notes, kept in memory and done
               again by the next schedule built after a write (not a
               keystroke, its undo or its redo), a CloseNote, a pass step
               that applied rows, a pass's end, or the exit flush
```

- **The stamps and the tombstones are one transaction** (`checked_write`,
  ADR-0038 r8). A failure is `EmptyDueTrash`'s refusal, and the next
  instant named is a pass's interval out, so a database that will not
  write is not asked in a loop.
- **A note a session holds open waits** until it is closed: nobody
  reading a note in the trash should see it vanish. It is not named while
  open; `CloseNote` reads the trash again and restates the status, so
  the schedule names it.
- **A note the quarantine holds a row of waits too** (ADR-0024). The
  held row may be a restore this device cannot open yet — written under
  a key epoch it lacks — so the stamp it still reads is not the
  account's, and the delete would purge the restored note everywhere. It
  is not named until its rows apply.
- **No event of its own.** The emptied notes were already in no view;
  `EmptyDueTrash` follows the views as any write does.
- **A pass does not empty the trash.** It only marks the instant to be
  read again: a pull may bring a note trashed long ago elsewhere, a
  restore, or a row the quarantine releases.

No card carries a countdown. Keep states the seven days once, in a
banner, and puts no per-note deadline on any card.

### A person's Empty trash keeps Delete forever's rules, not the clock's

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/application/trash.rs
```

`EmptyTrash` is the trash menu's *Empty trash*: it names no ids and
deletes every note standing in the trash when it runs — the ones the
trash view shows, and any past their days the clock has not emptied
yet — as Keep's *Empty Trash* does after its one question. A note
trashed while the question was up goes too; one restored meanwhile is
not in the trash and stays, with nothing to refuse. It shares the
clock's walk (`Account::empty_trash` beside `sweep_trash`, one
`checked_write`), so a fault deletes nothing and is the command's
refusal, and each note's `DELETE` is owed to the next pass as Delete
forever's is.

The two emptyings differ on purpose, and merging them breaks one:

```yaml
                     the clock's (EmptyDueTrash)   the person's (EmptyTrash)
which notes:         stamped before the seven      every trashed note
                     days' start
a note held open:    waits until it is closed      deleted, as DeleteForever
                                                   deletes it
a quarantined note:  waits, unnamed                kept, and named
                                                   NoteHasUnreadChange
answer:              Done                          ActedOnNotes { applied,
                                                   refused }
the trash instant:   floored after it              only marked, as any write
                                                   marks it
```

A note held open is deleted because no phone screen can tap *Empty
trash* while an editor is open, and leaving it would need a reason the
shell does not have a sentence for. A quarantined note is named because
the person asked for this emptying and is owed why the trash is not
empty; the clock asked nobody.

### The trash's instant is named after the last emptying

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/trash.rs
    - mobile/lib/sync/sync_clock.dart
```

The shell's clock fires each kind of instant once and skips one no later
than the last it fired of that kind (`sync_clock.dart`), so a core that
named the same past instant again is not asked again. A note can come due
*behind* an instant already fired: pulled from a device that trashed it
long ago, closed after its days ran out, released from the quarantine.
Named at its own due time it would be skipped, and would wait for the
next start. So a note
already past its days is named at the moment the core reads it, and never
at or before the millisecond of the last emptying — at that millisecond
the shell may just have fired. Naming "now" alone is not enough: in a
test, and on a fast phone, the close or the pull lands in the same
millisecond the emptying ran.

The floor is the last emptying and not the last instant named. Reads in
one millisecond — each step of a pass marks the instant — must name the
same instant, or every restatement would raise `StatusChanged`.

## The projection, and how a range is computed

A view holds the cards it last answered, each with the key that
placed it, and the number of the newest write it includes
(`changed_records`, [`storage.md`](storage.md#a-derived-table-is-invalidated-by-the-database-never-by-its-writers)).
`ViewCount` is their length, `ViewWindow` clones a range of them —
both walk every note first when the view's last update failed — and
one private method brings every open view up to date and says what
moved:

```text
reproject(origin) -> Vec<CoreEvent>
  reading = the notes written after the oldest view's number, and the
            notes held open; the pictures' standing; the notices'
            copy marks; the labels
  for each open view, in the order of its id as a string (view-10
  before view-2):
    before = the view's cards
    if reading is whole, names no other record, and the standing and
       the copy marks are the ones the view was drawn against:
        each note written or open: taken out, placed again by its key
        each note gone: taken out
        each card trashed before the trash's seven days: taken out
    else:
        cards = project(sort, filter)          # a walk of every note
    if that failed:
        if the view was current: mark it failed,
            push ViewChanged { view_id, 0, len(before), origin }
    else if the view had failed:
        push ViewChanged { view_id, 0, max(len(before), len(cards)),
                           origin }
    else if let Some((from, to)) = moved_range(before, the view's cards)
        push ViewChanged { view_id, from, to, origin }
  let the database forget what every view has read
```

**One function places a note**, for a walk and for a note placed again
(`Drawing::place`), so the two cannot come to disagree about a card or
its key. A card left where it was is the one the view already held,
shared rather than built again, so the diff compares it by its address
and pays only for the cards a write touched.

**That is the whole of the back-pressure answer: at most one
`ViewChanged` per open view per command or pass, never one per record.**
A pull of a thousand notes is one diff of each open view.

A write command reprojects with `Origin::Local { command_id }` and a
pass with `Origin::Remote`. A refused write command stored nothing, so
it reprojects nothing and raises nothing, though an open note's
session may already hold its change ("A refused write leaves the open
note ahead of its row" below); a refused pass may have pulled, and
raises what the pull moved (under "The events").

**`origin` is what keeps a shell from counting its commands in
flight.** Without it a screen cannot tell its own keystroke coming back
from another device's edit — which is wrong the moment two screens are
open on one note.

**A view follows a local command without being reopened.** The list a
screen draws is the core's answer, not a copy the shell has to remember
to refresh.

**A view whose update fails says so through its own pair: one
`ViewChanged` over every card it held, then a refusal of the reads.**
The event makes the shell read; `ViewCount` and `ViewWindow` on a
failed view walk every note first and answer `Refused` while that walk
fails, so the shell shows its "could not be read" panel instead of
cards that are behind. A list opened over the same fault meets the same
refusal from `OpenView`, so one fault gets one answer whether the list
was open or not. No event or failure of its own carries this: a notice
names a copy of a note, and the status is sync's, while this is a local
read fault. A view that fails again raises nothing more; the shell has
already read.

**Every read of a failed view tries again**, so the shell's Try again
answers the whole, current view once the fault has cleared, with no
write in between. **It walks every note at its next reprojection too**,
and the first one that succeeds raises a `ViewChanged` over the whole
view, whether or not a card moved: without it the panel would stay over
a view that is whole again. A view that kept following the numbers past
an update it never applied would hold the cards that update missed for
good; the walk is what rules that out. The walk costs a read only of a
failed view: a current view's reads stay a slice of the cards it holds.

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
therefore holds its cards and `moved_range` compares cards by
equality. The cost is a card per note per open view, held; a write
re-places only the cards of the notes it wrote, and the diff compares a
card it left alone by its address ("What a reprojection costs").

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

**A view that follows a write reads the notes the write touched**, once
per command, per step of a record pass that applied rows and at its
end: the notes numbered since the oldest view was drawn and the notes
held open, read once for every view (`Account::note_changes_since`).
A closed note comes from the note index and an open one from its
session, so nothing decodes a row that has not changed since it was
last read (`sync.md`, "The tables"; `storage.md`, "A derived table is
invalidated by the database, never by its writers"). A keystroke reads
one note, whatever the account holds.

**A walk of every note is what a view falls back to**, and what its
first draw is (`project`, over `Account::notes()`): every note's entry
read and parsed, and every admitted note made a card. It costs a few
milliseconds a view at 1,000 notes and 45-50 at 10,000. A view walks
when what it cannot place by note moved — a record that is not a note,
which may be the labels or the settings naming them, or the pictures'
standing, which an attach, an upload or a delete moves — and after its
own update failed, at a read as well as at the next update. A label's
rename and an upload therefore cost a walk of each open view; a
keystroke, a list command on a note and a page a pull applied do not.

```yaml
Notes view, two views open, release, host, ms (decodes; each range
over two runs, nothing owed and one picture owed; Status, SetPinned,
Edit and SyncPass the median of 5 per run, the four rows above them
one sample per run, since each is the first or second of its kind):
                      N = 1,000                 N = 10,000
  over an emptied index, on a database of its own:
  first Start         29-34 (1000)              385-425 (10000)
  OpenView after it   4.4-5.1 (0)               49-56 (0)
  then, with no Start before it:
  first OpenView      28-33 (1000)              351-401 (10000)
  second OpenView     3.3-4.3 (0)               38-48 (0)
  Status              0.2-0.3 (0)               2.0-4.3 (0)
  SetPinned, closed   3.8-4.1 (4)               34-38 (4)
  steady Edit, open   0.7-0.8 (0)               3.0-3.3 (0)
  SyncPass, open      4.4-4.9 (0)               52-55 (0)
host load (uptime) 2-6 beside each run, 12 cores; taken by
what_a_view_costs_at_scale
```

What is left of a steady keystroke at 10,000 is the write (0.4 ms),
the views (0.8 ms for two) and the status: the ledger's read of
whether any record owes an edit, a scan of `sync_records` the database
answers (about 2 ms), and the three picture answers, which are queries
("The status: two axes, already classified"). What is left of a
`SetPinned` and a tick is mostly the trash's next instant, read again
after them by a walk of every note for its trash stamp, 31-37 ms at
10,000 ("The trash keeps a note seven days").

**The first walk over an emptied index decodes every note once** and
writes its entry; every later one decodes only what was written since.
The index is empty over held notes after a step that empties it, and
on a disk too full to write it (`storage.md`, "A derived table is
invalidated by the database, never by its writers"); a sign-in fills it
a page at a time. In the app that first walk is `Start`'s trash sweep,
so the start screen waits for it and the `OpenView` after it reads
entries. Its misses are decoded on every core: a first `Start` at
10,000 notes costs about 0.4 s on the host. One core takes about 1.5 s
for the same walk, and that is what the browser build pays, since it
decodes one note at a time.

## A list command on an open note is an undo step

A field written to a note an editor holds open goes through that
session, so undo and the anchors stay consistent. The consequence is
that pinning from the list while an editor holds the note open puts the
pin one Ctrl-Z away. It is what
`NoteOperation::WriteField` already does, so it is consistent rather than
new; the alternative, writing the stored note under a live session,
loses the write, because the session goes on writing the whole document
afterwards.

**The trash stamp is the exception.** Trash and Restore go through
the session, for the same reason, but in a commit outside undo
(`Session::write_trash_stamp`): trashing and restoring move the note
and are not edits of it, and a step for either would be one no press
can reach while the note is trashed (Undo there is `NoteInTrash`) and
the first one reached after a restore. The rule is keyed on the
field in `NoteWrite::on_session`, not on the command, so no command
writes the stamp as an undo step. The steps already on the stack stay:
the next Undo after a restore takes the edit made before the trash.

**A move is the other exception.** `MoveNote` ranks an open note, the
moved one or a twin, through its session in a commit outside undo
(`Session::write_rank`): a change of place is no edit (ADR-0039 r22),
and a step for it would let Undo put the card back where it was dropped
from. It does not go through `NoteWrite`; `Placing::write_rank` calls
the session directly. Unlike the trash stamp, it also leaves the edited
time alone (`document.md` D8).

**`KeepCopyContent` writes outside undo too**, through a session method
of its own (`Session::write_content`) rather than through
`NoteWrite`: the copy review, not the note's editor, made it, and the
pictures it moves cannot come back with an undo. Every list command
keeps its undo behaviour.

## A batch is one command over a set of notes

`ActOnNotes { note_ids, action }` is what a selection's bar sends:
the ids and one `NoteAction` — set pinned, set archived, set colour,
add or remove a label, trash, restore — each carrying the value its
single command carries, never a toggle. Delete forever is not one:
nothing selects in the trash, and emptying it is `EmptyTrash`. The
single-note commands stay, for the editor and a card's own buttons.

```yaml
every note attempted:   whatever the one before it answered. A
                        refusal is that note's outcome; the notes after
                        it still take the action
each its own write:     the action's single command, sent through
                        write(), so the trash check (NoteInTrash) and
                        every refusal are that command's, and a note an
                        editor holds open is written through its session
                        as above. Nothing applied is undone by a later
                        refusal
one answer:             ActedOnNotes { applied, refused }: applied in
                        the order sent, refused as NoteRefusal
                        { note_id, failure }. Every id sent is in
                        exactly one of the two
the views follow once:  after the last note, one ViewChanged per open
                        view whatever the batch's size; a NoteChanged
                        for each applied note an editor holds open
nothing applied:        no event, as a refusal raises none
```

What a mixed selection pins (pin unless every note is pinned), the
question before a trash, the undo and which notes the selection holds
afterwards stay the shell's: they are the screen's, and read off cards
it already holds. One transaction for the whole batch was not taken:
the per-note write path goes through an open session where there is
one, so a batch is a set of independent writes.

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
                                  the carets the core is holding, over
                                  the note opened for editing
                                  (document.md, "A note reopened for
                                  editing takes its history in as
                                  updates")
  Edit(id, op) ───▶ Edited { changed, automatic, caret, anchor_id,
                             can_undo, can_redo }
       │                          stored at once; sealed by the next pass;
       │                          anchor_id holds `caret`, replacing the
       │                          last edit's
  HoldCaret(id, 8) ▶ CaretHeld { anchor_id: 1 }
       │            replacing the last hold's
       │            (a pass pulls somebody else's insertion)
       │            NoteChanged { id, Remote }
  ResolveCaret(id, 1) ▶ CaretAt { at: 12 }
  Edit(id, ToggleMark { at: 12, end: 12, Bold })
       │                          a press under the caret: pending,
       │                          nothing written
  MarksOn(id, 12, 12, view) ▶ MarksOn { bold: true, .. }
       │                          read where the next keystroke lands;
       │                          the press stays pending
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
trashed_at is on the Note and not on the Card:
  a note is opened by id — from the trash, from a copy review's notice —
  with no view behind it to say where it stands; a card is answered by
  a view whose filter already decided that (Trash admits only trashed
  notes, every other filter none), so on a card it would be a constant.
  The seconds rather than a flag, so a shell can say how long ago; a
  shell reads "in the trash" as present. OpenNote opens a trashed note
  all the same: the trash screen shows one read-only, and the core
  answers every edit to it NoteInTrash
copy_notice is the ledger's, not the note's:
  a kept copy's cause and the note it was made from, while its notice
  stands on this device ("What is not moving"); read per answer, so it
  is on the Note of a trashed copy too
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
  both are edits of the note and put an entry on the record. Neither
  takes an undo step (`document.md`): the remove queues the blob's
  delete with it (ADR-0014 §5), so an undo would put back an entry
  whose bytes are going, and until uploaded the attach's bytes are the
  only copy, so an undo would take off an entry with no delete owed
  and the transfer pass would forget them. Neither is a NoteOperation:
  an operation a shell could run with an arbitrary string would put an
  address on a note with no bytes behind it
attach refuses a picture over the server's cap before sealing it:
  PictureTooLarge carries the limit it was refused against, the
  server's max_blob_bytes less the envelope, read at the session's
  first transfer and kept on the device, 10 MiB less the envelope
  until one is read (`attachments.md`, "The byte cap is the server's,
  and its read is no attempt")
AttachmentBytes is a command and not an Operation:
  it reads, may download, and changes no note; a download answered
  deleted moves the cards and the open note that name the picture, a
  download that lands the bytes raises AttachmentsArrived for them,
  and every download's answer restates the status, since stored bytes
  and a deletion learnt each take a picture out of the count
TryPictureAgain is a command beside it, and asks nothing itself:
  a person's tap on a tile whose download failed. It ends that one
  picture's waits — a 404's and a stall's — as SyncNow ends every
  picture's (ADR-0032's 2026-10-06 revision), and the tile's next
  AttachmentBytes is the download, parked as any drawing's is. A
  second message carrying both would fork the tile's one load path.
  A string that is not an address is refused as AttachmentBytes
  refuses it; an address with no wait answers Done and changes
  nothing
Undo and Redo are commands and not Operations:
  they are session-level, and an Operation is what a keystroke maps to
MarksOn is a read command of its own, not a field on Edited:
  Edited is sent without the selection — a caret move is CaretMoved,
  which carries no position, and another device's edit reaches the
  screen as a Note read with no Edited at all — so a field would need a
  second message change and still miss those. It answers
  Session::mark_is_on per mark, the pending toggle included: a caret
  read as a typed character's position is (the caret tie), a range as
  ToggleMark's is. It writes nothing; refused as HoldCaret is
```

**An anchor never leaves the core.** `HoldCaret` answers a number, and a
shell can only hand that number back. The token is spent by resolving:
there is no release command, because a shell would forget to send it and
the anchor would then live as long as the session. `CloseNote` drops
every caret of that note, and so does the pass step that ends the
note's session.

**A hold replaces the note's previous one.** The core keeps one held
caret per open note, beside the one an edit answered, and neither
replaces the other. The shell sends a hold on every keystroke and every
caret move and only ever resolves its newest token, so every earlier
anchor would otherwise stay until `CloseNote`. A refused hold replaces
nothing. An older token is refused `NoSuchAnchor`, which happens only
when a resolve races a newer hold; the shell then keeps the caret it
draws. Nothing else reads a held anchor: it is this process's and no
part of the document, so another device's edit never needs it.
Measured by `keystroke_over_a_session`'s
`what_held_carets_keep_while_a_note_stays_open` (release, host, A0's
note, 10,000 holds, no edit between them):

```text
resident memory grown   one per hold kept   one per note kept
  kept                  1,232-1,352 KB      0 KB
  each resolved at once 0 KB                0 KB
```

Every hold kept costs about 130 bytes each, about 1.3 MB per 10,000;
one per note kept grows by nothing.

**An `Edited` that answers a caret holds it too**, and `anchor_id` is
its token, spent the same way. The core keeps one per open note: the
next edit's answer replaces it, with a caret or without one, so a token
the shell never spends is dropped rather than kept. An anchor the core
cannot take answers `anchor_id: None` and refuses nothing — the edit is
already written. Undo and redo answer through the same path.

**A shell that never sends `CloseNote` keeps that session, its undo
stack and its carets for the process's life**, and the note is sealed by
every pass for as long. There is no reaper, exactly as there is none for
a view.

### The checklist is answered, not derived

`Note` carries the body twice over. `lines` is the text, in text order,
and `unchecked_rows` / `checked_rows` are the two sections a checklist
screen draws, each in the checklist's own order. A row names a line
rather than repeating it:

```yaml
line:     its index in Note.lines, so the text is read from there
id:       what the row is, where line is only where it stands: 16 hex
          digits, stable while the line stays, unique in its section;
          a context row carries its line's id
parent:   the flat line a nested row hangs under, by the same index;
          None on a flat row
context:  an unticked parent standing above its ticked children in the
          checked section (Keep's greyed parent). It is not an item, and
          the same line stands in unchecked_rows as well
```

**A shell may not work the sections out for itself.** A drag writes a
placement and never a character ([`document.md`](document.md) D11), so
from the first drag the checklist's order is not the body's and nothing
in `lines` carries the rank it reads in. Deriving it in a shell would
also put a checklist rule in every shell, one copy per platform.

Both lists are empty while `shows_checkboxes` is false. The view over a
body without boxes answers every line as an unchecked row — a section no
screen draws, and one each shell would have to learn to ignore.

A row is three scalars and a string, so it crosses
`flutter_rust_bridge` and `postMessage` alike. The conversion is
`note_of`'s, from `Checklist::of`: which section a line falls in, what
order the rows read in, where a context row goes and what a row is
named by stay the document crate's answers, and the facade copies them
across without restating one.

### A row is drawn by its id; its line is only where it stands

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/messages.rs
    - core/crates/keepclone-core/src/application/editor.rs
```

**A shell that keys a row's field or widget by `line` hands the field to
another row** whenever a line is added or removed above it — another
device's edit, an undo — and on Android the keyboard restarts and drops
the word it was composing. `id` is the key for that: the line's key in
the document ([`document.md`](document.md), "A checklist row is named by
its line's key"), which survives an edit above, a return inside the row,
a join onto it, a tick, a drag and an undone deletion, and is the same
on every device.

It is a **string of 16 hex digits**, not a number: the 64 bits do not
survive a JavaScript number, and a shell over `postMessage` would round
two ids into one. It is **only something to draw by**. Every operation
still names a line, counted in the view it was computed against; no
command takes an id, and the core never reads one back.

### What `Start` does to a session

`Start` closes every editor session as it drops every view: the shell
that restarted knows none of them. **Closing seals**, so every
operation the store took is kept — each was stored as it was made —
and what goes is the undo stack, the held carets, and a change the
store refused that no later write has stored ("A refused write leaves
the open note ahead of its row" below). A command naming a note closed
this way answers `NoteNotOpen`, and the shell opens it again.

**A refused `Start` has still closed every editor.** The one write a
close makes brings the note's unsent edit due at once; when the store
refuses it, the note is closed all the same and the edit goes out on its
cadence instead. The close goes on to the next note, and the refusal is
the first failure. So a refused `Start` leaves no session open and
names no note, and the next `Start` has nothing to close and answers
`Started`. A sign-out runs the same close, with the same outcome
(under "Leaving an open account cancels its passes").

**A refused `CloseNote` has closed the note too**, for the same reason:
only the seal failed. It restates the status as a close that went
through does, so a note in the trash that waited for being open is
named again.

**`OpenNote` on a note that is already open answers `Done` and keeps the
session it has.** There is no reference count under it: one `CloseNote`
closes the session, and a second screen still holding the note gets
`NoteNotOpen` and opens it again.

**A note closed and opened again answers a view past every one drawn
before the close.** The core cannot tell that second screen's reopen
from a fresh one — `OpenNote` names a note and nothing else — and the
screen goes on sending keystrokes against the view it drew, 0 when it
has only typed since its read. A reopened log counting from 0 would take
that for current and write the keystroke unrebased into text a pass
moved while the note was closed. So every view drawn before a close, a
`Start` or a fork reset is `ViewOutOfDate`, whatever its number, and
the read the shell makes on that refusal hands over one that holds
("An offset is counted in the view the operation names" below).

### A refused write leaves the open note ahead of its row

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/account/attachments.rs
    - core/crates/keepclone-core/src/account/labels.rs
    - core/crates/keepclone-core/src/account/copies.rs
    - core/crates/keepclone-core/src/application/editor.rs
    - core/crates/keepclone-document/src/session.rs
    - mobile/lib/notes/editor/open_note_editor.dart
```

**Every write to an open note changes its session first, then stores
the session's whole document.** When the store refuses that write — a
full disk, a database that will not write, a row deleted under the
note, `B050`'s refusal of an import that would wait
([`sync.md`](sync.md), "A local edit's import never waits, and is
refused if it does") — the transaction rolls back and the row stays as
it was. Nothing puts the session back, except for a picture's attach
or removal (below). The command answers `Refused`, or the pass's step
fails, and the session holds a change its row does not.

```yaml
the writes that change the session first:
  edit_note (account/notes.rs):
    Edit, Undo and Redo: run_on_session, then write_note
  apply_to_note (account/notes.rs):
    a register of an open note (pinned, archived, the colour, a label,
    the trash stamp): on_session, then write_note
  attach_picture, remove_attachment (account/attachments.rs):
    the entry put on or taken off the session, then write_note_with_blob
    or write_note_removing_blob. The one exception: a refusal puts the
    session back to what it held before the picture's change (below)
  move_note (account/notes.rs):
    the rank of each note it places that is open, written through
    on_session inside the transaction that writes the move (write_rank)
  keep_copy_content, keep_note (account/copies.rs):
    the note's new content, and the copy's pictures off and its trash
    stamp, written through an open session inside the transaction that
    ends the notice (write_either)
  purge_label (account/labels.rs):
    the ids taken off every open session inside the transaction that
    writes the purge
  strip_purged_after_pull (account/labels.rs), in a step of a pass:
    a purged id taken off an open session, then write_records
a read after the refusal:
  Note, and a card a list builds of the note, read the session
  (Account::note, Account::listed), so they answer a change the row
  does not hold. The refused command reprojects nothing and raises
  nothing; a list shows the change when it next builds that card
what stores the change later:
  the next write of that note the store takes, whatever it writes: the
  next edit, or the refresh in a record step of a pass, which imports
  the row into the session and writes the session's whole document
  (refresh_open_note). The refresh does not pass the note over: no
  kept copy both describes the row and stands at the session's
  version (nothing_reached). A fault that stays refuses those writes
  too
what drops it:
  anything that drops the session first: CloseNote, Start, a sign-out,
  a fork reset (reopen_reset_note), a deletion a pass brings, the
  process ending. A close writes no document; it only brings the
  stored edit due (Account::close_note)
the undo stack:
  an Edit, a register written through apply_to_note other than the
  trash stamp, and move_note's rank put a step on the session's stack
  before the write, so a refused one leaves a step for a change the row
  never got. A refused Undo or Redo has already moved the stack. An
  attach, a remove, a kept copy's writes and the strip are no undo step.
  A refused attach or remove that changed the note leaves both stacks
  empty: the session's document is put back as a new one. One that
  wrote nothing (the picture already on, or already off) puts nothing
  back, and the stacks stay
```

**A refused picture write puts the session back.**
`write_note_with_blob` stores the entry and its bytes in one
transaction so that an address never reaches a note without bytes
behind it. Left ahead after a refusal, the session would hand the
entry to the next write the store takes — an edit, or a pass's refresh
— and `write_note` would store it without the bytes: a picture on the
note that no device can load, after the editor said it did not go on.
A refused remove left ahead would have its next write take the entry
off with no delete of the blob queued, its bytes kept on this device
and the server for good. So `Session::add_attachment_storing` and
`Session::remove_attachment_storing` take the store's write with the
change, and when it fails put the document back to the version it held
just before (`Document::put_back_to`;
[`document.md`](document.md), "A put-back reuses the ids of the changes
it drops"): the entry is off again, or still on, and nothing of the
change is in the note's history, so no later write stores it. A write
still pending before the change was committed first and stays in the
note, with no undo step behind it.

A refused `KeepCopyContent` is a defect, `B241`, and not intended: the
deletes of the pictures it takes off an open note or copy roll back,
the session keeps the entries off, and the next write stores them off.

**A shell cannot read a refused act as one that changed nothing**,
except a picture's attach or removal. A read would show the refused
change as kept, and closing the note would drop it. The mobile editor
locks on such a refusal and reads nothing
([`editor.md`](../../../mobile/doc/architecture/editor.md), "A read no
second read cures, a write the core will not store, or a core that
does not answer, locks the editor"). It locks on a refused picture as
well, which loses nothing: after the put-back no part of the picture's
change is on the session unstored, so the lock keeps no text a close
would drop, and leaving and opening the note again is the retry. A
fault that refused only the picture's write may let the next
keystroke's through, so the lock is stricter than the picture needs,
never wrong. A new write path through an open
session behaves as the edits do unless it puts the session back
itself, as the picture writes do. A change that makes the core put the
session back on every refused write rewrites this trap, and that
lock's reason with it.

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

### An offset is counted in the view the operation names

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/view_log.rs
    - core/crates/keepclone-core/src/application/editor.rs
    - mobile/lib/notes/editor/open_note_editor.dart
```

Every `at`, `end` and `caret` indexes the text the shell last drew — plus
every operation it has sent since — and **not** the document as it
stands. The core rebases it through what has landed since. `Note` answers
the view it hands over, an `Edit` and a `HoldCaret` name the view they
were computed against, and one naming a view the core no longer holds is
`ViewOutOfDate`, with nothing written. So is one indexed by a line or a
gap when the body changed since its view: a line number cannot be
rebased. A change to the title alone moves no line and lets it through.
The backspace at a checklist row's start is such an operation, so a
keystroke can be refused this way. There is no retry: the shell reads
the note again.

These rules are a decision on record
([ADR-0043](../../../doc/adr/0043-an-edit-is-counted-in-the-note-the-app-showed.md)),
binding every shell; what follows here is their detail.

**`view` counts the changes to the open note's text that the shell did
not make**, in the order the core applied them: one per import that moved
an offset, one per commit an `Edit` made beyond its first (the marker a
return continues), one per undo, redo or repair the core wrote on its
own. A mark, a colour or a checked flag moves no offset and does not
advance it. An operation naming the current view with nothing unseen is
applied untouched, so an ordinary keystroke costs one comparison.

The window this closes is not hypothetical: between another device's
edit reaching the core and the field being written back, a character
typed at the end of "Oat milk" was landing in the middle of the "oat "
the other device had inserted. A shell cannot fix it — it is handed a
note, not a diff — so the rebase is the core's, and is made once for
every shell.

At most 64 unseen changes are kept per open note. Past that the oldest
goes, and an operation naming it is `ViewOutOfDate` with `held` saying
what the core is at — a memory bound that says so rather than rebasing
from a log it has dropped.

**The bound counts imports, not remote changes.** Loro applies an
import as one diff however many commits its bytes carry, and a pass
imports into an open note once, so a pull of any size is one change per
text, and a pass adds at most three: the body, the title and a repair
the session writes on its own. Reaching 64 takes at least 22 passes
that each moved the note's text with the shell drawing none of them —
near two minutes of passes at the five-second cadence, and 65 passes
when only the body moves — while a shell reads the note again in the
first gap between keystrokes. What a refusal costs is more than one
keystroke: every `Edit` after it names the same view and is refused
too, and the read that follows repaints the field, so everything typed
between the first refusal and that read is gone. Nothing wrong is
written.

**A view number is never issued twice for a note in a process.** A
close, a `Start` and a fork reset each drop the note's log, and the
core keeps one floor for every note: one past the highest view any
dropped log reached. Two notes may share a number, since a view only
names its own note's log. Every log the core makes starts at the
floor, with nothing kept — nothing relates an offset in a document a
reset replaced, or one a pass moved while the note was closed, to the
text the log now counts. Every view
drawn before is `ViewOutOfDate`, 0 included — the number a shell holds
when it has only typed since its read, and which a log starting again
would take for current — and so is any higher one, which a log starting
below it would reach again by counting. A note's first open in a process
still answers 0: the floor is 0 until a log is dropped. A new
application, after a sign-out, starts it at 0 again, and no editor
outlives that.

**A delete drawn around an insertion the shell had not seen keeps it.**
The range becomes several spans — the person's own text on either side —
deleted right to left in one commit, so it is one change, one `Edited`
and one undo step. A mark is not split that way: a mark is two anchors,
and text inserted between them is inside the range.

**The document is held to what the operation said it would write.** What
it reported for the operation is compared with what the rebased offsets
described, and an operation that wrote something else — a backspace
taking an automatic edit back, a list command, a repair the editor made
on its own — has **all** of what it wrote counted as unseen instead of
being taken for the shell's own. The shell reconciles on exactly those,
so a view that has moved is what it is already answering; the cost of
guessing the other way is an offset rebased through a log that is
missing a change.

**A return at an item's end is held to two positions.** With checkboxes
shown the document writes the new `\n` after the item's own, one past
the `at` of `SplitLine` ([`document.md`](document.md), "Where the new
line is placed while checkboxes show"): the item's attributes live on
its `\n`, and the item is not rewritten. The text is the same either way, so the shell counts
the `\n` at `at`, and the record the core rebases the kept entries
against stays there — that is what keeps text another device put at
the start of the next item on it. Held to `at` alone, the return would
count as unseen, and everything typed after it under the same view
would land one position into the next item.

**A typed character goes where the caret is drawn.** `HoldCaret`
against a view older than an insert exactly at the caret places the
caret *before* the insert, which is where the anchor keeps it had the
insert arrived after the hold ([`document.md`](document.md), "Anchors:
a caret across an import") — except where that is a line's start in the
document, where it goes after, so a return on the item above leaves a
row-start caret on its row. Text typed against that older view
(`InsertText`, `TitleInsert`) is tied the same way, so the character
stays on the word being typed: `Wond|` with the other device's `REMOTE`
landed unseen at 4, and `e` sent at 4, reads `WondeREMOTE`, not
`WondREMOTEe`. The title has no line start, so there it is always
before. The device that places second decides, and the other reads the
same text: the rebased operation is written into a document that
already holds the other device's text, so no peer order is involved.

**A return goes after it.** `SplitLine` at that tie keeps the other
device's text on its line and opens an empty row — `WondREMOTE\n|` — as
a return at the end of a Keep list item makes a new item after it,
whatever another device appended to the item. A forward delete and a
range's start hold forward as well, and a backspace and a range's end
backward: neither ever deletes a character nobody saw. The cost of two
rules is a paste with a line break: the shell sends it as pieces, text,
return, text, each against the same older view, so its text goes
before the remote text and its return after it. `a\nb` pasted at
`Wond|` with `REMOTE` landed there unseen reads `WondaREMOTE\nb`: the
other device's text ends up inside the pasted text. The piece after the
return meets no remote insert at its offset, so the line-start rule
plays no part in it.

#### An insertion's tie is decided once, and both halves of the rebase read it

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/view_log.rs
    - core/crates/keepclone-core/src/application/editor.rs
```

The mapping places the operation (`rebase_operation`), and the rebase
then transforms every kept entry against it (`ViewLog::rebase`). Those
are the two halves of one transform, and both have to give the tie to
the side the mapping gave it to: the entry first after a forward
mapping, the operation first after a backward one. Answered differently
they do not compose — the operation carried from one unseen change to
the next sits an insertion off, the entry after it is read against a
position nothing stands at, and the *next* operation named against the
same view lands wrong. No single-operation test sees it; the two-operation
tests in `application_view.rs` do. The typed tie reads the document (a
line's start), so it is decided in `editor.rs` before the operation
runs and handed through, never recomputed after.

#### The caret an edit answers is counted in the document, not in the view the edit named

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/editor.rs
    - mobile/lib/notes/editor/open_note_editor.dart
```

`Edited.caret` is where the operation left the caret in the document as
it now stands: a change absorbed before the operation was rebased under
it, so the offset already counts that change. Holding it with
`HoldCaret(caret, view)` against the view the edit named maps it through
that change a second time — `tea\n` absorbed, then a return at the end
of `bread` answers 15, and the hold reads 15 in the old view and lands
at 19, inside `eggs`. Drawn bare instead, it is moved by any change that
lands between the answer and the shell's read: the same return, with
`tea\n` arriving just after it, draws 11 inside `bread`.

So the core anchors the caret where it computed it, in the same step,
and `Edited.anchor_id` is the token
([ADR-0043](../../../doc/adr/0043-an-edit-is-counted-in-the-note-the-app-showed.md)
r5: a caret the app keeps across a remote edit is a marker the core
holds). A shell draws what that token resolves to, and the bare offset
only where there is no token or it is refused. No mapping from the
document back into a view exists, and none is needed.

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

So `sync_pass` brings every record in `open_records` due before it
seals, and an open note goes out like any other. It brings them due to
the pass's own reading of the clock, the one the seal then filters by:
a second reading can fall a millisecond later, past that filter, and
the note would wait for the next pass. A note nobody has edited owes
nothing — its `due_at` is `NULL` — so a pass over open notes queues
nothing for them.

**No second timer and no idle flush.** A pass is the one thing that
decides when an edit goes out; one mechanism is less machinery to carry
through the shell migration, and a CRDT document makes sending a
half-written sentence harmless. An idle flush stays possible later if
the uploads prove too chatty.

**A seal never reads the live session.** `Sealer::seal_as` exports a
checkpoint or a delta from the stored record — from the engine's kept
copy when that copy still describes the row, which is the row's own
document and not the session's, read in place — and writes the record
back only when it owes a cut, which decodes a document of its own to
change. The shell's `Session` — its undo stack, its typing step, its
carets — is structurally out of the way. That is what makes this safe
against *An undo stack may not outlive the history it stands on*
([`document.md`](document.md)), and it is why compaction, which does
reopen a document, still skips every record held open.

Do not add a debounce, a second schedule or a "seal only deltas while
open" rule here. An open note seals as whatever `kind_for` already
chooses: forcing deltas would mean a note open for hours never got its
first checkpoint.

## The schedule: the core owns the rule, the shell owns the timer

The core decides when a pass is due and answers when it wants to be
asked again; the shell runs a timer on that answer and feeds lifecycle
events back. A Web Worker and a phone have different timer facilities —
the browser has no foreground service and Android has rules of its own —
and the rule is the half that must not be written twice (`P001` r3).

```yaml
Schedule:
  next_pass_at:           five seconds after the last pass was sent,
                          or now; absent while a record pass is in
                          flight. A pass is stamped when it is sent, so
                          one the person asked for moves the next
                          automatic one five seconds out
  pass_in_flight:         a record pass is in flight, from its Accepted
                          to the step that ends it
  next_transfer_at:       the same loop, for the pictures; absent while
                          a transfer pass is in flight
  next_status_change_at:  when the core's own answer moves with nothing
                          happening — the activity floor lapsing, the
                          stale boundary, the stuck one
  next_trash_due_at:      when the next note's seven days in the trash
                          are up, for EmptyDueTrash; named in every
                          account state and lifecycle ("The trash keeps
                          a note seven days")
  last_tried_at:          when the latest record pass, exit flush or
                          transfer pass started: the sync screen's
                          "Last tried". In memory; a return to the
                          front does not clear it
```

**The schedule is how a shell learns a pass ended.** Either pass
answers `Accepted` and goes on at the network; while it does, the
schedule names none of its kind, and its end names the next one, five
seconds after the one that ended started — at once for a transfer
that a `SyncNow` arrived during. The end raises
`StatusChanged` before its `PassFinished`, so a shell that re-reads the
schedule on every `StatusChanged` — which it does anyway — re-arms
without storing anything about the pass. `pass_in_flight` is there
for a pass a shell asked for — a "Sync now", or a return to the front:
one coalesced into a running record pass gets no `PassFinished` of its
own, so it waits for a schedule that says none is in flight. It is
served by that pass alone: an edit typed after the pass sealed goes on
the next pass, five seconds after the running one started, and the
status says it waits until then. The shell keeps that window small by
showing the button busy
while the status reports activity (ADR-0032 r2026-10-06). A shell killed mid-pass reads
the schedule on start and finds both due: nothing about a pass in
flight is durable.

**Five absolute timestamps and no duration.** ADR-0032 §7 keeps
anything that moves with the clock off the status, so a republish five
seconds later is a no-op; a timestamp is stable and the shell subtracts.
`last_tried_at` is here and not on the status for the same reason: it
moves at every pass's start, so on the status it would republish it
every five seconds while sync fails, and the sync screen already reads
the schedule once a second for its countdown.
`None` for a pass means none is due until something changes: the account
needs a newer app — which `pass.rs` already refuses — or the shell is in
the background, which is ADR-0021's rule that the app syncs while it is
open. The schedule names none for a signed-out account either, but no
shell reads that: the answer that finds the account signed out also
drops it out of `Open` ("the phases"), and the schedule is not answered
there. The trash's instant is not gated by either:
emptying the trash needs no pass. A shell in the background arms no
timer anyway, so a backgrounded app empties when it comes back, at once.

**Lifecycle is a command, not a port.** The three ports are traits the
core calls *out* through; this is the shell telling the core, and a
trait for it would be a callback into a shell, which ADR-0038 keeps out
of the core. `Foreground` makes a pass due now; `Background` stops the
schedule and seals and sends what is owed; `GoingAway` seals and sends
and leaves the schedule alone, because the process is ending and what
the core would want next is nobody's question — and a shell that says it
is going away and then stays open is not left with no schedule. Both
cancel a record pass in flight before they flush, and a transfer pass
unless its call out is an upload already sent: the edits are what
cannot wait, what a record pass's steps committed stays and the flush
pushes the rest, a download cut off goes again on a later pass, and
each cancelled pass's `PassFinished { Cancelled }` comes among the last
events of the lifecycle command. **An upload already sent runs on**:
it is the only copy and goes whole, so cutting it off at every
departure would starve a large picture on a slow link. Its answer
stores the picture whenever it comes; while the app is still away the
pass ends there, `PassFinished { Cancelled }` raised with the answer
rather than with the lifecycle command, and the next owed picture waits
for `Foreground`, after which the pass goes on as one never left
(`attachments.md`, "Leaving the app lets an upload already out run
on"). A shell does not wait for a transfer's end at a departure.

**Connectivity is fed nowhere.** Offline is derived from the passes —
the record pass and the transfer — which are the only source that
cannot lie: a device on wifi with no route to a private server is
connected and unreachable. A shell that knows the network came back
asks for a pass, a `SyncPass` — what "sync now" is too, as `SyncNow`,
which adds a full account's storage read on the pass and makes a
transfer due at once with every picture's wait ended. A `SyncPass` is
the record pass only, so an `Unreachable` transfer's offline clears
when the transfer's own schedule next runs one, within five seconds in
the foreground; after a `SyncNow` that transfer is the one the tap made
due, and its end is what the status reads.

## The status: two axes, already classified

`Status` answers ADR-0032's two axes as typed enums with the severity,
the loudness ladder and the remedy derived beside them, so a shell
switches and never classifies. Two surfaces deriving the ladder
independently is the defect ADR-0032 exists to prevent one layer up.

```yaml
activity:   Idle | Downloading | Uploading    what a pass moved
health:     Healthy | Blocked | Broken        ADR-0032's other axis
loudness:   Calm | Warn | Alarm               how loudly to say it
severity:   Local | Systemic                  whose problem it is
remedy:     None | SyncNow | UpdateTheApp | FreeSpace
            | FreeDeviceStorage | Report
at_risk:    Outbound | Inbound | ThisDevice, or none
                                              which headline a sync that
                                              keeps failing says
counts:     queued, held_count, quarantined_count,
            attachments_not_on_device, notes_waiting_for_room,
            notes_with_pictures_too_large, notes_with_pictures_owed,
            notes_with_pictures_not_on_device, stalled_pictures,
            notes_with_pictures_not_stored,
            trashed_notes_with_pictures_not_stored
facts:      account_state, has_undelivered_work, last_synced_at,
            last_successful_sync_at, is_stale, is_stuck,
            last_attempt_failed, last_pull_failed, is_offline,
            last_stall_at
```

**`account_state` never reads `SignedOut` to a shell.** The answer
that records it — a pass, a flush or the first sync of `Open` — also
drops the account to `NoAccount { cause: SignedOut }` ("the phases"),
and `Status` is refused `NoAccount` from then on. So no rung, loudness
or remedy is derived for it: code for a state no shell can read would
be dead code. The engine keeps the record, so an `Open` over a token
that drop could not remove drops from it without asking the server.

**A pass, flush or transfer refused with an error is a failed
attempt.** `last_attempt_failed` answers the last record pass or flush
and the last transfer, whatever each ended in: an outcome other than
`Completed`, or an error — an answer from the server this build does
not read, or a fault on this device. `PassOutcome` has no word for the
error and needs none, because the shell draws either the same: health
at least `Blocked`, with `SyncNow` where no other rung stands, until
the record pass that failed is followed by one that completes and the
transfer that failed by one that completes with no upload rejected.
`is_offline` is read off the same endings: an `Unreachable` outcome
sets it; a refusal the server answered clears it, since an answer is
proof of a route; and a fault on this device leaves it as the ending
before it left it, since it says nothing about the server.

**A refusal keeps where it arose**: the server's answer, a fault on
this device, or this device's storage full. The last is SQLite's
`SQLITE_FULL`, read in `StorageError`'s conversion before the error
becomes text (`StorageError::DeviceFull`), and told apart from a
damaged database because the person can fix it. While either slot's
last ending is a full disk the remedy is `FreeDeviceStorage`, ranked
after `UpdateTheApp` and `FreeSpace` and before `Report`; health stays
as the ending made it, so the colour follows the ladder. The systemic
remedy never answers it, nor `FreeSpace`. A command refused by a full
device keeps its answer, `Failure::Internal`: only the sync status
names the fix.

**`last_pull_failed`: the download failed.** Set as a record pass
ends, from whether its pull read the log to its end (the engine's
`PassMoved::drained`, which the pull sets where it writes
`last_pull_at`). An exit flush clears it when its pull drains and
otherwise leaves it: a flush that pulled a moment ago skips its pull,
and that says nothing about the download. The sync screen reads it for
its line on what has not come in.

**A transfer that fails is a failed attempt too**
([ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md)'s
2026-09-24 revision): otherwise a photo that never uploads leaves the
status green once the notes have synced. The transfer keeps an ending of
its own beside the record pass's, and `last_attempt_failed` and
`is_offline` each hold while either says so. Each slot follows the
rules above, so a fault on this device keeps the transfer's own offline
and never borrows or rewrites the record pass's.

```yaml
transfer ends:                               failed   offline
  an error on this device                    yes      as the transfer left it
  Unreachable                                yes      yes
  ServerUnavailable / UpgradeRequired /
    SignedOut                                yes      no
  Completed, an upload rejected (400, 403,
    a proxy's 413)                           yes      no
  Completed, the server's 413 / a 507 / a
    download 404, 410 or bad hash            no       no
  Completed, a download whose body stalled
    after its headers                        no       no
  Completed, nothing rejected                no       no
  Completed at its budget, pictures still
    owed                                     no       no
  cancelled (Background, GoingAway,
    sign-out, a removal of the picture
    going up; a kept upload's answer
    while the app is away)                   as it    as it
                                             left it  left it
```

A cancelled transfer leaves its slot as the transfer before it left
it: a cancel says nothing about the server or the pictures, only that
the shell left while a call was out, that the app was still away when
a kept upload's answer came, or that the picture going up was removed.

**Either, and not the newer**, for two reasons. A record pass that
completes says nothing about a picture that could not go up, so it does
not clear a transfer's failure; only a transfer that completes does.
And a transfer with nothing to send asks the server nothing but its
cap on one blob, once a session, and whatever that read answers it
completes (`attachments.md`, "The byte cap is the server's, and its read
is no attempt"), so it must not clear an unreachable record pass's
offline on no evidence. The cost is a beat: a transfer that found the server
unreachable keeps "offline" standing after the record pass reconnects,
until the next transfer runs. The server's 413 does not count because
it is permanent and said on the picture: a status failing over it would
offer a sync that moves nothing. A proxy's 413 does count: the picture
stays owed and goes up once the proxy lets it through
(`attachments.md`, "A 413 marks a picture only when the server says
so"). A full account is its own broken state. A
download whose body stalled moves neither axis: the server answered,
so the trouble is that picture's (ADR-0032, 2026-10-06); it waits out
its put-off, the screen's line of pictures not on this device counts
it, and `stalled_pictures` names it (below).

**A picture refused as too large is named, and moves no axis.** Its note
synced, so
[ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md)'s
2026-09-14 revision says it on the picture, in its viewer and on the
sync screen, and never through health, severity, loudness or the badge.
`notes_with_pictures_too_large` is what the sync screen lists: one
entry per live note naming a refused picture, in note-id order and
empty while there are none, as `notes_waiting_for_room` names what a
full account holds back.

```yaml
NoteWithPicturesTooLarge:
  note_id:        the note, to open or draw a card for
  picture_count:  how many of its pictures the account refused; the
                  number the sync screen says, one or more
```

**A trashed note is left out of it.** The trash is read-only, so the
sync screen could offer nothing to do about one there, and a restore
brings the note back into the list with the rest. The shell cannot
work either fact out itself: a `Note` read per id needs an `OpenNote`
first, a session an editor may share, so the core answers both. The
status is restated after every writing command, so the list is built
only when a probe of the blob table finds a refused row; without one it
costs no note decode. With one it reads only the notes that may name a
refused picture, as the owed list below reads the owed ones, and never
every note: a picture can stay refused for good.

**A picture still on its way names its note, and moves no axis
either.** `notes_with_pictures_owed` lists, in note-id order, the notes
naming a picture this device sealed and the account has neither stored
nor refused: the notes whose tile says "Not uploaded yet", so the sync
screen can say what is waiting to go out besides queued rows. The blob
tables cannot answer it alone, because a `blobs` row is keyed by
address and one address can be named by several notes or none; what a
note names lives only in its document.

- **A trashed note is listed.** Its picture still goes up, because the
  transfer sends a pending address while any note names it, the trash
  included; leaving it out would say nothing is waiting while it waits.
  This is where it parts from the too-large list, which is what to act
  on; this one is what is in flight.
- **Ids, not counts.** ADR-0032 r2026-09-16 keeps the status free of a
  number of pictures: `restate` compares the whole `Status` by value, so
  a count would republish it once per picture a pass sends. Two owed
  pictures in a note and three are one entry, so the list moves only
  when a note gains its first owed picture or loses its last — an
  attach, a transfer pass, a removal, or a pull taking the picture off
  the note. Trash and restore do not move it.
- **The same probe first, then a query.**
  `Account::notes_with_owed_attachments` asks the blob table whether
  anything is owed (`owes_uploads`) and reads no note when nothing is.
  Otherwise it reads only the notes that may name an owed picture
  (`blobs::notes_maybe_naming_undelivered`): those whose index entry
  names an owed address, found by a query over `note_index_addresses`
  and `blobs`; every note the index misses, which `changed_records`
  names (`storage.md`); and every note held open, read from its session
  rather than its row, for the reason the trap below gives. Which of
  them name one is then read off each note by the rules a walk of every
  note would apply, so the rules above hold by construction.

  ```yaml
  Command::Status, two views open, release, host, ms, median of 5,
  no note decoded in any cell:
                       nothing owed       one picture owed
    N = 1,000          0.2                0.3
    N = 10,000         2.0-2.9            2.2-2.4
  taken by: what_a_view_costs_at_scale in keystroke_over_a_session.rs,
    the notes built below the facade (doc/toolbox.md, the
    keystroke_over_a_session row)
  ```
- **Off every axis.** Health, severity, loudness, the remedy and
  `queued` do not read it; `has_undelivered_work` already says a
  picture is owed, and says it as a bool.

**A picture not on this device names its note, and moves no axis
either** ([ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md)'s
2026-10-06 revision: no surface says "synced" while a picture that can
still arrive is missing). Five fields answer "does this device have
everything" beside the count, read off the one answer the count comes
from (`Account::missing_attachments`, `SyncEngine::blobs_not_on_device`),
and for the last, the index entries of the few notes it names:

```yaml
notes_with_pictures_not_on_device:  the notes naming a picture the
    count counts, in note-id order, trashed ones included: what the
    sync screen lists so a person finds the grey box
stalled_pictures:  those pictures whose last download stalled after
    the server answered, in address order: what a tile offers a retry
    on. A picture leaves it when its bytes land or no note names it
last_stall_at:  when the latest of them stalled, in Unix millis; None
    while the list is empty
notes_with_pictures_not_stored:  the listed notes naming a picture the
    account answered "not stored" the last time it was asked for, none
    of their pictures stalled, in note-id order. The last answer, not
    the account's present state: the picture may have been stored
    since. The sync screen tells "not on the server when this device
    last asked", with deleting the picture as the way out (RFC008); the
    tile on that way asks again before the Delete is offered
    (attachments.md, "The not-stored list is the last answer"). A note
    leaves it when the picture lands, the account answers it deleted,
    or the note stops naming it
trashed_notes_with_pictures_not_stored:  those of them in the trash, in
    note-id order: a trashed note takes no edits, so the screen names
    restoring it, or deleting it forever, as the way out. It follows a
    trash and a restore
```

- **A picture that can never arrive is in none of them, nor in the
  count**: one the account answered deleted that this device holds no
  bytes for (`attachments.md`, "A picture the account deleted is drawn
  nowhere"), and one whose bytes did not hash, refused for the rest of
  the process. A picture the account answered "not stored yet" is
  counted and its note listed, twice: a device cannot tell it from one
  on its way, so it stays in the count, and its note is named as not
  stored, so the person learns why and the way out (`attachments.md`,
  "A picture never stored keeps "synced" off for good").
- **An instant, never an age.** `last_stall_at` moves when a download
  stalls and goes when the last stalled picture lands; the screen
  works out "tried 5 minutes ago" on its own clock (ADR-0032 §7). A
  person's *Sync now* or tile retry moves the stall's wait and not its
  instant, so the instant stays the last failed try's until the next
  one fails or lands.
- **In memory, as the stall's wait is.** A restarted app knows of no
  stall, and of no "not stored", until the account answers again; the
  count and the notes come back from the first status.
- **The same query, and one small read.** The notes come from the rows
  the count's query already reads (each address with its `record_id`)
  and from the notes it already reads apart; the stalls and the "not
  stored" answers from the engine's memory. Which of the not-stored
  notes are in the trash is the one read of notes the status adds:
  each by its key from its index entry (`Account::trashed_among`), the
  open note from its session, and nothing at all while no note is
  named not stored, which is the ordinary state. So the guard below
  holds a keystroke with pictures missing, one of them not stored, to
  zero note rows decoded too.
- **Off every axis.** Health, severity, loudness, the remedy, `queued`,
  `has_undelivered_work` and the badge read none of the six; the shell
  moves the healthy idle headline and glyph off the check with the
  count alone, after what is owed outward.

**"Last synced" is the last pull that drained, not the last whole
pass.** ADR-0032 §6 asks the inbound question — since when may this
device not be seeing other devices' changes — and the sync cursor
already answers it durably, so no column was added for it. The shell
reads it for the line under a healthy headline and for the time in its
line on what has not come in; neither is the ladder's instant.

**The ladder counts from the last successful sync**
([ADR-0032](../../../doc/adr/0032-what-the-app-says-about-sync.md)'s
2026-10-10 revision): `last_successful_sync_at`, when a sync last ended
with nothing left to send. It moves only on a pass that reached the
server: it is stamped as a record pass, or an exit flush, ends
`Completed` while the transfer's last ending is `Completed` with no
upload rejected. A transfer's end never stamps it, because a transfer
with nothing to send asks the server nothing; the next record pass
does. Both slots, because a record pass that completes says nothing
about a picture refused on every pass, and right after a start the
transfer's slot is empty, so a record pass alone would move the
instant over a picture that has not gone up since before the restart.

**A flush that asked the server nothing is no ending.** The exit flush
skips its pull when one drained recently, and with nothing to send it
then completes without a request. Recorded as `Completed`, it would
clear an offline phone's offline and reset the ladder of a phone whose
download keeps failing at every trip to the background. So a flush
that completed with its pull skipped and no row the server took
(`PassMoved`: not `drained`, `sent` 0) leaves the record pass's ending
as it was, as a cancel does.

`is_stale`, `is_stuck` and `next_status_change_at` count from
`last_successful_sync_at`, else from `watching_since`. The instant is
a device `meta` row of the same name, so a restart does not reset the
ladder: a phone restarted every day would otherwise never climb. A
write of the row that fails is not raised; the instant stays where it was, which errs
towards louder, and the next sync that succeeds writes it again.

**`at_risk` is the headline a sync that keeps failing says**, so the
shell compares no two instants. It is set only past the first window,
online, with the last attempt failed and `SyncNow` the remedy — any
other remedy is its own headline — and it is, in order: `Outbound`
while `has_undelivered_work` (a row, an edit not sealed, or a picture
owed, a picture refused on every pass included); `ThisDevice` when
either slot's failure is a fault on this device; `Inbound` otherwise.
Offline has none: it keeps its own words, and never asks for a report.

**Undelivered work is three questions, not one.** A row in the outbox is
the obvious one; an edit typed a moment ago is in no row yet, because a
row is made when the cadence seals it; and a picture sealed here may be
waiting on a transfer pass. A status built from the outbox alone would
say the account has everything while the newest edit was still on this
device — which is the permanent failure this surface exists to prevent.
That is also why `SyncEngine::owes_edits()` reads "this record owes an
edit" and not "it owes one that is due yet": bringing an open record's
due date forward is what every pass does before it seals, and it must
not turn a note somebody is writing into a synced one.

### The pull runs before the push, so the pull's time cannot measure an outbound failure

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/status.rs
    - core/crates/keepclone-sync/src/pass.rs
```

A record pass pulls to the end of the log first and pushes last
(`pass.rs`, steps 4 and 10), so a pass whose push the server refuses on
every try — a 5xx, a 429, a status this build does not read — still
drains its pull and moves `last_pull_at` to now. A loudness ladder
counted from that instant stays calm for good over edits that never
leave this device; a fault on this device after the pull does the
same. The ladder therefore counts from `last_successful_sync_at`,
which only a record pass or flush that reached the server and
completed moves, with the transfer's last ending completed too.
`last_synced_at` keeps meaning the drained pull, which is the right
answer to the inbound question and the wrong one to "is what I made
here on the server".

### The count of pictures not on this device reads the open note from the kept copy

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/status.rs
    - core/crates/keepclone-sync/src/blobs.rs
    - core/crates/keepclone-sync/src/engine.rs
```

The status is restated after every writing command, a keystroke
included, and `attachments_not_on_device` has no source but the notes
themselves: a pull writes no `blobs` row, so what a note names lives
only in its document. The count therefore reads what every note names,
less the addresses the account answered deleted that this device holds
no bytes for (`attachments.md`, "A picture the account deleted is drawn
nowhere") and those whose bytes did not hash; the notes the status
lists beside it, and the stalled pictures, come from the same read.
**It must not decode the open note's row.** That row keeps every change
since the note was last compacted, and an open note is never compacted, so it
grows with every keystroke of the session. Loro's decode costs per
change held, not per byte: 0.24 ms at the start of a session and 3.0 ms
after 1,600 keystrokes, while the row grew 7%.

So `blobs::not_on_device` reads the note the engine's kept copy
describes from that copy (`sync.md`, "An open record's document is kept
decoded between keystrokes"), and every other note's addresses from the
note index, which holds them (`storage.md`): one query over
`note_index_addresses`, joined to the held rows and to `blob_contents`,
with a note the index misses decoded apart and filled. It reads the
copy in place: it never takes it, keeps it or decodes into it, because
a count must not change what the next keystroke finds. The copy is used
only while the row is byte for byte what it was decoded from, so a pull
or a seal that rewrote the row is counted from the row.

```yaml
one 200-line note, release, median Edit around keystroke N:
  decoding the open row:   1.1-1.4 ms at N = 0, 4.1-4.7 ms at N = 1,600
  reading the kept copy:   0.9 ms at N = 0, 1.1 ms at N = 1,600
  what still grows:        the store's whole-snapshot export,
                           0.11-0.16 us a keystroke; for a trimmed
                           note also with every change held
                           (storage.md, "A trimmed note's save grows
                           with the changes it holds")
```

`keystroke_over_a_session.rs` holds the measurement (`doc/toolbox.md`)
and the guard, which fails when the count after the 1,600th keystroke
costs more than twice the count after the first. It times the count and
not the whole keystroke: in a debug build the store's export alone
doubles a keystroke over the session. It compares two timings, which a
loaded host moves apart, so it asserts only when the measurement's row
runs it. In every `cargo test`, `application_index.rs` holds a steady
keystroke, the count its status runs included, to zero note rows
decoded. What the account's size adds is not a decode, and not a walk
either: the count is a query over the addresses the notes name, and a
view re-reads only the notes written since it was drawn ("What a
reprojection costs"). `attachments.rs` holds the count, the notes
naming a missing picture, the owed list and the refused list to what a
walk of every note answers, on an account holding each kind of note a
query could miss; `application_index.rs` holds a keystroke with
pictures missing, one of them stalled, to zero note rows decoded.

### A tick reads the open note from the kept copy

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/application/sync.rs
    - core/crates/keepclone-core/src/application/record.rs
    - core/crates/keepclone-core/src/application/transfer.rs
    - core/crates/keepclone-sync/src/seal.rs
    - core/crates/keepclone-sync/src/transfer.rs
    - core/crates/keepclone-sync/src/blobs.rs
    - core/crates/keepclone-sync/src/engine.rs
    - core/crates/keepclone-document/src/loro/version.rs
```

While a note is open the schedule sends a `SyncPass` and a
`TransferPass` every five seconds, typing or not. **A step of either
that decodes the open note's row stalls the person typing, and longer
the longer the note has been open**: the row keeps every change of the
session, and its decode goes from 0.3 ms to 3 ms over 1,500 keystrokes.
Eight steps of a tick meet the open note — the seal, the refresh, the
count after the pass, the transfer's walk of the notes (three walks if
the free, the uploads and the download order each read their own), the
count after the transfer, and the next keystroke's merge. So each reads
the engine's kept copy instead (`sync.md`, "An open record's document
is kept decoded between keystrokes"):

```yaml
seal:          Sealer::export_of reads the copy in place; a cutting
               seal decodes the row, because it changes what it exports
refresh:       Account::nothing_reached asks the engine whether the
               row is present, not deleted, byte for byte the copy's,
               and the copy at the session's version (a note the step
               reset is reopened before this is asked); yes reads,
               imports and writes nothing
transfer walk: one per pass, inside the free's transaction; the
               uploads and the download order read what it returned
the counts:    blobs::not_on_device, over the same walk
next keystroke: finds the copy where the last write left it, because
               nothing above took it; a write that applies nothing
               puts back the document it holds (engine.rs merge_edit)
```

**A note nobody types into gets its copy from the refresh.** Opening a
note fills the session and not the engine's slot, and a pull that
wrote the open note leaves a copy of the old bytes. The refresh then
reads the row and writes the session back; that write applies nothing
and keeps the document it decoded, so the first tick decodes the note
and the ticks after it do not (`sync.md`, "A merge that applied
nothing keeps its document too").

**The refresh's skip is decided by the row and the versions, never by
what a pull says it applied.** A quarantine released, a keyring retry,
a fetch and a cut each write a row no received set names; each leaves
bytes the copy does not describe, so the refresh reads the row. The
version is what catches the one case the bytes cannot: a pull lands in
the open note and the refresh after it fails, and the next keystroke
merges the session into that row and keeps the result as the copy — a
copy that describes the row while the session lacks what the pull
brought. A write that changes nothing, made from the session before the
refresh ran, leaves the same kind of copy. A refresh that went by the
bytes alone would never bring it. `account_sync.rs` pins that case
after a keystroke and after a write of nothing, the pull after a
keystroke, and a note deleted here whose delete could not be sent (its
row is still stored, tombstoned, with the copy's bytes).

**What the skip rests on is two facts, and no promise from a
writer.** The kept document is exactly the decode of the bytes it is
keyed to, so a row the copy describes holds what the copy holds; and
the copy stands at the session's version, so it holds nothing the
session lacks. Whatever writes the row — through `merge_edit` or around
it — either changes the bytes or leaves a copy at another version, and
the refresh reads the row. **The versions are compared as versions**
(`keepclone_document::same_version`), never as bytes: a version's
encoding follows the order its peers arrived in, and a note several
devices wrote holds the same version under other bytes in the session
and in the copy. A byte compare would decode such a note three times on
every tick, for as long as it stayed open.

**A transfer step that left every picture's answer as it was rebuilds
no view.** A card's inputs a transfer can move are what this device
still owes and which pictures the account deleted that it holds no
bytes for (`cards.rs`, `attachments_of`), so each step of the transfer
(`application/transfer.rs`) reads `attachment_standing` before and
after and reprojects only when they differ, or when either read
failed. The pass's reprojection,
its restate, its labels and its notices stay unconditional: a pass
repairs account records, compacts, and moves the clock the trash view
ages by, and "the pass changed nothing" has no single source.

`Account::note_rows_decoded` counts every decode of a note row the
engine makes; `application_sync.rs` holds a tick that moves nothing,
and the keystroke after it, to zero decodes of the open note, and so
the tick after the first on a note open only to be read, the tick
after the one that pulled into it, and a keystroke after a colour the
note already had; `application_index.rs` does the same with closed
notes beside it, and `account_sync.rs` at the account for a note
several devices wrote. A tick that moves nothing, in each of the three
files, fails when the seal, the refresh or the transfer's walk decodes
the open note; all of them run in every `cargo test`. Its sibling,
`Account::transactions_begun`, counts the transactions the database
begins, and holds each checked command to one ("A page landed beside a
command cannot see a command split in two", below).
`keystroke_over_a_session.rs` holds the guard (a tick after 1,500
keystrokes costs at most twice one at the start, at the account, in
memory, the one note alone), which compares two timings and so asserts
only when the measurement's row runs it, and the release measurement
(`doc/toolbox.md`):

```yaml
the 200-line note open, release, ms, on a file,
median of ticks 1-5 -> ticks 44-48 (a shared, loaded host: +-30%):
  N = 1:    SyncPass 10.0 -> 12.3, TransferPass 0.2, the stall 13.9 -> 16.0
  N = 20:   SyncPass  9.3 -> 10.3, TransferPass 0.3, the stall 13.0 -> 14.1
  N = 100:  SyncPass 11.2 -> 11.7, TransferPass 0.4, the stall 15.3 -> 15.7
  first Edit after a tick: 4-6x a steady one, whatever N
note rows a tick and the keystroke after it decode: 0
the TransferPass as steps, its calls answered as the harness drives
  them, on a host loaded 1.5-3x (SyncPass read alike there):
  N = 1: 0.3-0.6, N = 20: 0.4-0.7, N = 100: 1.0-1.1; decodes still 0
```

What is left is not this page's: the first Edit after a tick pays the
log restart that follows the pass's `wal_checkpoint(TRUNCATE)`
(`storage.md`; T055), the same at one note as at a hundred.

**A command waits behind one step of a transfer, never behind the
pass.** The transfer is steps with the network between them
(`application/transfer.rs`), so what a command sent during it can wait
for is the step running when it arrives: the first, the free's walk of
every note, or the step that takes a call's answer, which reprojects
the views when a picture's delivery moved. The whole pass — what a
pass held to its end kept every command waiting — is the steps plus
every call's wait at the network:

```yaml
a transfer uploading one picture, two views open, release, host, ms,
median of 3 (a shared, loaded host):
                 the whole pass   its first step   its longest step
  N = 1,000          10.9              5.2               5.7
  N = 10,000        158.5             78.5              80.0
  the calls are the fake server's, answered as they are polled, so the
  whole pass here holds no network wait
taken by: what_a_command_waits_behind_a_transfer in
  keystroke_over_a_session.rs (doc/toolbox.md)

over the bridge, release library, a backend on this host:
  an 8 MiB picture's upload, Accepted -> PassFinished:   219 ms
  Accepted, after the first step:                          4.2 ms
  195 keystrokes sent while it was out: median 0.88 ms, slowest 3.8 ms
  a steady keystroke, nothing going up: median 0.84 ms
taken by: tool/measure/core_bridge_test.dart (doc/toolbox.md)
```

On a phone the upload is seconds — 10 MiB at 1 MB/s is ten — and every
keystroke sent meanwhile is answered as if no pass were running; what
the phone's figure is stays open until a device measures it.

**A command waits behind one step of a record pass, never behind the
pass.** The record pass is steps the same way (`application/record.rs`):
a page's step is its transaction, the open notes' refresh and, when it
applied rows, one reprojection of every open view; the seal and the
compaction are a piece of ten notes a step (`pass.rs`,
`RECORDS_PER_STEP`); the push's steps are its gate and request, and its
ack. Each page's step re-places in every open view
only the notes that page wrote ("What a reprojection costs"), so on a
first sync of 10,000 notes two open views add little to the pass, and
the list follows every page:

```yaml
a first sync, release, host, ms, median of 3 (load 2-5):
                          the whole pass   its longest step   steps
  N = 1,000,  two views     542-549            55-58            12
  N = 1,000,  no view       558-566            54-60            12
  N = 10,000, two views    7697-8062          136               102
  N = 10,000, no view      7407-8489          121-137           102
  the calls are the fake server's, answered as they are polled, so the
  whole pass here holds no network wait
taken by: what_a_command_waits_behind_a_record_pass in
  keystroke_over_a_session.rs (doc/toolbox.md)

500 notes written offline pushed, one open, release, host, ms, median
of 3 (load 2.5):
                          the whole pass  its longest step  steps
  on a file                      646           31            101
  in memory, no log              541           11            101
  the longest step of each kind, on a file / in memory:
    a seal piece 19 / 4.6, the step sending the push 7.6 / 6.9,
    the step taking the ack 31 / 11, a compaction piece 27 / 8.2
  at 1,000 notes: longest 31 on a file, 16 in memory; sending 26 / 10
taken by: what_a_command_waits_behind_a_push_of_owed_notes in
  keystroke_over_a_session.rs (doc/toolbox.md)

over the bridge, release library, a backend on this host, median of
3 runs (load 4-7):
  500 owed notes pushed, Accepted -> PassFinished:        1343 ms
  Accepted, after the first step:                          1.8 ms
  398 keystrokes sent while it was out: median 2.2 ms, slowest 30 ms
  (the three runs' slowest: 27, 30, 40 ms)
  a steady keystroke, nothing going out: median 1.5 ms
taken by: tool/measure/core_bridge_test.dart (doc/toolbox.md)
```

**What is left over a frame is the write-ahead log, not the pass.**
On a database held in memory every step stays near a frame or under
it; on a file the longest steps are those whose commit crosses
SQLite's thousand pages and copies the log into the file, 15-30 ms on
this host, and the pass's own last step, which empties the log
(`storage.md`). A pass writing 500 notes crosses that mark two or
three times, and any write may cross it, a keystroke's included.

**What still grows with the backlog** is the one batch: the gate, the
push's request and its ack each run over every row sent, reading no
document and no envelope they do not send — a few ms at 500 notes,
about twice that at 1,000, one long step each at ten thousand. One
note whose own decode passes a frame cannot be split either.

### A pass's activity is each step's

Both passes are steps with the network between them
(`application/record.rs`, `application/transfer.rs`), so the status a
shell reads while one is out says what it is doing. `Uploading` stands
for as long as a push or a picture's upload is out, as ADR-0032 §4
asks, and is held for ADR-0032 r5's one-second floor once the account
has stored what the server took; `Downloading` is entered by the step
that applies a page, or lands a picture, and held the same way. A step
that ends the pass in a refusal keeps what an earlier step earned.

Health is not latched beside the activity: a pass that pulled a page
and then failed answers `Blocked`, never `Downloading`.

## What is not moving: held rows, the quarantine, the notices

The outbox gate's three reasons (ADR-0028) and the quarantine
(ADR-0024) reach a shell as typed rows a screen lists, each with what it
is waiting for.

```yaml
HeldRow:        record_id, record_kind, row_kind, reason, error_type,
                can_retry
QuarantinedRow: record_id, seq, record_kind, row_kind, error_type,
                app_version
```

**Nothing on a row can carry a payload** — id, seq, kind, reason, error
type, app version, and that is ADR-0024 §9's own list. That is what
makes a "what is set aside" screen safe to draw at all.

**The reasons are typed and `error_type` is not.** Reason, record kind
and row kind are closed sets a shell switches on. `error_type` is an
open set — the engine's constants and whatever a server answers — and no
shell branches on it, because the core derives the remedy; it is
displayed, and it goes in a bug report.

**`can_retry` is true only for a row the server refused for good.** The
other two reasons clear when the fact behind them does, so a "try again"
on them would be a button that does nothing. A retry naming a record
holding no rejected row is `NoHeldRow` rather than a silent `Done`.

A device writes a copy of a note in two cases, and the copy is raised as
`NoticeRaised { note_id, copy_id, cause }`, listed until acknowledged.
`cause` is which: `Horizon`, a device that came back further behind than
the account keeps (ADR-0027, ADR-0040), where the note is still there
to compare; `DeletedElsewhere`, a device that owed an edit of a note
deleted for good on another one (ADR-0013), where `note_id` names a
note no read finds. A shell words each cause on its own, because a
sentence true of one is false of the other.
The notices are raised off the engine's ledger rather than off the
pass's own answer, so a copy written before a restart still reaches the
next shell; a cause this build does not know is in no list, because a
review screen that could not word it is worse than none.

While a notice stands, the copy's `Note` carries
`copy_notice: CopyNotice { cause, note_id }` and both notes' cards a
`copy_notice` mark ("The card"). `note_id` is set while this device
holds the note, the trash included, so an editor offers to open it;
it is `None` once the note is deleted for good, which a
`DeletedElsewhere` copy's always is. The note a copy was made from
carries nothing on its `Note`. `AcknowledgeNotice` writes no note, yet
it raises `NoteChanged` for the copy where an editor holds it open,
because the copy's read loses its `copy_notice`.

### Keeping a copy's content is one command, and moves the pictures

A review ends one of three ways besides closing: `AcknowledgeNotice`
keeps both notes, `KeepCopyContent { copy_id }` writes the copy's
content onto the note the notice names and puts the copy in the trash
(ADR-0027's keep-one, the old client's *Keep mine*), and
`KeepNote { copy_id }` puts the copy in the trash and leaves the note
(the other keep-one, below).

```text
SD  KeepCopyContent { copy_id }

  one transaction (SyncEngine::checked_write), BEGIN IMMEDIATE:
  1 the ledger: a notice naming copy_id?      no ─▶ NoSuchNotice
  2 the notice's note, then the copy, off their rows:
      not on this device  ─▶ NoSuchNote { that id }
      in the trash        ─▶ NoteInTrash { that id }
  3 the note written from the copy     (its session if open, else stored)
  4 the copy: every picture off, trashed now          (likewise)
  5 both records, the deletes, the notice removed; committed
  ─▶ Done; ViewChanged per view that moved; NoteChanged { Local } for
     the note, then the copy, each where an editor holds it open;
     StatusChanged where the status moved. No LabelsChanged, no
     NoticeRaised
```

**One command, not a write followed by `Trash` and
`AcknowledgeNotice`.** ADR-0014 §4 decides a version kept from the
review as one write: split, the copy's pictures would be named by two
notes until the trash arrived, and removing either would delete both.
A sequence is also written once per shell, and a killed app or a
refused second step would leave a live copy beside a rewritten note.
The notice is a device-local row in the same store as the records, so
one transaction reaches it, and the checks read inside it: a page the
record pass applies between two commands trashes or deletes the note
before the command reads it or after it wrote, never between. The
rows are what the transaction holds: a note open in an editor is
written in its session inside it, a failed transaction does not undo
that, and it lands with the note's next write, as after any failed
write to an open note. A refusal writes and raises nothing. A copy
deleted for good takes its notice with it, so its answer is
`NoSuchNotice`. `NoSuchNote` and `NoteInTrash` naming the note are the
review's copy-alone case, and `NoSuchNote` is the answer to every
`DeletedElsewhere` notice, whose note's record is forgotten;
`NoteInTrash` naming the copy is the notice-alone case. The ledger
names the pair, never the copy's `copy_of`.

**What moves is the old client's `_chosen`:** the title, the body,
pinned, archived, the colour, whether checkboxes show, the labels (less
any this device knows are purged, `set_note_label`'s rule) and the
pictures, in the copy's order. The note keeps its rank, its creation
and its copy marks.

**The note keeps its record and its history.** The copy's changes
cannot be imported (`sync.md`, "Only the device behind the horizon
forks"), so this device writes the note until it reads as the copy, as
new changes of its own stamped now: a line diff
(`editor::write_content`, `document.md`). Lines both versions share
keep their `\n`, so another device's carets and rows on them stay.
Its unpulled edits merge as measured in both peer orders: inside a
kept line it stays there; anywhere in a replaced run it lands at the
start of the run's first new line; at the start of a kept line that
follows a replaced run it lands in that line or at the start of the
run's first new line, by peer order; a tick on a kept row stays, and
one on a rewritten row lands on the new row or is lost, by peer order
(`editor/content.rs`). The copy's own steps stay
in the copy's history and go with it when it is deleted for good.

**No undo step on either note** (`document.md`, "A write the session
makes on its own has to be kept out of undo"): the write is made on the
review, not in either editor, and it frees pictures no undo may put
back. An editor open on the note counts it as a change it did not
make, so an `Edit` drawn before it is rebased or answered
`ViewOutOfDate`; one open on the copy then meets `NoteInTrash`.
`Restore` of the copy brings it back without pictures and without a
notice.

**The pictures follow the content.** The copy's pictures move to the
note and come off the copy in the same write, so no address is named by
two notes and no delete is queued for one that moved; each picture only
the note had drops off it and its delete is queued (§5), the one this
device could not read at the fork included (D020). Nothing is sealed
and nothing downloaded. The moved pictures are added one commit each,
so the note draws them in the copy's order (ADR-0034).

### Keeping the note is one command too, so a moved note is read

`KeepNote { copy_id }` is the review's other keep-one: the copy goes to
the trash, the notice ends, and the note is not written.

```text
SD  KeepNote { copy_id }

  one transaction (SyncEngine::checked_write), BEGIN IMMEDIATE:
  1 the ledger: a notice naming copy_id?      no ─▶ NoSuchNotice
  2 the notice's note, then the copy, off their rows:
      not on this device  ─▶ NoSuchNote { that id }
      in the trash        ─▶ NoteInTrash { that id }
  3 the copy stamped trashed now, outside undo (its session if open,
    else stored); its pictures stay
  4 the copy's record, the notice removed (CheckedWrite::end_notice);
    committed
  ─▶ Done; ViewChanged per view that moved; NoteChanged { Local } for
     the copy where an editor holds it open; StatusChanged where the
     status moved. Nothing for the note
```

**One command, not `Trash` then `AcknowledgeNotice`.** `Trash` reads
only the note it names, and a second one answers `Done`: sent by the
shell, it would trash the copy beside a note another device had trashed
meanwhile, leaving both in the trash, and answer `Done` over a copy
already in the trash. The rule that no keep-one lands beside a note
that is gone or in the trash is the same on every platform, so it is
the core's (P001), checked as `KeepCopyContent` checks it and in its
order, in the transaction that writes. The refusals mean what they
mean there, and the shell answers both keep-ones with one arm. The
sync crate's part is `CheckedWrite::end_notice`, which ends a notice
inside the caller's transaction and decides nothing.

`Restore` of the copy brings it back whole, its pictures with it, and
without a notice.

## Settings, typed all the way down

```yaml
Settings:
  account:  snapshot_cadence_seconds, recovery_kit_saved
  device:   note_sort, note_layout
```

How long the trash keeps a note is in neither half: it is no setting
("The trash keeps a note seven days").

**Which half a setting is in is the type's answer, not a convention.**
An account setting rides the settings record and reaches every device; a
device setting lives in this device's own `meta` rows and no pass
carries it.

**The device half holds how this device arranges the account's list:**
its order and its layout, grid or list. Both describe the notes of the
account that is open, so both share that account's lifetime: they are
read only while it is Open, and a sign-out, which empties the database,
takes them with it. The sort feeds a projection, so `SetNoteSort` is a
write every open view follows. The layout feeds none, so `SetNoteLayout`
is answered beside the reads, off the write half: it moves no view and
raises no event, even when time has moved something that the next
command or pass will report. A layout is a choice between two rather than a column
count, because how many columns a grid gets is the window's width, and
that is the shell's to measure. A stored value this build cannot read
falls back — the sort to last edited, the layout to the grid — rather
than refusing the settings read.

**The theme is not one of them.** Which brightness a screen paints in
is the device's, not the account's: it holds on the welcome and sign-in
screens, before any account opens, and after a sign-out. A setting read
only while an account is Open, from a database a sign-out empties,
cannot answer any of those, so the theme is platform glue in ADR-0038's
sense and the shell keeps it (`mobile/doc/architecture/settings.md`).

**A value is bounded, not drawn from a closed set.** The core refuses
nothing a person could sensibly mean — a cadence of 1 second to an hour
— and `OutOfRange { value, least, most }` says what should have been
sent. Which four cadences a screen offers stays the shell's menu, so a
fifth choice is not a change to the core.

**Choosing the value already in force writes nothing**, so an account
that never changed a setting still has no settings record to point at
(`doc/security.md`). That rule lives on `keepclone_document::Settings`
and is not written a second time here.

### A label name is folded by the document crate, never by `name_order`

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/labels.rs
    - core/crates/keepclone-core/src/application/name_order.rs
    - core/crates/keepclone-document/src/account/labels.rs
```

There are two folds in this repository and they are deliberately
different. The document crate's decides whether two names are *the same
name*: case folded, `ß` expanded, **accents kept**, so "Zürich" and
"Zurich" are two labels. `name_order.rs`'s decides what order a reader
expects to see them in: it strips accents, so those two file together.

So the application never folds a name to decide sameness. It decides
only what it can decide locally — a name that is blank, a label id
nothing resolves — and reads the rest off the answers the facade
gives: `create_label` answers `None` for a name an active label
already holds, `rename_label` answers `false` for one another label
holds, and `label_answering_to` says which label that is. A second
fold here would let a name be refused as a duplicate by one rule and
stored as a new label by the other — and the same holds one layer out:
a shell that decided by its own fold whether to offer a create would
offer it where the core refuses.

`name_order`'s fold does answer one more question: which labels a typed
text finds. `LabelsMatching` keeps the active labels whose folded name
contains the folded query, so `zurich` finds "Zürich" as the old
client's `nameContains` did. That is a search, and it only chooses what
a list draws: it refuses nothing and stores nothing, so the two folds
still never meet on one name. It is the core's for the same reason
the order is: a shell that folded would be a third fold.

## Labels, and the names that must not be lost

```yaml
CreateLabel:   blank              -> LabelNameEmpty
               an active name     -> LabelNameInUse { name, label_id },
                                     the active label holding it
               a trashed name     -> LabelCreated, under the trashed
                                     label's own id, with its notes,
                                     active under the name as typed
RenameLabel:   blank              -> LabelNameEmpty
               no such label      -> NoSuchLabel, a purged id included
               another's name     -> LabelNameInUse { name, label_id },
                                     the holder, active or trashed
               a trashed label    -> Done; active under the new name,
                                     its id and its notes kept
Trash/Restore: no such label      -> NoSuchLabel, a purged id included
               otherwise          -> Done
PurgeLabel:    no such label      -> NoSuchLabel, a purged id included
               not in the trash   -> LabelNotInTrash, nothing written
Labels:        the active and the trashed, by name_order's fold
LabelsCarried: the active, in that order, each All, Some or None over
               the named notes; a note not held here is not counted
LabelsMatching: the active whose name contains the query, both by
               name_order's fold, in Labels' order; the query as
               typed, an empty one answering every active label;
               writes nothing
```

**A name in use is refused, never merged into.** A merge nobody asked
for loses one of the two names and there is no way back to it; the
merges that do exist are the ones two devices create concurrently, and
those are the engine's to collapse.

**The refusal names the label that holds the name.** `label_id` is the
label the document crate's fold finds for the name as sent, so a shell
that meant that label — `#work` typed with "Work" on file — takes it
without comparing names itself, as the old client's `idForName` did.
`name` is the name as sent, and a shell renders neither.

**Trashing keeps the name and purging takes it away.** Trashing is
reversible, and a label leaves the trash three ways, each under its own
id and with its notes:

| Command | The name it comes back under |
|---|---|
| `RestoreLabel` | the name it was trashed with |
| `CreateLabel` of a name the label answers to | the name as typed: "work" for a trashed "Work" |
| `RenameLabel` | the new name |

`TrashLabel`, `RestoreLabel`, and a `CreateLabel` that brings a trashed
label back each cut the labels record's history, as `RenameLabel` does,
though none removes a name: another device that renamed the label before
syncing then rebuilds on the cut, where the label's name and state merge
one by one. A label renamed on one device and trashed on another ends in
the trash under the typed name on both, in either sync order, and also
when the app is left right after the change: the exit flush holds a
record owing a cut back for the next pass rather than send it as a
delta (ADR-0018, "The labels record"; `B235`). A `CreateLabel` of a new
name goes as a delta.

A purge takes the label off every note that carried it and cuts the
labels record's history, so the name is in no row the account keeps
(ADR-0018, `B037`) — and asking for that name again makes a new label,
never the purged one resurrected. Nothing brings a purged label back:
`TrashLabel`, `RestoreLabel` and `RenameLabel` of its id answer
`NoSuchLabel` and write nothing.

On a note an editor holds open, the purge goes through the session too,
but as no undo step: one commit outside undo takes every id off
(`Session::strip_labels`). The label went from the labels screen, not
from the note, and a note's undo is about the person's edits to it
(ADR-0039 r9), as Keep's is. An undo step there would bring back ids
that resolve to nothing: a press that shows no change, and writes the
ids back onto the note on every device. The person's own last edit
stays the next undo, and its redo brings back no id either. A step of
the person's that holds the purged ids — the label taken off before the
purge — is undone as Loro restores it, and the account strips the
purged ids again in the same write. A step that held nothing else is
spent: the same press goes on to the step below, so every Undo and
Redo that answers `changed` changes the note. A spent step with
nothing below answers unchanged and greys the button (`document.md`,
*Loro's undo answers done for a step that changes nothing*).

**A purge made elsewhere reaches a key it never saw.** A label put on,
or brought back by an undo, on a device that had not pulled the purge
survives the merge; after every pass, bootstrap and flush the account
takes such ids off on whichever device holds both, an open note through
its session outside undo like the purge itself, and the note is
announced with the rest of what the pull moved (`document.md`, *A purge
strips only the keys its device has seen*).

Merged and purged ids are no entry of `Labels`: an alias is not a
label anybody chose, and a purged one has no name left to draw. Each
entry names its `aliases` instead — the merged ids whose chain ends at
it, sorted, empty for a label no merge touched — so a shell holding an
id that a pull merged away, a view's filter above all, finds the label
it now is without a second read, and re-opens the view under it rather
than leave the core's view on an alias a later rename could split
off. An alias whose chain ends at a purge, or loops, is in no entry's
`aliases`: it resolves to nothing. The
entries and their aliases are answered from one read of the labels
record, through the document crate's `aliases_by_survivor`.

### A create or a rename brings a trashed label out of the trash

```yaml
trap:
  binds:
    - core/crates/keepclone-document/src/account/labels.rs
    - core/crates/keepclone-core/src/application/labels.rs
```

`RestoreLabel` is not the only way out of the label trash. A
`CreateLabel` whose name the document crate's fold matches to a trashed
label writes that label active again, under its own id and the name as
typed. A `RenameLabel` of a trashed label writes it active under the
new name: `Labels::rename` writes `active(name)` whatever state the
entry was in. Neither refuses, and neither leaves the label in the
trash.

Both are asking to use the label. A create of a trashed label's name is
the person wanting that label back, and making a second label beside it
would leave two labels answering to one name. A rename is an edit of a
label the person is looking at as one in use. The Android labels screen
offers no rename on a deleted label; it reaches this only from a rename
row left open while a pull trashes the label, and the person then sees
the label they renamed, in use, under the name they typed.

So making `Labels::rename` keep a trashed label trashed, or the
application refuse a rename of one, is a change of behaviour, not a
fix: it would need a new `Failure` and a sentence in every shell. A
shell decides nothing here: it re-reads `Labels` after every write and
draws the label among those in use because `Labels` says so. The label
trash is ADR-0018's own tier — Keep deletes a label from every note at
once and has none — so how a label leaves it is this app's rule.

### Taking a label off a note takes off every id it resolves from

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/account/labels.rs
```

A note keeps the ids it was given: a merge aliases the losing id and
rewrites no note (ADR-0018), and every read resolves what a note
carries. So a note can carry a label under its alias, while the shell
holds the survivor's id, the one `Labels` lists: a view opened on an id
a pull then merged away is re-opened under the survivor as soon as
`Labels` names the id among its `aliases`. Writing
`RemoveLabel`'s id verbatim would take off an id the note may not
carry, leave the alias, and the next projection would resolve the
label straight back onto the card.

`set_note_label` therefore resolves on removal, the way `purge_label`
does: it takes off `Labels::carried_ids` of the id given — the label's
own and every alias's, whatever state the label is in — and the id
given itself, so an id that resolves to nothing still comes off. It is
one write to a stored note; through an open session it is
`Session::remove_labels`, one undo group around a removal per id, so
one undo brings the label back under every id it had and one redo
takes it off again — no press in between does nothing visible.

`AddLabel` stays verbatim. Normalising an add would be the
cleanup-on-write ADR-0018 rejects, and a shell has no alias to send;
removal resolves only because taking the label off is the change the
person asked for. The one add refused is of an id this device knows
ends at a purge: it writes nothing and answers `Done` (an editor's
`AddLabel`, unchanged), because a label sheet drawn before the pull can
still send it and nothing here would take it off again.

### Which labels a selection carries is answered, not compared

A sheet over a selection ticks a label every selected note carries,
dashes one only some carry and leaves the rest empty — Keep's
tri-state. What a card and a note carry are label *names*, resolved
through the alias chain; `Labels` carries ids and names. A shell that
matched the two would be comparing names in its own language, and a
merged or renamed label is exactly where that comparison and the alias
chain part. So `LabelsCarried { note_ids }` answers the sheet whole:
every active label in `Labels`' order, each with its id, its name and
its `LabelCoverage`.

The count is in notes, over the rule the card's strip draws by
(`active_carried` in `application.rs`): an id counts only when it
resolves to an active label, and two ids of one merged label are that
label once. A note named twice counts once. A note in the trash or the
archive counts like any other: the read answers for the notes it is
named, and which notes a screen lets a person select is the screen's.
A note this device does not hold is left out rather than refused,
because a selection can outlive a note another device deleted for good,
and the notes still held are still the ones to mark; no note counted
answers every label `None`.

Each named note is read once and the labels record once per answer:
the list, its names and every id the notes carry are resolved against
that one read, as a projection resolves its cards. Names come in the
same reply as the marks, so no pass lands between them. What is left is
a document read per note, which is what opening a view over the same
notes costs.

It is a read over a set, not a write over one. What `T061` has to
settle for a command over several notes — what a refusal part-way
through leaves — does not arise: nothing is written, no event is
raised, and there is no partial outcome. What the two share is the
argument's spelling, `note_ids`.

## Devices

`Devices` and `RevokeDevice` reach the server, because the list is the
server's; only the names are the account's, joined on by the id a device
enrolled under. `RenameDevice` is a record edit and not a call, and it
cuts the devices record's history so the old name is in no row the
account keeps. `Devices` and `RevokeDevice` are parked on their calls
("What this module does not own"), as the API key commands beside them
are: the core serves every other command while the list comes back,
and the reply follows when it has.

**A row carries both ids, because a revoke and a name want different
ones.** `id` is the account's row id, which is what the server's path
takes; `device_id` is the installation's own, which is what a name is
stored under and what a device that enrols again comes back as. Handing
a shell one of them would make it guess.

**Revoking the device that is asking is refused**, with
`ThisDeviceCannotBeRevoked`. Signing this device out empties this
database and keeps the notes — a different act, with a different
warning, and `F111`'s path through `Enrolment::sign_out`. Keep's own
list words the two differently for the same reason. The core knows its
own row by the `device_id` its database holds, not by the server's
`current` flag, so a server that flags the wrong row neither lets this
device revoke itself nor stops a revoke of another. The flag decides
only on a database that holds no id: one that moved onto this account
from another without a sign-out. A row's `current` stays the server's
word, which is what a shell draws "Sign out" or "Remove" from.

**A revoke reads the list before it sends anything**, so a row the
account does not hold is `NoSuchDevice` and nothing was revoked on the
way to finding that out — which is what a device revoked from somewhere
else in the meantime looks like. The timestamps stay as the server sent
them: nothing in the core parses one, and making them millis would mean
a date dependency this core does not carry.

## The events

```yaml
ViewChanged { view_id, from, to, origin }:
  at most one per open view per command, step of a pass, or flush; a
  record pass's step rebuilds the views only when it applied rows, and
  at the pass's end
NoteChanged { note_id, origin }:
  one per open note a step of a pass or a lifecycle flush moved,
  refused ones included, after the ViewChanged events, in id order;
  and one for each note a command writes that an editor holds open
  (the note and then the copy, for KeepCopyContent; the copy alone,
  for KeepNote and for AcknowledgeNotice, which writes no note but
  ends the copy's copy_notice)
NoticeRaised { notice }:
  one per copy this shell has not been told about, after each step of
  a record pass, refused ones included, and on a Start
DeletedNotesReturned { note_ids }:
  at most one per step of a record pass, refused ones included, naming
  in id order every note this device deleted — forever or by the
  trash's emptying — whose delete the server refused over another
  device's change and whose fetch brought it back here since the last
  step; after the notices and before the status. Not on a flush, whose
  fetches the next step names, and not on a Start: nothing of it is
  stored, and no other device raises it
AttachmentsArrived { hashes }:
  one per step of a transfer pass that landed a picture, refused
  passes included, naming exactly the hash it landed; none for a step
  that landed nothing. And one per drawing's AttachmentBytes whose
  download landed the bytes, naming that hash, after that answer's
  view and note events and before its StatusChanged
UploadsOrdered { orders }:
  under the shell's mover, one per command that hands an order out —
  the UploadsHeld report, a TransferPass, the Edit that attaches a
  picture — naming every picture it handed out, oldest first; before
  the command's status, and never before the report
UploadsCancelled { cancelled }:
  under the shell's mover, Listed { addresses } where a removal, a 507,
  a 401 or a 426 cancels orders, or the report cancels one held for a
  picture no longer owed; Every where the account is let go of, and
  where a Start or a SignOut finds no account open. The files are gone
  by then
PassFinished { command_id, ended }:
  exactly one per SyncPass, SyncNow or TransferPass answered Accepted and not
  coalesced, a cancelled one included, naming that command; the last
  event of the step that ended it, among the last of the lifecycle
  command that cancelled it, and on a sign-out or the server's drop
  the first, ahead of PhaseChanged. A transfer whose upload out is of a
  picture no note here names any more is cancelled by the writing
  command or the record step that let go of it (a removal, a delete
  forever, a pulled delete): its Cancelled is that command's last
  event, after its StatusChanged, and in a record step it comes after
  the step's StatusChanged and before the record pass's own
  PassFinished when the same step ended that pass
  (attachments.md, "A removal stops its picture's upload").
  ended is Record { outcome } | Transfer { transfer } |
  Refused { failure } | Cancelled
LabelsChanged:
  at most one per label command, step of a record pass or lifecycle
  flush, refused ones included, and only where the label entries differ
  from the ones it last said; no payload
StatusChanged:
  at most one, and only where the status or the schedule a shell would
  read back has actually moved
Logged { level, line }:
  at most one per pass's end, and only where the ending differs from
  the last one said for that pass since the account opened; the first
  event of
  the step or flush that ended the pass. Never for a cancel, nor for a
  flush that asked the server nothing ("The log's lines", below)
```

**The order is fixed**: the views, then the open note, then the
labels, then the notices and the deleted notes back, or the arrivals,
then the status. The log's line for a pass's ending, when it has one,
comes before all of them in the step or flush that ended the pass, so
the status is still that step's summary and `PassFinished` its last
event. The status is the summary of where the account stands
once everything else has moved, so it is stated after what moved and
never before it. A record pass raises notices and deleted notes back
and no arrivals; a transfer pass raises arrivals and neither of the
others, and no labels, since it pulls no record.

**A deleted note back is said where it is back, and nowhere else.**
The engine keeps the records a refused delete brought back in memory
until the facade takes them, after each record step; the facade names
the notes among them this device now holds. A note whose every row
the quarantine held is not back yet, and is not named; it appears with
no word when the rows apply. Since the fetch is stored state, a stop
between the refusal and the fetch still names the note, in the step of
the next process whose fetch lands. The event carries no reason
(RFC005): the server's one refusal that brings a note back is another
device's change, and a delete that failed for a while (no network, a
server error) stays owed and is sent again, bringing nothing back.

**Both passes raise their events per step, each step in that order**,
so an open note shows a page as the step that stored it ends, and a
tile turns as its own picture lands rather than when the last one has:
the first step's events come with the `Accepted` answer (before it,
as every command's do), and each later step's come when the call's
answer is taken. The pass's `PassFinished` follows the
status of the step that ended it, last.

**`LabelsChanged` is a comparison, not a count of writes.** The
application keeps the entries it last announced — read when it is
built, since a shell reads `Labels` at start — and after a step of a
record pass, a flush or one of the five label commands the core took
it reads them again and raises the event only when they differ. So a
trash of a label already in the trash raises nothing, a pull of many
label changes raises one, and a merge `keep_labels` collapsed on the
pull raises one
though every name a list reads is what it was: the entries are
compared, never the names. A read that fails raises nothing and keeps
what was said, so the next comparison still sees the change. No other
command pays for the read — a keystroke comes through the same path —
and a refused command moved no entry. It carries no payload and no
`Origin`: whatever moved, a shell asks `Labels`, and a list on a label
that is gone goes home whichever device deleted it.

**A lifecycle flush raises the views, the open notes, the labels and
the status, in that order, and nothing else.** `Background` and
`GoingAway` flush; what the flush pulled is announced then and not at
the next pass, so an editor a shell keeps open behind them is not stale
until the app comes back, and a note the flush reset stops answering
the view numbers drawn before it at once. Like a pass, it announces
every open note that moved since the last announcement, and the marks
it drains are spent, so the pass that follows does not announce the
same change again. It raises no notices, which a shell in the
background may drop unseen, no deleted notes back, for the same
reason — the next record step of the same process names what its fetch
brought — and no arrivals, because a flush downloads nothing.
`Foreground` runs no flush, so it announces no note: what is waiting is
the next pass's, due at once.

**Every step of a record pass, and every flush, brings the open notes
up to what it stored, whatever the engine answered.** A page lands in
the step that stored it, before the next command is served, and an
unexpected status at the push, an unreadable answer or a local fault
can end the pass in an error after a page has been stored; an editor
left on the note as it was would draw a document the stored record
has moved past — on a note the pull reset, one still answering the
view numbers drawn before it. So the account refreshes the open notes
at the end of each step: a note the pull reset is re-opened,
one it purged is closed, one it moved is marked, and a pull that
applied nothing marks nothing. A refresh that succeeds is followed by
the strip of purged label ids (under "Labels"), which marks an open
note it takes one off. A refresh that fails on one open note still
refreshes the others and is not retried. **A note the pull reset that
will not re-open is closed in that step**, as one it purged is: it is
marked, so `NoteChanged { Remote }` follows, a read or an edit after it
is `NoteNotOpen`, and the shell's `OpenNote` reads the reset row as it
is stored — or is refused while the row still will not read, and holds
nothing open. No session is left over the document the reset replaced,
which every write would have been refused from, and nothing waits for
a later refresh. A failed refresh does not stop the
pass: its steps go on, and its end is `PassFinished { Refused }` with
the engine's own error, else the first refresh failure in id order —
a flush's reply is the same refusal. The marks the events drain are
spent, so the next step or flush does not announce the same change
again. A refused step raises what a step does, the notices included;
a refused flush raises a flush's and no notices, which the ledger
keeps for the next pass. Either keeps the activity earlier steps
earned and is recorded as a failed attempt (under "The status"), so
the status it raises reads at least `Blocked`.

**A transfer pass that stores or refuses a picture moves its card and
its open note**, because each draws the picture's delivery: the card's
diff reports it as `ViewChanged`, and the account marks every open note
naming a stored or refused address, so `NoteChanged { Remote }` follows.
**A download moves neither**: the delivery of a picture this device did
not seal is `Delivered` before its bytes arrive and after. So it is said
by the step that landed it, in `AttachmentsArrived`, by hash and with
no note id — a tile is keyed on its hash, and the same picture may be
drawn on a card, in an editor and in a viewer at once. A `NoteChanged`
for it would redraw an editor that did not move. **A drawing's own
download says it too**: a tile's load that failed stays failed in the
shell's image cache until an arrival names its hash, so after a person
tries a picture again from the editor, the card behind it would keep
its grey box for the life of the process if only a pass could say the
bytes came.

**A transfer pass refused with an error still announces what it
moved.** Each upload's confirmation, each 413's mark and each
download's bytes commit as they come, so a pass that ends in an error
after one of them — a fault in this device's storage, the only error a
transfer ends in, since every answer the server gives it is read — has
moved pictures all the same, and a card or an editor redrawn only on
success would draw them `Owed` until a later pass completes. The
engine therefore keeps what the transfer moved as each row commits,
cleared as the next one starts, and the account marks the open notes
from that record whatever the engine answered. Its end is
`PassFinished { Refused }`; each step's events are a transfer's — the
views, the open notes naming a stored or refused address, the
arrivals, the status — so a refused transfer that moved nothing
redraws nothing, and one after a pass that moved does not announce
that pass's pictures again. The activity its earlier steps earned
stands, and it is recorded as a failed attempt in the transfer's own
slot (under "The status"), so the status it raises reads at least
`Blocked` until a transfer completes. A picture that landed is
announced by the step that landed it, so a transfer refused at a later
picture has already said so. The tests make this device's storage
refuse one chosen write to reach these endings (`storage_fault.rs`
under `keepclone-storage/tests/support`).

**A pass that changed no open note raises no `NoteChanged`**, so a shell
is never told to redraw an editor that did not move. A note the pass
deleted is reported as changed once, and the step that applied its
tombstone drops its session: a read or an edit after that step answers
`NoteNotOpen`, and the `OpenNote` a shell sends to recover answers
`NoSuchNote`. One event, then refusals, and no second event type; the
last refusal is the one that says the note is gone
(`tests/application_rows.rs` pins the sequence). That step also drops
what the facade held for the session, as a close does: its view log,
with every view it issued retired, and its carets, so a `ResolveCaret`
naming one answers `NoSuchAnchor`. It is one sweep after each step's
refresh (`Application::forget_ended_sessions`), so whichever path ended
the session, nothing of it waits on the shell's `CloseNote`, which
then answers `Done` with nothing left to drop. A note a fork reset
that will not re-open goes the same way up to the `OpenNote`, which
answers `Done` on the reset row once it reads, with every view drawn
before refused (`tests/application_view.rs`).

**The page's step is where what is kept ends.** The copy of a note
that owes an edit (`DeletedElsewhere`) is read from the stored document
in that step, and every edit the core answered is in it, those served
while the page was out included. An edit that reaches the core after
the step is refused and is in no note, the copy's included: at most
what the shell sent in one round trip over the bridge, between the
step and the refusal that closes the editor — at typing speed a
character or none. Nothing carries it on (ADR-0013, "What the copy
keeps is what the core took"); the shell says so, "What you typed last
could not be kept.", and that sentence is the true one.
`tests/application_record.rs`'s
`a_keystroke_after_the_step_that_purges_its_note_is_kept_nowhere` pins
both sides of the step.

**A note trashed on another device while it is open here is a
`NoteChanged { Remote }` like any pulled edit.** The trash stamp is a
register in the note's document, so the pass imports it into the open
session as it would a keystroke, and the `Note` read after it answers
`trashed_at`; a restore clears it the same way. There is no
`NoteTrashed` event: the event says the note moved, and the read says
where it stands.

**A list command on a note an editor holds open raises `NoteChanged
{ Local }` as well as `ViewChanged`.** Otherwise a second screen open on
one note draws a stale colour, which is the exact hole `origin` exists
to close.

**`StatusChanged` carries no payload**; the shell asks `Status` and
`Schedule`, which it would do anyway to redraw. It is raised where the
status can have moved — a write, a pass, a transfer, a lifecycle event,
a retry, an acknowledge, a `Start` — and a read raises nothing, so
windowing a view still costs no status transaction. That is a ledger
read per writing command, which is accepted: the badge is wrong without
it.

## The log's lines

The core logs through no crate and holds no logger. It decides which
of its pass endings a person's log should say, in which words, and
hands each to the shell as `CoreEvent::Logged { level, line }`; the
shell writes it into the one log it keeps beside its own records
(`mobile/doc/architecture/log.md`). The rule is the core's because it
is the same on every platform (P001), and an event rather than a
logging facade because a global logger is one no parallel test can
capture a test at a time.

**A line reads the endings the status reads, and one fault besides.**
Every place a pass's ending is recorded — a record pass, an exit flush
that reached the server, a transfer, each ending in an outcome or in an
error — goes through `SyncState`, which hands the ending to the
pass's run in `application/pass_log.rs` as it records it. So a new site
that records an ending cannot skip the log, and the log says nothing
the status does not count: a cancel, and a flush that asked the server
nothing, are neither.

**The one line that is not an ending** says that a record pass or a
flush found this device's copy of the account's settings unreadable
and set it aside (`core/doc/architecture/sync.md`, "An unreadable
settings record is set aside and fetched again"). The pass goes on and
the status counts nothing, since the next pass that reaches the server
repairs it; but settings changed here and not yet synced are lost, and
a defect that keeps writing such bytes would otherwise repair itself
unseen. It is an error, said once, on the step that set the record
aside (`Account::take_settings_set_aside`), ahead of that pass's
ending and outside every run. **The opening is the exception**:
`Account::bootstrap` drives its pass in one call, which may set the
record aside and replace it before any step is reported, so the line
comes with the next record pass's first step. That is why it says what
happened and not when the repair lands:

```text
Notes sync: this device's copy of the account's settings could not be read; it was set aside to be fetched again from the account, and settings changed here that had not synced are lost
```

**A run of equal endings is two lines.** Each pass keeps its run — the
record pass and the flush share one, the transfer has its own, as their
slots in the status are kept apart — as the ending last said and how
many passes have ended that way since. An ending equal to it is
counted and says nothing; one that differs says itself and the run it
ends:

```text
Notes sync: completed
Notes sync: the server is not answering right now (HTTP 503) (after 12 passes that ended: completed)
Notes sync: completed (after 4320 passes that ended: the server is not answering right now (HTTP 503))
```

The first ending since the account was opened is always said, so each
run of the app starts its log with how sync went. Two statuses are two
endings: a 503 then a 429 is two lines.

```yaml
level:
  info:    completed, and an unreachable server, which is a state here
           and not a fault
  warning: what the server answered — unavailable (429, 5xx), a newer
           app needed, signed out, the account full, an answer this
           build does not read, a picture upload refused
  error:   a fault on this device — its storage (a full device named
           apart), a record that will not open, the keyring
words:
  outcome: a fixed sentence per case, the status code in it
  error:   "failed (<kind>): <the error's Display>", the Display read
           before refusal() consumes the error
  transfer that completed with uploads refused:
           "completed, but the server refused <n> picture upload(s)"
```

**What a line may carry.** A person may send the log to anyone, so a
line carries status codes, error kinds, the core's error messages and
counts, and never note content, a label's or a device's name, the
server's address or the account's id (ADR-0001). The endings carry
none of those, and the words are built from the endings alone.
`tests/application_log.rs` drives a 503, a 429, a 418, a 500, an
unreachable server, a storage fault and a refused picture over an
account holding a marked title, body, checklist item and label, and
checks that no line carries a marker, the server's address or the
device's token. An error's Display can quote a SQLite or Loro message;
none of the faults the test drives quotes content, and a variant that
ever did would log its kind alone. The settings line is fixed words,
and `tests/application_unreadable_settings.rs` checks it the same way.

## What this module does not own

The thread, the mailbox, the reply channel, the `StreamSink` and the
runtime are the bindings' — one answer per shell, and the worker spike
showed each of the four is answered there. `serve` is `async` because
some commands are still held to their end inside themselves: the exit
flush; and the session's `Start`, which reads the secure store, the way
onto an account (`ServerInfo`, `CreateAccount`, `Enrol`,
`RestoreKeysAndEnrol`, `Open` with its bootstrap) and `SignOut`. The
`Http` port carries no `Send` bound, so a `!Send` future satisfies it.
No executor is linked in: the tests drive it with a bare
`block_on`, the phone's actor thread on a current-thread tokio runtime,
and a worker with `spawn_local`.

**Nor does it send any call** (`application/calls.rs`). A binding
sends a command through `serve`, which answers `Now` with the reply or
`Later` with the command parked on a call: `Devices`, `RevokeDevice`,
an `AttachmentBytes` whose bytes are not on this device, and the open
account's lifecycle commands (`Passphrase`, `SetPassphrase`,
`RemovePassphrase`, `RestoreKeys`, `RecoveryKit`, `ApiKeys`,
`MintApiKey`, `RevokeApiKey`) have nothing to do but wait for the
server, so their reply waits at the network, not the core. `parks` in
`calls.rs` is the one list of them, which `Session::serve` and
`Application::serve` both route by: a command it does not name goes to
`dispatch_now` (below, the trap). After every command and every answer
the binding asks `take_call` for each call waiting to go out — a
record pass's, a transfer pass's, a parked command's; a `'static`
future owning a clone of the `Http` port and the request, nothing of
the application — sends it beside its loop, and hands what it
resolves to back through `arrived`, then collects the parked
commands' replies with `take_answers`. A record pass between two
pieces of its seal or its compaction has a call too, one that sends
nothing and answers as soon as it is polled: the binding spawns it
like any other, so the next piece's turn comes behind every command
already waiting (`application/record.rs`). A drawing's download is handed
out only while fewer than two are out, the ask made last first, and an
ask its turn answers from this device leaves a reply and no call; while
any drawing waits, a transfer step downloads nothing
([`attachments.md`](attachments.md#a-drawings-downloads-go-two-at-a-time-the-last-asked-first)).
`calls_in_flight` names the
tickets something still waits on, so a binding holding a call of
another ticket drops it: that pass was cancelled, and an answer that
came anyway is ignored by ticket. Tickets are unique in the process,
so a call sent before a sign-out never answers the next account's.
A call that ended without resolving — it panicked where the binding
polled it — is handed back by its ticket through `call_lost`: a pass
waiting on it ends refused, a failed attempt on this device with what
it had not finished still owed, and a parked command is answered
refused
([`bindings.md`](bindings.md#a-call-that-panics-ends-what-waits-on-it-refused)).
Because the call borrows nothing, the application stays a plain `&mut`
of whoever serves it, and a borrow held across the wait does not
compile (ADR-0038, "One writer, and what it serialises"). The phone's
loop is `bindings.md`'s; a worker's mailbox takes the answer the same
way. `dispatch` is `serve` for a caller with nothing else to serve
meanwhile, the tests': it drives a parked command's call to its answer
in place, a drawing's with no count of what else is out, and leaves a
pass's calls to `take_call`.

**Setting or removing a passphrase makes two calls**: the read of the
account's key material, and the write of it rewrapped, parked again
under a new ticket as a revocation's delete is. A secret the command
carried waits parked as the `SecretString` it came in and goes in the
step that opens the material; the keyring that opens is never parked.
A sign-out between the two calls answers the command `NoAccount` and
the read's late answer makes no write. A write already sent when the
account closes may still land on the server: nothing is lost by it,
since the passphrase just typed or the recovery code opens the account
either way.

### A command whose work is a call goes in `parks`, never in `dispatch_now`

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/calls.rs
    - core/crates/keepclone-core/src/application/session.rs
    - mobile/lib/core/core_client.dart
```

`Session::serve` and `Application::serve` both route by `parks`, and
only what it names reaches `park_command`. A new command whose work is
a call is named in both. Written instead as an arm of `dispatch_now`
that awaits its call, it gives the same reply, so no test of the reply
sees anything, and every command behind it waits out the round trip.
A parked command left out of `parks` is not held: it reaches
`dispatch_now`, which has no arm for it, and is answered
`Refused { Internal }` ("dispatched to the wrong half"), which its
reply tests see.

The shell has the same list: the new command joins `answeredByItsCall`
too. A command the core parks but the shell keeps in its lane still
holds every later command in Dart until it answers.
`tests/session.rs`,
`an_edit_is_answered_while_a_passphrase_or_key_commands_call_is_out`,
and `test/core/core_client_test.dart` are the checks.

### What a passphrase's stretch holds

The calls wait at the network, but the Argon2id work between them runs
on the core's thread, in the step that hands the read's answer back:
the material is opened with the secret given, and sealed again under
the new passphrase, each at the settled cost (`doc/encryption.md`). So
setting the first passphrase stretches once, replacing one twice, and
removing one once; the repair, the kit and the key commands not at all.
A command sent meanwhile — the clock's pass, a note opened from the list
behind — waits for that step and not for the round trips. Moving the
work off the core's thread would need a thread or a blocking task the
core does not have (no executor is linked in, and a browser worker has
no second thread), and the person is on the passphrase screen waiting
for this same answer, so it stays.

What the step holds the core for, release, median of 3
(`keystroke_over_a_session.rs`,
`what_a_command_waits_behind_a_passphrase_change`, `doc/toolbox.md`):

```yaml
host (x86_64, F152):
  setting the first one (1 stretch):  94 ms
  replacing one (2 stretches):       179 ms
  removing one (1 stretch):           90 ms
phone (arm64-v8a):  not measured yet; the cargo ndk row of
  doc/toolbox.md runs the same test on one
```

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
pictures, the trash the note stands in, the events and a session's
lifetime.

More files carry the sync surface, over the same fixture:

```text
tests/application_sync.rs     the schedule, lifecycle and the status —
                              each claim a cell of ADR-0032 rather than
                              a method call
tests/application_record.rs   the record pass parked at the network: a
                              command answered while each of its calls
                              is out, an open note brought up in the
                              step that stored its page, one pass in
                              flight, the cancel on the way out
tests/application_transfer.rs the transfer parked at the network: a
                              keystroke answered while each of its calls
                              is out, one pass in flight, the cancel on
                              the way out, and a note written between
                              two steps
tests/application_log.rs      the log's lines: which endings are said,
                              at which level, a run as two lines, and
                              that no line carries what the account
                              holds
tests/application_checked.rs  a command's check read in the transaction
                              that writes it, with a page landing
                              between two commands, and each such
                              command held to one transaction
tests/application_rows.rs     the held rows, the quarantine, the retry
                              and the copies a fork kept
tests/application_account.rs  the settings, the labels, the devices,
                              and what a restarted shell is told
tests/application_label_race.rs
                              one label changed on two devices before
                              either has synced: the list, the chips
                              and whether each device is told
tests/application_unreadable_settings.rs
                              a settings record whose stored bytes do
                              not decode: what still works while it
                              does, how a pass and a flush replace it,
                              and the one line the log says
```

The two permanent failures those last files settle are named after what
goes wrong rather than after a method:
`a_label_operation_loses_no_name_and_brings_none_back` runs every label
operation across two devices and asks after each whether a name that
should be there is gone or a deleted one is back; and
`a_device_revoked_by_mistake_is_refused_and_nothing_is_revoked` names
this device, a row the account has not got, and the device id where the
row id belongs, and checks that the account still has both devices
afterwards.

Two of them are `#[ignore]`d in `tests/live_convergence.rs`, because
they are about the wire and not about a fake: that an edit made with the
note still open reaches the other device, and that somebody else's edit
lands in a note this device still holds. Running them is a by-hand check
belonging to no test task (`doc/toolbox.md`):

```sh
cd core && KEEPCLONE_SERVER_URL=<url> \
    cargo test -p keepclone-core --test live_convergence -- --ignored
```

### A page landed beside a command cannot see a command split in two

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/account/notes.rs
    - core/crates/keepclone-core/src/account/labels.rs
    - core/crates/keepclone-core/src/account/copies.rs
    - core/crates/keepclone-core/tests/application_checked.rs
    - core/crates/keepclone-sync/src/checked.rs
```

A command whose check runs in a `checked_write` — `MoveNote`,
`DeleteForever`, `PurgeLabel`, `KeepCopyContent`, `KeepNote`,
`EmptyTrash` and the due-trash sweep — promises that its check and its
write are one transaction (ADR-0038, "Every guarantee stands on one
transaction"). The tests that land a page beside such a command
(`beside_the_page` in `application_checked.rs`) cannot break that
promise: the owner runs a command to its end before it applies a page,
so the page lands before the command or after it, never between two of
its transactions. Moving the check into one `checked_write` and the
write into a second, the easy way to add a read before a write, leaves
every one of those tests green.

What sees it is a count. `Account::transactions_begun` passes up a
counter `Storage::transaction` keeps, and every read and write the
engine makes runs in a transaction of its own, so a second one shows
whatever opened it. Each writing path of the seven commands has a test
that drives it at the account and asserts the count moved by exactly
one — `MoveNote` has two: between ascending neighbours, and between
neighbours that do not ascend (twins), which reads every note's rank. They are the last section of
`application_checked.rs`, and for the trash's two walks, which are the
crate's own, the test module of `src/account/notes.rs`. A split on a
path no test drives is not seen, so a new writing path needs its own
test. No test counts a refusal: it returns from the first transaction
whether the command is split or not, so a count of it cannot fail.

The count does not see what begins no transaction. A check read from
an open note's session before the `checked_write` is one:
`checked.rs`'s module rule forbids that read, and no test catches it.
A write that goes only into open notes' sessions is another, so a
check in a `checked_write` followed by such a write counts one. Nor
does it see `Storage::get` and `Storage::set`, which run outside a
transaction, on the `meta` table only.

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
  │ NoAccount { cause }                                              │
  │   no keyring, or no token, or a database bound to no account     │
  │   cause  SignedOut: bound and the keyring held, no token         │
  │          None:      anything else                                │
  │   takes  Start · Phase · ServerInfo · AddressVerdict ·           │
  │          CreateAccount · Enrol · RestoreKeysAndEnrol ·           │
  │          SignOut (a no-op that succeeds)                         │
  │   every other command -> Failure::NoAccount                      │
  └───────────────┬──────────────────────────────────▲───────────────┘
                  │ Enrol | RestoreKeysAndEnrol      │ SignOut
                  │   -> Reply::Enrolled             │   (entries gone,
                  │                                  │    tables emptied,
                  ▼                                  │    cause None)
  ┌─────────────────────────────────────────────────────────────────┐ │
  │ Enrolled                                                         │ │
  │   keyring + token held, database bound; the Account is not open  │ │
  │   takes  Start · Phase · ServerInfo · AddressVerdict · Open ·    │ │
  │          SignOut · Enrol · RestoreKeysAndEnrol                   │ │
  │   every other command  -> Failure::AccountNotOpen                │ │
  └───────────────┬──────────────────────────────────────────────────┘ │
                  │ Open { app_version }   (opens AND bootstraps)      │
                  │    -> Reply::Opened { bootstrap }                  │
                  │    a bootstrap that ended SignedOut takes the      │
                  │    drop's edge below from here, in the same        │
                  │    answer; Open is never announced                 │
                  │    refused -> the database stays held and the      │
                  │    phase Enrolled; a missing keyring or token is   │
                  ▼    read again, and NoAccount announced             │
  ┌─────────────────────────────────────────────────────────────────┐ │
  │ Open                                                             │ │
  │   Application<H, C> owns the Account                             │ │
  │   takes  every list, note and pass command, delegated unchanged  │ │
  │     plus Passphrase · SetPassphrase · RemovePassphrase ·         │ │
  │          RestoreKeys · RecoveryKit · ApiKeys · MintApiKey ·      │ │
  │          RevokeApiKey · SignOut                                  │ │
  │   Open · Enrol · RestoreKeysAndEnrol · CreateAccount             │ │
  │                        -> Failure::AccountAlreadyOpen            │ │
  └───────────────┬──────────────────────────────────────────────────┘ │
                  ├─ SignOut ──────────────────────────────────────────┘
                  └─ the server said SignedOut  (a refusal, either
                     pass ending there, or the first sync of Open)
                       the token entry alone is removed; the keyring and
                       every record stay; the drop lands even when the
                       removal or a seal is refused
                       -> NoAccount { cause: SignedOut }, announced by
                          PhaseChanged
```

**The cause is read off what the device holds, not remembered.** A
database bound to an account and its keyring with no token is the state
the server's drop leaves, and it reads as `SignedOut` whenever it is
found; a sign-out removes all three and a fresh install has none, so
neither carries a cause. So `Start` after a restart settles the same
`SignedOut` the drop announced, and it lasts exactly as long as that
state — until the device joins an account again or signs out. A
keychain that lost the token alone, and a join cut off between binding
the database and writing the token (`enrolment.rs`, `bind`), leave the
same state and read the same; the way back from each is joining the
account again.

**Which refusal it was is not knowable here.** A device revoked from
another one, one signed out after 90 days without a call (ADR-0003) and
a token the server never knew all meet one bodiless 401, so there is
one cause. A device that signed itself out carries none: its shell holds
the `Done` it asked for, and after a restart nothing tells it from a
fresh install. The core names the cause and never words it; the
sentence is the shell's.

**`PhaseChanged` compares the whole phase, cause included.** A sign-out
on a device the server dropped announces `NoAccount { cause: None }`,
because the notes the cause was about are gone.

**Both passes carry the token, so both reach that edge.** Each says so
in the event that ends it, `PassFinished { Record { SignedOut } }` or
`PassFinished { Transfer { SignedOut } }`, raised by whichever step met
the 401 — which may be `arrived` rather than a command — and the exit
flush and a parked command say so in their reply, so the session
watches both. A session watching only replies would leave a device
asking the server with a token nothing honours.

**So does the first sync of `Open`, in the same answer.** A bootstrap
that ends `SignedOut` drops from `Enrolled` straight to
`NoAccount { cause: SignedOut }`: the reply is still
`Opened { bootstrap: SignedOut }`, after one `PhaseChanged`, and `Open`
is never announced. It is the usual way a phone meets its revocation,
and the only way it meets the 90-day sign-out, because the app was
closed when either happened. An account shown open here would show the
notes as synced while no pass could run. A launch whose engine already
recorded the refusal answers that from the record without asking the
server, and drops the same way.

**The server's drop always lands.** Its answer is final, and nobody
asked for the drop who could be told it failed. A keychain that refuses
to remove the token leaves the token behind, and the account closes
anyway. What the next `Open` over that token does depends on what met
the refusal. A pass records it in the engine (`http.rs`), so the `Open`
drops at once from that record, without asking the server, and removes
the token then. An account call records nothing (`account/keys.rs`
turns its 401 into a refusal), so an `Open` online meets the 401 in its
first sync and drops in the same answer, and an `Open` offline opens
the account until a pass reaches the server. A seal the store refuses
does not stop the drop either: the note is closed past the refusal, its edit stays in the
records due on its cadence, and a signed-out device sends nothing until
it joins again. A sign-out the person asked for keeps its refusal
(below).

**Leaving an open account cancels its passes.** A sign-out, and the
server's drop, raise each pass's `PassFinished { Cancelled }` before
the account goes, ahead of the `PhaseChanged`, and answer a command
parked on its call `NoAccount`; the call's answer, if it
comes, finds no account and writes nothing into the emptied database.
The cancel is made once the editors have closed and before the account
is let go of, so a sign-out refused because an editor would not seal
leaves the account open and the pass in flight. Every editor is closed
even so, as after a refused `Start` ("What `Start` does to a session"),
so the next sign-out has nothing left to seal and goes through.

**Every transition raises exactly one `CoreEvent::PhaseChanged`, and a
command that moved nothing raises none.** The event carries its phase,
where `StatusChanged` carries nothing: a status is something a shell was
going to redraw anyway, and a phase is what a shell *routes* on — a
payload-free event would cost a round trip on every route change.

### The routing rule, whole

```yaml
NoAccount:  Start, Phase, ServerInfo, AddressVerdict, CreateAccount,
            Enrol, RestoreKeysAndEnrol, SignOut -> run
            everything else                     -> Failure::NoAccount
Enrolled:   Start, Phase, ServerInfo, AddressVerdict, Open, SignOut,
            Enrol, RestoreKeysAndEnrol          -> run
            everything else                     -> Failure::AccountNotOpen
Open:       everything but Open, Enrol, RestoreKeysAndEnrol and
            CreateAccount                       -> run or delegate
            Open, Enrol, RestoreKeysAndEnrol,
            CreateAccount                       -> Failure::AccountAlreadyOpen
```

A command that does not fit is **refused rather than attempted**, so
nothing it would have written is written — on disk or in the secret
store — nothing reaches the server, and no event is raised.

`CreateAccount` is refused while an account is open, as every other way
onto an account is: no shell sends it there, and an account made there
could not be joined without signing out of this one first.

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
Session::moving_uploads:  who sends picture uploads for every account
                          the session opens; the core's own unless said
                          (attachments.md, "Two movers")
Command::Start:           with no account open, re-reads KEYRING_ENTRY,
                          DEVICE_TOKEN_ENTRY and account_settings_id
                          and settles the phase and a NoAccount's cause
                          from the three; with one open, reads none of
                          them, keeps Open and drops every open view.
                          Answers Started. PhaseChanged only if it moved,
                          and the open account's own announcement — the
                          status and any unacknowledged notice — carried
                          through behind it. Under the shell's mover it
                          also forgets what is out until the next
                          UploadsHeld, or, with no account open, raises
                          UploadsCancelled Every and empties the
                          file-copy directory
Enrol / Open / SignOut / the revocation drop:
                          set the phase from what they did
an Open refused KeyringNotHeld or NoAccount:
                          the entry Enrolled stands on was not there, so
                          the three reads run again and the phase moves
                          where they say, announced once. A read refused
                          here leaves Enrolled. Any other refusal reads
                          nothing and leaves Enrolled
Command::Phase:           a read of the settled value, and no store read
```

That is **two secret-store reads per launch and no more**, and two more
only after an open that found an entry missing. A phase read per
command would be two per command, which on a phone is a keychain call
on every screen transition. A refused open reads nothing again because
the likeliest refusal is a keychain that did not answer, and a second
read there waits as long again.

### Why a secret is a type here too

Four things travel through this vocabulary that must never reach a log
line, a panic or a `Debug`: a passphrase, a recovery code, an API key,
and the device token in a picture upload's order. The token enters it
only there, as the whole `Authorization` value of an `UploadOrder`
under the shell's mover: the shell sends the upload, so it has to send
the header (RFC029 c). It rides in memory and the core writes it
nowhere; everywhere else it goes from `Enrolment` into the secret store
and is never handed out.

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
Phase carries one thing, a NoAccount's cause:
  a shell routes on the phase, and the cause decides what the screen it
  routes to says — a device holding an account's notes the server no
  longer accepts it for, or one holding nothing. Riding the phase, it
  reaches PhaseChanged and Reply::Phase alike, a restart needs no second
  read, and a cause on Open cannot be written. Anything else a shell
  wants — which server, how many devices — is a command, and putting it
  on the phase would make a route change a reason to redraw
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
  carries how it went. Offline is one of those outcomes, not a failure;
  SignedOut is one too, and the server's drop has come in that answer
NoSuchApiKey rather than a silent success:
  revoking a key that is gone is what a key revoked from another device
  looks like, and a shell refreshing its list wants to be told
```

### Where the code is

```text
src/application/session.rs    Session, the phase read, the transitions,
                              the routing table, the pre-open commands,
                              EnrolmentError -> Failure
src/application/lifecycle.rs  the open account's lifecycle commands: the
                              call each parks on, the step each answer
                              is for, and the four AccountError kinds
                              only they meet
tests/session.rs              the phases, the routing, the refusals, the
                              enrolment commands, the secrets claim
tests/live_session.rs         #[ignore]d: the defaulted constructor
                              against a real server, naming no crate but
                              keepclone-core
```
