# Client Architecture

How the Flutter client is built. **The sync model is not described here** —
it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with the
reasoning in [`doc/adr/`](../../doc/adr/README.md). Read that first; this
covers only what is local to the client.

> See [`doc/history/architecture-v1.md`](../../doc/history/architecture-v1.md)
> for the original brief this was built from, and
> [`doc/roadmap/`](../../doc/roadmap/ROADMAP.md) for what is still open here
> — the client tasks are the ones carrying `components: frontend`.

## What this is

An offline-first notes app (a Google Keep-style clone), built as an
**architecture prototype**: the goal was a clean, extensible foundation for
multi-device sync and conflict resolution later, not a feature-complete
app yet. See [`doc/prototype.md`](../../doc/prototype.md) for the product
roadmap and what's still missing.

## Layers

```
lib/
  main.dart       entry point
  app.dart        composition root: wiring, the auth gate
  core/           shared plumbing: the Module interface, logging, http,
                  theme, util, crypto, app lifecycle
  database/       AppDatabase and the migration history
  notes/          data/ domain/ presentation/  (notes, labels, editor)
  auth/           data/ domain/ presentation/
  settings/       data/ domain/ presentation/  (the account's pointers
                  and settings, and this device's own preferences)
  sync/           data/ domain/ presentation/  (one banner; the rest is
                  infrastructure)
```

**Feature-first, matching the backend's package-by-feature layout.** Within a
module, dependencies point inward: `presentation -> domain -> data`, and
nothing in `data/` or `domain/` imports Flutter widgets.

**Each feature is a module that wires itself**
([ADR-0022](../../doc/adr/0022-features-are-modules.md)). One class per
feature builds its own parts, takes what it needs from other modules as
constructor arguments, publishes its API as a list of `providers`, and
disposes what it built. `app.dart` constructs the modules in dependency
order, flattens their providers into one `MultiProvider`, and disposes
them — it wires, it does not implement.

`core/module.dart` holds the interface. There are four modules, constructed
in dependency order in `app.dart`: `settings/settings_module.dart` first,
because the other three read the account's pointers through it; then
`notes/notes_module.dart`; then `auth/auth_module.dart`, which owns the
session's authenticated clients and the single reaction to a refused token;
then `sync/sync_module.dart`, which moved the flush timer out of `app.dart`
and takes its client factory from auth.

**A table definition lives with the domain that owns it**, not in a schema
folder: `notes/data/notes_table.dart`, `sync/data/record_snapshots_table.dart`.
You navigate by feature, so the schema for a feature should be where you are
already looking — `Documents` sitting three folders from `Note` was a real
obstacle, not a hypothetical one.

`database/app_database.dart` is the exception and is a composition root, like
`main.dart`: it imports every table because the schema genuinely is one
artifact, with one `schemaVersion` and one ordered `MigrationStrategy`. Note
that Drift routes all runtime access through the generated `AppDatabase`
(`_db.notes`, `NotesCompanion`), so repositories import *it* rather than the
table files -- moving a table changes where you read the schema, not who
depends on it.

## The service layer

A feature is `presentation → service → data`
([ADR-0022](../../doc/adr/0022-features-are-modules.md)'s 2026-08-10
revision). **The service holds the business rules and owns the transaction
boundary; the repository holds rows and queries and does not leave its
feature.** There are four — `NoteService`, `LabelService`, `SettingsService`
and `DeviceNameService` — and a module publishes only its service, so no
repository is reachable from a widget.

**A slice has a fourth part where it touches the wire: its `RecordHandler`**
([ADR-0023](../../doc/adr/0023-records-route-to-their-domain.md)). It is the
only class in the feature that knows a record exists — what the kind is
called, where the record lives, how its payload turns into JSON — and the
service declares how a record of that kind is applied and assembled by
binding both onto it in one call. The module builds it, registers it and
holds the closure that unbinds it. See Sync, below.

The reason is not tidiness. **A change and the promise to sync it have to
commit together** ([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)),
and before this layer existed that was an unwritten convention five
repositories each happened to remember: a caller that forgot lost the edit
silently, and no layer existed that could see both the write and its
publication. Now exactly one kind of class opens transactions, and it is the
same kind that says a record is owed.

`core/transactor.dart` is what it opens them with. `Transactor.run` is one
method backed by `AppDatabase.transaction`, injected so a service never
imports the database — business logic that can reach `AppDatabase` can reach
every table in the app — and so a test can prove a rollback without owning a
database. `DatabaseTransactor` also marks its zone, which is how code several
calls further down can tell that a transaction is open; `RecordGateway`
reads that marker and refuses to mark a record dirty outside one.

`NoteService` covers notes *and* documents. The two domains stay separate
locally (see below), but they travel as one record
([ADR-0011](../../doc/adr/0011-one-snapshot-per-note.md)), so no caller wants
one without the other and there is nothing for a second service to own.
`AuthService` predates the layer and is not one of the four: it owns the
session and the keyring rather than a table.

**One service holds another, once.** `LabelService` takes `NoteService`,
because purging a label strips its id from every note carrying it and that
is a note write. It calls `NoteService.touch`, the funnel's entry for a
change that happened in another table — the same one `addLabel` and
`removeLabel` use — inside the transaction the purge opens, so the marker,
the `note_labels` deletions and every touch commit together and the note
domain decides what a touched note owes the account. Open-coding that in the
labels domain meant re-deciding it:
the funnel queues only when a row actually changed, and `note_labels` has no
foreign key, so a row can name a note that no longer exists — which the
labels domain queued a record for, and there was nothing to assemble. The
dependency runs one way — nothing in the note domain holds a `LabelService`
— which is why `NotesModule` can build one before the other and no binding
is needed.

## Two domains, one document editor — locally only

Two things happen when you open a note, kept deliberately separate **in the
client**:

- **Note domain** — title, pinned, archived, labels, rank, timestamps.
  Simple state, lives in the `notes` table.
- **Document domain** — the rich content, owned by
  [AppFlowy Editor](https://github.com/AppFlowy-IO/appflowy-editor). We
  don't reimplement a document model; `documents.content_json` just
  stores whatever `Document.toJson()` produces.

They're joined by `noteId`, and locally a change to one never implies a
change to the other — pinning a note doesn't touch the document, and typing
doesn't touch the note row. That separation is what keeps the notes list off
the document blobs and gives `EditorSession` a single thing to own.

> **This split does not exist on the wire.** A note syncs as *one* snapshot
> carrying both halves ([ADR-0011](../../doc/adr/0011-one-snapshot-per-note.md)).
> The apparent inconsistency is deliberate: it is the right boundary for UI
> and state, and the wrong one for a blind server, which would need a
> discriminator column purely to serve a distinction it is not supposed to
> have. Read ADR-0011 before "fixing" it in either direction.

### Why AppFlowy, and when to revisit it

Decided in [ADR-0006](../../doc/adr/0006-appflowy-editor-stays.md). AppFlowy
Editor is heavier than Google Keep's actual formatting needs (Keep offers
roughly h1/h2, bold, italic, underline, and clear-formatting). It was kept
anyway: it is already integrated and working, it covers the formatting Keep
has plus room to grow, and — importantly — the sync layer no longer depends
on it. Since what crosses the network is a snapshot the server never parses,
swapping editors later is a client-local migration, not a protocol change.

The thing most likely to force a re-evaluation is the checklist experience
(drag-to-reorder items, checked items graying out and sinking to the bottom).
Note that this is *not* a second kind of note: in Keep, checkboxes are a view
toggle over the same content, and inline formatting survives toggling them.
AppFlowy already ships todo-list nodes and is used this way by AppFlowy's own
app, so this is expected to be app-layer work — but if it fights us,
`super_editor` (finer per-line control) and `flutter_quill` (a Delta model
close to Keep's line-based one) are the alternatives worth spiking.

## EditorSession: the editor's lifetime, in one object

`EditorSession.open(noteId)` loads a note and its document and builds one
`EditorState` that lives exactly as long as the editor screen is open.
Two things fall out of this almost for free:

- **Undo/redo is session-scoped.** AppFlowy's `UndoManager` belongs to the
  `EditorState`, so closing a note and reopening it starts a fresh, empty
  history — no manual bookkeeping required.
- **One funnel.** Every keystroke flows through
  `EditorSession._onTransaction` → `NoteService.recordTransaction`,
  the single place that (a) overwrites the `documents` row and
  (b) marks the note dirty — in one transaction, so text can never
  end up safe on this device and unknown to every other. A future
  remote-accepted change would go through the same funnel.

### Closing an editor settles the note

`EditorSession.dispose` hands the note back to `NoteService.endSession`,
which settles it:

| The note | What closing does |
|---|---|
| created for this session, still holds nothing | **discarded**: trashed, and `discardedNotes` says so |
| a version waited out the session | that version becomes the note, the local text becomes a conflict copy |
| every note | its pending snapshot is taken now rather than on the timer |

**Discarding is trashing**, which is what Keep does: an empty new note is
created like any other and backing out of it puts it in the trash rather
than leaving it in the list, and the shell says `Empty note discarded`. It
needs no mechanism of its own for that reason — the trashed state syncs as
an ordinary snapshot, every device converges on it, and the retention window
drops it seven days later
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md)).

**Empty** means no title and no body text (`notes/domain/note_content.dart`).
Labels, pinning and archiving are not content, so a pinned, labelled note
with no words in it is still discarded — Keep's reading of the same
question.

Only a note the session created: `justCreated`, which only the notes list
can say, because it is what created the note. An existing note the user
emptied is an edit, and stays.

The discard runs **before** the commit on close, so what goes to the account
is the trashed note rather than an empty live one corrected a moment later.

**Whether the note holds anything is read from the database, not from the
editor.** The last keystroke's write has committed by then — the session
waits for it, see `EditorSession._track` — and a note kept or thrown away on
a stale reading is the one mistake this must not make. Nothing waits on the
settle itself: a failure is logged, and costs nothing, because the schedule
in `scheduled_snapshots` still owes whatever snapshot it missed.

### The document is owned; everything else is watched

The `EditorState` is the session's own — that is the point of the class. The
note and the label set are not: they come from `NoteService.watchNote(id)`
and `LabelService.watchIndex()`, and a mutator writes and waits for the row
to come back rather than patching what it just sent.

The version that patched is what this replaced, and it was wrong in the one
field the notes list sorts by: `updateTitle` stamped an `updatedAt` of its
own — a *different* time from the one `NoteRepository.update` wrote, and to
milliseconds where the column stores seconds — while the toggles did not
touch it at all. The screen and the list beside it disagreed about when the
note was last edited.

Watching costs an event-loop turn: after `await session.togglePinned()` the
pin is in the database and not yet on screen. It buys the changes a session
cannot make for itself — a label attached on the labels screen, a label
renamed by sync, a version pulled from the account — which used to arrive
only when something remembered to call a `reloadNote()` that no longer
exists.

Because drift re-runs a watched query on any write to the tables it reads,
`NoteRepository.watchNote` ends in `.distinct()`; without it, typing in one
note would redraw every other note's open editor.

