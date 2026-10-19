# The notes list

The screen `Phase.open` draws: this account's notes, laid out the way
Google Keep lays them out. It is `mobile/lib/notes/list/`, and
[`doc/slices/list/list.md`](../slices/list/list.md) says what that slice
owns.

Everything about *which* notes and *in what order* is the core's, over
four commands (`core/doc/architecture/application-api.md`), and so is
what each card shows. What is here is drawing, measuring, and the view
state around them — the split
[ADR-0031](../../../doc/adr/0031-a-card-from-the-core-a-layout-per-shell.md)
decides, and the reason this shell predicts a height rather than
discovering it.

## The view's lifecycle

```text
SD  a view, from a screen opening to the screen going

 screen              OpenNotesView                 core
 ────────────────────────────────────────────────────────────────────
  initState ───────▶ settings() ──────────────────▶ Settings
                     open(sort, filter) ──────────▶ ViewOpened{ id }
                     pending := whole view, drain
                     ViewCount ───────────────────▶ Counted{ count,
                                                             pinned }
                     ViewWindow(id, 0, count) ────▶ Window{ cards }
                     draw

                     ◀───────────── ViewChanged{ id, from, to }
                     union into pending, drain

  dispose ─────────▶ id := null, CloseView ───────▶ ViewClosed
```

Five claims hold this together, each with a test in
`test/notes/list/open_notes_view_test.dart`.

**Every draw goes through one drain, the first included.** The drain
draws the pending range and loops while more has arrived; a second
drain would send the same two commands again. A change that lands
during the first draw is unioned into the pending range and drawn after
it, for the range the change named, rather than as a second load of the
whole view beside the first. A pause holds the first draw like any
other: a view opened while a route covers the list is drawn when the
last pause is lifted. Whoever asks for a draw while a drain runs —
`open`, `resume`, `retry` — is answered when that drain ends, which is
when the range it put in has been drawn, stopped with a trouble or been
held by a pause.

**The view id is the generation.** Every `await` is followed by a check
that the id captured before it is still the one the notifier holds. A
re-open mints a new id and `dispose` clears it, so the two defect shapes
this repository keeps meeting — a window answer landing after the view
was closed, and a newer range overtaking an older window answer — have
one guard and no counter.

**`ViewCount` is re-read before every window, and the splice rebuilds
from it.** A changed range is a scan over *both* lengths, so its `to` may
lie past the new end; a shell that took the length from `to` keeps cards
that are not there. The count is the only statement of a view's length.

**`NoSuchView` is not shown to anybody.** It means the core no longer
holds this view — a second `Command.start`, or a hot restart against a
live core — and a dropped view and a hand-closed one answer alike, so
there is one path: open a view again and redraw the whole of it. The
cards held are kept until that redraw has answered: it asks for every
position, so what the re-opened view answers replaces them, and a
redraw that is refused or finds the core gone leaves them as they were.
The pass that follows a re-open may not re-open again, which is what
stops a core that keeps answering `NoSuchView` from being asked forever.

**There is no reaper and no timeout.** A screen that never closes its
view leaks a projection per navigation, so `dispose` closes it exactly
once, and an open that finished after `dispose` closes the id it was
just handed.

Being offline is not an error here: none of the four commands reaches a
server.

### The drain is freed in the same step as its last check

```yaml
trap:
  binds:
    - mobile/lib/notes/list/open_notes_view.dart
```

An awaitable gate has two ways to lose a range. The first shows as a
list that misses a change until the next one arrives; the second as a
list that stops updating for good.

- **Freed after the drain's future completes.** A `whenComplete`, or an
  `await` before the field is cleared, leaves a step between the loop's
  last look at the pending range and the gate coming free. An event
  delivered in that step finds the gate busy, and nothing draws it.
- **Taken with `_draining ??= _drainLoop()`.** An `async` function runs
  without a pause up to its first `await`. A drain with nothing to draw
  reaches its `finally` and clears the field before it returns, and the
  `??=` then stores the finished future: the gate stays busy for good.

So `_drain` sets the field to a `Completer`'s future before the loop,
and clears it in the `finally` with no `await` between the loop's last
check and the clear. A test covers each shape: a change raised as a
draw lands, and a resume with nothing to draw.

### A window shorter than its count needs no second read

```yaml
trap:
  binds:
    - mobile/lib/notes/list/open_notes_view.dart
```

`ViewCount` and `ViewWindow` are two commands, and the core can move
the view between them: a sync pass, or a command from another screen.
A window that asks past the view's new end answers the cards there are
(`View::window`), and `_spliced` stops at the first position that
neither the window nor the held list answers. The list is then shorter
than the count it was drawn under. That is not a hole to fill with a
second read:

1. **An event is on its way.** Every reprojection that moves a view
   raises one `ViewChanged` over both lengths
   (`core/doc/architecture/application-api.md`, "The projection, and
   how a range is computed"). A view whose update fails raises one over
   every card it held, and its next read rebuilds it from every note
   with no event of its own (below). The id check does not drop the
   event: the count was sent after the view's id was taken, so the
   event comes after too.
2. **The list is never shorter than the view the window read.** The
   window stops at the view's new end, so the break comes at or after
   it.
3. **The event's draw ends the list whole.** It goes through the drain
   like every change. Its range runs over both lengths, so it names
   every position past the short end that the view now holds; the draw
   re-reads the count, re-windows that range and rebuilds the list from
   the count.

A second read on every short window would send a count and a window
that the event's draw sends anyway: the double read the one drain
exists to remove. What the person can see in between is one frame: a
list short of the count, which draws no Archive (below), or, when the
window covered only part of a held list, cards that have since left.
After a re-open, the dropped view's cards past the new end are that
frame too.

**The widening in `_toFetch` reads a failed view that grew.** A failed
update raises its one event over the cards the view held, the old
length, and the `ViewCount` that event prompts walks every note and
raises nothing (`application-api.md`, "Every read of a failed view
tries again"). Notes added during the fault lie past every range the
core named, and only the widening, to every position the held list
lacks, reads them; without it the list stays short with no event on
its way. It is not what heals the race above, where the event's range
reaches the tail itself, so the race's tests stay green without it.
The test "a view whose update failed is read whole, notes added during
the fault included" is the one that holds it.

**The shell has no guard of its own for a core that shortens a view
and raises no event.** Such a list stays short until an unrelated
change, and nothing notices: this path rests on the core's event
contract.

The race's tests are the group "a list read across a change ends
whole": notes gone from the end on the first draw, from the middle
under a held list, and from the end under a re-opened view, each with
the event landing before the window's answer and after it. Each
asserts the cards as the core reads them and that nothing is sent
beyond the event's own draw.

## A failed read leaves the notes on screen

A read of the view that is refused, or that finds the core gone, sets
the view's trouble and takes no card away. What the screen shows
depends on whether any are held:

| Cards held | The list or the trash shows |
| --- | --- |
| some | the cards, with `ReadRefusedBanner` first in the scroll view: the sentence and Try again |
| none | `TroublePanel` in place of the list, under the sync banners: the sentence and Try again |

Keep never takes notes off screen because a refresh failed, and the
notes already read are still the person's; the banner says the list may
be out of date. The screen cannot tell a refresh from a recovery after
`NoSuchView`, so every refused read is answered the same way. The
sentence is the one the panel says, and Try again is the view's
`retry` in both.

The banner has the sync banners' place and look — a `MaterialBanner`
on `errorContainer`, scrolling away with the notes — and stands above
them, since it is about these notes. It is the list's own widget, not
one of `SyncBanners`: that sliver is sync's port. In the trash it
stands above the sync banners and the window line.

While the banner is up, the cards can be selected and acted on as
usual. Each action is its own command, and a refusal of one says its
own sentence.

## The sync banners stand over every view and every state

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
    - mobile/lib/notes/list/trash_view.dart
```

`SyncBanners` — update required, a systemic hold, a copy to review —
is first in the body whatever the body is: Notes, Archive, a label or
the trash, with notes or without, the spinner while a view opens, and
both trouble panels. The banners are about the account, not the view.
A device whose build is too old has pulled nothing, so its list is
empty; a banner shown only over notes would leave it on "No notes
yet", which is false, with nothing saying why (ADR-0029's standing
banner). The old client stood its banners above every body its notes
screen drew.

**One method builds them, and every arm is handed it.**
`_heading(trouble)` on the screen's state answers the slivers that
stand first: a failed read's banner when there is one, then
`SyncBanners` with `_runCovered`. `_NotesScrollView` and `TrashView`
put them first in their own scroll view; the arms with nothing to
scroll go through `_UnderTheHeading`, a `CustomScrollView` of the
heading and a `SliverFillRemaining(hasScrollBody: false)` holding the
arm's own widget — the shape "Nothing in Trash" has. An arm that
returns its widget bare compiles, draws, and hides every banner in
that state; one that mounts `SyncBanners` itself has to remember
`_runCovered` too, or the routes the banners push leave the list
unpaused.

**A sliver in every arm, not a strip above the body.** Over notes the
banners scroll away with them, and a banner sits in the same place
whether the view holds a card or not. `hasScrollBody:
false` sizes the arm's widget to what is left or to its own height,
whichever is more, so a panel under a banner on a sideways phone at a
large text scale scrolls rather than overflows. A centred panel or
sentence moves by half a banner's height when a banner comes or goes.

The trash takes all three. Here it is a destination of the one screen,
not a screen of its own as in the old client, and update required and
a hold are what say sync has stopped there too.

## The list pauses while another route is on top

Every keystroke in the editor reprojects this view and raises one
`ViewChanged` for a list nobody can see. The screen therefore pauses
before it pushes and resumes after the push returns, and the ranges that
arrived meanwhile union into one and drain once.

**A push without a pause, or a pause without a resume, is a list that
stops updating.** Both are tests, because `F118` through `F121` each add
push sites to this screen. One call — `OpenNotesView.pausedDuring`, which
every push and the account route go through — is what makes it hard to
have one without the other: it resumes in a `finally`, so a route that
throws leaves the list live and the screen says it could not open it.
It also logs what was thrown, as `SEVERE` with its stack trace: a push
throws only on a bug, and the sentence alone tells the developer
nothing.

**The sync surfaces' routes are pushes too.** The indicator and the
systemic-hold banner push the sync screen, the copy notice the copy
review, and an editor opened from the sync screen stands over it; none
of them is this screen's push, and each covers the list as much as the
editor does. So the list hands both surfaces its run, `_runCovered`,
typed as the sync slice's `RunCovered`, and they push through it. It
is a required argument: a host that forgot it would get no pause and no
error. The editor above the sync screen needs nothing of its own: the
sync screen's push answers only when that screen is left, and it cannot
be left while the editor is on top of it.

**Pauses nest.** A drag pauses too, from the lift to the answer
(below). The view drains when the last pause is lifted, not the first.

### A screen whose build throws does not make its push throw

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
```

`NavigatorState.push` adds the route and returns `route.popped`; the
route's page is built in a later frame. A builder that throws is
reported to `FlutterError` and drawn as an error widget, and the
future `push` returned neither throws nor rejects: it waits for a pop.
So "That screen could not be opened. Try again." and the `SEVERE`
record from `pausedDuring` follow only from `push` itself throwing,
and a test that wants them has to make `push` throw. The list's tests
do it with a `Navigator` whose state overrides `push`
(`_RefusingNavigator` in `notes_list_selection_test.dart`); a
screen with a throwing `build` never reaches the sentence.

## How much of the view is asked for

The first draw asks for the whole view: `ViewCount`, then
`ViewWindow(0, count)`. That is a baseline choice, and its limit is
worth writing down beside `T027`'s note about the projection walk.

A projection already builds a `Card` for every note the filter admits,
once per command or pass, whether the shell asks for one card or all of
them — so a window saves the core no work; it saves a bridge crossing,
measured at about 0.13 ms per command (`F110`). What the whole view buys
is that every height is known, which is what makes the packing and the
scroll extent exact rather than extrapolated.

**The window shape is kept in full.** The refresh really does window
`from..to`, so the day the whole view stops being the right first ask,
the number in `_beyondAnyLength` becomes a page size and nothing else on
the screen changes. What would have to be solved then is what a masonry
cannot do lazily: which index a scroll offset maps to, past the frontier.

## A card's height is known before the card exists

`note_card_metrics.dart` walks the rows the widget draws — the collage,
the title, the gap, the preview, the label strip with its copy chip,
play icon and labels — measuring each run
with a `TextPainter` configured the way the `Text` above it is, and takes
every fixed number from `NoteCardGeometry`.

The preview and the collage are each planned once and drawn from that
plan (`CardPreviewPlan`, `AttachmentBoxPlan`), so neither is described
twice. The rest of the card is described twice — by the widget and by the
metric — and the matrix in `test/notes/list/note_card_metrics_test.dart`
is what holds them together: the real card built over every arrangement
that changes a height, at two column widths and three text scales,
asserted equal to the prediction **exactly**. A tolerance there would
hide the next drift as well as this one, and the symptom of a drift is
cards drawn on top of each other.

### The prediction has to add the rows in the card's own order

```yaml
trap:
  binds:
    - mobile/lib/notes/list/layout/note_card_metrics.dart
    - mobile/lib/notes/list/widgets/note_card.dart
```

The heights are doubles, and double addition is not associative: the
same rows summed in another order can land one ulp away from the drawn
card's height, and the exact matrix fails on it. So `_heightOf` and
`_textHeight` add up the way the laid-out card does, box inside box —
the text column's children in order, the padding round them, the
collage above that, the margin last. Regrouping those sums, or nesting
the card's widgets differently without regrouping them, is a change to
the prediction even when every number stays the same.

## The metrics memo is keyed by instance, not by content

```yaml
trap:
  binds:
    - mobile/lib/notes/list/layout/note_card_metrics.dart
```

The core's generated `Card` carries three lists — the labels, the
attachments, the preview's lines — and its `==` compares each with `==`,
which for a `List` in Dart is identity. Two structurally identical cards
out of two windows are therefore **not** equal, and their `hashCode`s
differ too.

That is the behaviour the memo wants and not a defect to work around: a
changed range that re-windowed one position hands back one new instance
and leaves the other few hundred alone, so one card is measured and the
account is not.

What it costs is that a card which left the view would be remembered
forever, on a screen that lives as long as the app does. `retain` is what
bounds it: the section prunes the memo to the cards it was just handed,
once per recompute.

## A `Chip`'s outline is layout, not paint

```yaml
trap:
  binds:
    - mobile/lib/notes/list/layout/note_card_metrics.dart
    - mobile/lib/notes/list/widgets/note_card.dart
```

Two numbers of Material's own have to be mirrored in
`NoteCardGeometry.labelChipSize`, because a `Chip` cannot be asked how
tall it will be:

- `_kChipHeight` is 32 and is private. It is the floor of a chip's
  content box.
- A shape's stroke is drawn **inside** the box it is given: `Ink` pads
  its child by the decoration's `dimensions`, so a one-pixel outline
  costs two pixels on each axis. Material's own arithmetic does not
  account for it.

The density adjustment is applied at half strength on the vertical axis
and not at all on the horizontal one — `_RenderChip` only ever applies
the vertical half. The prediction matrix is what notices if a Flutter
release moves any of this.

## A kept copy's chip leads the label strip

While a copy's notice stands on this device, the core answers
`Card.copy_notice`: `KeptCopy` on the copy, `HasKeptCopy` on the note it
was made from (ADR-0027). The card draws it as the strip's first entry,
before the play icon and the labels, in the words
`NoteCardGeometry.copyNoticeWords` holds: "Kept copy", "Has a kept
copy". It is outside the three-entry label budget, so no label is
dropped for it.

Keep has no kept copies. What Keep does show as a fact about a note is
a chip at the card's foot, a reminder or a label, so the mark is one of
those and no louder. It is filled with the scheme's
`secondaryContainer`, which is what tells it from an outlined label,
and its outline is drawn in the fill's colour at a label chip's width.
Its box is therefore a label chip's box, and the metric predicts it
with `labelChipSize` like any label ("A `Chip`'s outline is layout, not
paint"). It is not a control: a tap on it opens the note, as a tap
anywhere on the card does.

The list works nothing out. The mark comes and goes with the core's
answer, so *Not now* leaves it, and every outcome of the review takes
it away with the `ViewChanged` the core raises.

## The play mark wears the note's colour

A note that holds something the collage does not draw — a voice memo,
any file that is not a picture — shows one play mark in its label
strip. On Default it is the scheme's grey pair: a
`surfaceContainerHighest` circle with an `onSurfaceVariant` glyph. On
a coloured note it wears the note's control surface, the control fill
the core hands with the card's colour, with an `onSurface`
glyph, which is what a picture tile not drawn yet wears above it.

A grey of the scheme's own would be a disc set into the colour. Keep
draws its marks on a card, its label and reminder chips, as a
translucent dark over the note's colour; the control surface is the
same idea and ADR-0033's one rung. Keep's own play mark on a coloured
card has not been compared on a device. `onSurface` on that surface is
the pair the palette's contrast test holds at 4.5:1, over the eleven
and over any imported colour.

`NoteCard.build` resolves the surface once and hands the one value to
the tiles and to the mark, so the two cannot disagree. It is paint
only: the mark's size, and so the card's height, is the same on every
colour.

## A section per masonry, an index space per section

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
    - mobile/lib/notes/list/masonry_section.dart
    - mobile/lib/notes/list/layout/masonry_layout.dart
```

`Pinned` and `Others` are `cards[0..pinnedCount]` and
`cards[pinnedCount..]`, sliced from the one list the core ordered, and
each gets a masonry of its own. **One layout sliced in half would draw
the second section at the first's offsets**, and an `itemBuilder`
reaching the whole card list instead of its own slice compiles, renders,
and repeats the pinned notes under `Others`. Neither empty case catches
it; an ordering assertion does.

A label's view has a third, `Archive`, under the two: the core holds
that view's archived notes last and counts them, so `Others` there is
`cards[pinnedCount..length - archivedCount]` and `Archive` the rest,
again a masonry of its own (`core/doc/architecture/application-api.md`,
"A label view is not the notes filter narrowed by a label").
`OpenNotesView` keeps where Archive starts in the core's whole count,
not a count from the end: the held list can be shorter than the count
(the view moved between the two commands), and a count from the end of
a short list would draw live cards under `Archive`. Clamped between the
pinned section's end and the held list's, a short list draws no Archive
until the range already on its way redraws it.

`Pinned` is headed when it holds a card, `Archive` likewise. `Others`
is headed when it holds a card and either of the other two is drawn, so
a view whose notes are all pinned, or all pinned or archived, draws no
`Others`. A view with only live unpinned notes draws no heading. A
header over the only section claims there is more below it, and a
header over an empty section claims notes that are not there.

## A card's own `pinned` never sections the list

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
    - mobile/lib/notes/list/open_notes_view.dart
```

`pinned_count` and `archived_count` are what section the list.
**`Card.pinned` is never
read to section it**: no card in Keep or in the client this replaces
carries a pin marker, and a windowed shell that scanned for the boundary
would be re-deriving an answer the core already gave. It is read in
exactly one function, `everySelectedIsPinned` in `selection.dart`, which
answers a different question — whether the batch bar's pin sets `true`
or `false` over the selection — and has no other source: no message
says which of a set of notes are pinned. A grep for `.pinned` under this
slice answers that one file.

The check is a widget test in `notes_list_screen_test.dart`: a card
that says pinned, at a place the core's count puts under `Others`, is
drawn under `Others`.

## The extent is the packed height, and the scrollbar is honest

`MasonryGridDelegate` forwards four methods to `MasonryLayout` and does
no arithmetic of its own. Flutter ships no delegate that varies a tile's
main-axis extent and forbids none either:
`getGeometryForChildIndex` returns a full `SliverGridGeometry`,
`mainAxisExtent` included. What was missing was never the seam; it was
the heights.

`SliverGrid` asks its child delegate for a scroll-extent estimate first
and falls back to `gridDelegate.getLayout(constraints).computeMaxScrollOffset(...)`
when it declines — which the stock builder delegate always does
(`widgets/sliver.dart:901-914`, `widgets/scroll_delegate.dart:174-179`
in the pinned SDK). So the extent is the packed height at every offset
rather than the average of whatever is on screen.

Two properties of the packing are what make this well-behaved rather than
merely allowed, and both follow from "a card goes into the column that is
currently shortest, ties to the leftmost":

- **Scroll offsets never decrease as the index grows.** A card's offset
  is the minimum of the column offsets before it, and placing a card only
  raises one of them. `RenderSliverGrid.performLayout` takes its leading
  scroll offset from the first index it builds and from nothing else,
  which is correct only under exactly this.
- **The first visible index is the smallest whose *trailing* edge is past
  the offset**, found by binary search over a non-decreasing table of
  deepest-bottom-so-far — not the first index past the offset. Extents
  vary, so a taller earlier card can still overlap a later short one.

## What happens to the scroll position when the view shrinks

Nothing anchors to a card, and neither does Keep: the offset is a number
on a `ScrollController` the `State` creates once, and the cards are
replaced around it. What can move it is the extent shrinking underneath.

`ScrollPosition.applyContentDimensions` calls `correctForNewDimensions`,
which defers to `ScrollPhysics.adjustPositionForNewDimensions` and calls
`correctPixels` when that answers something other than the current pixels
(`widgets/scroll_position.dart:642-682`, `698-710`).
`RangeMaintainingScrollPhysics` is what Material's default physics
carries, and it enforces the new boundary unless the position was already
out of range or an animation is running
(`widgets/scroll_physics.dart:576-619`). So a view that shrank leaves the
person at the new end rather than at zero.

## What is reserved, and what is left named

The card reserves the exact box its pictures will fill, from the
dimensions on the core's own `CardAttachment` and never from a byte
(ADR-0034). A card is therefore the same height before a download as
after. The packing and the tile that fills each box are `pictures`'
(`architecture/pictures.md`), shared with the editor's collage; the
card adds the packing's height and draws its boxes.

The collage is full-bleed on the card, as it is in the editor and in
Keep: packed at the card's own width (`NoteCardMetrics.cardWidth`, the
column less the margin), drawn flush with the card's top and sides, and
clipped by the card's rounded corners (`Clip.antiAlias` on its `Card`).
The border is on the foreground, so an uncoloured card's hairline and the
selection's border lie over the picture. The title, the preview and the
label strip keep the card's whole 12 dp padding, so the title sits 12 dp
below the collage — `NoteCollage.gap`, where the editor's sits below its
own.

The drawer's remaining tile is a slot and nothing more: Help &
feedback. The drawer is drawn whole so that each unit changes one tile
rather than re-laying the drawer out; a tile that is not built yet
answers a tap by saying so. The label rows sit under a `Labels`
heading, drawn with no labels too; its Edit and Create new label push
the labels screen (`architecture/labels.md`), and Trash is a
destination, below.
Settings and Account are callbacks, `onSettings` and `onAccount`, run
under the same pause as a pushed screen: both are pushed by the
composition root, which already reaches the slices they belong to
(`architecture/settings.md`).

## Selecting notes

A long press selects a card; while anything is selected a tap adds or
removes rather than opening the editor, the app bar is the batch bar,
the plus is gone and the drawer's edge swipe is off. The close control
and the system back both clear the selection, and the destination
stays; what back does next is the destination's (see "One screen,
several destinations").

**The selection holds ids and never cards**, and selecting *is* the set
being non-empty, so no flag can disagree with it. Every redraw prunes it
to the ids the view answered, which is what ends the mode after a trash,
and after an archive outside a label's view: the notes leave the view,
they leave the selection, and an empty selection is not selecting. In a
label's view the notes stay, so a clean `Archive` or `Unarchive` ends
the mode itself (see the batch section below).

**Selection is not a layout input.** The border is the side of the
card's own `Card.shape`, which a `Material` strokes inside the box it
was given, so a selected card is exactly as tall as an unselected one
and `NoteCardGeometry` never hears about it. A test measures the
card's own `Material` before and after — not the `NoteCard`, whose rect
is the grid's slot and stays the same whatever is drawn inside it.

### A card's long press is one recognizer

```yaml
trap:
  binds:
    - mobile/lib/notes/list/widgets/note_card.dart
```

The press hangs off one `GestureDetector.onLongPressStart`, not
`InkWell.onLongPress`. A detector builds a single long-press recognizer
for the whole `onLongPress*` family, so dragging a card adds its move
and end callbacks to the recognizer that selects. A second recognizer
beside it — `InkWell`'s — enters the same gesture arena and one of the
two loses: press-to-select and hold-and-move-to-drag stop being one
gesture. The drag is `onLongPressMoveUpdate` and `onLongPressEnd` on
that detector, of the card still in the list, which is why that card
stays in the tree for the whole drag (below). A pointer the system
takes mid-drag arrives as `onLongPressCancel` on the same detector,
never as `onLongPressEnd`.

## Dragging a card

Under the manual sort, in the notes view, a card held and then moved
lifts and can be put somewhere else in its section. Under any other
sort, and in the archive or a label view, the press selects and nothing
lifts — and nothing says so, as in Keep. The other sorts are the notes'
own dates and title, with nothing for a drag to write; the archive and
a label view are the one order seen through a filter, where a drop
would name neighbours nobody can see. In the trash a long press does
nothing: no selection, no lift and no note opened. The trash claims
the card's long press with a callback that does nothing, because a
card with no long-press recognizer lets its tap win on release,
however long the press.

```text
SC  one drag, two columns, Others; f is dragged over e

 rest            lifted            making room       dropped
 [d ] [e ]       [d ] [e ]         [d ] [::]<-gap    [d ] [f ]
 [f ] [g ]       [  ] [g ]         [e ] [g ]         [e ] [g ]
 [h ]            [h ]              [h ]              [h ]
                   ╔f═╗              ╔f═╗
                   ╚══╝ finger       ╚══╝ finger
 long press:     past the slop:    target moved:     one MoveNote(f,
 f selected      selection ends,   [d f e g h] packs previous d,
                 view paused,      shortest column   next e); f held
                 a copy follows,   first: only e     at the gap until
                 the slot is empty slides, 180 ms,   the answer
                                   into f's old slot
```

- **The lift.** The long press selects; moving past `kTouchSlop` turns
  it into a drag, which ends the selection and pauses the view. A copy
  of the card — the selected border, solid, and the one shadow on a
  list of flat cards, the checklist row in the hand's lift (elevation
  6; in dark a halo of the text's colour) — is drawn on the overlay and
  follows the finger (`drag/floating_card.dart`). It goes at the drop
  and at a cancel. A press that never moves stays a selection.
- **Making room.** The section re-packs in the preview order, and only
  when the target changes; each card slides from its old place to its
  new one in 180 ms, as paint (`drag/settling_card.dart`), so the
  height prediction hears nothing of it. The pointer is read against
  the layout on screen through an origin captured once, at the lift,
  plus the scroll since (`drag/card_drag.dart`).
- **The edge.** Held near the top or bottom of the list, the card
  scrolls it (`EdgeDraggingAutoScroller`), and each scroll aims again.
  The scroller takes the card's rect in the list's coordinates, so it
  is handed the rect again after every step, or it stops once the rect
  it had is on screen.
- **The drop.** One `MoveNote`, naming the two cards either side of the
  gap by id. The core writes the rank; no rank exists in Dart. A drop
  on the card's own slot sends nothing.
- **The answer.** The dropped order is held until the core's answer has
  been drawn: the send, then the resume that draws the view, then the
  hold is let go — so the card does not go back to its old slot for a
  frame and come again. A refused move says so in one sentence and the
  card slides back. The resume is in a `finally`, so a refused or
  thrown send does not leave the list paused. While an answer is out
  no card in that section lifts — the order drawn is one the core has
  not confirmed — and a press there only selects. The lift is tried
  again on every move of the finger, so an answer that lands while the
  same press is still moving lifts the card then, late.
- **A cancel.** The system taking the pointer — a home or back gesture,
  a call, the screen going off — is a drop nowhere: the copy goes, the
  card is back in its slot, the scroll stops, the view resumes, and
  nothing is sent. The recognizer reports it as a cancel and never as
  an end, so a drag that listened only for the end would leave the copy
  on screen and the list paused for good.

Every range raised between the lift and the answer — another device's
pass, say — waits in the pause, and is drawn after the drop: no card
moves under the finger that the finger did not move.

### A drop's neighbours come from the card's own section

```yaml
trap:
  binds:
    - mobile/lib/notes/list/masonry_section.dart
    - mobile/lib/notes/list/drag/card_drag.dart
    - mobile/lib/notes/list/layout/masonry_layout.dart
```

`MoveNote` places the note against the two notes it is given, in the
account's one manual order: **between them when they ascend, right
after the previous when they do not**
(`core/doc/architecture/application-api.md`, "A MoveNote whose
neighbours do not ascend lands after the previous"). Pinned and Others
are two runs of that one order, interleaved, so the last pinned card
bounds nothing in Others: named as the `previous` of a card dropped at
the head of Others, it puts the card after every other card ranked
below it, which can be anywhere in Others; the head only when no card
there is ranked below it.

So a drag works on its own section's ids and nothing else. The
neighbours are two of them, and `null` at either end of the section —
never a card from across the boundary. The pause stops every redraw but
one already in flight at the lift, and that one can move a card — pinned
on another device, say — out of the section mid-drag. So the neighbours
are the two the person saw either side of the gap, each replaced by the
nearest card beyond it that the section still holds at the drop: a card
that left is skipped and never named, a drop on the card's own slot
sends nothing, and a card that itself left sends nothing
(`CardDrag.moveAcross`). Two kept that the redraw put out of order are
sent as the person saw them: the core lands the note right after the
previous, where it was dropped. A pair that a card arriving between
them made non-adjacent is sent as it is too, since the core ranks
between the two whatever lies between them. Reading
the drop's position as an index into the changed section instead lands
it one slot off for every card that left before it. The pointer is read
against the section's own layout only: over the other section, or its
header, it aims at the nearest end of its own — above it is the head,
below it the tail (`MasonryLayout.insertionIndexAt`). No pinned card
moves when an other card is carried over them, and a drag never pins or
unpins anything: the pin is `SetPinned`'s. The test that holds this
drops at the head of Others with notes pinned above it and expects
`previous` to be `null`.

### The dragged card's element outlives every re-pack

```yaml
trap:
  binds:
    - mobile/lib/notes/list/masonry_section.dart
```

The gesture is running on the recognizer of the card **in the list**,
not on the copy in the hand. Three things would dispose that recognizer
mid-drag, and each loses the drop — the finger lifts, no `MoveNote` is
sent, and the pause is never lifted:

- **A re-pack.** Without `findChildIndexCallback`, the sliver rebuilds
  each index with whatever card is there now, and the dragged card's
  element goes the first time the target moves. With it, a card keeps
  its element by its key, which is also what gives the slide a state to
  start from.
- **An empty slot.** The slot draws nothing by `Opacity(0)`, not by
  swapping the card for a box: the card has to stay in the tree.
- **The scroll.** The sliver drops an element scrolled past its cache.
  The gap follows the finger, so this bites only where the gap cannot:
  a pinned card carried far down Others, whose gap stays at the tail of
  Pinned. The slot is kept alive while it is the one dragged.

## A batch is one command, and the core says what each note did

```yaml
trap:
  binds:
    - mobile/lib/core/core_notes.dart
    - mobile/lib/notes/list/notes_list_screen.dart
```

A batch is `ActOnNotes { note_ids, action }`: the selected ids and one
`NoteAction` — set pinned, set archived, set colour, add or remove a
label, trash, restore. The core attempts **every note whatever the one
before it answered**, each by the rules of its single command, and
answers `ActedOnNotes { applied, refused }`, naming each note once:
applied, or refused with the reason
(`core/doc/architecture/application-api.md`, "A batch is one command
over a set of notes"). `CoreNotes.actOnNotes` reads that into a
`BatchOutcome`. A command refused whole — no account open — is every
note refused with that failure, so a caller reads one shape. No Dart
code loops over notes sending a command each.

The core follows the views once for the whole batch: one `ViewChanged`
per open view, so the list redraws once and the screen does not pause
its view around a run. The pause is the drag's and a covering
route's. The account route resumes in a `finally`: pauses are counted,
and one a thrown route left standing would keep the list quiet for
good.

A run, or a sort being stored, can outlive the screen — a sign-out
mid-batch takes the screen away while replies are still out. What lands
afterwards touches neither the selection nor the view: both were
disposed with the screen, and notifying either would throw.

What a run that was partly refused leaves: what applied stays, the
selection holds exactly the refused notes (so the person can try them
again), and one sentence says how many could not be done. `SignedOut`
and `AccountFull` get their own sentence; nothing the core answered is
rendered.

**A selection the person changed while a run was out is theirs.** A
run is out until the core answers, and the list stays in sight under
it, so back, the close control, a tap or a long press can
land before it ends. Any of those is a later choice than the run: the
run narrows the selection to its refused notes only if the person has
not changed it since the run began, and says the refusal either way.
Back during a run therefore leaves selection mode closed, as in Keep,
whose batch actions finish at once and have no run to outlive the
press. `NotesSelection.changesByPerson` counts `select`, `toggle` and
`clear`, and nothing else: the redraw's prune is the list's doing — a
note that left the view, or another device's trash — and counting it
would stop an untouched run from holding its refused notes.

Pin sets a value and never toggles per note: a mixed selection pins,
and only an all-pinned one unpins. Notes offers `Archive` and the
archive `Unarchive`, each over the whole selection. A label's view
holds live and archived notes at once, so its bar reads `Card.archived`
(`selectedChangedBy` in `selection.dart`): `Archive` is offered when a
live card is selected, `Unarchive` when an archived one is, both for a
mix, and each acts on the selected cards it changes. The notes stay in
that view, moved between `Others` and `Archive`, so the prune does not
end the mode; a clean run ends it instead, as Keep does there, and a
mixed selection's notes the press did not change are deselected with
the rest. The end is `holdOnly` over the refused notes, none, which
`changesByPerson` does not count, and it applies only when the person
has not changed the selection while the run was out. Pin and colour
keep the selection in every view. Archive and trash say what they did
with an `Undo`, which runs the same batch the other way over the ids
the first one **applied**, as its `BatchOutcome` answered them — never
the selection, which has ended by the time anyone presses it, or holds
whatever the person selected since. The undo's own run leaves the
selection as it finds it.
The notice goes by itself: a snackbar carrying an action persists
unless told otherwise, and an `Undo` still up after the editor was
opened and closed would take back a decision long since made. Trashing
asks first, naming the trash's seven days as `TrashWindow` answers
them, and sends nothing but that read until the answer is yes.

The colour sheet and the label sheet are modal bottom sheets, not
routes: the list stays visible under them, so neither goes through
`_pushAndDrainOnReturn`. Each applies live and stays open, and each tap
is a run of its own.

**A colour run that is not clean closes the colour sheet.** Its run is
`_run` itself, so its sentence is the list's, said on the list's
`Scaffold` — and a modal sheet covers that snackbar. A run the core
refused for any note, or did not answer, therefore answers the sheet
"did not take", and the sheet pops itself: the sentence is on screen
and the refused notes stay selected for a retry. Only the colour sheet
closes, and only while it is the top route: a sheet already put away,
or under something opened since, closes nothing, and two refused taps
close it once. A clean run leaves it open. No later tap colours only
the refused notes, since the sheet is gone by then. The label sheet
says its own refusals inside itself (below).

### The label sheet's marks are the core's answer

The batch bar's `Label` opens the label sheet over the selected ids.
The sheet is the `labels` slice's ([`labels.md`](labels.md), "The
label sheet over a set of notes"); the list reaches it through
`openLabelSheet`, over its own `widget.core`, and the sheet sends each
tap as one `ActOnNotes` over the ids it was opened with.

To tick, dash or empty a row the sheet has to know which selected
notes carry each label, **by id**, and a `Card` carries label
*names*, resolved through the alias chain. Matching those against
`Labels` would be comparing label names in Dart, which is the core's
fold to make. So the core answers the sheet whole: `LabelsCarried {
note_ids }` lists every active label with its id, its name and a
`LabelCoverage`, counted over the notes through the same rule the
cards' label strip uses (`core/doc/architecture/application-api.md`).
The drawer's copy of `Labels` is not read for it.

A tap is not `_run`: it neither narrows the selection to the refused
notes nor says anything on the list. The sheet acts on the ids it was
opened over, tap after tap, and says its own refusals inside itself,
where a snackbar would be under it. A read
that fails before the sheet opens opens nothing, and that one sentence
is the list's. A second press on `Label` while the read is out does
nothing.

The selection still follows the view, as after any batch: `_redraw`
keeps only the ids the view holds. In a label's own view, taking that
label off every note takes them all out of the view, so the selection
empties and the batch bar goes while the sheet is still open — the
notes that left the view left the selection. Otherwise closing the
sheet leaves the selection as it was.

## One screen, several destinations

The drawer's Notes, one row per untrashed label, Archive and Trash each
set a `NotesDestination` — a `ViewFilter` and the title the app bar
shows — on the one `NotesListScreen`, and the drawer marks the one
showing. No route is pushed, so the bar keeps the menu button. A view's
sort and filter are fixed when it is opened, so choosing a destination,
or a sort from the sort sheet, is `OpenNotesView.showAnother`: the id is
cleared before anything is sent, the cards go with it, the old view is
closed and the new one opened. Clearing the id first is what makes a
window answer still in flight for the old view fail the generation
check, exactly as a re-open's does — a test holds the old view's count
answer across a swap and sees it dropped.

**Back goes to Notes, and from Notes leaves the app**, as in Keep. A
back press takes the first step that applies: an open drawer closes,
then an open selection clears, then any destination but Notes — a
label, Archive, Trash — goes to Notes. Going home is the drawer's own
Notes tile, the same `showAnother`, so Notes opens at the top of its
list as it does from the drawer; no scroll position is kept across the
trip, and no history of destinations either: with nothing open, two
presses leave the app from any destination. Only Notes with the drawer
shut and nothing selected lets the pop through.

A destination chosen while the first open is still in flight is
recorded and the open in flight asks again when its answer lands, so
the view that ends up open is the last one asked for and the one it
replaced is closed. The second choice is answered when that view has
been drawn, not when it has been recorded. A destination chosen while
the old view is still being drawn opens its own view, and is answered
once the drain running for the old one has drawn the new one too.

**No view is opened before this device's settings are read.** The
first view's sort is `Settings.device.noteSort`, and a view's sort is
fixed when it opens. A destination chosen from the drawer before the
read answers — in the first moments after start, or after the read
failed and before `Try again` — is shown as chosen, in the title and
the drawer's mark, and no view is opened; the read that succeeds opens
the view for whichever destination is showing by then, under the
device's sort. Opening at once would open it under the default
`Manual`, and the read's own open would then find a view already open
and leave it in that sort. The sort control and the column toggle do
nothing until the read answers, for the same reason: the sheet would
tick `Manual` whatever the device carries, and the toggle would flip
the default layout rather than the device's.

The labels are drawn in the order `Labels` answered them — the core's
fold, merged and purged ids already out — and only a label carrying
`trashed` is dropped. They are read at start, each time the drawer
opens, on return from the labels screen and on `LabelsChanged`, and
each read retitles a label destination by its id: the name is only the
title, so a label renamed while its view shows is renamed in the app
bar too.

A label that stops existing while its view is open sends the list
home, because that view would be empty under a title that names
nothing: the read that finds its id absent, or carrying `trashed`,
shows `Notes` — the title, the view under the notes filter, the
drawer's mark — through the same `showAnother`, and says nothing. A name is never compared. Deleted on
another device, that read is the one `LabelsChanged` asks for, the
moment the pass that pulled it lands, drawer shut or open.

A label a pull merged into another of the same name stays on view as
the survivor (ADR-0018: an id always resolves). The read finds the id
among the survivor's `aliases` and the view is re-opened under the
survivor's id through the same `showAnother` — its name in the app
bar, its tile marked in the drawer — and nothing is said, since the
two names differ at most in case and Keep, having no merges, has
nothing to say. The core would fill a view left on the alias too, but
only while the merge stands: a rename written on the alias by a device
that had not pulled the merge makes it a label of its own again, and
that view would then show its notes under the survivor's title. A
re-open costs one scroll reset per merge, and merges are rare. A
survivor in the label trash sends the view home, as a trashed label
does.

**`LabelsChanged` waits while a route this screen pushed covers it.**
The editor, the labels screen, the account, settings and the routes the
sync surfaces push go through one wrapper that pauses the view and
counts the route; an event heard
under it is owed and read once the last one is left. Acting on it
there would be wrong for the labels screen: a label trashed and
restored on it raises twice, and a read between the two would send its
view home before the restore brought the label back. Only the labels
as they stand on return decide, which is why the return from the
labels screen always reads. The count is not the view's pause: a drag
pauses the view too, with the list in sight, and an event deferred by
it would wait for a route that may not come.

The sort sheet sends `SetNoteSort`, which writes this device's setting
and re-sorts no open view; the screen then re-opens its view under the
sort chosen. The sort already in force writes and re-opens nothing.

The column toggle sends `SetNoteLayout`, this device's setting beside
the sort, and the list is drawn in the other layout once the core has
stored it: one column for `List`, two for `Grid`, in every destination,
the trash included, as in Keep. The layout is read in the same
`Settings` answer as the sort, and no card is drawn before that answer
lands, so the first cards drawn are in the layout this device last
chose; until then the toggle's icon is the default's, and a tap on it
does nothing. A settings read that is retried reads the layout again.
A write the core refuses leaves the layout as it was and says so; a
tap while a write is out is ignored, and a layout stored after the
screen went touches nothing. No view is re-opened: the layout is
drawing, and no projection hears of it.

**`+` in a label's view makes a note carrying that label**, as Keep
does: its chip is on the empty note in the editor. Notes and Archive
make a bare note, and Trash has no `+`. The label is the destination's
`labelId` at the tap, the filter's id and never its name, sent as
`AddLabel` once `CreateNote` has answered: `CreateNote` takes no label,
and one write fewer is not worth a message change when a bare note is
all a failure between the two leaves. A label is not content, so the
note left empty is still discarded with `Empty note discarded`. A
label the core will not put on is said in the label sheet's sentences
for one note — `1 note could not be labelled. Try again.`, or the
signed-out or full one, or the core-gone one for a throw — before the
editor is pushed, so it shows over the editor, which opens on the bare
note all the same.

A second tap on `+` is ignored while a new note is being made and its
editor is open: from the tap until the editor's route returns, so the
push animation, while `+` can still be reached, is covered too. Without
it two quick taps make two notes and stack two editors. Nothing is said
and `+` is drawn as before, as for the layout toggle and the label
sheet. Every way the path ends releases it — a refusal, a throw, an
editor left or closed by itself — so the next tap makes a note.

### A new note's label goes on before its editor opens

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
```

`AddLabel` is a list command and needs no open note, but on an open
one it goes through the session and is a step of its undo (the core's
`pinning_an_open_note_is_an_undo_step`). `CreateNote` closes the note
it makes, so an `AddLabel` sent before the editor's `OpenNote` writes
the stored record, and `OpenNote` then starts a session with an empty
stack: Undo in the editor never takes the label off. Sent after, from
the editor, the label would be the first thing Undo removes. The order
is the client's: frb alone would let `AddLabel` and the editor's
`OpenNote` reach the actor either way round
(`core/doc/architecture/bindings.md`, "Two `dispatch` calls are not
ordered by frb"), and `BridgeCoreClient` hands the core one command
only once the one before has answered, so a label sent first lands
first. `_writeANewNote` awaits the label's answer before it
pushes the editor, so the order does not rest on the transport alone
and a refusal is said before the editor opens. The test "opens no
editor while the label is still being put on" holds `AddLabel`'s
answer back and sees no `OpenNote` and no editor until it lands.

### A PopScope that cannot pop keeps the drawer open

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
```

An open drawer closes on back through a `LocalHistoryEntry` it adds to
its route (`material/drawer.dart:526-551` in Flutter 3.41.9). But
`ModalRoute.popDisposition` asks the route's pop entries first
(`widgets/routes.dart:2037-2045`): any `PopScope` with `canPop` false
answers `doNotPop` before the local history entry is reached
(`:942-947`), and `Navigator.maybePop` then only calls the scope's
`onPopInvokedWithResult` with `didPop` false
(`widgets/navigator.dart:5553-5561`). So on every destination but
Notes the drawer would stay open while back went home under it. The
screen asks its `Scaffold`, through a `GlobalKey<ScaffoldState>`,
whether the drawer is open and closes it itself, first. The scope
cannot pop while the drawer is open on Notes either, for the reason the
next trap gives, so this is the one path back takes to the drawer.

### A drawer on the first route leaves back with Android while the PopScope can pop

```yaml
trap:
  binds:
    - mobile/lib/notes/list/notes_list_screen.dart
    - mobile/test/notes/list/notes_list_back_test.dart
```

Android decides ahead of each back whether Flutter hears it at all:
`WidgetsApp` sends `SystemNavigator.setFrameworkHandlesBack` for every
`NavigationNotification` (`widgets/app.dart:1440-1450` in Flutter
3.41.9), and on `false` Android finishes the activity itself. On the
first route the navigator cannot pop, so the answer is the route's:
`canHandlePop` is `popDisposition == doNotPop`
(`widgets/routes.dart:2137-2146`), sent when a `PopScope`'s `canPop`
changes. Opening a drawer adds a `LocalHistoryEntry`, and that only
calls `changedInternalState` (`:2224`), which sends no notification.
So under a scope that can pop, Android keeps the `false` it has and
back closes the app with the drawer open — and a widget test does not
see it: `handlePopRoute` starts after Android has handed back over, and
a screen pushed over a host route answers `true` through the navigator
anyway. `canPop` therefore also requires the drawer to be shut, learnt
from `onDrawerChanged` — which fires for an edge drag as well as the
button — so the route tells Android it handles back while the drawer is
open. The tests that guard this read the platform message with the
screen as `MaterialApp.home`.

## The trash is the same view under another filter

The trash is `NotesDestination.trash`: the list's one `OpenNotesView`,
re-opened under `ViewFilter.trash()` and the sort the list is showing,
drawn with the list's own `NoteCard`, metrics and masonry. Everything
about the view's lifecycle — the generation guard, the `NoSuchView`
re-open, the pause while the read-only editor is on top — is the
list's, because it is the list's view.

Under it the screen draws `TrashAppBar` and `TrashView`
(`trash_view.dart`): the menu button, `Trash`, `Empty trash` in the
overflow and the sync indicator, with no sort and no column toggle;
there is no plus, and nothing is selected. What the trash sends is a
`TrashActions` (`trash_actions.dart`), made on entering the trash and
disposed on leaving it, so a reply that lands after the person left
says nothing. The questions — delete forever, Empty trash — are the
screen's to ask; `TrashActions` is handed each one and sends only on a
yes.

What differs is what the trash is:

```yaml
which notes, and for how long:  the core's — the Trash filter admits a
                                note only inside its seven days, and
                                the core empties the rest on its own
                                clock (Schedule.nextTrashDueAt)
the window line:                TrashWindow's days — 7, fixed — above
                                the cards, permanent; no card carries a
                                deadline. The list's heading stands
                                above it: a failed read's banner, then
                                the sync banners
sections:                       one masonry, no Pinned header; the
                                pinned count is not read
a tap:                          the editor, as from the list; it
                                reads the note's trashedAt and opens
                                locked
Empty trash:                    one EmptyTrash once the question is
                                answered, naming no ids: the core
                                deletes what stands in the trash then,
                                in one transaction, and the views follow
                                once; a note kept over a change this
                                device cannot read is counted and said,
                                and an emptying refused whole deleted
                                nothing and says so
one tap, one send:              while a restore, a delete or an Empty
                                trash is out, every card's buttons and
                                Empty trash are off
```

A delete forever says nothing about copies made of the note, because
it takes nothing from them: a copy owns its text, its pictures and its
history (`core/doc/architecture/sync.md`, *A note deleted for good
takes nothing from its copy*).

**The core refuses to delete forever a note that is not in the
trash.** A note restored while the question is up — here, or on a
device whose restore this one has pulled — answers `NoteNotInTrash`
and stays. One card's delete is answered against the view as it is
after the answer: it sends nothing, and says the note is no longer in
the trash, if the view no longer holds it. What lands between that read
and the command is the core's refusal: "Restored on another device —
not deleted." Empty trash names no note, so it meets no such refusal:
the core deletes what is in the trash when the command runs, a note
restored meanwhile stays, one trashed meanwhile goes too, as Keep's
*Empty Trash* does, and nothing is said of either. A restore not yet
pulled is the server's: it refuses the delete, and the note comes back
to this device as the account has it, and the list says so
(*A deleted note that comes back is said, with a way to open it*,
below; ADR-0013).

**Nor does it delete forever a note it holds a change of that it
cannot read yet** — written under a key this device has not fetched, or
by a newer build. That change may be a restore, so the core answers
`NoteHasUnreadChange`, writes nothing, and the note stays in the trash
as this device last read it
(`core/doc/architecture/application-api.md`, *A Delete forever waits
for a change this device cannot read*). One card, and the editor's own
Delete forever over the screen beneath (`editor.md`), say "Not deleted:
another device changed this note, and this device cannot read that
change yet." Empty trash says it too, since the trash the person asked
to empty is not: "1 note was not deleted: another device changed it,
and this device cannot read that change yet.", or the plural. An
emptying the core refused whole — a fault in its one transaction, say
— deleted nothing: a signed-out device is told that,
and otherwise every note the question named counts as "could not be
deleted. Try again." No sentence names a remedy; the sync screen names
the cause of each held change and what clears it.

### A deleted note that comes back is said, with a way to open it

A note deleted forever, or taken by the trash once its seven days are
up, comes back when the server refuses the delete because another device
changed the note first. The person expected that content gone, so the
device that asked for the delete says so, once: the core raises
`DeletedNotesReturned` in the pass step whose fetch brought the notes
back, and the list's `_heard` shows a snackbar.

```yaml
one note:     "A deleted note was changed on another device, so it is back."
              action Open: the editor on that note, pushed as a card's
              tap pushes it
several:      "3 deleted notes were changed on another device, so they
              are back."
              no action: they may sit in different views
```

The sentence names no internal state and no cause but the true one: a
refused delete is the only thing that brings a deleted note back
(`RFC005`). It is said at once, over whatever route is on top — the app
has one `ScaffoldMessenger`, which shows it on the top route — and not
held until the list is in sight, as `LabelsChanged` is: a sentence that
arrived after the person left the editor would be about something they
no longer expect. It replaces the message showing, as every `_say`
does, and is not persistent. Nothing is stored: a restart does not say
it again, and no other device says it. Keep has no such message: its
trash is emptied by the one service that holds the note, so no delete
of its is refused (`doc/architecture/deletion.md`, *Purging*). The
snackbar with one action is Keep's form for a short message about a
note ("Note archived" · Undo).

### A trashed card's actions are packed, not predicted

```yaml
trap:
  binds:
    - mobile/lib/notes/list/trash_view.dart
    - mobile/lib/notes/list/widgets/trash_card_actions.dart
```

Each trashed card carries its own `Restore` and `Delete forever`, drawn
in a row beneath the card's coloured surface, in the card's own cell.
The old client drew them inside the colour; beneath it is the
maintainer's choice for now (2026-09-22), until the Keep UI is adopted. The masonry is given
`metrics.heightOf(card) + TrashCardActions.height`, and the row is a
`SizedBox` of that same constant, holding icons that do not scale with
text — so the cell is exact by construction and the card's metric is
the list's, untouched. Putting the row inside `NoteCard`, or giving it
text, makes its height a second prediction the metric does not make,
and the symptom is trashed cards overlapping. A test measures card and
row against the slot across column counts, widths and text scales.

## Where the recovery kit is offered from

The kit dialog needs a `SecretCrossing`, which is `lib/auth/`'s and is
deliberately the one file in that slice naming either crossing. The
offer therefore belongs to `PhaseRoute` in `main.dart` — the `app`
slice, which already reaches `auth` — and not to the list, which would
put a `notes → auth` edge in the registry for one dialog.

It is asked **once per opening of the account, while the account has
not recorded the kit as saved**. An opening is a move of the phase into
`open`: a start that finds the account open, or a sign-in. The core
raises `PhaseChanged` before the `Open` reply lands, so enrolment's own
screen is already being replaced when it could ask; the route that
follows the phase is the only host there is. The question is started by
that move and never by a draw of the open phase, which a theme change
repeats with no move at all
([`doc/slices/app/app.md`](../slices/app/app.md#a-materialapp-rebuild-rebuilds-the-home-routes-page)).
The standing row on the settings screen (`architecture/settings.md`) is
the way back to the kit in between.

**The offer asks before it sends `RecoveryKit`.** That command mints a
fresh API key on the server (`mobile/doc/architecture/auth.md`), and
nothing takes the key back when a dialog is dismissed — an offer made by
minting would leave a live key on the account at every cold start of a
phone whose kit is unsaved. So the offer is a question with `Show the
kit` and `Not now`, and only `Show the kit` mints and opens the kit
dialog. The affirmative is named for what it does — nothing is written
by tapping it, the person still copies the kit and confirms in the
dialog behind it — and the question's own sentence says that a fresh key
is made, so the disclosure is before the mint and not after. Nothing
about the question is stored, in the core or the keystore: the core's
`recoveryKitSaved` is the only fact kept, and for the one unrecoverable
loss in this product a second opening asking again is the right side to
err on. A `Not now` kept by the core would silence every later cold
start; one kept on the device would outlive a sign-out into another
account.

`Not now`, a question dismissed rather than answered — the barrier, the
back gesture — and a settings read that did not answer all end the
question for that opening, and the next opening asks again. So does a
settings read that answers once the person has opened something over
the list — Settings, the account, a note: the question is asked over
the list only, never over what they opened. Asking again
inside the same opening would need a timer or a resume hook, and the
settings row is already there for the person who changes their mind.
Because the opening is the once, no flag stops a second question: two
draws are not two openings, so two offers cannot run at once — two asks
would be two keys. A reply for an opening that has ended shows nothing,
even once the account has opened again: the route hands the offer
whether its own opening is still the current one, not whether some
opening is. A mint the core refuses is said in the offer's own sentence,
because by then the person asked for the kit and is waiting for it.
