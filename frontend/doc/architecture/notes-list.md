# The notes list, and how it works out where its cards go

The list is a masonry: a card is as tall as what it holds, and short notes
sit beside long ones. Nothing measures a card by building it — the heights
are worked out first, packed in plain Dart, and handed to a stock
`SliverGrid`. The decision and the alternatives it was chosen over are
[ADR-0031](../../../doc/adr/0031-the-notes-list-computes-its-own-layout.md);
this page is how the built thing is put together.

Everything here lives under
`lib/notes/presentation/notes_list/`.

## The four pieces

| Piece | What it is | Where it is tested |
|---|---|---|
| `widgets/note_card.dart` — `NoteCardGeometry` | every number a card's height is made of, and the two rules that bound its text | `note_card_test.dart` |
| `layout/note_card_metrics.dart` | how tall one card will be, at a column width and a text scale | `note_card_metrics_test.dart` |
| `layout/masonry_layout.dart` | given heights, a column count and spacings: rects, the exact extent, and the index range an offset can see | `masonry_layout_test.dart` |
| `layout/masonry_grid_delegate.dart` | four methods forwarded, so `SliverGrid` can render the above | `notes_list_screen_test.dart` |

**The durable asset is the model; the sliver is an adapter.** `MasonryLayout`
is a value with no widget in it, and it is what a later drag-to-reorder will
ask which index a point lands on. The delegate is thirty lines of forwarding
and is replaceable — see "If the adapter ever breaks" below.

## Why a delegate can do this

Flutter ships no `SliverGridDelegate` that varies a tile's main-axis extent,
but it forbids none either: `SliverGridLayout.getGeometryForChildIndex`
returns a full `SliverGridGeometry`, `mainAxisExtent` included, and the
framework's own documentation says tiles may be placed arbitrarily. What was
missing was never the seam — it was the heights, and those arrived when a
note's preview started travelling out of the list query with the note
([`editor.md`](editor.md)) instead of being read per card.

Two properties make the adapter well-behaved rather than merely allowed.

**Scroll offsets never decrease as the index grows.** A card's offset is the
minimum of the column offsets before it, and placing a card only ever raises
one of them, so the minimum cannot fall. `RenderSliverGrid.performLayout`
takes its leading scroll offset from the first index it builds and from
nothing else, which is only correct under exactly this property. It holds by
construction and `masonry_layout_test.dart` asserts it anyway, over
generated heights.

**The first visible index is not the first index past the offset.** Extents
vary, so a tall early card can still overlap a later short one that is
already gone. `minIndexAt` therefore answers with the smallest index whose
*trailing* edge is past the offset. It is a binary search over a running
table of the deepest edge reached so far, which is non-decreasing even
though the individual bottoms are not.

**The extent is exact, not extrapolated.** `computeMaxScrollOffset` returns
the packed height. `SliverGrid` asks its child delegate for an estimate
first and falls back to the grid layout when it declines — which the stock
builder delegate always does — so nothing else has to be wired up for the
scrollbar to be honest at every offset.

## The prediction, and the one thing that keeps it true

`NoteCardMetrics` walks the card's rows in the order `NoteCard` draws them —
marker and title, the gap, the preview, the label strip — measuring each run
of text with a `TextPainter` configured the way the `Text` above it is.

The hazard is structural: **a card is described twice**, and if the two
descriptions drift the list draws its cards on top of each other. Two things
hold them together.

- **Every fixed number lives once**, in `NoteCardGeometry`, and both the
  widget and the metric read it from there. Where Material's own defaults
  could not be predicted they stopped being defaults: the card's margin and
  the chip's padding, label padding, outline and density are set on the
  widgets explicitly.
- **The prediction is asserted against the laid-out card**, exactly, across
  a matrix of twelve arrangements at two column widths and three text
  scales. That test is the approach, not a nicety. If a case ever cannot be
  made exact, the thing to do is say so — a tolerance hides the next drift
  as well as the current one.

