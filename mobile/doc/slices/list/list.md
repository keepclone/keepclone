# `list` — the notes a person opens the app to

The screen the app opens on: the account's notes as Keep lays them out,
drawn from windows of a projection the core owns.
[`mobile/doc/architecture/notes-list.md`](../../architecture/notes-list.md)
is how it is built — the view's lifecycle, the packing, and the two
traps that bind the layout.

```text
lib/notes/list/
  notes_list_screen.dart     the scaffold, its app bars, the two
                             sections over one scroll view or the
                             trash, the destination showing and the
                             trash's actions while it shows, the drawer
                             hook, the plus, the pause, the batch
                             runs, where a drag is offered, the move a
                             drop sends, and their sentences
  masonry_section.dart       one section's masonry, and the host of a
                             drag in it: the lift, the preview order,
                             the edge scroll, the drop and the order
                             held until the answer
  open_notes_view.dart       the view state: the id, the sort and the
                             filter it was opened under, the cards that
                             arrived, the pinned count, the pending
                             range, how many pauses are standing
  selection.dart             the selected ids, and the one read of a
                             card's own pin
  notes_destination.dart     a view the drawer shows: a filter and the
                             title beside it
  trash_view.dart            the trash as a destination draws it: its
                             bar with Empty trash, the window line, one
                             masonry with each card's action row
  trash_actions.dart         what the trash sends while it shows: the
                             window read, restore, delete forever and
                             Empty trash, one at a time
  layout/                    the packing, the sliver adapter, the
                             height prediction, and where a point
                             drops a card
  drag/                      a drag as a value — its target, the order
                             it previews, the neighbours a drop names —
                             the copy in the hand, and the slide a card
                             makes when the section re-packs
  preview/                   the rows a card draws of a note's text,
                             planned once and drawn from that plan
  widgets/                   one card, the drawer, the batch bar, the
                             sort sheet, a trashed card's action row,
                             the question before Empty trash, and the
                             banner over notes a failed read kept
  theme/                     the card's own text numbers
```

## What it owns, and what it deliberately does not

It owns **drawing, measuring and the view state around them**. Which
notes a view holds, in what order, where the pinned section ends, what
a card shows, how a label name folds and what a rank is are the core's
(`core/doc/architecture/application-api.md`); `ADR-0038` r4 is why. The
shell opens a view with the sort the device's settings carry, asks how
many cards it has, asks for a range of them, and draws what comes back.

What follows from that is easy to get wrong, and each is checked:

- **`pinned_count` sections the list, never a card's own `pinned`.** A
  windowed shell cannot find the boundary by scanning, and a card that
  carried a pin marker would be re-deriving an answer the core gave.
  The one read of `pinned` is `everySelectedIsPinned`, which decides
  what the batch bar's pin sets and nothing about the sections.
- **No length is inferred from a changed range.** `ViewCount` is the
  only statement of a view's length.
- **The list never scans, filters or sorts what it holds.** A changed
  range is answered by asking the core again.
- **A drop names neighbours from its own section.** The core places
  the note in the account's one order, between the two it is given or
  right after the previous when they do not ascend
  (`core/doc/architecture/application-api.md`). Pinned and Others
  interleave in that order, so a neighbour from across the pinned
  boundary can land the card where nobody dropped it; a drag never
  pins or unpins either.

- **A batch is one command.** `ActOnNotes` over the selected ids and
  `EmptyTrash` over the whole trash; the core says which notes took it
  and which refused, and raises one change per open view, so no Dart
  code loops over notes and no batch pauses the view.

What is not here: the labels screen and the label sheet (their own
slice, `labels`), the palette and the colour sheet (`colour`), the
settings screen (its own slice, `settings`), search, and a picture:
the collage's packing, the tile in each box a card reserves and the
viewer are `pictures`'. Each is a sibling unit's;
the space each needs is left and named.

## Its edges

`core`, through `mobile/lib/core/**`; `editor` through its screen,
which is what a route is, and the two questions below and nothing
else; `sync` through its two hosted surfaces — and also through the
presence, which the list hands to the
pictures it draws and the editor it pushes, and through `RunCovered`,
the type of the pause the list hands the surfaces it hosts, so the
routes they push cover the list as its own do; `pictures` through the
packing, the tile and what a tile reaches;
`labels` through its screen and the function that opens its
sheet; and `colour` through the palette a card is filled from and the
sheet the batch bar opens. The questions before a trash and before a
delete forever are the editor's, which asks them too. `shared` through
the one question, the panel for a read that failed with no notes held,
the shared sentences and the dialog a not-built drawer tile answers
with, which the editor's not-built controls show too. Nothing here names
`package:keepclone_core`, opens a database or reaches a server.
