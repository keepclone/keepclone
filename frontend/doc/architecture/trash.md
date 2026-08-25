# The trash is a screen of its own

`TrashScreen` is pushed from the drawer the way settings and labels are, and
it is deliberately **not** a fourth `NotesView` beside active, archive and
label. Once it has its own app bar, no search field, no sort order, no column
toggle, no create button, its own card actions and its own tap, all it would
share with `NotesListScreen` is a grid and an empty state — and it would have
to carry a "which view am I" branch through every one of those.

**A card here renders what the list's cards do, out of the same read model.**
`watchTrash()` joins `documents` and emits `NoteListItem`, so `TrashedNoteCard`
gets its title and its preview from the one value it is handed and reads
nothing else — the preview comes from `documents.preview`, written when the
content was ([`persistence.md`](persistence.md)), never derived for display.
That includes the note's own formatting and its checkboxes: a trashed
checklist shows its unticked items with a box in front of each, because the
read model carries them and the trash renders the same value the list does.
A trashed note nobody ever opened has no document row and reads as the empty
preview it renders, which the left outer join is what preserves: an inner join
would drop the card altogether, and the trash is exactly where notes nobody
opened end up. The editor's own `watchNote` deliberately does *not* join that
column — it would re-run per keystroke for a string the editor never reads
([`editor.md`](editor.md)).

**A trashed note keeps its colour**, and it is the one thing about a note's
appearance this card *does* copy from `NoteCard` — same
`NotePalette.surfaceOf`, same cleared `surfaceTintColor`
([ADR-0033](../../../doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md)).
The trash is where a note is recognised rather than read, and its colour is
a large part of how one is recognised. What it does not copy is the label
strip, for the reason above: a note in a holding pen is being recognised,
not filed.

What the trash does not share is the list's layout. Its grid is a fixed
220-pixel tile, so its card may hang the preview off an `Expanded`; a card
whose height the list *predicts* may not, and `NoteCard` says so
([ADR-0031](../../../doc/adr/0031-the-notes-list-computes-its-own-layout.md)).
Whether the trash gets a masonry of its own is a question after `F054`.

**So the trash measures its own preview, and bounds it smaller.** The list
hands its cards a `NotePreviewPlan` because it needed the height before the
card existed; nothing here does, so `TrashedNoteCard` reads the width off
the box it was given and measures in a `LayoutBuilder`
([`notes-list.md`](notes-list.md)). Its bound is three rows of one line, and
**neither row past the items is drawn** — no "there is more" row and no
ticked count. A fixed tile has no room to be wrong in: a column that wants
more than it is given throws where a `Text` merely truncates. Three rows
still overflow at a raised font scale, so the preview is clipped to the
space there is, which is exactly what the `Text` it replaced did silently.

**The banner states the rule once, and no card counts down.** The one line a
card can grow says what *depends* on the note rather than how long it has —
see below — and it is true until something changes it, so it still needs
nothing that re-renders on a timer. Keep does the
same, and the alternative was a per-note deadline that needs a "time left"
formatter and changes on a screen nobody is watching. The number comes from
`SettingsService.current.trashWindow`, never a hard-coded seven days, so a
device that has pulled a longer window says the longer one — and the cubit
watches the settings stream, so a window changed on another device corrects
the sentence under an open screen. Dismissing it writes a device preference
through `DevicePreferencesService`: it describes this installation, so it
must not touch the settings record, whose every write marks that record
dirty. Unlike the theme it does **not** survive signing out — what it states
is the account's window, and the next account has its own and has never been
told it.

**The window is stated in two places, and neither of them knows a seven.**
The banner is one; the other is the question the editor asks before it
trashes a note (`confirmTrashNote`, [`editor-screen.md`](editor-screen.md)),
which takes the same number from `SettingsService.current` — a one-shot read
taken as the dialog opens, since a dialog has no reason to correct itself
while it is up.

**Delete forever is a second trigger for a purge that already existed**
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)). The tap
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

**Every delete a person confirms names what it takes from the copies that
forked off it.** A conflict copy's history starts at the fork; everything
before that belongs to both notes and is stored once, under the original's
record id
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md) §4). So
purging the original destroys versions the copy reaches no other way, and
until the question said so the app destroyed them silently.

All four questions in `trash_confirmations.dart` take a count and append one
sentence built in one place, so the four cannot drift apart — and zero
appends nothing, so a note nothing forked off asks exactly the question it
always asked, word for word. The count comes from
`NoteService.countHistoryDependentsOf`: a local walk over
`forked_from_record_id` across the notes already on the device, transitive,
through trashed links and counting only live notes. Nothing is stored,
nothing is pushed, and a dependent going in the same act does not count —
trashing a note together with the only copy of it raises nothing, because
afterwards nothing live is left to have lost anything.

**Two paths are exempt, for two different reasons.**

- **The window expiring asks nobody**, which is the commonest purge of all.
  Holding the note back instead would be storage the user can neither see nor
  reclaim, so the dependency is stated on the trashed note's own card while
  the clock is still running: *"1 note shares this note's history"*. The
  count comes from `watchHistoryDependentCounts`, watched rather than read
  with the card, because the note that ends the dependency is somewhere else
  entirely — trashing the last copy has to take the line off a card on this
  screen.
- **Keep-one raises nothing.** It trashes the copy, ADR-0027 §5 requires that
  flow to stay free of modals, and the copy is then here, where its card says
  what depends on it ([`conflict-review.md`](conflict-review.md)).

The screen's own two questions read the count rather than adding the cards
up. One live copy can hold its past under two notes in the trash at once — a
chain whose middle is also trashed — so a sum would count it twice.

**A trashed note opens in the ordinary editor, read-only.** It learns that
from `Note.trashedAt` — the row the editor already watches — rather than from
a flag the trash screen passes in, so a note restored underneath an open
editor becomes editable with nothing having to say so. The bottom bar is
disabled entirely but for the more button, whose sheet is its own two entries
rather than the live note's list greyed out: in the trash there is nothing to
search, colour or label. Restoring or deleting forever from that sheet pops
the screen.

**A tap anywhere on the note says why nothing happened** — the title, the
body, or any of the controls the trash greys out. One notice, one wording,
one **Restore**, and unlike the sheet's it leaves the user in the editor:
they tapped the note to edit it, and it is now a note they may edit. Repeated
taps replace the notice rather than queue behind it, since tapping around a
note that will not take an edit is the ordinary thing to do here.

The two halves are wired differently, and the difference is forced by what
they wrap. Over the title and body it is a `Listener`: a read-only
`AppFlowyEditor` still handles taps to move the caret and select text, so a
gesture detector there would lose the arena to the editor's own recognisers,
and absorbing the pointer instead would take scrolling and selection with it.
A listener never enters the arena at all, so both happen; it compares the up
position against the down one so a scroll is not announced as a tap. Over a
disabled control it is a `GestureDetector` (`SayWhyDisabled`): that button
has `onPressed: null` and registers no recognisers, so there is no arena to
lose, and opaque hit-testing catches the tap over its padding too.

**The more button never joins in.** It stays enabled and stays silent — it is
the one control here that works, and the only way out of the trash from
inside the editor.