**One Flutter constant is mirrored and cannot be shared:** `_kChipHeight`
(32) is private, and a chip's height is `max(32 - padding, label) + density
+ padding + outline`. The matrix test is what will notice if a release moves
it.

## A colour is a surface, and deliberately not an input

A note's colour is `Card.color` and nothing else
([ADR-0033](../../../doc/adr/0033-note-colour-is-a-hex-rendered-per-brightness.md)).
It adds no row, so it is not a term in the prediction and
`NoteCardGeometry` does not mention it: a coloured card and an uncoloured
one holding the same thing are exactly as tall as each other, and
`note_card_metrics_test.dart` carries that as a case of its own as well as
two coloured arrangements in the matrix.

That is the whole reason to state it. Every other thing a card shows is a
row, and a colour that had been added as one — a strip, a bar down the edge
— would have had to enter the arithmetic above, where anything that enters
is a number that can drift.

`NotePalette.surfaceOf` resolves the note's stored hex against the
brightness the app is in, and answers null for Default *and* for a value
this build cannot read. Null is what `Card.color` wants for "the theme
decides", so the unreadable case needs no branch here at all.

**`surfaceTintColor` is cleared on the card.** `Material` blends the tint in
at the card's elevation, so a card handed a swatch would paint something
near it rather than it — invisible in light, and enough to miss a contrast
bar in dark. Material 3 already defaults it to transparent; the card states
it because a swatch is not a default worth inheriting, and
`note_card_test.dart` asserts the colour that reaches the screen rather than
the one that was passed in.

### A `Chip` paints an opaque `canvasColor`, whatever its `backgroundColor` says

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/widgets/note_card.dart
    - frontend/lib/notes/presentation/note_editor/widgets/note_label_chips.dart
    - frontend/lib/core/theme/app_theme.dart
```

`RawChip` wraps itself in a `Material` with no colour of its own, and a
`Material` of the default `canvas` type falls back to `ThemeData.canvasColor`
— `colorScheme.surface`, under Material 3. The chip's `backgroundColor` and
`color` only reach the `Ink` *inside* that `Material`, which the M3 defaults
leave unset. So a chip on a coloured card is a grey blob over the swatch, and
no chip property reaches the thing painting it.

The lever is the theme: `AppTheme.chipsWithoutAFill` is the app theme with
`canvasColor` taken away, and both chip strips — the card's labels and the
editor's — run on it. It costs nothing on an uncoloured note, where the fill
and the surface behind it are the same colour. `note_card_test.dart` reads
the `RenderPhysicalShape` the chip paints and asserts it is transparent, so a
Flutter release that changes this fails there rather than on screen.

## Recomputing, and when

`_NotesMasonry` is stateful for one reason: **the heights are not worked out
in `build`.** Measuring the account costs a `TextPainter` layout per card,
and the list rebuilds whenever sync publishes.

The layout is rebuilt when any of these move, and reused otherwise:

- the items, the label index, or the column count — through
  `didUpdateWidget`
- the width, which arrives from a `LayoutBuilder`
- the text scale or the theme — through `didChangeDependencies`
- **the attention markers.** A marker takes 22 pixels off the title's width,
  which is enough to wrap it onto another line. It is an input for that
  reason and not for its own sake.

`NoteCardMetrics` memoizes per card, so an edit to one note re-measures that
note rather than the account. A recompute keeps the existing instance when a
fresh one would measure the same, which is what makes the memo survive
anything but a width, scale or theme change.

**The memo is keyed on the content it measured, never on a stamp standing
in for it.** It was first keyed on the note's id and `updatedAt`, which
reads like the note's content version and is not one: writing a body writes
the *document* row and deliberately leaves the note row alone
([`editor.md`](editor.md)). A card measured before the body was typed kept
that height, and the note overflowed its tile by every line the user had
since added. The key is now the `NoteListItem` itself — a value, so it
compares by content and costs a reference rather than a copy of the text —
with the strip's entries and the marker beside it.

## Sections, and the two index spaces they create

Pinned notes sit under a `Pinned` header and the rest under `Others`, which
is what tells a user why three notes moved to the top. No card carries a pin
marker, and none carries a pin control: the section is the whole of what the
list says about pinning, and the controls are the editor's and the selection
bar's.

**Headers appear if and only if something is pinned.** With nothing pinned
the list is one grid over every note, at the padding it always had; with
everything pinned there is a `Pinned` header and nothing after it, because a
header over an empty grid claims there is more below it.

The shape is a `CustomScrollView` holding, per section, a `SliverToBoxAdapter`
header and a `_NotesMasonry` — which is a **sliver**, and therefore belongs in
a scroll view and nowhere else. Each section gets its own instance, so each
has its own `MasonryLayout` over its own heights: one layout sliced in half
would draw the second section at the first's scroll offsets. Measuring does
not double, because an instance measures only the notes it was handed.

**Two sections mean two index spaces**, and that is where this goes wrong
quietly. An `itemBuilder` that reaches for the whole list instead of its own
instance's slice compiles, renders, and repeats the pinned notes under
`Others`. Neither empty case catches it; the ordering assertion in
`notes_list_screen_test.dart` does.

