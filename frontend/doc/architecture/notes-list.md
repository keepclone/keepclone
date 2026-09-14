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
| `../preview/note_preview_plan.dart` | which rows a preview draws as, how many lines each may take, and how tall they come to | `note_preview_view_test.dart`, `note_card_metrics_test.dart` |
| `../preview/note_preview_view.dart` | those rows, drawn — and nothing measured | `note_preview_view_test.dart` |
| `../attachments/attachment_grid_plan.dart` | which of the note's pictures pack into which rows, the box each fills, and how tall the collage comes to | `attachment_grid_plan_test.dart`, `note_card_metrics_test.dart` |
| `../attachments/attachment_grid_view.dart` | those boxes, drawn — and nothing measured ([`attachment-grid.md`](attachment-grid.md)) | `attachment_grid_view_test.dart` |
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
the collage, marker and title, the gap, the preview, the label strip —
measuring each run of text with a `TextPainter` configured the way the `Text`
above it is.

The hazard is structural: **a card is described twice**, and if the two
descriptions drift the list draws its cards on top of each other. Three
things hold them together.

- **Every fixed number lives once**, in `NoteCardGeometry`, and both the
  widget and the metric read it from there. Where Material's own defaults
  could not be predicted they stopped being defaults: the card's margin and
  the chip's padding, label padding, outline and density are set on the
  widgets explicitly.
- **Neither the preview nor the collage is described twice at all.** Each is
  a plan — `NotePreviewPlan` carrying the rows, their spans, their line
  budgets and their heights; `AttachmentGridPlan` carrying the rows of
  pictures and the exact box each tile fills — worked out by the metric and
  *handed to the card*, which draws them and measures nothing. `NoteCard`
  takes both as constructor arguments, and `_NotesMasonryState._cardFor`
  passes the plans the height was taken from. The rest of the card — title,
  chips, gaps — is still described twice.
- **The prediction is asserted against the laid-out card**, exactly, across
  a matrix of arrangements at two column widths and three text scales, with
  styled runs, headings, blank lines and checklists among them. That test is
  the approach, not a nicety. If a case ever cannot be made exact, the thing
  to do is say so — a tolerance hides the next drift as well as the current
  one.