"Exactly as long as the screen" is the intent, not something the types
enforce: `open()` is asynchronous and nothing cancels it, so a note popped
while it is still loading produces a session no screen is left to own.
`NoteEditorScreen._adoptSession` is where that is caught — it disposes such
a session on arrival, because it is the last code that will ever hold it.

### A live session is a writer, so sync waits for it

Decided in
[ADR-0030](../../doc/adr/0030-versions-arriving-under-a-live-editor.md).
What it replaced: `NoteService.applyRemote` wrote the `notes` and
`documents` rows underneath an open session, and the session's next
transaction wrote its in-memory document back over them — so whichever side
survived was decided by whether the user happened to type again, silently
either way.

The rule turns on what the note *owes*, not on what the screen is doing, and
"owes" means one thing: a row in `scheduled_snapshots`, which
`RecordGateway.hasPendingSnapshot` is how the note domain asks. Two notions
of dirty would eventually disagree, and the disagreement would be a lost
edit.

| The note | What happens to the arriving version |
|---|---|
| no session | its pending snapshot is flushed, then the version applies |
| session, nothing scheduled | applies, and the session reloads |
| session, scheduled edit | held until the session ends |

The first row is not about editors. A snapshot is assembled from the domain
tables when the edits stop, so between a change and its flush the edit
exists *only* there — and the outbox gate cannot help, because there is no
queued row for it to hold yet. Flushing before applying is what makes that
edit visible to the gate.

The third row is where the editor differs from everything else: it keeps
writing. Applying underneath it would be undone by the next keystroke, and
reloading it would delete text under a cursor, so the version waits in
`held_note_versions` — the payload itself, durably, because the pull cursor
has already moved past it.

**A held note is frozen in both directions**, which is the part that is easy
to leave out and expensive to leave out. A session goes on flushing every
five seconds of quiet, and each of those rows is assembled from tables that
provably exclude the held version — so releasing one overwrites, on the
server, the version this device chose to wait on. `SyncEngine._released`
asks `RecordGateway.isFrozen` first and leaves those rows queued. They are
not lost: when the session ends they leave the outbox with the conflict
copy.

When the session ends `NoteService.endSession` settles it, in **one
transaction whose internal order is the point**: the local text is read out
of the domain tables, the note's queued rows and pending snapshot are
withdrawn, the copy is written, and only then does the held version
overwrite the tables the local text came from. Anything less atomic either
loses that text or leaves a hold that makes a second copy at the next
launch. Keep-both itself belongs to the note domain, called from two places:
the gate, for a queued row, and the closing session, for a held one.

**A session that never closes is why the release also runs at launch.** A
killed process leaves the version durable and the session not, so
`releaseHeldVersions()` runs from the same post-frame callback as
`resumeScheduled()` and before it — releasing withdraws what the note owed,
so resuming afterwards finds nothing stale to take a snapshot of.

**Showing the arriving version means replacing the `EditorState`.**
AppFlowy's `Document` is final on it, so a new document is a new state; the
session swaps the field, re-subscribes its transaction listener and
notifies, and `AppFlowyEditor.didUpdateWidget` picks the new one up. The
undo history goes with it, which is honest — it described a document this
note no longer has. This only ever happens on the middle row of the table
above, so there is nothing of the user's in that history to lose.

## The note is one scrolling column, header to footer

`AppFlowyEditor` takes a `header` and a `footer`, and `PageBlockComponent`
renders them as the first and last items of the same scroll container that
holds the document's nodes. The editor screen uses both: the attention strip
and the title ride in the header, the note's labels in the footer. Nothing
of the note is outside the editor any more except the app bar and the
bottom strip.

**That is one decision, not two.** The labels belong under the body — that
is where Keep puts them and where the task that built this asked for them —
and once they are inside the editor's scroll container, a title pinned above
a body scrolling under it would leave the note in two independently moving
pieces. Keep scrolls the title away with the note too.

The consequence worth knowing: the header holds a `TextField`, inside a
scroll container AppFlowy owns. It works because `PageBlockComponent` wraps
both header and footer in `IgnoreEditorSelectionGesture`, so tapping the
title is not read as a gesture on the document.

**`NoteLabelChips` offers one gesture and no field.** Tapping any chip opens
the label-selection screen through `openLabelSelection` — the same function
the more menu calls, which is what makes "the same route" a fact rather than
a coincidence. There is no add-label box, because the editor already offers
two ways in (that screen, and the `#` picker below), and the chips carry no
delete handle, because removing one lives on the screen a tap opens and two
gestures on one small target is how a label gets removed by someone who
meant to look at it. An unlabelled note renders no strip at all; an empty
one inside the scroll container would be a permanent gap under every note.

## Typing `#` attaches a label

`HashtagLabelPicker` wraps the editor and offers labels while a `#label` is
being written. **Its state is derived, not tracked**: every time
`selectionNotifier` fires, `hashtagUnderCaret` recomputes the hashtag from
the document, and that single rule covers the whole feature —

- `labelHashtagAt` requires the `#` to open a word, so `C#` and `a#b` are
  prose and a second `#` starts nothing;
- typing on narrows the list, because the query is just the text behind the
  caret;
- a space, deleting the `#`, or moving the caret away closes it, because
  each of those makes the rule return null;
- **Escape closes it for free.** AppFlowy's `exitEditingCommand` sets
  `selection = null`, and this asks the selection. There is no second
  dismissal mechanism to keep in step with the first.

`selectionNotifier` is the right signal for the reason the markup toolbar
uses it: `EditorState.apply` ends by assigning the selection, and
`PropertyValueNotifier` fires on every assignment rather than only on a
change.

**The one piece of state it does keep is the dismissal**, and it exists
because completing leaves `#Work` behind with the caret at its end — a
perfectly good hashtag the recomputation would reopen on immediately. A
dismissal names the token it was made on (path and start offset), so
deleting the `#` and typing it again asks afresh.

**The card is placed a frame late, on purpose.** `selectionRects()` reads
render objects, which during the notifier callback still describe where the
caret was *before* the keystroke; placing the card from there puts it one
character behind the text it belongs to. So the recompute runs in a
post-frame callback, coalesced to once per frame.

**What is offered is `LabelIndex`'s to decide, not the widget's.**
`matching(query)` filters through `nameContains` — the fold `compareNames`
orders by and `namesMatch` compares by, extended to containment, because a
list filtered on raw lower case while sorted on the fold hides the entry
that typing the same text again would refuse to create. `nameToCreate`
answers with the typed text whenever no *active* label answers to it, which
is why the create row can sit above matches: with "Workout" on file, `#work`
offers `Create "work"` first and `Workout` under it. A trashed label
answering to the name is still offered for creation, because nothing else
can reach it and `LabelService.idForName` restores it with the notes it
carried.

**Completing is one method on `EditorSession`**, because the body saying
`#Wor` while the note carries "Work" is exactly the disagreement splitting
it across two callers would produce. It takes the hashtag *and where it
was*, rather than reading the caret, because a card outlives the frame that
opened it; if the paragraph has changed underneath, it writes nothing rather
than replacing text at offsets that now mean something else. Only the span
between the `#` and where the caret was is replaced, so completing from
inside a longer word keeps the tail.

AppFlowy's own `slashCommand` and `SelectionMenu` were not reusable: the
former returns false on mobile outright, and `SelectionMenuItem` models a
choice as a block insertion rather than as an edit plus a label.

## The editor's bottom bar, and its deliberate placeholders

`EditorBottomBar` is the frame the rest of the editor work hangs on: add,
colour, markup, undo, redo and more, left to right, with three bottom sheets
behind them. Most of what it offers does not exist yet — attachments and checkboxes
behind the plus, note colour behind the palette, search / copy / send behind
the more button — and each of those opens one plain
`showNotYetImplementedDialog` rather than being absent. **That is the
deliverable, not a shortcut**: the shape of the editor is decided once, and
each entry is wired by the task that builds its feature. Two entries lead
somewhere today: labels, to the existing labels screen, and delete.

**Each sheet returns the choice; the bar decides what a choice can do.**
`showAddToNoteSheet` and `showNoteActionsSheet` pop with an enum value the
way `showSortOrderSheet` pops with a sort order, so "which of these is built"
is one exhaustive `switch` in `_MoreButton` instead of five `Navigator` calls
spread through the sheet rows. When a feature lands, the compiler names the
place to wire it.

**Delete is the screen's, though the control is the bar's.** The bar reports
the choice through an `onDelete` callback and does none of it:
`NoteEditorScreen` trashes the note through `NoteService`, pops itself, and
says so on the app's own `ScaffoldMessenger` — the root one, so the notice
outlives the pop and lands over the list, which is where the user is by the
time they decide they did not mean it. Its undo is a `restore`, not an
unwind: it clears the stamp and queues a snapshot of its own, which is what
carries the undo to the other devices. Nothing asks for confirmation and
nothing waits for the server, because trashing is an ordinary edit
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md)); the
note leaves the list on its own, since the query the list watches excludes
trashed notes. Where it goes is "The trash is a screen of its own", below —
including what this same bar offers once the note is there.

**The palette sheet is empty on purpose.** Where the palette lives is settled
here; which colours it holds and where one is stored on the record is not.
Swatches that did nothing would prejudge that and would be the one
placeholder in this editor that looks like a working control.

**The app bar keeps pin and archive, and nothing else.** Undo, redo and
labels used to sit there and are now the bar's, because one screen offering
two controls for one action is worse than either alone. Undo and redo appear
as a pair once there is any history and are otherwise absent: `canRedo` is
only ever true directly after an undo, so showing each with its own stack
would shift the rest of the bar sideways on every undo and redo.

**Read-only reaches the bar too.** A note this device may not write hides
undo and redo — undoing writes the document back — and disables markup and
the more sheet's two writing entries, delete and labels. Trashing is one of
them because it queues the same snapshot a pin does, so offering it would
put a row behind the gate and make read-only a lie. Which entries those are
is `NoteAction`'s own property rather than a list the sheet keeps, since it
changes as each feature lands. The placeholders stay offered, because they
write nothing on any note. Markup is *disabled* rather than hidden, unlike
undo and redo:
those come and go with the history, while formatting is offered on every
note, so a greyed control is how the bar says "here, but not on this one".

The bar takes facts (`canUndo`, `lastEditedAt`, callbacks) rather than the
`EditorSession` that has them, so it can be driven from a widget test without
a session, a database and a sync module behind it. The more sheet's title is
`relativeTime` over the note's `updatedAt` — the same phrasing sync uses for
its last successful sync, so the app has one way of saying how long ago
something happened.

### The markup row is a peer of the bar, not a mode inside it

The underlined-A button replaces the bar with `MarkupToolbar`: H1, H2, Aa,
bold, italic, underline and clear formatting, scrolling horizontally, with a
close button pinned on the right that does not scroll — a control the user
has to scroll to in order to get back out is a trap.

**`NoteEditorScreen` chooses which of the two fills the strip.** The two rows
share the strip and nothing else, and the screen already holds the other half
of the decision: `readOnly`, resolved once at the top from
`attentionFor(status, noteId)`. Because the choice reads `_formatting &&
!readOnly`, a note frozen by sync *while the markup row is open* falls back
to the action bar rather than leaving live formatting controls over a
document that would refuse them.

