# `list` — the notes a person opens the app to

The screen the app opens on: the account's notes as Keep lays them out,
drawn from windows of a projection the core owns.
[`mobile/doc/architecture/notes-list.md`](../../architecture/notes-list.md)
is how it is built — the view's lifecycle, the packing, and the two
traps that bind the layout.

```text
lib/notes/list/
  notes_list_screen.dart     the scaffold, the app bar, the sections,
                             the drawer hook, the plus, the pause
  open_notes_view.dart       the view state: the id, the cards that
                             arrived, the pinned count, the pending
                             range, whether another route is on top
  layout/                    the packing, the sliver adapter, the
                             height prediction, the reserved picture
                             boxes
  preview/                   the rows a card draws of a note's text,
                             planned once and drawn from that plan
  widgets/                   one card, and the drawer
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
- **No length is inferred from a changed range.** `ViewCount` is the
  only statement of a view's length.
- **The list never scans, filters or sorts what it holds.** A changed
  range is answered by asking the core again.

What is not here: selection and the batch bar, the sort sheet, the
colour and label sheets, dragging a card, the trash and labels screens,
the settings screen, search, the sync indicator and the copy notice,
and the bytes behind a picture. Each is a sibling unit's; the space each
needs is left and named.

## The one edge it has

`core`, through `mobile/lib/core/**`. Nothing here names
`package:keepclone_core`, opens a database or reaches a server.