Which notes are in which group is `NotesListState.pinnedNotes` /
`otherNotes` — derived getters over a list the query already ordered
pinned-first (`data/note_repository.dart`), so there is no second list to
disagree with `notes` and no partitioning in the widget.

A note keeps its pin when it is archived, so **the archive sections its
notes too**. Keep unarchives on pin instead; changing that is a question for
`NoteService`, not for this screen.

## The order the list runs in, and which way

Three orders — last edited, date created, title — and, on the one in force,
a direction. Both sit on `NotesListState` for the session and neither is
written anywhere; `F055` is where the order, and the direction with it,
starts being remembered.

Both are **query** state and not list state. A drift stream carries its own
`ORDER BY`, so changing either re-subscribes (`notes_list_cubit.dart`) and
nothing is ever reversed in memory — which is also why the cubit's guard has
to compare both before it drops a subscription and builds a new one.

`widgets/sort_order_sheet.dart` stays a radio list and stays one tap.
Tapping a row that is not in force picks that order at its
`naturalDirection` — title A to Z, both dates newest first — so a reversal
never carries across and "Date created" cannot quietly come to mean oldest
first. Tapping the row that *is* in force, or the arrow it carries, turns it
around; a radio that is already on reports that tap only because the row is
`toggleable`. Only that row carries an arrow, because one on any other would
state a direction the list is not running in.

### A direction reverses one ordering term, and the four beside it are not it

```yaml
trap:
  binds:
    - frontend/lib/notes/data/note_repository.dart
    - frontend/lib/notes/domain/note_sort_direction.dart
```

`watchNotes` orders by `pinned DESC` and then by `_termsFor(order,
direction)`, which for the title order is four terms. The direction reaches
exactly one of them — `updated_at`, `created_at` or `title_folded`,
whichever the order is named after. The others look every bit as flippable
and are not:

- **`pinned DESC`** is not part of an ordering at all. Pinning exists to
  override one.
- **`title_folded = '' ASC`** buckets the untitled notes last. It is a
  bucketing rule and not a place in the alphabet — an untitled note has no
  title to show in reverse — so flipping it answers "reverse the titles"
  with a screen of notes that have none.
- **the tail's `updated_at DESC`** is the residual order of a bucket the
  user is not sorting.
- **`id ASC`** is a tie-break and only has to be stable, since `updated_at`
  is stored to the second.

Nothing throws when this is got wrong. The list comes back in an order
nobody asked for, and a plausible-looking one. What catches it is that
`note_service_test.dart` asserts both directions of the title order by
**position** rather than by membership: the pinned note stays first though
its name now sorts last, and the untitled pair stays the tail, still newest
edited first.

The same reasoning is why an omitted `direction` is `null` rather than a
constant: there is no one direction natural to all three orders, so a
`descending` default would have turned every existing unqualified title
query into Z to A.

## Multi-select, and the gesture it leaves behind

A long press on a card enters multi-select and selects it; a tap while one
is on adds a note or takes it out, and the app bar is replaced by
`widgets/selection_app_bar.dart` — close, the count, pin, colour, label, and
an overflow carrying archive and delete. While it is up the button that
makes notes is hidden, the drawer's edge swipe is off, and the system back
gesture leaves the selection instead of the screen.

**The selection is a set of ids on `NotesListState`.** Ids and not items,
because the list underneath re-emits: a note another device edits arrives as
a new `NoteListItem` under the same id. `selecting` is "the set is not
empty", so there is no second flag to disagree with it, and everything the
bar shows — the count, whether the pin control pins or unpins, which colour
is ticked — is a getter over that set and the visible notes.

Three rules keep it honest, all in the cubit:

- **`_emitVisibleNotes` prunes it to what is still visible.** A note
  trashed on another device drops out rather than being acted on by the next
  press, and the count can never read higher than what is on screen.
- **Pruning to empty leaves multi-select**, which is the same rule as
  deselecting the last note by hand. It is also what ends the mode after an
  archive or a delete: those take every selected note out of the view it was
  selected in, so nothing has to clear the selection explicitly.
- **`_switchTo` clears it.** The drawer is out of reach while selecting, so
  nothing drives this today; it is what keeps a selection from surviving a
  view change if one ever can.

