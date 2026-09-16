---
id: ADR-0031
kind: decision
title: The notes list computes its own layout
area: client
status: superseded
built: full
decided: 2026-08-16
revised: [2026-08-25, 2026-09-16]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      Keep's notes list is a masonry: a card is as tall as what is in it.
      Ours was a `GridView` with a fixed `mainAxisExtent`, so two of the
      card's own rules — a title that wraps freely and a body of up to
      ten lines — were unrenderable.
  - id: r2
    kind: empirical
    claim: >-
      No maintained package does masonry and reordering. The one that
      does masonry best is 0.7.0, last published about three years ago,
      and every package that unions the two capabilities is built on it.
  - id: r3
    kind: logical
    claim: >-
      A card's height must be a declared function of its content, never
      of the box it is given. A flexible child anywhere down its column
      would make the prediction wrong silently, and the runtime symptom
      is cards drawn on top of each other.
  - id: r4
    kind: logical
    claim: >-
      The durable asset is the geometry model and the sliver is a
      replaceable adapter — which is why the fallback is the same layout
      driving a `Stack` of `Positioned` children, correct rather than
      approximate.
alternatives:
  - name: flutter_staggered_grid_view
    rejected_because: >-
      Refused on 2026-08-15 because it is not maintained. A future
      Flutter release breaking it breaks the app's main screen, and
      vendoring it is the same unmaintained code with our name on it.
  - name: A RenderSliverMultiBoxAdaptor subclass measuring as it builds
    rejected_because: >-
      It needs no predicted heights and pays with estimated scroll
      extents, expensive backward scrolling and the least familiar code
      in this repository — and it answers "where is card n" only from
      inside the render tree.
  - name: A tolerance in the height-prediction test
    rejected_because: >-
      It would hide the next drift as well as the current one.