**One Flutter constant is mirrored and cannot be shared:** `_kChipHeight`
(32) is private, and a chip's height is `max(32 - padding, label) + density
+ padding + outline`. The matrix test is what will notice if a release moves
it.

### What a card reserves for a picture

A card draws the first two rows of the collage — six pictures — and nothing at
all for what is past them. The term it adds to the prediction is the plan's
height plus one gap above the title row, and it is **zero for a note that
holds no pictures**, so most cards are exactly the height they always were.

**The reservation never depends on a byte.** The dimensions are on the note's
own record, a tile that has not been fetched draws a flat placeholder in
exactly the box its picture will fill, and one whose blob is gone draws a
broken glyph in the same box — so a card is exactly as tall before a download
as after. The matrix asserts that with one picture, two, three, four, six and
seven, with a screenshot that makes a card taller than the screen, and with
three panoramas that make a row a hairline.

### The strip's leading icon

An attachment that is not a picture is drawn nowhere in the collage. The card
says the note holds one with a single round play icon at the head of the label
strip — one icon whatever the count, answering no tap — and **the strip is
drawn for that icon alone on a note carrying no labels**.

That is why `_stripHeight` walks the `Wrap`'s runs rather than multiplying a
count by one chip height. Every chip holds one line of the same style, so a
strip of chips alone is uniform; the icon is a fixed 24 pixels and at a narrow
width can end up on a run of its own with nothing to set that run's height but
itself. The arithmetic mirrors `RenderWrap`'s, including how it groups the
gaps: a finished run contributes its height *and* the gap after it, and the
last contributes only its height.

## What a card draws for the note's text

A card renders the note's own formatting, at the card's size rather than the
editor's: headings, bold, italic and underline stand in the same *relation*
to body text as they do in the editor, and a paragraph break is a line break
rather than a space. The numbers both sides read are in
`../note_text_styles.dart` — stated at the editor's body size of 16 and
rescaled to the card's `bodyMedium` — so parity is one shared value rather
than two sets of numbers that drift.

**The two budgets are different, because Keep's are.**

| | what is counted | how much | past it |
|---|---|---|---|
| a text note | wrapped lines | ten on the list, three in the trash | the last line ellipses |
| a checklist | items | ten on the list, three in the trash | a row of `…`, then a row counting the ticked items |

A text note draws as **one row**: the whole preview as a single span with a
line break between its lines, so one `TextPainter` measures it and `maxLines`
spends the budget and draws the ellipsis for free. A checklist draws **one
row per unticked item** — an empty box, an optional indent, and the item's
text wrapping to at most three lines. An item that wraps still spends one of
the ten, which is the rule Keep runs on and the reason the two budgets cannot
be one budget.

A ticked item is not drawn, and its words never reach the stored preview at
all; what is left of it is the count on the last row. The eleventh and
twelfth rows appear only when there is something to say, and the trash draws
neither ([`trash.md`](trash.md)).

**Nothing here is a control.** The box is a glyph: it answers no tap, and a
tap anywhere on the card still opens the note (`F050`). It carries the same
`Semantics(checked: false, label: 'Checkbox')` the editor's box does, because
a checklist that read out as a run of sentences would be a different card for
a screen reader than for an eye.

## What the measuring costs, and what it does not pay twice

Measuring is synchronous and happens before any card is built, so it lands on
the frame that first shows a list. Four things keep it off that frame more
than once.

- **The preview is bounded at the write.** Ten lines are stored, each cut to
  what its own budget can wrap, because an eleventh can never be reached
  ([`persistence.md`](persistence.md)). The column, the memo key, the
  equality check and the shaping all shrink with it.
- **A section keeps two metrics instances, not one.** One instance answers
  for one column width, so switching one column to two and back measured the
  whole account again at a width it had already measured. The width the user
  came from is the width they go back to, and `NoteCardMetricsCache` holds
  both. A text-scale, theme or direction change is not a round trip and drops
  everything.
- **A chip's label is measured per name, not per card.** An account has a
  handful of label names and hundreds of notes.
- **The memo-hit path allocates almost nothing.** Most notes carry no
  labels, and `LabelIndex.activeOf`, `NoteCardGeometry.labelStripEntries` and
  the memo key each answer a constant for none; a note that does carry some
  resolves them once per set of ids.

Two costs are left deliberately: the packing is rebuilt whole on any change,
which is negligible beside the measuring, and all of it is synchronous, which
is what buys the exactness
[ADR-0031](../../../doc/adr/0031-the-notes-list-computes-its-own-layout.md)
decided on.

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
- **the markers.** A marker takes 22 pixels off the title's width, which is
  enough to wrap it onto another line. They are an input for that reason and
  not for their own sake — and it is *whether* a card is marked that the
  prediction needs, never which of the three markers it is.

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

## One marker slot, and three things that want it

A card's title row has room for exactly one marker, and three facts compete
for it: sync's, that this note's record has something outstanding
([`sync-status.md`](sync-status.md)); the notes domain's, that this note is
one side of a copy nobody has reviewed
([`conflict-review.md`](conflict-review.md)); and sync's again, quieter, that
an edit of this note waits for room on a full account. **The held record
wins, then the copy, then the waiting edit**, because a record the account
will not take is the more urgent thing to say, and a waiting edit says
nothing about this note that the sync icon does not already say about the
account. The last is a grey `cloud_off` in `onSurfaceVariant`, and it is
there only while the account is full: `waitingMessagesFor` answers nothing
otherwise, so an account with room re-lays nothing out on an edit.

All three draw at `NoteCardGeometry.markerSize` in the same slot, so
`note_card_metrics.dart` takes one boolean and never learns which marker it
measured. A second marker beside the first would make the prediction wrong by
22 pixels on every card wearing both, and the symptom is cards overlapping.

The two arrive by different routes and that is deliberate: sync's is a
sentence resolved from `SyncStatus` in the widget tree, while the copy's
comes down the cubit's state from a query in the notes domain — because
whether a copy still has a counterpart is a fact about *two* notes, and the
second of them may be in the archive or under a label the list is filtered
away from. Neither vocabulary is derived from the other
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
§9).

**The copy marker is a tap target; the sync marker is not.** A card opens its
note, so the review gets a control of its own rather than overloading that
one, and the target is left at the icon's own size — Material's 48-pixel
minimum would be taller than the row the prediction measured.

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

Four orders — manual, last edited, date created, title — and, on the one in
force, a direction. Both sit on `NotesListState`, and both are remembered on
this device: they are written to `key_value` rows through
`DevicePreferencesService`, along with the column count, so the list opens
in what it was last left in
([`settings-and-bootstrap.md`](settings-and-bootstrap.md)). Nothing about
them reaches the account — which way one screen sorts is not a fact about
the account's notes, and none of the three appears in a payload.

**The cubit reads them before it asks for a note.** `_restoreView` runs from
the constructor and `_subscribeToNotes` does nothing until it has landed,
because the query carries its own `ORDER BY`: subscribing first and
correcting afterwards would show a frame of the manual order on the way to
whatever the user actually chose. Nothing is lost by waiting — the notes
stream's first emission was never synchronous either — and
`notes_list_screen_test.dart` asserts it by reading the titles on the first
frame that has a card on it at all, rather than after a settle, which is the
only way that frame can be caught.

**Read once, not watched.** This cubit is the only writer of the three, so a
stream would be a second source of truth for the list's own state, racing
the emits it already makes. The theme is watched for the opposite reason:
another screen writes it while the app runs.

**What may be stored is the note domain's, not the store's.**
`NotesListPreferences.fromStored` takes three nullable strings and resolves
them against the defaults in one place, so no caller decides what an absent
preference means — the shape `ClientSettings` has over the settings row. A
value this build cannot read degrades to the default rather than throwing,
and a direction stored against an order that is not `reversible` resolves to
that order's `naturalDirection`: `manual` has one direction, and a row left
behind by another order must not reach the query.

Both are **query** state and not list state. A drift stream carries its own
`ORDER BY`, so changing either re-subscribes (`notes_list_cubit.dart`) and
nothing is ever reversed in memory — which is also why the cubit's guard has
to compare both before it drops a subscription and builds a new one.

**Manual is first in the enum and is what the app starts on.** It orders by
`rank ASC, id ASC` — the order the user dragged the notes into — and it is
the one order a direction does not reach: reversing an arrangement somebody
made by hand has nothing to mean, so `NoteSortOrder.reversible` is false for
it, the sheet gives that row no arrow and `_termsFor` ignores the direction
it is handed. The `id` is not decoration; see the tie trap below.

`widgets/sort_order_sheet.dart` stays a radio list and stays one tap.
Tapping a row that is not in force picks that order at its
`naturalDirection` — title A to Z, both dates newest first — so a reversal
never carries across and "Date created" cannot quietly come to mean oldest
first. Tapping the row that *is* in force, or the arrow it carries, turns it
around; a radio that is already on reports that tap only because the row is
`toggleable`. Only that row carries an arrow, because one on any other would
state a direction the list is not running in.

### A direction reverses one ordering term, and the ones beside it are not it

```yaml
trap:
  binds:
    - frontend/lib/notes/data/note_repository.dart
    - frontend/lib/notes/domain/note_sort_direction.dart
