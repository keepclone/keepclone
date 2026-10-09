# `editor` — writing one note

The screen a person writes a note on, and the layer under it that turns
what a soft keyboard reports into the core's operations. `ADR-0039`
settles its shape; [`mobile/doc/architecture/editor.md`](../../architecture/editor.md)
is how it is built and what the platform does that looks like a bug.

```text
lib/notes/editor/
  note_editor_screen.dart    the scaffold, the scroll view, the bars
  open_note_editor.dart      the view state: the session, the keystroke
                             path, the reconcile, the anchor
  note_body_controller.dart  the core's runs painted over a field
  note_body_field.dart       the one TextField over the whole body
  note_checklist_body.dart   the rows, `List item` and the checked
                             section, while the boxes show
  checklist_fields.dart      a controller and a focus per row, and
                             their lifetime
  note_title_field.dart      the title, its `next` key, its clear
  note_pictures.dart         the collage above the title, the viewer
                             pushed over it, a pick attached
  relative_time.dart         "3 hours ago": the one way the app says
                             how long ago, and "Sep 12" past a week;
                             sync's words and the devices screen reach it
  input/                     the mapping, and nothing else
  drag/                      the drag as a value, and the handle
  widgets/                   the bars, the chips, the picker, a row,
                             the menu, the answers a disabled control
                             gives
```

## What it owns, and what it deliberately does not

It owns **drawing one note and sending what the person did to it**. It
owns no rule about what typing *means*: what a list marker is, when one
continues, how numbered lines renumber, how typing groups into undo
steps, what a checklist is — every one of those is the core's
(`core/doc/architecture/document.md`), and `ADR-0038` r4 is why. The
shell sends operations and draws answers.

The list of notes, the trash screen, the label sheet, the palette and
its sheet, and the sync strip are not here: they are their own slices,
and what this one takes from them is a parameter. The note's pictures
are drawn here with `pictures`' grid, tile and viewer, and sent as the
note's own
operations — `AttachPicture`, `RemoveAttachment` — through this
session. Whether
the note is in the trash is not one of them: it is the note's own
`Note.trashedAt`, read on every draw, so a note trashed on another
device while it is open locks in place; one deleted for good there is
the core's `NoSuchNote`, and the screen closes on it
([editor.md](../../architecture/editor.md#a-note-gone-from-the-account-closes-the-editor));
one the core will no longer read — a fault, the account closed under
it, the core not answering at all — or will not store what was done
to it locks in place and says why
([editor.md](../../architecture/editor.md#a-read-no-second-read-cures-a-write-the-core-will-not-store-or-a-core-that-does-not-answer-locks-the-editor)).

## Why `input/` is a directory and not three functions in the screen

The four files under `input/` have **no Flutter in them, no note id and
no core client**: they are functions over strings, integers and the
core's `Operation`. Two things follow.

The first is that the whole of the mapping is testable without a
keyboard, a widget or a bridge, which is what
`test/notes/editor/input/` does — and the mapping is where the silent
bugs are, because a text field counts UTF-16 code units and every
offset the core takes counts Unicode scalar values, against the view
the operation names (`../../architecture/editor.md`).

The second is that the checklist's per-row fields use the same layer
unchanged. A row sends the same operations with its line's start added
(`input/line_starts.dart`); putting the mapping in the body's
controller would mean writing it twice, and two mappings that disagree
by one emoji is the defect that is hardest to see. Nothing under
`input/` knows what a checklist is.

## Its edges

`core`, through `mobile/lib/core/**`. Nothing here names
`package:keepclone_core`, opens a database or reaches a server.

`pictures`, through its grid, its viewer, its picker port and the loop
that attaches a pick: the collage above the title is the card's own
packing, measured at the editor's width.

Nothing of `sync`. The presence the list or the sync screen was under
is handed across the push, because a pushed route is not under
`SyncRunning`, and on to the pictures; it is typed as `core`'s
`StatusPresence` (`lib/core/status_presence.dart`), the `Status` and a
signal that it may have moved, which `SyncPresence` implements. `sync` reaches
this slice — the set-aside card's *Open note* pushes the screen, and
its "Last synced …" says time through `relative_time.dart`, the words
the more sheet's "Edited …" and "Deleted …" say it in — so the edge
runs one way.

`auth` reaches `relative_time.dart` too: the devices screen says when
a device was last seen, and a key created and last used, with
`relativeTimeOrDate`. Nothing here reaches `auth`.

`labels`, through `open_label_sheet.dart` and `label_words.dart` and
nothing under them: a label chip and the more sheet's `Labels` open
the batch bar's label sheet over the one note, and the `#` picker says
a refused create in the labels' own words. The sheet is `labels`', and
it reaches nothing of the editor back.

`shared`, through the one question — the trash's and the delete
forever's, which the list asks too and so lives here — the panel
before the first draw, and the shared sentences.

`colour`, through the palette and its sheet: the screen is drawn on
the note's colour as the palette paints it, its controls wear the
palette's one rung over it, and the strip's `Colour` opens the batch
bar's colour sheet over the one note. What a pick sends is this note's
`SetColour`; `colour` reaches nothing of the editor back.