**`TextMarkup` (`notes/domain/`) holds the rules; the widgets hold none.** It
wraps one `EditorState` and answers, per style, "is this on the selection"
and "apply it". It is built per frame from `session.editorState` and holds
nothing, which is what makes it correct when a version arriving from the
account replaces that state entirely. It is deliberately *not* on
`EditorSession`: that class owns a lifetime — open, watch, persist, dispose —
and seven more methods about text styling would be a second job in it.

Everything in the row is AppFlowy's own
([ADR-0006](../../doc/adr/0006-appflowy-editor-stays.md)):
`formatNode` with a `heading`/`paragraph` node type for the block styles,
`toggleAttribute` for the character styles, and `formatDelta` with `null`
values to clear them — null rather than `false` because `composeAttributes`
drops null keys, so the delta ends up with no mention of the style instead of
a stored `bold: false` it carries around forever. No node type and no
attribute is introduced here.

Three rules are ours rather than the editor's, and each is a decision:

- **Pressing the block style a line already has returns it to body**, so H1
  is a switch rather than a one-way door. AppFlowy's own heading control
  behaves this way.
- **A press that would change nothing writes nothing.** Every applied
  transaction is a stored document, a queued snapshot and a sync, so "Aa" on
  a paragraph must not queue a version of an unchanged note.
- **A button shows what pressing it would turn off.** Over a range that is
  "the whole selection carries it". Under a caret it is the pending toggle if
  there is one and otherwise the style of the character just before — the
  same rule `toggleAttribute` uses to decide what the press does, so the
  button and its effect can never disagree.

**The row lives outside the editor, and that is load-bearing.** AppFlowy's
keyboard service clears the selection when its focus node loses focus
(`keyboard_service_widget.dart`), so a control that took focus on tap would
format nothing at all. Material buttons do not request focus on a touch tap,
so this works — but it works by a property of Flutter's buttons rather than
by anything the toolbar does, which is why
`markup_toolbar_test.dart` mounts a real editor, focuses it, and taps a
button to keep the property honest.

The row rebuilds from `selectionNotifier` and `toggledStyleNotifier` merged.
The first is enough for most of it: `PropertyValueNotifier` fires on every
assignment rather than only on a change, and `EditorState.apply` ends by
assigning the selection — so every transaction redraws the row. The second is
for the caret case, where nothing about the document changed and the only
news is what the next keystroke will carry.

## The trash is a screen of its own

`TrashScreen` is pushed from the drawer the way settings and labels are, and
it is deliberately **not** a fourth `NotesView` beside active, archive and
label. Once it has its own app bar, no search field, no sort order, no column
toggle, no create button, its own card actions and its own tap, all it would
share with `NotesListScreen` is a grid and an empty state — and it would have
to carry a "which view am I" branch through every one of those.

**The banner states the rule once, and no card counts down.** Keep does the
same, and the alternative was a per-note deadline that needs a "time left"
formatter and changes on a screen nobody is watching. The number comes from
`SettingsService.current.trashWindow`, never a hard-coded seven days, so a
device that has pulled a longer window says the longer one — and the cubit
watches the settings stream, so a window changed on another device corrects
the sentence under an open screen. Dismissing it writes a `DevicePreferences`
key: it describes this installation, so it must not touch the settings record,
whose every write marks that record dirty. Unlike the theme it does **not**
survive signing out — what it states is the account's window, and the next
account has its own and has never been told it.

**Delete forever is a second trigger for a purge that already existed**
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md)). The tap
writes a `note_purge_requests` row and withdraws whatever the note still owed
the account; `NoteService.trashedPastWindow` then unions those ids with the
ones whose window elapsed, and sync — which cannot tell the two apart — issues
the same `DELETE /sync/records/{id}` on its next flush. The notes domain never
reaches for the transport, and sync never learns what made a note eligible.

Three consequences worth knowing:

- **A requested note is invisible but present.** It is out of `watchTrash()`
  by a `NOT IN` subquery — one watched query, so the card leaves the moment
  the row is written — out of `watchNotes()` because it is still trashed, and
  its row survives until the purge lands. That survival is the point: it is
  what leaves the request *owed* rather than lost when the device is offline.
  Anything counting notes has to expect it.
- **Emptying the trash is one `DELETE` per note.**
  `SyncEngine._purgeFinishedRecords` loops and forgets after each success, so
  a partial failure leaves the rest requested and retried on the next flush.
  Batching it into one call needs a server change.
- **The request is never pushed.** The alternative is a snapshot of a note
  whose content says to destroy it, and it buys nothing: a device too offline
  to issue the `DELETE` is too offline to push anything.

**A trashed note opens in the ordinary editor, read-only.** It learns that
from `Note.trashedAt` — the row the editor already watches — rather than from
a flag the trash screen passes in, so a note restored underneath an open
editor becomes editable with nothing having to say so. The bottom bar is
disabled entirely but for the more button, whose sheet is its own two entries
rather than the live note's list greyed out: in the trash there is nothing to
search, colour or label. Restoring or deleting forever from that sheet pops
the screen.

**Tapping the title or the body says why nothing happened**, over a
`Listener` rather than a `GestureDetector`. A read-only `AppFlowyEditor`
still handles taps to move the caret and select text, so a gesture detector
wrapped around it would lose the arena to the editor's own recognisers, and
absorbing the pointer instead would win the tap and take scrolling and
selection with it. A listener never enters the arena at all, so both happen.
It compares the up position against the down one so a scroll is not announced
as a tap. The notice offers **Restore** and, unlike the sheet's, leaves the
user in the editor: they tapped the note to edit it, and it is now a note
they may edit.

## Persistence (Drift / SQLite)

| Table | Purpose |
|---|---|
| `notes` | Note-domain state |
| `documents` | Document-domain state (one row per note) |
| `held_note_versions` | versions waiting for an editor to close |
| `labels` | the account's labels: one row per entry, four states |
| `note_labels` | which labels a note carries, one row per pair |
| `note_purge_requests` | notes the user asked to be rid of now, until the delete lands |
| `settings` | one row: where the labels and devices records live, and the account's two settings |
| `record_snapshots` | the outgoing sync queue, for records of every kind |
| `record_heads` | where each record currently is on the server, and its kind |
| `applied_record_formats` | what an applied version declared, where it declared anything |
| `scheduled_snapshots` | records whose next snapshot has not been taken yet |
| `pending_snapshot_purges` | server-side versions waiting to be purged |
| `quarantined_records` | versions this device pulled and could not apply |
| `key_value` | device id, the theme, whether the trash banner was read, and the persisted pull cursor |

The first seven are the **domain tables**: the account's own content, written
through the feature services and read by the UI. The seven below them
are sync's bookkeeping.

`note_purge_requests` is a domain table for the same reason
`held_note_versions` is: *which notes this domain has finished with* is a
notes rule, and sync only asks for the answer
([ADR-0023](../../doc/adr/0023-records-route-to-their-domain.md)). It is a
table rather than a column on `notes` because `NoteRepository.replace` writes
the whole row from an arriving snapshot, so a version a sibling pushed for a
requested note would silently clear the column and lose the request.

`held_note_versions` sits with the domain tables rather than with sync's,
and that placement is the decision: *when* a version waits is the note
domain's rule, not the wire's ("A live session is a writer", above).
`quarantined_records` sits on the other side of that line for the mirror
reason: at the decode boundary a record has no known kind — it is inside the
payload that would not open — so there is no domain to hand it to
([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md) §6).

**The two holds are not one hold**, however alike the tables look.
`held_note_versions` holds what must not be applied *yet* and keeps one row
per note; `quarantined_records` holds what **cannot** be applied and keeps
one row per version, because a merged kind's intermediate version can carry
entries its successor does not. An editor closing releases the first; a
repair — a keyring, an upgrade — releases the second. They share exactly one
thing, the outbox freeze, and sharing a release rule between them would be a
bug.

`## Sync` states which way the relationship runs —
the domain tables are what a snapshot is built *from*.

One queue, not several: a note syncs as a single snapshot, so queueing it in
halves would only invite the halves to disagree — and the label set and
settings ride the same queue, tagged with their kind. That tag is local
only; nothing on the wire says what a record holds.

`labels` exists because a label can outlive its notes: Keep lets you create
an empty one, rename it and delete it, none of which a list derived from
notes can express. **Rows are never deleted from it.** A label leaves through
its state, because the labels record merges by union on arrival and any
device holding an older copy would otherwise resurrect it.

`record_heads` is one row per record — the `seq` and change id of the newest
version this device knows the server holds, and the record's kind — written
from both directions, for every kind. It answers two questions. Per row, it
is what a queued row's `parentChangeId` is compared against
([ADR-0027](../../doc/adr/0027-fork-detection-and-resolution.md)). Read as a
*set*, it is the records this device knows the account had, which is the only
thing a rejoining device can subtract a complete re-read of the log from to
find what was deleted while it was gone
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md)) — and
that is what the `kind` column is for, since a deletion found that way has no
tombstone and therefore nothing else to say whom to ask about it.

It looks like `pending_snapshot_purges` and is not: that one has a row per
*superseded* version and only for the two kinds that keep no history, this
one has a row per record and nothing is ever owed on it. Folding them
together would still mean a filter in the purge query and a pruning rule to
stop note heads accumulating forever.

`applied_record_formats` is the other row-per-record table, and it is sparse
where `record_heads` is not: it exists only for records whose newest applied
version said something this build could not fully act on — a `min_write`
above what its decoders support, or fields the owning domain did not
understand ([ADR-0026](../../doc/adr/0026-payload-format-versioning.md)). A
version that says neither deletes the row rather than writing an empty one,
so "there is a row" stays a fact. `min_write` is kept as the number the
writer declared rather than as a frozen flag, which is what lets an app
upgrade lift the freeze by comparison instead of by the record arriving
again.

`pending_snapshot_purges` is the memory that makes purge-on-push possible.
Labels and settings keep only their newest version, so the client needs the
predecessor's `seq` — knowledge only it has, arriving in a push ack or on a
pull. A row is removed once the purge it describes has succeeded, so a purge
attempted while offline is simply retried. It holds no content, which is what
separates it from `record_snapshots`: one is what this device owes the server,
the other is what it owes the server a *delete* of.

`scheduled_snapshots` is the third of that family, and the one that is not
about the server at all: it is what this device still owes *itself* a
snapshot of. `SnapshotQueue` buffers a record marked dirty in memory until
the debounce window closes, and a process the system kills takes that buffer
with it — so the dirty record is written down (id and kind, no content) and
deleted in the same transaction that writes the queue row. Whatever is left
there at the next launch is exactly what the last process never got to take,
and `resumeScheduled()` takes it, which is the only reason a note typed
seconds before the app died reaches the server at all
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)).

The row is written **in the caller's transaction**, which is why
`RecordGateway.markDirty` returns a future the services await inside their
own `Transactor.run` block: a change and the promise to sync it commit
together, or neither does. Drift resolves a statement through the current
zone, so nothing is handed to the queue to make that work — the service only
has to open the transaction. It is a rail rather than a convention:
`markDirty` reads `Transactor.inTransaction` and refuses outside one, because
the failure it prevents is silent.