```

`watchNotes` orders by `pinned DESC` and then by `_termsFor(order,
direction)` — two terms for each date order, four for title:

```
manual:       rank ASC,               id ASC
lastEdited:   updated_at <axis>,      id ASC
dateCreated:  created_at <axis>,      id ASC
title:        title_folded = '' ASC,  title_folded <axis>,
              updated_at DESC,        id ASC
```

The direction reaches `<axis>` and nothing else — `updated_at`,
`created_at` or `title_folded`, whichever the order is named after — and
nothing at all under `manual`. The terms beside it look every bit as
flippable and are not:

- **`pinned DESC`** is not part of an ordering at all. Pinning exists to
  override one.
- **`title_folded = '' ASC`** buckets the untitled notes last. It is a
  bucketing rule and not a place in the alphabet — an untitled note has no
  title to show in reverse — so flipping it answers "reverse the titles"
  with a screen of notes that have none.
- **the title tail's `updated_at DESC`** is the residual order of a bucket
  the user is not sorting.
- **the closing `id ASC`**, which every order ends on, is a tie-break and
  only has to be stable. Reversing it would turn a run the user cannot
  order into one that reorders itself when the direction changes.

Every order needs that closing term, because none of the columns above it
separates every pair of notes. Both date columns are stored to the second,
and a batch written in one transaction — five notes coloured, or trashed —
lands one `updated_at` on all of them; every untitled note folds to the
same empty string; a deterministic first `rank` is the same on two devices
that were offline when they made their first note. `watchTrash` orders by
`updated_at DESC, id ASC` for the first of those reasons.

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

## Dragging a note into a new position

Only on the main list, only under the manual order, and only within the
section the dragged card is already in. **Nothing on screen says so**: where
a drag is not offered the two callbacks are simply null, and the long press
still selects. Keep behaves the same way — a label view, the archive and the
trash have no order control at all, so there is nothing there to reorder
against.

The pieces, and what each one owns:

```yaml
note_card.dart:        reports the gesture and its own rect, decides nothing
masonry_layout.dart:   insertionIndexAt(point) -- which slot a point is in
note_reorder_drag.dart: the drag as a value -- anchor, preview, neighbours
settling_card.dart:    translates a card from where it was and tweens home
notes_list_screen.dart: _NotesMasonry runs the session and writes the drop
```

**The preview is the packing itself.** When the target index changes the
section re-packs `previewOrder(items)` into a fresh `MasonryLayout` and
every card is given its new tile; `SettlingCard` draws each one at its old
place and slides it home, so a re-flow reads as the cards moving aside. In a
masonry that is the only honest preview there is: a drop indicator can imply
a position the packing then does not produce.

**A drop writes one rank, for one note.** `neighboursIn(preview)` gives the
two ranks the card came to rest between, `rankBetween` gives one string, and
it goes through `NotesListCubit.moveNote` to `NoteService.setRank` like
every other note write. A drag that never passed the slop, or that ends
where it started, writes nothing — `NoteReorderDrag.moves` is what says so,
and it counts an insertion index either side of the note's own slot as no
movement. The preview order is held until the query comes back with it, or
the cards would snap home and move again a frame later.

Auto-scroll at the edges is `EdgeDraggingAutoScroller` over
`Scrollable.of(context)`, which is exported from `package:flutter/widgets.dart`
and cost no dependency. Its `onScrollViewScrolled` re-aims the target from
the last known pointer, because the list moving under a stationary finger
changes the answer exactly as moving the finger does.

### The dragged card stays in the tree, unpainted

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/notes_list_screen.dart
```

