# The editor's two domains, and one session

> **This page has a successor.** ADR-0039 makes a note a CRDT document
> the Rust core owns, and
> [`core/doc/architecture/document.md`](../../../core/doc/architecture/document.md)
> is now the specification of the document and every operation on it.
> Until the Flutter shell is re-plumbed, what is described here is still
> what the app runs; where the two disagree, the core's page is the
> target.

What is on screen when a note is open is [`editor-screen.md`](editor-screen.md);
this page is the state behind it.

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

**The cards read one value that crossed the line, and it crossed it on the
write.** A card shows the start of its note's content, so something has to
carry it. What it does *not* do is read a blob: `DocumentRepository.store`
runs `notePreviewOf` over the document when it stores it,
`documents.preview` holds the result, and `watchNotes` — along with
`watchTrash` ([`trash.md`](trash.md)) — joins that one column and emits a
`NoteListItem`: the note, and what its card additionally shows. So no card
ever parses a document, and the derivation happens once per write instead of
once per card per rebuild. It also has to be that way round: a card whose
text arrives a frame later cannot say how tall it is, and the list's layout
is computed from card heights before any card is built
([`notes-list.md`](notes-list.md)).

**What crosses is the note's own formatting, not its plain text.**
`notePreviewOf` (`domain/document_preview.dart`) walks the tree once and
answers a `NotePreview`: the lines, each with its heading level, its indent
and its runs of bold, italic and underline. One rule covers every block —
a node carrying a delta is a line, whatever its type — because a note has
only paragraphs and headings left, and a list marker is text on the line
rather than a block. A note showing its checkboxes derives differently: the
unticked items only, in the document order `ChecklistView` keeps, plus the
count of the ticked ones, whose words never reach the column at all.

**The bound is applied at the write, because no card can show more.** Ten
lines are stored in either mode, and each is cut to the characters its own
line budget can wrap (`domain/note_preview.dart`). That is one bound for
the column, the query, the equality check, the metric's memo key and the
shaping. The value is stored as JSON and **decodes on demand**: a watched
query rebuilds every `NoteListItem` on every emission, and `documents` is
written on every editor transaction, so a preview that parsed on the way
through would parse the whole account per keystroke.

> **This split does not exist on the wire.** A note syncs as *one* snapshot
> carrying both halves ([ADR-0011](../../../doc/adr/0011-one-snapshot-per-note.md)).
> The apparent inconsistency is deliberate: it is the right boundary for UI
> and state, and the wrong one for a blind server, which would need a
> discriminator column purely to serve a distinction it is not supposed to
> have. Read ADR-0011 before "fixing" it in either direction.

### `notes.updated_at` is not the note's *content* version

```yaml
trap:
  binds:
    - frontend/lib/database/**
    - frontend/lib/notes/presentation/notes_list/**
```

It stamps writes to the note row — title, pinned, archived — and a body edit
goes to the `documents` row and deliberately leaves it alone, as above. So
anything caching per note and keyed on that timestamp is stale for the
single most common edit there is. It cost the notes list a card measured
while its note was empty and kept at that height once ten lines had been
typed into it, overflowing by 179 pixels on a device while every test
passed. Cache on the content, not on a stamp that looks like it stands for
the content.

### What a note may carry, and why it is narrower than AppFlowy's default

**A note is styled lines, not a document of block types.** What it may hold
is exactly what the toolbar can make — a paragraph, an H1, an H2, bold,
italic, underline — plus a bulleted or numbered marker that is *text on the
line*. Nothing a user can type produces anything else.

That is a decision, and it was not the state of things. Until `F062` the
block map spread `standardBlockComponentBuilderMap` whole and the editor was
handed no `commandShortcutEvents` at all, so a note inherited every block
type and every shortcut the package shipped: `> ` made a quote, `---` a
divider, `# ` a heading, `` `code` ``, `**bold**`, `*italic*`, `~~strike~~`,
the slash menu, a `todo_list`, tables, indent and outdent. **Google Keep has
none of it** — it does not even render `*asd*` in italics — and two of the
inherited features were actively wrong: `` `code` `` produced markup no
toolbar button could remove, and `~~strike~~` made a struck line
indistinguishable from a ticked one.

So the three lists are narrow on purpose, and each is narrow in its own way:

| List | Shape | Why that shape |
|---|---|---|
| `noteBlockComponentBuilders` | a page, a paragraph, a heading, and an error builder | Named, so nothing arrives by inheritance |
| `noteCharacterShortcutEvents` | an **allow**-list: return, and the marker's two automatic edits | A deny-list regains whatever the next package upgrade adds, which is the failure this replaced |
| `noteCommandShortcutEvents` | a **deny**-list over the package's | Forty navigation, deletion and clipboard commands named one by one would drift the other way; what is removed is short |