**The record abstraction stops at the wire.** These are real tables with real
columns, and feature work never sees a record — that view exists only in the
sync layer, where the server must not understand anything
([ADR-0018](../../doc/adr/0018-records-on-the-wire.md)). A note syncs as one
record; the whole label set syncs as another.

Notes reference labels **by id**, through `note_labels`, so renaming one is a
single small write rather than a rewrite of every note carrying it. The array
a snapshot carries is a wire format and stops there: locally the relation is
a relation, which is what makes "every note carrying this label" an indexed
query rather than a pass over every note decoding JSON. SQLite can query a
JSON array — `json_each` is a table-valued function — but it cannot index
one, so the column version was a scan with no way out of it.

A note's labels are a **set**: nothing stores an order, because label order
is a display rule rather than data. `LabelIndex` applies it — every list of
labels it hands out is already sorted by name, so the drawer, the labels
page, a note's card and the editor all say nothing about ordering and cannot
disagree about it.

That sort goes through `core/util/name_order.dart`, which folds case **and
accents** before comparing. Dart's `compareTo` works on UTF-16 code units, so
every accented letter lands after `z` — "Ärzte" past "Zoo", which is wrong in
German and obvious on screen. Folding gives DIN 5007-1 order (ä as a, ß as
ss). It is not locale-aware: Swedish sorts ä after z deliberately, and this
gets that wrong. Proper collation needs ICU, which Dart's `intl` does not
ship.

**The same fold decides whether two names are the same name**, through
`namesMatch` beside the comparator. Ordering and equality that disagree are
worse than either being wrong: matching on `toLowerCase()` while sorting on
the fold left "Strasse" and "Straße" side by side in the list and counted as
two labels, so typing one minted a second id. `namesMatch` is what
`LabelIndex.findByName` answers with — the lookup that decides whether a
typed name reuses an existing label — and what `LabelService` groups by when
it collapses duplicates arriving from another device. It is not
`compareNames(a, b) == 0`, which breaks a fold tie with the originals so the
order stays total and therefore separates exactly that pair.

That collapse is also the migration: an account already holding both
spellings, created when equality was case-only, aliases one into the other
on the next labels record it applies, because the pass reads the whole label
set rather than the entries the record brought.

What a snapshot encodes is sorted by id, so a note whose labels
did not change encodes identically every time and no history diff shows an
edit nobody made. An id always resolves —
through an alias for merged labels, to a marker for purged ones — so every
label comparison goes through `LabelIndex`, an immutable snapshot of the
label set with synchronous `resolve()`. Skipping it does not crash; it
silently mismatches, which is worse.

That is why label filtering is **not** in `NoteRepository`: deciding whether
a note's raw ids mean the label being filtered on needs the label set, so
`NotesListCubit` watches both and joins them. The index reaches the UI
anyway, because rendering a note's chips needs it too.

There is one schema version. Earlier upgrade steps described shapes no
installation ever shipped, so with no production data to preserve they were
folded into the initial schema — matching the backend, which carries a single
`V1__init.sql` for the same reason.

`record_snapshots` is an **outbox**: a row is deleted once the server has
acked it, so every row still there is one this device owes the server. It is
not a local copy of the account's history — nothing reads a delivered row,
and a local mirror could not converge anyway, because a version-level purge
writes no tombstone and pull is a forward-only scan
([ADR-0021](../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md)).
The history that matters lives on the server
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)), and the
mirror that matters locally is the domain tables above.

Deleting *after* the ack rather than before is what makes that safe: a lost
ack leaves the row queued, and the resend is deduplicated server-side on
`client_change_id`. Only the rows the ack **named** are deleted: a push is
atomic per record, so part of one can come back refused
([ADR-0028](../../doc/adr/0028-outbox-gate.md)).

The table carries the row's status as `hold_reason`, null while the row may
go out. It is one nullable column rather than a status beside a reason
because the two could disagree, and a held row's whole status is which fact
holds it; `error_type` beside it keeps the server's code for a refusal, and
nothing else — never a message, which could quote the payload.

One deliberate performance detail: the queue coalesces rapid keystrokes on
the same note into a single row (debounced 5s, flushed immediately when a
dirty note is closed, and flushed again as the app leaves the foreground),
while the domain tables still update on *every* transaction. In testing, 44
keystrokes queued as exactly 1 sync row.
Coalescing is simply "keep the newest snapshot", since that's what gets
queued. The close-triggered flush is what makes a retained version
meaningful rather than arbitrary
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)).

That coalescing buffer is also the one place an edit exists nowhere else,
which is what `scheduled_snapshots` and `SnapshotQueue.resumeScheduled()`
answer for. The lifecycle half is `OnLeavingForeground` in
`core/lifecycle/`: a small widget that turns the app leaving the screen into
a callback, so `app.dart` wires the exit in one line rather than growing a
`WidgetsBindingObserver` of its own
([ADR-0022](../../doc/adr/0022-features-are-modules.md)). It sits inside
`App` because what it calls is `SyncModule.deliverOnTheWayOut`, and the sync
module is only reachable there.

**It listens on `hidden`, not on `paused`.** `AppLifecycleState.paused` is
only ever entered on iOS and Android and `detached` only there and on the
web, so an observer built on either is silently dead on desktop. `hidden` is
the state every platform reaches — an app about to be paused on mobile, a
minimized window on desktop, a hidden tab on the web — and Flutter
synthesizes it on the way to the others so that a cross-platform handler can
be written once. A desktop window closing passes through none of them, so
`didRequestAppExit` covers that separately; it is the only exit the app can
*await* rather than merely start, and it never answers `cancel`, because a
window that will not shut is worse than a lost edit. Everywhere else the
callback is started and not awaited, and it can fire more than once for one
exit, so what hangs off it has to be safe to call again.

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
([ADR-0028](../../doc/adr/0028-outbox-gate.md) §7).

## Sync

The protocol, the cursor rules and the conflict model are in the root
[`doc/architecture.md`](../../doc/architecture.md). What's client-specific:

```
SyncEngine.flush()
  -> replay quarantined_records    retry what earlier passes could not apply
  -> SyncTransport.pull(cursor)    drain first, then
  -> gate the outbox               release a record's rows, or hold them
  -> SyncTransport.push(snapshots) ack names what it stored and what it refused
  -> advance and persist the cursor
```

**The domain tables are primary, and the client keeps no local change log.**
`notes`, `documents`, `labels` and `settings` are written through their
services; a snapshot is assembled *from* those rows at flush time, never
the other way round. History lives on the server
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)), so there
is nothing local to replay — a pulled record is applied and discarded.

**Pull before push is load-bearing, not tidiness.** A device that hasn't
caught up ships a stale body inside its next metadata write and reverts
someone else's typing.

**What cannot be applied is held, and the replay is why it comes first.**
A version that would not open, or opened and could not be read, goes into
`quarantined_records` keyed by `seq`
([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md)), and
every flush walks that ledger before it pulls, so a repair lands ahead of the
versions that follow it. A record's chain stops at its first failure: the
versions after it stay held even where they would apply on their own, because
putting a later state on a record whose earlier one is missing drops entries
for a kind that merges. Every retry is one `SyncTransport.reopen` and no
network, which is what makes retrying on every flush the cheap answer to
"which event changed the answer".

**Every payload declares which generation wrote it, and the reader acts on
that rather than on hope**
([ADR-0026](../../doc/adr/0026-payload-format-versioning.md)).
`PayloadFormat` reads `format`, `min_read` and `min_write` out of the
envelope — required on every payload, so a missing one is `malformed-envelope`
and is held — and `rungFor` compares them against the generation the *kind's*
decoders were written for, which each `RecordHandler` declares. `RecordGateway`
resolves the rung before the domain is asked anything, because the rung is
what says whether asking is safe. Three of the four apply; the fourth throws
`newer-payload-generation`, which is an ordinary `UnreadableRecord` and so
lands in the same ledger, retried on every flush and released by the upgrade
that raises the number it was compared against.

**What the two degraded rungs cost is paid on the way out, not on the way
in.** `SyncEngine` writes what each applied version declared into
`applied_record_formats` — a sparse table, a row only where there is
something to remember. It keeps two things with one lifetime: the `min_write`
the writer set, which `_frozenRecords` compares against this build to hold a
read-only record's queued rows back, and the payload fields the owning domain
did not understand, which `SnapshotQueue` merges back into the next payload it
assembles for that record. That merge is where the round-trip rule actually
happens, and its order is the precedence: carried fields first, the domain's
payload over them, the stamp over both. Which fields are "not understood" is
answered against each handler's `payloadFields` rather than by diffing what
this build would assemble — a note out of the trash carries no `trashed_at`,
and a diff would put it back.

**A hold is retried forever, and nothing is dropped.** A payload from a
record type this build has never heard of is indistinguishable from one a
release next month will understand, so there is no rule that could safely
discard either; the accepted cost is a ledger that can grow, and the
mitigation is that its depth is readable (`SyncModule.quarantineDepth`).
What is reported about a held version — through `SyncModule.quarantinedRecords`
— names the record, the `seq`, the kind, the failing app version and a
constant naming the failure. Never a message: `FormatException` prints its
`source`, and `parseRecordTime` puts the field it choked on into its
`message`, so the obvious implementation copies note text into a bug report.

**Pull before push is not enough on its own**, which is why the push path
gates its own rows
([ADR-0027](../../doc/adr/0027-fork-detection-and-resolution.md)). A queued
row is a payload frozen at flush time; a pull landing afterwards updates the
domain tables and leaves that row exactly as it was. So every row records
`parentChangeId` — the change id of the version its edit started from,
mirrored into the payload for siblings — and every applied or acked version
updates `record_heads`. A row whose parent is neither one of this device's
own queued change ids nor the record's head is a fork, and
`RecordGateway.resolveFork` hands it to the domain that owns its kind.

**Resolution is per record, and that is the part worth reading twice.** An
offline stretch leaves a *chain* of rows for one note, each following the
one before it, so only the chain's first row is a fork by the rule above —
and pushing the rest would put the local branch on the account's note
regardless. The gate therefore holds the whole branch together and hands the
domain its newest payload. For notes that payload becomes a conflict copy: a
new record, a root, carrying `forkedFrom` and a `Conflicted copy:` title,
queued in the branch's place. The merged kinds re-assemble instead — their
apply already merged the account's entries in, so a fresh payload *is* the
resolution — and settings pushes as it stands.

**One notice covers every copy this device makes without asking.**
`NoteService.copyNotices` carries a `NoteCopyNotice`: which cause — a note
edited in two places, or notes restored after the account deleted them while
this device was signed out — and the copies it produced. The notes list shows
it as a `SnackBar`, offering "Open copy" only when there is a single one to
open, and it counts rather than repeating itself, because a rejoining device
settles every note it owes in one pass.

**Every one of those checks is the same seam now**: `SyncEngine._gate`, run
between the pull and the push, which reads the whole outbox and answers per
record with one of five reasons or with nothing
([ADR-0028](../../doc/adr/0028-outbox-gate.md)) —

- `frozen-by-quarantine`, from the quarantine ledger: the record has a
  version this device could not read. A queued snapshot was assembled from
  domain tables that provably exclude it, so pushing it overwrites content
  this device knows about
  ([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md)
  §2).