### One recognizer per card, and only half of it is used

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/widgets/note_card.dart
```

The long press belongs to `F026` as much as to selection: the interaction is
one gesture — press to select, keep holding and move to drag — and it cannot
be built from a `LongPressDraggable` beside a long-press callback, because
both want the pointer at the same instant and the arena grants it to one of
them.

So the card wraps its `Card` in a plain `GestureDetector` and gives it
`onLongPressStart`. Flutter builds **one** `LongPressGestureRecognizer` for
the whole `onLongPress*` family, so the drag's `onLongPressMoveUpdate` is a
second callback on that same recognizer rather than a competitor to it. It
is deliberately unwired: a half-built drag is worse than none and would be
rewritten there. `InkWell.onLongPress` would have been the wrong recognizer
— it reports the press and nothing after it.

### The selection border is paint, not layout

The card's `shape` carries a `BorderSide` when it is selected. A `Material`
draws a shape's border *inside* the box it was given, so the card does not
move and `NoteCardMetrics` never hears about selection — which is the whole
point, since the memo in `_NotesMasonry` is keyed on content and a card's
predicted height must stay a function of what it holds. Selection is
therefore *not* among the inputs the layout is recomputed on.

`note_card_test.dart` measures a selected card against an unselected one and
asserts the heights are equal, and lays a selected card out in its predicted
box. If that ever fails, the answer is an overlay —
`Positioned.fill(IgnorePointer(DecoratedBox(...)))` over the card's child,
which costs no layout by construction — and never a term in
`NoteCardGeometry`.

### A batch is one transaction and ten records

`NoteService.setPinned`, `setArchived`, `setColourOfAll`, `trashAll`,
`restoreAll`, `addLabelToAll` and `removeLabelsFromAll` each open one
transaction around the existing per-note writes. Ten notes are ten rows, ten
snapshots and ten outbox rows however it is written — a note is the unit of
sync ([ADR-0011](../../../doc/adr/0011-one-snapshot-per-note.md)) — so the
transaction buys atomicity and nothing else. `Transactor` is reentrant,
which is what lets the batch reuse the single-note paths: each `markDirty`
still lands inside the transaction that wrote the row it promises
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).

**The bar's actions set a value; they do not toggle one.** A selection can be
mixed, and ten `togglePinned` calls over a mixed selection invert each note
rather than doing what the user pressed. The pin control reads
`allSelectedPinned` and unpins only when every selected note is already
pinned. The single-note toggles stay as they are: the editor is their caller,
and a toggle is the right verb for one note with its state on screen.

Labelling a selection is the same screen one note uses
(`presentation/labels/labels_screen.dart`), over a list of ids: a row is
ticked when every
selected note carries the label, shows a dash when only some do, and a press
means "on unless they all have it already".

## What this leaves for later

- **Reordering.** The model already knows every card's rect, so "which index
  is under this point" is a method on `MasonryLayout` rather than a reach
  into the render tree. That is the reason the geometry is a value — and the
  recognizer the drag escalates out of is already on the card, with its
  movement callback free.
- **A width-derived column count.** The count is an input, so deriving it
  from the available width is one line here rather than a rewrite.
- **The trash's layout.** Its cards read the same `NoteListItem` this list
  does ([`trash.md`](trash.md)), but `trash_screen.dart` keeps its
  fixed-extent grid and its own card. The layout model is reusable there
  whenever that is worth doing.

## If the adapter ever breaks

The symptom is cards drawn on top of each other or gaps between them, and
the first thing to check is the prediction matrix rather than the sliver.

If `RenderSliverGrid` itself turns out to misbehave, the fallback is neither
a package nor a render object: it is the same `MasonryLayout` driving a
`Stack` of `Positioned` children inside a `SingleChildScrollView`. That
loses lazy building — and nothing else, because the geometry is already
exact rather than discovered. Take it only after writing down what the
render sliver actually did.

## A `Chip`'s outline is layout, not paint

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/layout/**
```

`_RenderChip` sizes the content box, applies half the density adjustment and
adds the padding — and then `Ink` pads its child by the decoration's
`dimensions`, which for a shape with a one-pixel `BorderSide` is
`EdgeInsets.all(1)`. So a chip is two pixels wider and two taller than
Material's own arithmetic accounts for. `NoteCardMetrics` predicted 144.5×28
against a measured 146.5×30 until that was found, which is one chip row of
error on a card.

## A `SliverGrid`'s scroll extent is already exact if its layout's is

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/layout/**
```

`SliverChildBuilderDelegate.estimateMaxScrollOffset` returns null, and the
usual next step is `_extrapolateMaxScrollOffset`, which averages the
children on screen over the ones that are not — wrong for a masonry.
`SliverGrid` overrides that fallback with
`gridDelegate.getLayout(constraints).computeMaxScrollOffset(...)`, so a grid
layout that knows its own height needs no child-delegate subclass at all.
One was written and then deleted, and only a test that scrolls to the end
and checks the last card sits flush proves which of the two is answering.
