# `list` — the notes a person opens the app to

The screen the app opens on: the account's notes as Keep lays them out,
drawn from windows of a projection the core owns.
[`mobile/doc/architecture/notes-list.md`](../../architecture/notes-list.md)
is how it is built — the view's lifecycle, the packing, and the two
traps that bind the layout.

```text
lib/notes/list/
  notes_list_screen.dart     the scaffold, the two app bars, the
                             sections, the drawer hook, the plus, the
                             pause, the batch runs and their sentences
  open_notes_view.dart       the view state: the id, the sort and the
                             filter it was opened under, the cards that
                             arrived, the pinned count, the pending
                             range, how many pauses are standing
  selection.dart             the selected ids, and the one read of a
                             card's own pin
  act_on_selection.dart      a batch: one command per note, and what
                             each answered
  notes_destination.dart     a view the drawer shows: a filter and the
                             title beside it
  trash_screen.dart          the trash: the same view under the Trash
                             filter, the window line, one masonry,
                             Empty trash, the read-only editor push
  layout/                    the packing, the sliver adapter, the
                             height prediction, the reserved picture
                             boxes
  preview/                   the rows a card draws of a note's text,
                             planned once and drawn from that plan
  widgets/                   one card, the drawer, the batch bar, the
                             colour, label and sort sheets, the
                             question before a trash, and a trashed
                             card's action row and its two questions
  theme/                     the eleven colours, and the card's own
                             text numbers
```

## What it owns, and what it deliberately does not

It owns **drawing, measuring and the view state around them**. Which
notes a view holds, in what order, where the pinned section ends, what
a card shows, how a label name folds and what a rank is are the core's
(`core/doc/architecture/application-api.md`); `ADR-0038` r4 is why. The
shell opens a view with the sort the device's settings carry, asks how
many cards it has, asks for a range of them, and draws what comes back.

Three things follow that are easy to get wrong and are checked:

- **`pinned_count` sections the list, never a card's own `pinned`.** A
  windowed shell cannot find the boundary by scanning, and a card that
  carried a pin marker would be re-deriving an answer the core gave.
  The one read of `pinned` is `everySelectedIsPinned`, which decides
  what the batch bar's pin sets and nothing about the sections.
- **No length is inferred from a changed range.** `ViewCount` is the
  only statement of a view's length.
- **The list never scans, filters or sorts what it holds.** A changed
  range is answered by asking the core again.

- **A batch is one command per note.** The core has no command over a
  set of notes, so what a batch did is composed from one reply each,
  with the view paused for the run and drained once.

What is not here: dragging a card, the labels screen (its own slice,
`labels`), the settings screen (its own slice, `settings`), search, and the bytes behind a
picture. Each is a sibling unit's; the space each needs is left and
named. The label sheet is built and not offered: nothing the core
answers says which selected notes carry a label by id
(`../../architecture/notes-list.md`).

## Its edges

`core`, through `mobile/lib/core/**`; `editor`, `sync` and `labels`
through one screen or widget each, which is what a route or a hosted
surface is. Nothing here names `package:keepclone_core`, opens a
database or reaches a server.