- `frozen-by-owning-domain`, from the domain that owns the kind
  (`RecordGateway.isFrozen` → `RecordHandler.isFrozen`, a virtual
  defaulting to false): it is holding a version it read perfectly well.
  Today that is a note with a live editor and an unassembled edit
  ([ADR-0030](../../doc/adr/0030-versions-arriving-under-a-live-editor.md)).
- `needs-a-newer-writer`, from `applied_record_formats`: the record's newest
  version asked for a writer this build is not
  ([ADR-0026](../../doc/adr/0026-payload-format-versioning.md)).
- `conflict`, from the fork rule above. Written down *before* the domain is
  asked to resolve it, so a resolution that fails leaves a row saying why it
  stayed rather than one that looks queued and is silently re-examined every
  five seconds.
- `rejected-permanently`, from the server: the rows a push's `rejected` list
  named, or — from a server that refuses the whole request rather than
  answering per record — the batch that provoked it.

The first four are recomputed on every pass, so nothing has to remember
that a hold cleared. The fifth is not, and its two ways out are the
supersede rule (a newer version of the record is delivered, which makes the
held row redundant, since a snapshot is the whole record) and
`SyncModule.retryHeldRecord`, which drops the record's held rows and marks
it dirty so the next flush assembles it again from the domain tables.
`SyncModule.heldOutboxDepth` and `heldOutboxRows` are the read paths the
sync status is built on ("What sync says about itself", below); like the
quarantine's, the detail type has no field that could carry a payload.

**The first two freeze the record the same way and are not the same fact**,
which is why one word became two. The gate asks the quarantine first and
the domain only if it has not answered, so a record that is both broken and
open in an editor records the quarantine — the remedy outranks the
reassurance. And `frozen-by-owning-domain` is the one hold nothing has gone
wrong about: it is filtered out of everything the shell derives (see
"What sync says about itself"), leaving the row where it belongs, inside
the pending count, as an edit that is waiting.

**The domain hold stays where it is.** The table
(`notes/data/held_note_versions_table.dart`), the write
(`NoteService.holdIfEditing`) and the release (`NoteService.endSession`)
are the notes slice's; sync stores none of it and asks a yes/no question
through [ADR-0023](../../doc/adr/0023-records-route-to-their-domain.md)'s
routing seam, at gate time rather than by subscription, because the gate is
about to send bytes and needs an answer true at that instant.

**The pull position is auth's to drop, not sync's.** `AuthService.enrol` is
the only place that can tell a device rejoining an account it was signed out
of from an ordinary restart — a restart goes through `restore()` and never
reaches it — so it is where the cursor row is deleted, through
`LocalAccountData` rather than by reaching into sync's table. Why the log has
to be re-read at all is in the root
[`doc/architecture.md`](../../doc/architecture.md). What is client-shaped is
what enrolment does about work this device never delivered — anything in
`record_snapshots` or `scheduled_snapshots`: it writes a mark
(`rejoin_reconciliation` in `key_value`) and drops the position anyway. The
mark is durable because the pass it asks for may be finished by a later
flush, or a later launch, than the one that started it. Its value is the
account it was written for, so a mark that somehow outlived the wipe an
account switch performs names an account the database is no longer bound to
and is ignored — enrolment elsewhere empties every table first, but this pass
re-creates notes and hands them to the push, which is not a thing to do on a
probability.

**`RejoinReconciler` is the pass, and `SyncEngine` runs it between the pull
and the push.** Three things around it are load-bearing and none of them is
in the reconciler:

- Everything owed is assembled first (`RecordGateway.flushAll`), so the
  branch being classified is entirely in the outbox rather than partly in
  the debounce buffer.
- `_pullAll` starts at zero while the mark stands, and reports whether it
  *drained* — an empty page, not the cursor-did-not-advance rail. A re-read
  resumed halfway would hand the pass a log it had only seen the end of, and
  a pass on a partial reading would call every record it had not reached
  deleted. Until one reaches the end the flush returns without pushing.
- `_applyAll` skips what the re-read would destroy: a version at or below its
  record's head, and a tombstone for a record with rows still in the outbox.
  The first would overwrite an undelivered edit in the domain tables; the
  second would drop that edit's row along with the record, before anything
  could keep it as a note of its own.

The reconciler itself only subtracts: the records `record_heads` says the
account had, minus the records the re-read delivered, is what the account has
deleted. Most of those carry nothing — they are notes this device had only
read — and the ones that carry a branch are the edits it never delivered.

What that costs is the domain's to say. `RecordHandler.resolveDeleted` is
handed the record and its branch, if any, and returns the records it is
finished with; sync drops exactly those and leaves the rest alone. Its
default keeps nothing and names nothing, which is why a labels record missing
from the log is not deleted — only a note is ever dropped outright, and a
merged set the account has moved past is republished
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md),
[ADR-0027](../../doc/adr/0027-fork-detection-and-resolution.md) §3).

**When the loop runs is a decision, not an accident**
([ADR-0021](../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md)).
There is no background sync: the client syncs while it is open, plus one
best-effort push as it leaves the foreground, so a note written just before
the app closes usually reaches the server rather than waiting for the next
launch. Best-effort means exactly that — when the platform's grace window
closes first, the queue rows stay intact and go out next time.

Both halves of that exit are built, and both are one method:
`SyncModule.deliverOnTheWayOut` flushes the queue and then asks the
scheduler to sync. The order is load-bearing rather than incidental — the
flush makes queue rows and the push reads them, so a push that ran first
would carry the previous version. The flush happens even with nobody signed
in, because durability does not depend on there being a session; only the
push is skipped. A schedule the process never got to take is still resumed
at the next launch, which is what covers the exits nothing is told about.

**One of the two exits actually waits.** `hidden` is the platform telling
the app it is going, so the attempt is started and never awaited — nothing
may delay the app leaving. `didRequestAppExit`, the desktop close button, is
the platform *asking*, and `OnLeavingForeground` awaits it. So the exit push
is bounded by a two-second timeout there: `ApiClient` sets no request
timeout of its own, and an unbounded wait would turn a server that accepts a
connection and then says nothing into a window that will not close. A
timed-out attempt reports `SyncSkipReason.timedOut` rather than a failure —
the flush it started may still be running, and a queue row is forgotten only
on the server's acknowledgement, so nothing is lost either way.

**Two components own the loop, and `app.dart` owns neither.**

- **`SyncScheduler`** (`sync/domain/`) says *when* a flush runs, next to the
  engine that says what one does. It holds the interval, the timer, the
  in-flight guard, the preconditions and the policy for a failed sync, and
  builds nothing: every dependency arrives through its constructor, which
  is what lets it be tested without a widget tree or a network.
- **`SyncModule`** (`sync/`) is the feature's module. It is the only place
  the per-session stack is assembled — `ApiClient` → `SyncApiClient` →
  `Aead1SyncCodec` → `HttpSyncTransport` → `SyncEngine` — and the only
  place sync names what it needs from elsewhere. It publishes `syncNow()`
  and a stream of outcomes; `SyncEngine` is deliberately *not* on the
  provider context, because a caller reaching it directly walks around the
  in-flight guard.

**The preconditions arrive as a value, not a poll.** The module derives a
`SyncActivation` from `AuthService.session`: a session *and* a keyring
produce `SyncActive`, carrying the engine and the hook that releases it;
either one going produces `SyncSuspended`. The scheduler subscribes, so a
suspension stops the loop entirely rather than leaving it to discover a
missing session per tick. The preconditions are then explicit — a session, a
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

**What a failure *is* lives apart from what is reported about it.**
`classifySyncFailure` answers the first — unreachable, temporary,
permanent, update-required, a refused session, or a defect — and both
`SyncEngine` and `SyncScheduler` ask it: the engine to decide whether to
hold the rows a push carried, the scheduler to decide what to publish. Two
classifiers would have drifted, and the drift would be an outbox replaying
a batch the user was told was refused
([ADR-0028](../../doc/adr/0028-outbox-gate.md) §3).

**A 401 is the one that cannot be read off a status code.** What it means
depends on which kind of client sent it, and only the API boundary knows
that (see Auth): it raises `SessionRejected`, which the classifier reports
as `SyncSessionRejected` and does not act on — the session has already
ended, and the scheduler stops because the session went null. The outcome
exists so a user who pressed "Sync now" is told why nothing happened. It is
named for the *session* because two other refusals share this classifier
and neither is this one: content the server will never accept is
`SyncRejected`, with the rows it named already held, and a client below the
API floor is `SyncUpdateRequired`, which blames no row. The permanent class
is listed rather than taken as "any 4xx", because the rest of that class
says something else entirely: a 404 is the wrong address and a 429 is "not
now".

**Below the floor, the loop stops rather than retrying.**
`ApiClient` puts `Keepclone-Api-Version` on every request, and a server that
answers **426** has said something no later tick can change
([ADR-0029](../../doc/adr/0029-api-version-negotiation.md) §4). So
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
`outcomes` (see "What sync says about itself"). The module holds the
`SnapshotQueue` for the first of those, and it is the one dependency it has
that is not per-session: the queue outlives every session, because what it
holds has to survive signing out and back in.

`HttpSyncTransport` talks to the real backend; `MockSyncTransport` remains
for tests. Swapping the real one in required no change to `SyncEngine` or
the repositories, which is what the abstraction was for.

**Content leaves the device sealed, inside an envelope**
(`{"v":1,"enc":"aead-1",…}`, see `SyncCodec`), and the record id is bound
into the seal — which is why `encode` and `decode` take one
([ADR-0005](../../doc/adr/0005-end-to-end-encryption-is-always-on.md); the
keys themselves are under "Keys" below). Having the envelope from the start
is why turning encryption on stayed a client-only change. A payload the
codec cannot open crosses the boundary as `UnreadableContent` rather than
being dropped: dropping stalls nothing, but the cursor moves past it either
way, so it was lost for good
([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md)).
`SyncTransport.reopen` is the other half of that — the retry hands an
envelope the quarantine kept back to the transport, because opening one is
the transport's job and this device may have acquired the key since.

**Every record crosses through one gateway, in both directions**
([ADR-0023](../../doc/adr/0023-records-route-to-their-domain.md)).
`sync/domain/record_gateway.dart` holds the registry; each feature registers
one `RecordHandler` for the kind it owns, and that handler is the only class
in the feature that knows a record exists. A record lands through the same
service the UI writes through, so adding a field to a note is one file's work
rather than two that do not import each other.

![The record gateway: one feature slice, one crossing](record-gateway.svg)

Four slices exist — notes, labels, settings, devices — and each is this
picture with its own names.

**Outbound.** A service writes through its repository and calls
`markDirty()` in the same transaction. That writes a dirty row — record id
and kind, no content — and nothing else; nothing is on the wire yet. When
the edits stop, or at the next launch for a row the last process left
behind, the gateway asks the handler for the record; the handler asks the
service for the payload it bound, turns it into JSON, and the result becomes
an outbox row. Assembling then rather than at `markDirty` is what coalesces
a burst of edits into one record
([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)).

**Inbound.** `SyncEngine` hands a pulled record to the gateway, which reads
the kind out of the payload and looks up the handler registered for it. The
handler turns JSON into the domain's own payload type and calls the apply
the service bound, which writes through its repository. The whole apply is
one transaction, so a record either lands or does not — including the two
reactions a handler may have to its own addressing, which are the only places
applying a record queues one.