**Links are the exception, and they survive.** Keep renders a pasted URL as
a link and opens it, so the `href` `pasteCommand` gives one is untouched and
so are the two commands that follow a link. Only making a link from a
selection with a keyboard shortcut is gone, which Keep has no equivalent for.

**A rich paste cannot make one either — but only because AppFlowy's
clipboard never delivers HTML.** `pasteCommand` tries the clipboard's HTML
first, and `htmlToDocument` would turn it into list, quote, `todo_list`,
divider and table nodes; at 6.2.0 that branch is unreachable and every paste
falls through to `pastePlainText`, which emits one paragraph per line
([below](#appflowys-clipboard-never-hands-the-decoder-any-html)). Narrowing
the decoder was weighed during `F062` and left out — it would cost a rich
paste its bold and italic — so this half of the range rests on a
dependency's implementation detail rather than on anything decided here.
`F064` is what would make it a decision.

**A note can still *hold* a block type it cannot be typed into**, and that is
what the error builder is for: one written before `F062`, or arriving by sync
from a client that predates it, renders as an ordinary line rather than
AppFlowy's blank 30px placeholder, which would leave the text in the document
and nowhere on screen.

**The list marker is Keep's, and it is text.** `* ` transforms into `• ` on
the space; `- ` and `1. ` stay exactly as typed; all three are markers, and
return continues one while the backspace immediately after undoes what
return wrote. The mechanism is one idea — an automatic edit, atomic and
undoable by the next backspace — and it lives in
`presentation/note_editor/marker_typing.dart` over the string arithmetic in
`domain/list_marker.dart` ([`editor-screen.md`](editor-screen.md), "A list
marker is text on the line"). Being text is what makes the stroke through a
ticked item continuous, what makes two marked lines copy as plain text with
their markers, and what puts `• ` into a card's preview.

### AppFlowy's clipboard never hands the decoder any HTML

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/note_editor/**
```

`AppFlowyClipboard.getData` reads `Clipboard.kTextPlain` and returns
`html: null` unconditionally; the field is non-null only after a test has
called `mockSetData`. Every paste in the package goes through it —
`pasteCommand`, `pasteTextWithoutFormattingCommand` and the context menu's
`handlePaste` alike — so `pasteHtml`, `pasteHTML` and the whole of
`html_document_decoder.dart` are dead outside tests. The app now passes a
`contextMenuBuilder`, and a mobile paste button reaches the same place
(`editor-screen.md`, "What a selection in the note offers"), but neither is
a second route into the decoder: both run `pasteCommand`, deliberately and
not the package's `handlePaste`, so there is exactly one paste path and
`F064` has one door to fix.

Two ways to get this wrong. The cheap one is to read the decoder and
conclude a note is full of block types it never receives. The expensive one
is to write a test that pastes HTML, watch it drive `pasteHtml`, and believe
it says something about what a user can do — it says what `mockSetData` can
do. A claim that has to hold for a real paste is proven on `pastePlainText`,
or on the IME, which is where a paste on a phone actually arrives.

This is a version fact rather than a decision, so it expires: the branch is
shipped, AppFlowy's own tests cover it, and their app pastes rich content.
Re-read `clipboard.dart` after any `appflowy_editor` upgrade.

### Why AppFlowy, and when to revisit it

Decided in [ADR-0006](../../../doc/adr/0006-appflowy-editor-stays.md). AppFlowy
Editor is heavier than Google Keep's actual formatting needs (Keep offers
roughly h1/h2, bold, italic, underline, and clear-formatting). It was kept
anyway: it is already integrated and working, it covers the formatting Keep
has, and — importantly — the sync layer no longer depends on it. Since what
crosses the network is a snapshot the server never parses, swapping editors
later is a client-local migration, not a protocol change.

**The "room to grow" half of that argument is spent, deliberately.** The
range above is now decided rather than inherited, and the record was revised
to say so. What the editor is still being paid for is a document model, a
caret, an IME and a delta — not a set of block types this app has taken
back.

The thing most likely to force a re-evaluation was the checklist experience,
and all of it has now been built without touching the editor
([`editor-screen.md`](editor-screen.md), "Checkboxes are a mode over the
note"). It is *not* a second kind of note: in Keep, checkboxes are a view
toggle over the same content, and inline formatting survives toggling them
([ADR-0007](../../../doc/adr/0007-checklists-are-a-view.md)). AppFlowy ships
a `todo_list` node and its own app is built on it, and this one deliberately
is not: that node replaces the line's own block type, so a heading could not
stay a heading under the toggle. The box is additive instead — an attribute
on the document root, an attribute on a line, and the packaged slot in front
of every text block — which is app-layer work and nothing more.

Reordering is answered too, and answered inside the document: a drag moves
nodes among the root's children, so nothing the editor had to be persuaded to
do was involved and the order round-trips through `content_json` like any
other edit. What it cost was app-layer work of a different shape: the handle
rides in the same packaged slot the box does, the preview is a transform per
line, and the line under the finger is the block's own element re-parented
into an overlay ([`editor-screen.md`](editor-screen.md), "A checklist line is
dragged by its handle").

Checked items sinking, and the one level of nesting under them, are answered
too — and they are where the editor pushed back hardest. The caret's own
hit-test binary-searches the root's children on the assumption that their
rectangles rise with the index, and the selection service cannot be replaced
from outside, so a rendering order over an unchanged document was not
available: **sinking is a real move, and the note therefore needs a canonical
order of its own**. A line carries a rank string for it — minted by the same
`rankBetween` the notes list is ordered with, but inside `content_json` and
about a line rather than a record, so [ADR-0015](../../../doc/adr/0015-ordering-via-rank-strings.md)
is not in play — and nesting is a flat `indent` attribute rather than node
depth, because a ticked child leaves its parent and a heading cannot render
children at all ([`editor-screen.md`](editor-screen.md), "A ticked item sinks,
and nests one level"). Still no schema change and still nothing a blind server
could read.

So the checklist experience is built, and it did not force the editor out.
If something later does, `super_editor` (finer per-line control) and
`flutter_quill` (a Delta model close to Keep's line-based one) are still the
alternatives worth spiking.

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

### `Document.blank(withInitialText: false)` has zero nodes

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/editor_session.dart
```

A brand new note needs `withInitialText: true`, or there's nowhere for a
cursor to land — the note looks fine but is silently untappable.

### Closing an editor settles the note

`EditorSession.dispose` hands the note back to `NoteService.endSession`,
which settles it:

| The note | What closing does |
|---|---|
| created for this session, still holds nothing | **discarded**: trashed, and `discardedNotes` says so |
| a version waited out the session | that version becomes the note, the local text becomes a conflict copy ([`conflict-review.md`](conflict-review.md)) |
| every note | its pending snapshot is taken now rather than on the timer |

**Discarding is trashing**, which is what Keep does: an empty new note is
created like any other and backing out of it puts it in the trash rather
than leaving it in the list, and the shell says `Empty note discarded`. It
needs no mechanism of its own for that reason — the trashed state syncs as
an ordinary snapshot, every device converges on it, and the retention window
drops it seven days later
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)).

**Empty** means no title, no body text and no attachment
(`notes/domain/note_content.dart`). Labels, pinning and archiving are not
content, so a pinned, labelled note with no words in it is still discarded —
Keep's reading of the same question. A photograph is: a note whose whole
content is one picture is kept.

Only a note the session created: `justCreated`, which only the notes list
can say, because it is what created the note. An existing note the user
emptied is an edit, and stays.

The discard runs **before** the commit on close, so what goes to the account
is the trashed note rather than an empty live one corrected a moment later.

**Whether the note holds anything is read from the database, not from the
editor.** Every write the session started has committed by then — it waits
for all of them, see `EditorSession._track` — and a note kept or thrown away
on a stale reading is the one mistake this must not make.

*All* of them rather than the newest, which was enough only while every write
here was a keystroke: those are serialised by the database and finish in the
order they start, where sealing a photograph takes seconds and a keystroke
landing behind one would have replaced it, leaving the close to discard a
note whose only content was still in flight.

**And a pick of several pictures is one piece of work, not several.** Between
two of them there is a moment when nothing at all is outstanding, and a close
landing in that moment finds an empty note and discards it while the rest of
the pick is still coming. So the caller that knows the pick is one gesture
hands the whole of it to `settleBehind`, once
(`notes/presentation/note_editor/attach_pictures.dart`). Closing never waits
on the settle itself; signing out does, through `NoteService.trackSettle`,
because a settle still running at the clear would write the note back
([`auth.md`](auth.md#a-closed-editor-still-writes-so-signing-out-has-to-wait-for-it)).
A failure is logged, and costs nothing, because the schedule in
`scheduled_snapshots` still owes whatever snapshot it missed.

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
note would redraw every other note's open editor. The same rule is why that
query joins labels and *not* `documents`: the card queries want the preview
and are meant to re-run when it moves, while an editor that watched the
document table would re-run per keystroke for a column it never reads.

"Exactly as long as the screen" is the intent, not something the types
enforce: `open()` is asynchronous and nothing cancels it, so a note popped
while it is still loading produces a session no screen is left to own.
`NoteEditorScreen._adoptSession` is where that is caught — it disposes such
a session on arrival, because it is the last code that will ever hold it.

### A live session is a writer, so sync waits for it

Decided in
[ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md).
What it replaced: `NoteService.applyRemote` wrote the `notes` and
`documents` rows underneath an open session, and the session's next
transaction wrote its in-memory document back over them — so whichever side
survived was decided by whether the user happened to type again, silently
either way.

The rule turns on what the note *owes* and what it *holds*, not on what the
screen is doing, and "owes" means one thing: a row in
`scheduled_snapshots`, which `RecordGateway.hasPendingSnapshot` is how the
note domain asks. Two notions of dirty would eventually disagree, and the
disagreement would be a lost edit.

| The note | What happens to the arriving version |
|---|---|
| no session | its pending snapshot is flushed, then the version applies |
| session, nothing scheduled | applies, and the session reloads |
| session, scheduled edit | held until the session ends |
| already holding a version, open or not | held in that one's place, until the hold is released |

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

The fourth row is asked first, and it is the one that outlives the editor.
A hold is released when the session ends or at the next launch, and the
note is no longer open by then, so a note nobody has open can still be
holding. `NoteService.holdIfEditing` asks the table rather than whether an
editor is open, and holds the newer version in the same row: its payload,
and the `supersedes` of the first, because what the local text forked off
has not changed. Why applying there loses the user's text is the trap at
the end of this page.

**A held note is frozen in both directions**, which is the part that is easy
to leave out and expensive to leave out. A session goes on flushing every
five seconds of quiet, and each of those rows is assembled from tables that
provably exclude the held version — so releasing one overwrites, on the
server, the version this device chose to wait on. `SyncEngine._released`
asks `RecordGateway.isFrozen` first and leaves those rows queued. They are
not lost: when the session ends they leave the outbox with the conflict
copy.

When the session ends `NoteService.endSession` settles it, in **one
transaction whose internal order is the point**: the held version is read,
the local text is read out of the domain tables, the note's queued rows and
pending snapshot are withdrawn, the copy is written, and only then does the
held version overwrite the tables the local text came from. Anything less
atomic either loses that text or leaves a hold that makes a second copy at
the next launch. The held version is read there and not before, because a
version held in between would otherwise be deleted by a release writing the
older one. Keep-both itself belongs to the note domain, called from two
places: the gate, for a queued row, and the closing session, for a held one.

**A session that never closes is why the release also runs at launch.** A
killed process leaves the version durable and the session not, so
`releaseHeldVersions()` runs from the same post-frame callback as
`resumeScheduled()` and before it — releasing withdraws what the note owed,
so resuming afterwards finds nothing stale to take a snapshot of. Nothing
waits for it, sync included: a version pulled first for such a note is held
by the fourth row, and the release writes whichever version is held when
its transaction reads it.

**Showing the arriving version means replacing the `EditorState`.**
AppFlowy's `Document` is final on it, so a new document is a new state; the
session swaps the field, re-subscribes its transaction listener and
notifies, and `AppFlowyEditor.didUpdateWidget` picks the new one up. The
undo history goes with it, which is honest — it described a document this
note no longer has. This only ever happens on the second row of the table
above, so there is nothing of the user's in that history to lose.

#### A hold outlives its session, so whether a note is open does not decide whether a version applies

```yaml
trap:
  binds:
    - frontend/lib/notes/domain/note_service.dart
    - frontend/lib/notes/data/held_note_version_repository.dart
```

It reads as though it should: a version is held under an editor, so a note
with no editor open applies what arrives. But the hold is released after the
editor has gone, and nothing that pulls waits for the release. Two windows
are open:

- **At launch.** `releaseHeldVersions` runs from a post-frame callback
  nothing awaits (`app.dart`), so the first flush can pull a newer version
  for a note that holds one and is open nowhere.
- **In `endSession`.** The note leaves `_openNotes` first, and its release
  runs after the discard.

A version applied in either window lands in the tables the release copies
the user's text out of. The release then writes the older held version over
the newer one, and its copy holds the newer version instead of what the user
typed, which is gone from the device. So what decides is whether the note
*holds* a version, read from `held_note_versions` — never from `_heldNotes`,
which a new process starts empty.

Two more steps belong inside a transaction for the same reason. `_release`
reads the held version inside its own: read before it, a version held in
between replaces the row, and the release writes the older version and then
deletes the newer one. `holdIfEditing` decides and holds in one: apart, a
release committing between the two leaves a version held on a note with
nothing left to release it, frozen until the next launch — which then copies
the account's own version and tells the user it kept their text. Both rest
on drift running one transaction at a time on a connection, which is also
why neither may be split back into a check and a separate write.