The card under the finger is drawn twice: once on an `OverlayEntry` that
follows the pointer, and once in its own tile in the section, at
`Opacity(opacity: 0)`.

The obvious build — leave the tile empty, since the gap *is* the preview —
compiles, previews correctly, and never reports the drop. Taking the card
out of the tree takes its `GestureDetector` with it, which disposes the
`LongPressGestureRecognizer` the drag is running on, and a disposed
recognizer reports no `onLongPressEnd`. The symptom is a drag that previews
perfectly and writes nothing, with the floating card left on the overlay.

So the tile keeps the card and paints nothing. `Opacity` still hit-tests,
which does not matter — the pointer is already this recognizer's — and an
opacity of exactly 1 costs nothing on every other card, which is why it is
one widget with a value rather than a branch between two.

### A drop between two notes that share a rank lands beside them

```yaml
trap:
  binds:
    - frontend/lib/core/util/rank_between.dart
    - frontend/lib/notes/presentation/notes_list/layout/note_reorder_drag.dart
```

Two notes can hold the same rank. Minting is deterministic — every locally
created note takes `rankBetween(null, lowest)` — so two devices that were
offline when they made their first note produce the same string, and the
query breaks that tie by `id`
([`records.md`](../../../doc/architecture/records.md)).

Nothing sorts strictly between a string and itself, so a drop aimed at the
gap between such a pair cannot be expressed: `rankBetween('n', 'n')` answers
`'nn'`, which is above both, and the card lands beside the pair rather than
inside it. It is repeatable and it looks like an off-by-one.

**This is accepted, not a bug to work around.** A suffix on minted ranks
would make the collision unlikely rather than impossible — two concurrent
drags into one slot tie whatever minting does — so the `id` tie-break is
needed either way, and the suffix would buy a lower probability for a
permanent wrinkle in every rank string.

### The drag's anchor is captured once, not derived per frame

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/layout/note_reorder_drag.dart
```

`NoteReorderDrag.origin` is the packed area's top-left in global
coordinates, and it is read exactly once — on the update that starts the
drag, from the card's own render box: `cardGlobalTopLeft -
rectOf(from).topLeft`. Afterwards the only thing that moves it is the
scroll, and `pointerInLayout` adds that as a number.

Re-deriving it per frame is the tempting version and it is wrong twice
over. The section re-packs as the drag moves, so by the second frame the
render object at that index belongs to a different note; and the walk to a
sliver's origin is viewport arithmetic that this file has no other reason to
know. One subtraction at drag start replaces all of it, which is also what
makes the mapping a pure function a test can drive.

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

### One recognizer per card, and the drag hangs off it

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/notes_list/widgets/note_card.dart
```

Selecting and dragging are one gesture — press to select, keep holding and
move to drag — and it cannot be built from a `LongPressDraggable` beside a
long-press callback, because both want the pointer at the same instant and
the arena grants it to one of them.

So the card wraps its `Card` in a plain `GestureDetector` and gives it
`onLongPressStart`, `onLongPressMoveUpdate` and `onLongPressEnd`. Flutter
builds **one** `LongPressGestureRecognizer` for the whole `onLongPress*`
family, so all three are callbacks on the recognizer that selects rather
than competitors to it. `InkWell.onLongPress` would have been the wrong
recognizer — it reports the press and nothing after it.

The card reports and decides nothing: it measures its own render box,
because it is the only widget that has one, and hands the rect over with the
update. Whether the movement is past the slop, which slot the pointer is
over, and whether a drag has begun at all are all `_NotesMasonry`'s.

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

- **Rebalancing the ranks.** They grow about a character every fourth
  insertion, and nothing shortens them again
  ([ADR-0015](../../../doc/adr/0015-ordering-via-rank-strings.md)). No task
  exists for it.
- **Reordering without a drag.** There is no keyboard or screen-reader way
  to move a note, and no task for one. The drag is the only way in.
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