**Reading and writing fail differently, and that line is drawn in the
handler.** `RecordHandler.readPayload` wraps `jsonToPayload`, so a payload
whose shape this build cannot parse raises `UnreadableRecord` and its record
is held; whatever the bound *apply* raises propagates and aborts the flush,
because a device that cannot write is broken rather than poisoned
([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md) §5).
A kind that arrives naming a record type this build does not know is held by
`RecordKind.fromWire`; a *known* kind with no handler stays a `StateError`,
because `requireComposed` refuses that arrangement at startup and it can only
mean the gateway was assembled by hand.

**Addressing is the handler's, and it is why the coupling went.** A note's
record id is its own id. The label set, the device names and the settings
record are found through the account's pointers, which stay where they were
(prioritised bootstrap is built on them) but are now read only by handlers.
No service and no repository names a record id, and `LabelService` and
`DeviceNameService` no longer hold `SettingsService` to learn one.

**Three things follow from a record arriving, and all three live in a
handler.** A labels or devices record whose id this device does not know yet
is *adopted* as the account's pointer, or the device would mint a second id
for a set that already has one. A settings record naming a *different*
pointer moves it, and the gateway — which compares the addresses either side
of that apply — tells the handler that owns the one that changed; labels and
devices both republish, because both merge by union and everything this
device wrote is still under the id it lost
([ADR-0018](../../doc/adr/0018-records-on-the-wire.md)). The republish fires
once per divergence — after it the ids agree — and not at all for a snapshot
naming no pointer, because the apply keeps this device's own in that case and
so nothing moved.

**Composition is asserted at startup, not discovered at the first record.**
A registry loses two things the `switch` it replaced gave free, so `app.dart`
checks both once the modules are built: every `RecordKind` has a handler, and
every handler has a binding. Registering one kind twice is an error at
registration rather than a silent overwrite. The module holds the closure
that undoes its binding and calls it in `dispose` — after the service layer
landed, no service in this app has a lifetime of its own.

`RecordKind` stays an enum in `sync/`: it is the wire's own vocabulary, the
payload declares it and both ends read it, and a closed set is what makes the
startup assert possible at all. What a kind *implies* is not on the enum —
`keepsOnlyNewestVersion` sits on the handler, because a note's history is a
feature notes have and a label set's is not.

**Deleting a record is the same split.** Purging is a sync capability;
*which* records have outlived their usefulness is a domain rule, and only
notes have one. It has two halves. The first is the trash window, which
`NoteService` owns and which it *reads* rather than holds: it takes a
`Duration Function()` that `NotesModule` wires to `SettingsService`, so a
window changed here or on another device takes effect at the next purge with
nothing to rebuild. The second is a user who is finished with a note, which
does not wait for the window at all
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md), and "The
trash is a screen of its own" above). Both reach sync as record ids and it
cannot tell them apart, which is the point. Sync
asks the gateway what every domain has finished with, purges each server-side
and then forgets it locally. Forgetting is a **broadcast**: a tombstone
carries no payload and therefore no kind, so every handler is asked and only
the owner has rows under that id. Sync drops its own rows for the record —
the outbox row above all, since one outliving the note it describes would
push it straight back — in the same transaction.

**Notes are overwritten; the label set is merged.** Union by id,
last-write-wins per entry, so two devices creating labels offline both keep
theirs. A note whose editor is open with an unsaved edit is the one case
where the overwrite does not happen at all — the version is held until the
session ends ("A live session is a writer", above).

There are exactly two places `applyRemote` is not a blind overwrite, which
makes them exactly the places someone will "fix" to match the pattern
everywhere else. The label set is one. The other is one field:

**`recovery_kit_saved` only ever goes false → true.** A device that has just
answered the prompt but not yet pushed would otherwise have that undone by an
older settings snapshot arriving, and the user would be asked again about a
kit they already saved. It is monotonic because it records an *answer* rather
than a value, and nothing in the app un-answers it — so `applyRemote` ORs it
with what is already stored instead of taking the newer side. The two
pointers beside it keep the ordinary rule, except that an absent one leaves
this device's own alone rather than clearing it.

**The settings row also carries the account's two settings**, and they follow
the pointers' rule rather than the flag's: `trash_window_days` and
`snapshot_cadence_seconds` are last-write-wins, and a snapshot that omits one
leaves this device's own alone. Both columns are nullable and null means
"nobody has changed it" — the defaults live in `ClientSettings`, not in the
row, so moving a default later moves it for every account that never chose.
`SettingsService` publishes them twice over: `watch()` for a screen, and a
cached `current` for the two callers that need a `Duration` synchronously —
a timer being armed and a purge cutoff being computed. The cache follows the
row rather than being refreshed on write, so signing out — which empties the
table without passing through the service — returns this device to the
defaults.

**Reading a setting must never write the row.** The settings record is
deliberately absent until something changes it
([`doc/security.md`](../../doc/security.md)), so every accessor tolerates a
missing row and answers with the default, and choosing the value already in
force writes nothing at all.

**A device preference is not an account setting.** The theme —
light, dark or follow-the-system — is this installation's: Keep's is
per-device, and a phone forced into a desktop's theme is the wrong
behaviour. It lives in `key_value` behind `DevicePreferences`, appears in no
payload, and is exempted from `clearAccountData` alongside the device id, so
signing out does not undo it. Putting it in `SettingsService` would also
break that service's one invariant — every write there marks the settings
record dirty, and a device preference must tell the account nothing.
`ADR-0018` already scopes the settings record to *the account's* settings, so
this is the boundary being named rather than a new decision.

**Bootstrap runs before the first pull, and does not live in sync.** The
settings record id is derived, so a device that has just enrolled fetches it
by id and then fetches the addresses inside it — rendering the shell without
waiting on a cursor scan of the whole account. It is a prioritisation, not a
correctness mechanism: the same records arrive again during the pull and
apply idempotently.

The sequence is `account_bootstrap.dart`, beside `app.dart`, and it is two
statements in the order they happen. **Sync owns the *when*, the account owns
the *what*.** `SyncEngine` runs it once before its first pull, behind a flag
set only on success so a launch that starts offline still gets the fetch when
the network returns; what it runs it through is `BeforeFirstPull`, whose one
method is handed a fetch-and-apply function and can therefore do nothing
else. Putting the sequence in the engine is what the first attempt did, and
it buried a two-step dependency inside a private method in the wrong layer.

**Which records belong to which step is each domain's answer, and it cannot
be skipped.** Every `RecordHandler` declares a `RecordFetch` — the account
entry point, after the entry point, or with the cursor scan — as an abstract
member with no default, so a domain added in a year is asked at the moment it
joins record-based sync rather than by someone remembering to edit the
sequence. Composition asserts exactly one kind claims the entry point: two
would leave the order between the steps undefined, none would leave nothing
to start from.

It deliberately does *not* live on `RecordKind`, which the same instinct
suggests, because the enum is the wire's vocabulary — its values are
serialised — and whether a domain's state is wanted before the shell renders
is a property of that domain, not of its wire label. It is the same reason
`keepsOnlyNewestVersion` sits on the handler.

### What sync says about itself

`SyncStatusTracker` holds one `SyncStatus`, `SyncModule.status` publishes
it, and every surface that shows any of sync reads that one value. Before
this there were two counts of the same thing — the notes list's and the
account screen's — each refreshed by hand after a different set of actions,
and a device that was syncing fine looked exactly like one that had been
broken for a week.

**The tracker only keeps it true; the derivation is a pure function.**
`SyncStatus.from` takes the facts read together — the persisted last
success, the pending count, the held rows, the quarantined versions,
whether the build is below the API floor, and whether the last attempt was
unreachable or failed — and returns the state, the severity and the remedy.
It can therefore be tested exhaustively without a clock, a database or a
stream, and the tracker is left with subscribing, persisting and re-reading.

**The rows ride on the value, not beside it.** `SyncStatus` carries the
`OutboxHoldDetail`s and `QuarantineDetail`s themselves, not their lengths,
so the screen that names a record and the icon that counts them are one
fact rendered twice. A screen that loaded its own list would be the `F001`
defect again, one layer up. That makes **value equality load-bearing**: the
tracker republishes on every attempt whether anything moved or not, so
`SyncStatus`, `OutboxHoldDetail` and `QuarantineDetail` all compare by
value — with `listEquals` from Flutter's foundation rather than
`package:collection`, which is a transitive dependency only and would trip
`depend_on_referenced_packages`. Get that wrong and the five-second tick
rebuilds the notes grid.

**`SyncStatus.needingAttention` is the filter everything derives from.**
It is `held` minus the rows held under `frozen-by-owning-domain`, because
that one is not a fault: it is a version waiting on the note's own editor
([ADR-0030](../../doc/adr/0030-versions-arriving-under-a-live-editor.md)),
and it clears when the user closes the note. State, severity and remedy all
read the filter, so such a row makes nothing amber — while
`pendingChangeCount` still counts it, so the shell says an edit is waiting
rather than looking synced. Before the reason was split, a version arriving
under an open editor turned the app bar amber.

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

**Three states, because the icon aggregates over everything.** `synced`,
`waiting`, `attention`. "Syncing now" is not among them: it would be an
answer to a question only the account screen's button asks, and that button
spins on its own. Attention is where being honest costs something — a held
row is an undelivered edit, and a quarantined version is content this device
knows it does not have.

**Offline is a state, and it escalates.** Quiet while the last success is
recent, `attention` once nothing has synced for 24 hours, queued work or
not: a device that has not pulled in a day is showing stale notes. A device
that has never synced measures that window from when the tracker started,
because a day of not reaching the server is the same fact either way. That
escalation is the whole point — without it "offline for a minute" and "the
server address moved last week" look identical again.

**The last successful sync is durable**, in `key_value` beside the pull
cursor (`last_successful_sync`, ISO-8601 UTC). A timestamp that reset every
launch could only say "not since this app opened", which every healthy
device is true of for its first five seconds. A value that will not parse
reads as "never": a status is not worth failing a launch over.

**Severity is the domain's and loudness is the shell's**
([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md) §6,
[ADR-0028](../../doc/adr/0028-outbox-gate.md) §6). `RecordHandler` declares
`holdSeverity` — abstract with no default, like `fetchedWhen` and
`resolveFork`, so a kind added later cannot inherit an answer nobody thought
about. Notes and labels are `local`, settings and devices `systemic`. The
gateway routes the question (`severityOf`), the status takes the worst
outstanding, and the icon renders it as colour: the warning token for
`local`, `colorScheme.error` for `systemic`. A quarantined version with no
kind at all counts as systemic — it failed before anything could say what it
was, so it cannot be ruled out as the account's own state.

**Colour is never the only carrier.** Amber is this app's seed colour, so
`colorScheme.tertiary` and its neighbours are all in that family and a
warning drawn from one would read as decoration; the warning is an explicit
token per brightness, in the `StatusColors` theme extension. The same
sentence the colour stands for is on the tooltip and on the icon's semantics
label.