refines: [ADR-0015]
depends_on: [ADR-0006, ADR-0010]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0031
binds:
  - frontend/lib/notes/presentation/notes_list/**
  - frontend/doc/architecture/notes-list.md
detail:
  - frontend/doc/architecture/notes-list.md
---

# ADR-0031: The notes list computes its own layout

Keep's notes list is a masonry: a card is as tall as what is in it, and a
one-line note sits beside a ten-line one. Ours was a `GridView` with a fixed
`mainAxisExtent`, so every card got the same box whatever it held — and two
of the card's own rules were unrenderable because of it, since a title that
wraps freely and a body of up to ten lines are exactly the things a fixed
tile cannot show.

## What is decided

**1. The list predicts each card's height and packs the cards itself.**
`NoteCardMetrics` answers how tall a card will be from the content it will
draw; `MasonryLayout` packs those heights into the shortest column and
answers where every card sits, how tall the list is, and which indices a
scroll offset can see. A small `SliverGridDelegate` hands that to a stock
`SliverGrid`.

**2. A card's height is a declared function of its content**, never of the
box it is given. Its column is a fixed set of rows with nothing flexible on
the vertical axis, and every constant either the widget or the metric needs
lives once, in `NoteCardGeometry`. A flexible child anywhere down that
column would make the prediction wrong silently.

**3. The prediction is a tested contract.** `note_card_metrics_test.dart`
builds the real card across a matrix — empty, one line, past ten lines, a
title of forty words, one unbreakable word, no labels, three labels, the
`and N more` case, with and without the attention marker, at two column
widths and three text scales — and asserts the predicted height equals the
laid-out height **exactly**. A tolerance there would hide the next drift as
well as the current one, and the runtime symptom of drift is cards drawn on
top of each other.

**4. Where Material's defaults cannot be predicted, the card stops using
them.** `Card.margin`, and a label chip's `padding`, `labelPadding`, `side`
and `visualDensity`, are set on the widgets from `NoteCardGeometry` rather
than inherited from the M3 defaults. The look is the same; what changes is
that a Flutter release can no longer move the card without moving the
prediction with it.

**5. The scroll extent is exact.** `computeMaxScrollOffset` returns the
packed height, so the scrollbar is honest at every offset rather than
extrapolated from whichever cards happen to be on screen.

## Why not a package

`flutter_staggered_grid_view` is a lazy masonry, pure Dart, MIT, with no
transitive dependencies, and it was the original recommendation. It was
**refused on 2026-08-15 because it is not maintained** — 0.7.0, last
published about three years ago, still pre-1.0. That is decisive for code in
the render path of the app's main screen: a future Flutter release breaking
it breaks the notes list, and the mitigation on offer, vendoring it, is the
same unmaintained code with our name on it.

The search that established there was no alternative, run across pub.dev for
the whole requirement — masonry *and* reordering, on every platform this
ships to, actively maintained:

| Package | Masonry | Reorder | Lazy | State |
|---|---|---|---|---|
| `flutter_staggered_grid_view` | yes | no | yes | 0.7.0, ~3 y — refused |
| `waterfall_flow` | yes | no | yes | fluttercandies, MIT, 3.1.1 ~18 mo |
| `flutter_reorderable_grid_view` | **no**, equal tiles only | yes | with a builder | maintained, 5.7.0 |
| `reorderable_grid` | no | yes | yes | 1.0.13, 6 mo |
| `reorderable_staggered_scroll_view` | yes | yes | no | 0.0.2, 2 y, built on the refused package |
| `flutter_staggered_grid` | yes | no | yes | 0.1.2, 2 likes, unattributed republish |

**No maintained package does both.** The two capabilities are disjoint
across the ecosystem, and every package that unions them is built on the one
that was refused. A masonry package would have bought a shortcut now and
charged a rewrite when manual reordering lands.

## Why not a render object

A `RenderSliverMultiBoxAdaptor` subclass that measures children as it builds
them needs no predicted heights — and pays for that with estimated scroll
extents, expensive backward scrolling, and the least familiar code in this
repository. It also answers "where is card *n*" only from inside the render
tree, which is the wrong place for the reordering
[ADR-0015](0015-ordering-via-rank-strings.md) leaves to the client to ask.
That question is now `MasonryLayout.insertionIndexAt`, on the value rather
than in the render tree, which is what this decision bought.

## What it costs

**A card is described twice** — once by the widget, once by the metric — and
the two can drift. That is a real hazard and it is why point 3 is a decision
rather than a nicety. *It no longer holds for the preview: see* Revisions.

**One Flutter constant is mirrored.** `_kChipHeight` (32) is private, and a
chip's height cannot be computed without it. The matrix test is what notices
if a release moves it, which is a fair trade only because the toolchain is
pinned ([ADR-0010](0010-toolchains-pinned-in-repo.md)).

## What would reopen this

Flutter shipping a masonry sliver of its own, or a maintained package that
does masonry *and* reordering. Either would make the adapter deletable; the
geometry model would stay, because the reordering needs it.

## What happens if the adapter misbehaves

The fallback is not a dependency and not a render object: the same
`MasonryLayout` drives a `Stack` of `Positioned` children inside a scroll
view. That loses lazy building and keeps everything else, and it is correct
rather than approximate because the geometry is already exact. That
asymmetry — the durable asset is the model, the sliver is a replaceable
adapter — is the reason this shape was chosen.

## Relations

Depends on [ADR-0006](0006-appflowy-editor-stays.md), because the editor
keeps the document and a card's preview is therefore a stored string rather
than a parse, and on [ADR-0010](0010-toolchains-pinned-in-repo.md), which is
the reason a Flutter internal may be mirrored at all.

It refines [ADR-0015](0015-ordering-via-rank-strings.md) by constraining it:
the manual reordering that decision defers needs to know where each card is,
and the geometry model decided here is what will answer that.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md). Layout is a
  shell's: the browser lays cards out in the DOM and the Flutter shell may
  keep this masonry when it is re-plumbed, fed windows of a projection in
  order. What is no longer decided is that *the client* computes a layout,
  since there are two clients and one of them is a web page.

- **2026-08-25** — `F057` gave a card the note's own formatting, and took the
  preview out of *What it costs*. It is no longer described twice: the metric
  works out a `NotePreviewPlan` — which rows are drawn, how many lines each
  may take, and how tall they come to — and hands it to the card, which draws
  it and measures nothing. The rest of the card, title and chips and gaps, is
  described twice as before.

  Nothing decided here is overturned. Point 3 gained styled runs, headings,
  blank lines and checklists as matrix cases and is still asserted exactly;
  points 1, 2, 4 and 5 are untouched, and `MasonryLayout`, the delegate and
  the packing were not opened. The *Relations* line saying a card's preview
  is "a stored string rather than a parse" is now a stored **value** rather
  than a parse — the same property, a wider type.