**Every attention state names exactly one remedy** — sync now, update the
app, or report — derived from the typed hold and quarantine reasons, worst
first. `undecryptableEnvelope` sits under "sync now" deliberately: a key
that has not arrived yet does arrive, and the retry is what applies the
record then.

**Which record, and what to do about it, is three surfaces reading the same
value.**

- **`RecordsNeedingAttentionScreen`** (`sync/presentation/`) lists every
  held row and every quarantined version with its kind, the head of its
  record id, the reason in the user's terms and — where the server named
  one — its code. It offers `Retry` where `canRetry` says one can work
  (`SyncModule.retryHeldRecord`, then a refresh), and `Copy detail`
  always. Reached from a tile on the account screen, which is absent while
  nothing is held.
- **`SystemicHoldBanner`** is the escalation ADR-0026's "Escalation, not
  lockdown" asks for: a held note is a marker on one note, a held settings
  record is systemic and raises an app-level banner. It sits between
  `UpdateRequiredBanner` and `RecoveryKitBanner` in the notes list, and
  stays down while the first of those is up — a client below the API floor
  is systemic by definition, and two banners for one fact is one too many.
- **The note itself.** `NoteCard` takes an `attentionMessage` — a plain
  sentence, resolved by the list from `attentionMessagesFor`, so notes'
  presentation never imports sync's domain types — and marks the card with
  the reason on the marker rather than only in its colour. The editor
  resolves `attentionFor` once and, for a record this device may not write,
  refuses the edit everywhere at once: title, body, labels, pin and
  archive. They all assemble the same snapshot, so a pin that quietly
  queued a row the gate would hold makes "read-only" a lie. Above the title
  it says why, and that what is on screen is this device's own last
  version.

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
a bug report ([ADR-0024](../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§9). "Which note is this?" is answered by the marker on the note's own
card, not by putting a title on the list.

**The tracker owns no timer.** The scheduler ticks while a session is
active and publishes an outcome each time, so staleness is re-evaluated at
least that often; while suspended there is no session and the login screen
is what is on screen. A timer here would also have to be unwound in the
widget-test harness, whose teardown ordering is already load-bearing. The
cost is that staleness rides somebody else's loop — a change that stopped
that loop with a session live would freeze the icon.

**Teardown order: tracker first, then scheduler.** The scheduler owns the
`updateRequired` notifier the tracker listens to, and disposing a notifier
that still has listeners surfaces as a flake somewhere else entirely.

## Auth

The app opens on a sign-in gate when there's no stored session
(`presentation/auth/login_screen.dart`). It asks for a server address as well
as credentials — this is self-hosted software, so there's no host to assume.

A successful login stores a **never-expiring bearer token** in the platform
keychain via `flutter_secure_storage`, so you sign in once per device. That's
deliberately different from the device id in `key_value`, which identifies but
doesn't authorize, and lives in plain SQLite.

`App` builds the sync stack *after* login (it needs the server URL, the token
and the account's keys), which is why `SyncEngine` is constructed there rather
than in `main.dart`.

**A rejected token drops the app back to the gate, from wherever it is
noticed.** Being signed out is routine rather than exceptional — another
device revokes this one, or the server signs it out for inactivity, which
is load-bearing for tombstone collection
([ADR-0003](../../doc/adr/0003-opaque-per-device-tokens.md)) — so the
reaction is not a thing each screen remembers. It happens once, in
`ApiClient._sendRaw`, which every authenticated call passes through:

```
401 on an authenticated client
  -> AuthModule tells AuthService.signOutAfterRevocation()
  -> session goes null
  -> the gate swaps to the login screen, SyncModule releases its stack
  -> throws SessionRejected, so the call that hit it still fails
```

Everything downstream already followed from that transition, so this
introduced no new state. `AuthModule` owns it, and
`AuthModule.authenticatedClient` is the only place in `lib/` the hook is
installed — `SyncModule` takes that method as its client factory rather
than building clients of its own policy.

That single choke point is also the app's only network seam. `App` takes an
optional `AuthenticatedApiClientFactory` — `null` in `main.dart`, a fake
transport in a widget test — and because every authenticated client is
built through `AuthModule`, supplying it replaces the transport for the
account API and for sync at once. The factory is *handed* the revocation
hook rather than installing one, so a faked transport still runs the real
reaction to a refused token.

**A client is anonymous or authenticated, and says which.** The status code
is not what distinguishes a revocation: a 401 means "your token is gone"
only if a token was sent at all. Rather than test that per call,
`ApiClient` has two constructors. `ApiClient.anonymous` serves the
endpoints reached before there is a session — `/server/info`, `/accounts`,
`/auth/enrol` — sends no `Authorization` header, and takes no revocation
hook, so a bad API key stays an ordinary `ApiException` with its
login-screen message and *cannot* be mistaken for a session ending.
`ApiClient.authenticated` carries one session's token and reports it being
refused.

**The token is fixed when the client is built, like the server address.**
Both come from one `Session` and stop being valid at the same moment, so
neither is a per-call argument: `SyncApiClient` and `AccountApiClient`
name endpoints and never mention tokens. That is also why there is no "no
token to send" case — the sync stack is assembled only once a session
exists and released when it goes, so the condition is unrepresentable
rather than merely handled. It used to be a fabricated 401, which made the
client's own local state look like a revocation.

**A refused token can outlive the session that sent it.** A reply arriving
after the user has enrolled again rejects the *previous* token, so
`AuthModule` compares the refused token against the current one before
acting. Without that, re-enrolling while a request was in flight would sign
out the session just created.

Two things a revocation deliberately does **not** do: it does not touch
local data or the keyring (see Keys, below), and it does not explain itself
on the gate. Saying so is the sync surface's: the account screen reports
`SyncSessionRejected` to whoever pressed "Sync now", and the ambient status
leaves the outcome alone, because a session that has ended is not a state a
signed-out shell has anything to say about. What becomes of unsynced edits
after re-login is settled: enrolment marks them, and the rejoin pass
described under Sync filters them against a fresh reading of the log.

## Keys

Every record is encrypted before it leaves the device, always
([ADR-0005](../../doc/adr/0005-end-to-end-encryption-is-always-on.md)). The
format is specified once in [`doc/encryption.md`](../../doc/encryption.md);
what follows is only how this client is put together.

```
crypto/crypto_suite.dart   every primitive, behind one narrow interface
auth/domain/keyring.dart   the account's keys, and the recovery code
auth/domain/keyring_vault  create / unlock / rewrap
auth/domain/passphrase_service  set / change / remove, against the server
auth/data/keyring_store    the keyring in the platform keychain
sync/domain/sync_codec     the aead-1 envelope, at the transport boundary
sync/domain/record_ids     HKDF(id_key, "settings") -> a v4-shaped id
```

`CryptoSuite` exists so `package:cryptography` is swappable in one file, and
so the tests can state the format rather than the library.

**Enrolment is where a human secret is used.** Joining an existing account
takes both halves of the recovery kit — the API key gets a token, the recovery
code opens the keyring — and creating an account generates both instead of
asking. Afterwards the keyring is read from the keychain and nothing asks
again during ordinary use.

**The one other place is the passphrase screen**, which is a rewrap and never
a rotation: `PassphraseService` reads the account's key material, opens it
with the secret offered, seals the keyring that came out under the new
passphrase, and `PUT`s the result. Sealing *what the server's own material
opened to* is what makes the new wrap agree with the recovery wrap beside it,
so no wrong answer can leave an account with a wrap nobody can open; and
because the keyring on the device never changes, the upload is the only
commit there is and a failed one leaves the account untouched. The current
secret may be the passphrase or the recovery code, since both open the
keyring and the user who has forgotten the first is the one who needs this
([ADR-0020](../../doc/adr/0020-key-management.md)).

It is built by `AuthModule` rather than `AuthService` for the same reason
`DevicesScreen` reads its client from there: this is an ordinary
authenticated call long after enrolment, so it belongs behind the client that
reports a refused token, not behind the hookless one enrolment uses.

**The keyring is a separate keychain entry from the token**, and the two clear
independently: signing out drops both, while a *revocation* drops the session
and keeps the keyring, because the unsynced notes on the device can only be
read with it.

**The codec sits at the transport boundary**, so `SyncEngine`, the services
and the UI never see ciphertext. The cost of that placement is recorded in
`doc/encryption.md`, and the quarantine is what pays it: a payload this
device cannot open is kept sealed and opened again on a later pass, so the
cursor no longer runs past records it might later read. The app still treats
"session but no keyring" as not-enrolled and sends the user to the gate — the
biometric lock is `F031`'s, and it no longer waits on this.

**Record ids are derived per call, not held.** `SettingsService` takes a
`RecordIds Function()`: it is built at startup and the keys arrive at sign-in,
so a value captured at construction would be the wrong one for the account
that eventually signs in.

## What's not here (yet)

Reminders, background colors/images, FTS search. Concurrent edits now fork
and keep both sides; what is missing is the surface for *reviewing* a
conflict copy — comparing the two, merging by hand, collapsing back to one
(F013).
Background sync is not missing but declined
([ADR-0021](../../doc/adr/0021-foreground-sync-and-best-effort-delivery.md));
what is genuinely unbuilt is the exit push that decision relies on, and the
scheduled job that would make delivery independent of the app being opened.
Deletion is built end to end
([ADR-0013](../../doc/adr/0013-deletion-via-tombstone-and-purge.md)) — the
editor's delete, trashing, retention, the purge, the rejoin filtering above,
and the trash screen to restore from, delete forever from or empty.
Ordering and attachments
are designed and unbuilt (ADRs
[0015](../../doc/adr/0015-ordering-via-rank-strings.md),
[0014](../../doc/adr/0014-attachments-as-content-addressed-blobs.md)); note
that `rank_between.dart` is in place ahead of the UI that will use it. See
[`doc/prototype.md`](../../doc/prototype.md) for the fuller picture.

## A few things that bit us building this

Worth knowing if you're setting this up fresh:

- **Flutter/AGP version matters.** `device_info_plus` (pulled in
  transitively by `appflowy_editor`) fails to build against Android
  Gradle Plugin < 8.3. We're on Flutter 3.32.0 with AGP 8.3.2 / Gradle
  8.4 for that reason.
- **`Document.blank(withInitialText: false)` has zero nodes.** A brand
  new note needs `withInitialText: true`, or there's nowhere for a
  cursor to land — the note looks fine but is silently untappable.
- **freezed/json_serializable output lives in `lib/_gen/`**, mirroring
  the source tree, via a `build_extensions` override — see `build.yaml`.
- **A drift stream re-runs on any write to the tables it reads**, and emits
  the result without comparing it to the last one. A query watching a single
  row therefore fires for every change to every other row — so a watcher
  whose emissions cost something (a rebuild, a notification) wants
  `.distinct()` and a value-equal model to make it mean anything.
- **A drift `textEnum` column needs its enum imported by `app_database.dart`**,
  not just by the table file. The generated code is a `part` of that library,
  and a part sees only what its parent imports — so the analyzer stays happy
  while the compiler fails with "'LabelState' isn't a type" from a file you
  did not write.
- **`String.compareTo` sorts by UTF-16 code unit, so "Ärzte" comes after
  "Zoo".** Anywhere a list of user-typed text is shown alphabetically, sort
  through `core/util/name_order.dart` rather than directly. Note that
  `NoteSortOrder.title` still does not — it orders in SQL, where a Dart
  comparator cannot reach, so it needs either a folded sort column or the
  list sorted in Dart.
- **`AppLifecycleState.paused` does not exist outside iOS and Android**, and
  `detached` not outside those and the web. A lifecycle observer written
  against either compiles, runs, and never fires on a Linux desktop build.
  `hidden` is the state every platform reaches, and Flutter synthesizes it
  on the way to the others for exactly this reason; a desktop window close
  reaches none of them and needs `didRequestAppExit`.
- **You cannot reconcile against the outbox, because a delivered row is
  gone.** "Re-queue any note newer than its newest queue row" reads like the
  obvious recovery for an edit lost to a process kill, and it re-queues the
  entire account: an online device's steady state is *no* queue rows at all,
  so every note qualifies, and every launch would deposit a duplicate
  retained version of each one. What is durable enough to compare against is
  the *schedule*, not the result — see `scheduled_snapshots` above.
- **Dart's own exceptions quote the payload that broke them.**
  `FormatException` prints its `source` from `toString()`, and this app's
  `parseRecordTime` puts the offending field into its `message` — so the
  obvious "report what went wrong" on a quarantined record ships note text
  into a field the user pastes into a bug report. What is stored and logged
  is a constant from `sync/domain/unreadable_record.dart` and never a
  message; `QuarantineDetail` exists as a separate type from
  `QuarantinedRecord` so the reportable shape has no payload field to leak.
- **A drift transaction travels by `Zone`, in both directions.** That is what
  lets `SnapshotQueue` write its dirty row into whatever transaction the
  calling service opened, without being handed anything. It is also why a
  debounce timer armed inside that call is a bug: the timer inherits the
  transaction's zone, so its flush resolves to a transaction that committed
  minutes earlier and drift throws "Cannot use the database after the
  transaction completed". The queue captures the zone it was *built* in and
  creates its timers there.
- **A transaction around each helper is not a transaction around the
  operation.** `LabelService.purge` writes the `purged` marker and then
  strips the id from every note carrying it. Each half opened one of its own
  — enough for either alone, and it reads as covered — so the operation had
  no boundary at all: a process ending between them left the label reading as
  gone while every note still carried an id that resolved only to a marker,
  and nothing came back to strip it. Transactions nest, so
  the fix is one `Transactor.run` around the caller. The boundary belongs
  where the invariant is, and an invariant spanning two writes is never
  inside either one.
- **A `pull` whose cursor does not advance is an infinite loop.** The loop
  ends on an empty page, so a server handing back rows beyond the cursor it
  returns spins forever. `SyncEngine` now breaks and warns instead; it was a
  test fake that got this wrong first, which is the cheap way to find out.
- **Argon2id's `p` must stay 1.** `package:cryptography` runs lanes on spawned
  isolates. `p=4` benchmarked twice as fast and then hung the test suite with
  `Segment processing timeout`, and Flutter web has no `Isolate.spawn` at all.
  The settled cost is `m=64 MiB, t=2, p=1`. The general lesson is worth more
  than the number: that benchmark ran under `dart run` and exercised a code
  path the app does not — measure in the runtime you ship.
- **`await subscription.cancel()` never resumes under a fake clock.** With
  nothing to unwind, `cancel()` returns Dart's shared pre-completed future,
  which belongs to the *root* zone — so the continuation is scheduled on the
  real microtask queue, which `fake_async` (and therefore every widget test)
  never turns. `SyncScheduler`'s teardown hung on exactly this. The cancel
  itself takes effect synchronously, so do not await it. The same trap sits
  behind `Future<void>.value()` as a "nothing to wait for" placeholder:
  `EditorSession` holds `Future<void>?` and skips the await instead.
- **`await service.watchSomething().first` deadlocks a widget test**, and
  nothing says so. Not a drift quirk but the fake clock's general contract:
  nothing that rides a real timer resolves by awaiting inside `testWidgets`.
  Drift schedules a watched query's emissions on timers, only `pump` turns
  that clock — and the body that would pump is the thing blocked on the
  await. Nobody breaks the circle. Assert through the widget tree, or await
  a *future* read (`getNote`, a plain select) — those complete on
  microtasks, which the fake clock drains itself. A stream's own contract
  belongs in a VM test, where the clock is real. And `tester.runAsync` is
  not the way out: it delivers a drift *future* but hangs on a drift
  *stream*, because the emission timer sits in the fake zone's queue, which
  `runAsync` steps outside of rather than turns. `readWatched`, a helper
  built on the belief that it was (`B011`), timed out on its first caller
  (`F011`) and was deleted.
- **A hung widget test used to look identical to a slow one**, because the
  binding's default timeout is ten minutes: no output, no name, nothing to
  read. `test/flutter_test_config.dart` sets it to 30 seconds for the whole
  suite, which is more than thirty times the slowest test here, so anything
  reaching it is stuck rather than slow — and the runner names it.
- **A backgrounded app does not finish a route transition.** After
  `handleAppLifecycleStateChanged(hidden)`, a `pageBack()` in `app_test`
  leaves the editor exactly where it was; the tree then comes down in the
  binding's own cleanup, *after* the test body has closed the database. So a
  screen still on screen at the end of a test settles against a database
  that is gone, and — because `App.dispose` unbinds the record handlers
  first — against a gateway that no longer routes its kind.
  `EditorSession._settle` logs rather than throws for that reason, which is
  safe: `scheduled_snapshots` still owes whatever snapshot it missed
  ([ADR-0016](../../doc/adr/0016-snapshot-cadence-and-retention.md)).
  `testWithHarness` closes an open editor before teardown for every test —
  through the navigator, not the back button, since an editor mounted as
  `home` has neither a button nor anything to pop — and `app_test` does the
  same in its own fixture.
- **`flutter_test` hides a widget test's real network calls rather than
  preventing them.** `TestWidgetsFlutterBinding` installs an `HttpOverrides`
  whose client answers 400 to everything, so a widget test that reaches for
  the network neither fails nor connects — it quietly asserts against a 400
  nobody wrote. `app_test.dart` signs in with a real session, so once the
  lifecycle callback began asking for a push (`F039`) it was doing exactly
  that. The fix is a seam, not a note: `App` takes an optional
  `AuthenticatedApiClientFactory`, `null` in `main.dart` and a fake transport
  in the test. Configuring `Session.serverUrl` is not the same thing — the
  address is still dialled for real.

  **That override would reach every file in the suite, not only the widget
  tests.** `test/flutter_test_config.dart` initialises the binding for all
  of them, to set the timeout above, and the binding installs the override
  in its constructor — so a plain VM test gets it too, whether or not it
  ever pumps a widget. When it reached `test/integration/`, nothing failed:
  `_backendIsUp` read the 400 as "no backend" and the whole file skipped
  itself, indistinguishable from a machine that never started a backend —
  silence, from the only tests that catch the client and server disagreeing
  about the wire (`F011`). The shield is structural rather than a line in
  one file: `test/integration/` has a `flutter_test_config.dart` of its own
  that initialises nothing, and the tool takes the *nearest* config and
  stops looking — so every future file in that directory is covered too.
- **An Argon2 tag length is an input, not a window.** A 24-byte tag is not the
  first 24 bytes of the 32-byte one. `test/core/argon2id_vector_test.dart`
  pins both against the C library's vectors; keep it, because a `cryptography`
  upgrade that changed the output would otherwise make every existing keyring
  silently unopenable.
- **Argon2id never completes inside `testWidgets`, at any `p`.** It yields
  through real timers, and a widget test's clock is fake, so the await simply
  never returns — the test hangs until the runner kills it rather than
  failing with anything to read. That is a second, separate reason not to
  reach for the real crypto from a widget test: `passphrase_screen_test.dart`
  drives a hand-written `PassphraseService` and leaves the derivation to
  `passphrase_service_test.dart`, which is an ordinary VM test.

## Testing

**Widget tests here are sociable, and that is a decision.** A screen is
pumped over the real cubits, the real services and a real in-memory
database, with fakes only at the wire — where the common ecosystem style
stubs the cubit (`MockBloc`/`whenListen`) and never has a database under a
widget test at all. Sociable tests are what this repo's testing rules ask
for — drive the real boundary, hand-written fakes over mocking frameworks —
and they catch what solitary ones cannot: provider wiring, record-handler
binding, the query behind the screen. The price is that the whole slice
runs on `testWidgets`' fake clock, which is Flutter's standard widget-test
contract, met here on every test rather than rarely. Two rules follow, both
learned the expensive way ("a few things that bit us" has the detail):

- **Pump; never await real async.** A drift *future* resolves under the
  fake clock, a drift *stream*'s emission does not. Assert through the
  widget tree or await a future read; a stream's own contract belongs in a
  VM test, where the clock is real.
- **Write widget tests with `testWithHarness`**
  (`test/support/test_harness.dart`). It builds the harness and owns the
  teardown — which must run in-body, last, with any open editor closed
  first — so no test carries that ordering by hand.
- And if something is stuck anyway, it fails in 30 seconds with its own
  name (`test/flutter_test_config.dart`) rather than hanging until somebody
  kills the runner.

`fvm flutter test` covers the database, the four feature services,
`Transactor`, `EditorSession`, `RecordGateway`, `SyncEngine`,
`SyncScheduler`, `SyncModule`, `HttpSyncTransport`, `SyncCodec`,
`AuthService`, `AuthModule`, `PassphraseService`, and the screens. The two sync components are
driven directly, with hand-written fakes and `fake_async` for the timer and
no widget tree at all — which is the point of their having been extracted. Label resolution has tests of its own (`label_index_test.dart`,
`label_merge_test.dart`) because its failures are silent — a filter that
skips resolution returns fewer notes rather than an error — and HKDF is
checked against RFC 5869's vectors rather than against itself.

`tool/golden_path_check.py` drives the real app on a connected
device or emulator via `adb`, walking the golden path in the order a new
user meets it: enrol on a real server, create a note, edit it, format it,
label it, restart the app, delete it to the trash, and sync each of those.
It asserts twice over — once against what the screens publish, and once
against the on-device SQLite file, which is where the heading node, the
`note_labels` row, the `trashed_at` stamp and the draining outbox are. It
needs a running backend, because enrolment is against a real server, and it
is run by hand rather than as part of `fvm flutter test`.

Two things it had to work around are worth knowing before changing it.
**Icon-only buttons publish no accessible name**: Flutter maps an
`IconButton`'s tooltip to Android's `setTooltipText`, which
`uiautomator dump` does not record, so pin, formatting, more and account
come out of the tree anonymous and are found by their place in a bar
instead. And **the editor's bottom bar sits behind the soft keyboard rather
than above it**, while the dump still reports it at its unshifted position —
so the check puts the keyboard away before reaching for that bar, exactly as
a user has to.

`test/integration/live_backend_sync_test.dart` runs the real sync stack
against a real backend (`cd ../backend && docker compose up -d`), driving
two simulated devices through push and cross-device pull. It's the only
test that catches the client and server disagreeing about the wire format,
since everything else stubs the network out. It skips itself when no
backend is reachable.
