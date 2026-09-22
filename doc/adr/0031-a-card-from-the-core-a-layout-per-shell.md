---
id: ADR-0031
kind: decision
title: A card comes from the core, the layout from each shell
area: client
status: accepted
built: partial
built_note: >-
  The core's `Card` and the phone's masonry over it are built (F107,
  F112). The DOM shell's CSS layout is F099's and is not written.
decided: 2026-08-16
revised: [2026-08-25, 2026-09-16, 2026-09-22]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      Keep's notes list is a masonry: a card is as tall as what is in it,
      and a one-line note sits beside a ten-line one. A fixed tile cannot
      draw two of the card's own rules — a title that wraps freely and a
      body of up to ten lines.
  - id: r2
    kind: logical
    claim: >-
      What a card's height depends on is content, not pixels: its title,
      the runs of its preview, its label names and its pictures'
      dimensions. The core answers exactly that, per card, and never a
      pixel — so both shells size one description of a note, and neither
      reads a body to lay a card out.
  - id: r3
    kind: logical
    claim: >-
      A card's height must be a declared function of its content, never
      of the box it is given. A flexible child anywhere down its column
      would make the prediction wrong silently, and the runtime symptom
      is cards drawn on top of each other.
  - id: r4
    kind: empirical
    claim: >-
      No maintained Flutter package does masonry and reordering. The one
      that does masonry best is 0.7.0, last published about three years
      ago, and every package that unions the two capabilities is built
      on it.
  - id: r5
    kind: logical
    claim: >-
      In the browser the layout is the DOM's. A shell that predicted
      heights there would re-measure in JavaScript what the browser
      packs natively, and would have to agree with it exactly or draw
      cards over each other.
  - id: r6
    kind: logical
    claim: >-
      On the phone the durable asset is the geometry model and the
      sliver is a replaceable adapter — which is why the fallback is the
      same layout driving a `Stack` of `Positioned` children, correct
      rather than approximate.
alternatives:
  - name: The core answering heights
    rejected_because: >-
      A height is a platform's text metrics, theme and text scale
      applied to fonts the core cannot see. It would carry a layout
      engine per shell to answer one number, and the shell that owns
      the pixels would still have to agree with it exactly.
  - name: One packing written once and driven by both shells
    rejected_because: >-
      It buys nothing in the browser, which packs columns for free, and
      it would cost the phone the exact extent a predicted packing gives
      it. What is worth writing once is the card, not the packing.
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
depends_on: [ADR-0010, ADR-0034, ADR-0038]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0031
binds:
  - core/crates/keepclone-core/src/application/cards.rs
  - core/crates/keepclone-core/src/application/preview.rs
  - mobile/lib/notes/list/layout/**
  - mobile/lib/notes/list/widgets/note_card.dart
  - mobile/doc/architecture/notes-list.md
detail:
  - mobile/doc/architecture/notes-list.md
  - core/doc/architecture/application-api.md
---

# ADR-0031: A card comes from the core, the layout from each shell

Keep's notes list is a masonry: a card is as tall as what is in it, and a
one-line note sits beside a ten-line one. Two questions follow from that,
and they belong on different sides of the bridge. *What is on this card*
is one answer for every shell, and the core gives it. *Where the card
goes* is the platform's, and each shell answers it in its own terms —
the phone by predicting heights and packing columns, the browser by
handing the cards to CSS.

```text
CD  one card, two layouts

        keepclone-core: application slice
        ┌──────────────────────────────────────────────┐
        │ Card: title · preview lines of runs · labels │
        │ colour · shows_checkboxes · attachments with │
        │ their dimensions.      No pixel, no body.    │
        └───────────────┬──────────────────┬───────────┘
   windows of a         │                  │
   projection, in order │                  │
        ┌───────────────▼────┐   ┌─────────▼──────────────┐
        │ Flutter, list slice│   │ DOM shell (F099)       │
        │ NoteCardMetrics ──▶│   │ cards into CSS columns │
        │ MasonryLayout      │   │ the browser measures   │
        │ MasonryGridDelegate│   │ nothing is predicted   │
        └────────────────────┘   └────────────────────────┘
```

## What is decided

**1. The core answers what a card draws.** `Card` carries the title, the
preview as lines of marked runs with their headings and indents, the
ticked count and whether it was truncated, the label names in the order
the strip draws them, the colour verbatim, whether the note shows
checkboxes, and each picture with the dimensions its record carries. It
carries no pixel and no body. A shell that had to parse a note to lay a
card out would read that note twice, and two shells that each derived
"is this a drawable picture" would pack two different collages for one
note.

**2. The phone predicts each card's height and packs the cards itself.**
`NoteCardMetrics` walks the rows the widget draws — the collage, the
title, the gap, the preview, the label strip — measuring each run with a
`TextPainter` configured the way the `Text` above it is, and answers how
tall the card will be before it exists. `MasonryLayout` packs those
heights into the column that is currently shortest, ties to the leftmost,
and answers where every card sits, how tall the section is, and which
indices a scroll offset can see. `MasonryGridDelegate` forwards four
methods of that value to a stock `SliverGrid` and does no arithmetic of
its own.

**3. The packing takes the projection in order.** The core hands a view
out in windows, and sequential packing needs nothing more than that the
windows arrive in order: a card's offset is the minimum of the column
offsets before it, so tops never decrease as the index grows and the
extent is the deepest bottom. That is what makes a masonry compatible
with a list the core owns and the shell only ever sees part of.

**4. A card's height is a declared function of its content**, never of
the box it is given. Its column is a fixed set of rows with nothing
flexible on the vertical axis, and every constant either the widget or
the metric needs lives once, in `NoteCardGeometry`.

**5. The prediction is a tested contract.** The matrix in
`note_card_metrics_test.dart` builds the real card over every
arrangement that changes a height — empty, one line, past ten lines, a
long title, one unbreakable word, headings, checklists, no labels and
many, with and without pictures — at two column widths and three text
scales, and asserts the predicted height equals the laid-out height
**exactly**. A tolerance there would hide the next drift as well as the
current one.

**6. Where Material's defaults cannot be predicted, the card stops using
them.** `Card.margin`, and a label chip's `padding`, `labelPadding`,
`side` and `visualDensity`, are set on the widgets from
`NoteCardGeometry` rather than inherited. The look is the same; what
changes is that a Flutter release or an app theme can no longer move the
card without moving the prediction with it.

**7. The scroll extent is exact.** `computeMaxScrollOffset` returns the
packed height, so the scrollbar is honest at every offset rather than
extrapolated from whichever cards happen to be on screen.

**8. The web shell lays out in the DOM.** F099's shell gives the cards
to CSS and measures nothing: the browser's layout engine is the layout,
and the same `Card` is what a card component renders. Nothing of points
2 to 7 applies there — no predicted height, no packing, no extent of our
own — and that asymmetry is the decision, not an omission.

## Why the core stops at the card

A height is a platform's text metrics, theme and text scale applied to
fonts the core cannot see. The core would need a layout engine per shell
to answer one number, and the shell that owns the pixels would still
have to agree with that number exactly or draw its cards over each
other. What is worth answering once is what is *on* the card, which is a
property of the note: the preview's runs under the list's bounds, the
labels resolved through the alias chain and ordered, and a picture's
dimensions read off the record. Those are the inputs both layouts start
from, and getting them from one place is why a card looks the same on a
phone and in a browser.

## Why the phone packs it itself

`flutter_staggered_grid_view` is a lazy masonry, pure Dart, MIT, with no
transitive dependencies, and it was the original recommendation. It was
**refused on 2026-08-15 because it is not maintained** — 0.7.0, last
published about three years ago, still pre-1.0. That is decisive for
code in the render path of the app's main screen: a future Flutter
release breaking it breaks the notes list, and the mitigation on offer,
vendoring it, is the same unmaintained code with our name on it.

The search that established there was no alternative, run across pub.dev
for the whole requirement — masonry *and* reordering, actively
maintained:

| Package | Masonry | Reorder | Lazy | State |
|---|---|---|---|---|
| `flutter_staggered_grid_view` | yes | no | yes | 0.7.0, ~3 y — refused |
| `waterfall_flow` | yes | no | yes | fluttercandies, MIT, 3.1.1 ~18 mo |
| `flutter_reorderable_grid_view` | **no**, equal tiles only | yes | with a builder | maintained, 5.7.0 |
| `reorderable_grid` | no | yes | yes | 1.0.13, 6 mo |
| `reorderable_staggered_scroll_view` | yes | yes | no | 0.0.2, 2 y, built on the refused package |
| `flutter_staggered_grid` | yes | no | yes | 0.1.2, 2 likes, unattributed republish |

**No maintained package does both.** The two capabilities are disjoint
across the ecosystem, and every package that unions them is built on the
one that was refused. A masonry package would have bought a shortcut now
and charged a rewrite when manual reordering lands.

## Why not a render object

A `RenderSliverMultiBoxAdaptor` subclass that measures children as it
builds them needs no predicted heights — and pays for that with
estimated scroll extents, expensive backward scrolling, and the least
familiar code in this repository. It also answers "where is card *n*"
only from inside the render tree, which is the wrong place for the
reordering [ADR-0015](0015-ordering-via-rank-strings.md) leaves to the
client to ask. `MasonryLayout` answers it on a value instead, which is
what this decision bought.

## What it costs

**Part of a card is described twice** — by the widget and by the metric
— and the two can drift. Not the preview and not the collage: each is
planned once by the metric (`CardPreviewPlan`, `AttachmentBoxPlan`) and
handed to the card, which draws the plan and measures nothing. The rest
— title, gaps, chips — is two descriptions, and point 5 is why that is a
decision rather than a nicety.

**Flutter internals are mirrored.** `_kChipHeight` (32) is private, and a
chip's outline costs a pixel on every side because a shape's stroke is
drawn inside the box it is given. Neither can be asked for. The matrix
test is what notices if a release moves them, which is a fair trade only
because the toolchain is pinned
([ADR-0010](0010-toolchains-pinned-in-repo.md)).

**Two layouts have to look alike.** The phone's masonry and the
browser's columns are different code, and a card that reads differently
on the two is a product defect no compiler catches. The shared `Card` is
what holds them together; the pixels are not shared and are checked by
looking.

## What a change to the card's shape obliges

A field added to `Card` is one edit in the core's `application` slice
and two on the shells: the phone's metric has to measure the row it adds
and the matrix has to gain the case that moves its height, and the web's
card component and its CSS have to draw it. A field neither shell draws
is a field the core should not carry, and a field only one shell draws
is the tell that a product question was decided by accident.

The ownership, so that a reviewer knows whose file to open:

```yaml
core, application slice:  Card, the preview under the list's bounds,
                          a picture's dimensions as the collage's input
mobile, list slice:       NoteCardMetrics, MasonryLayout, the delegate,
                          NoteCardGeometry and the card widget
web shell (F099):         the card component and its CSS
```

`binds:` names the first two. The DOM shell has no path in the
repository yet, so nothing here can bind it; F099 adds its directory to
this record when it lands.

## What would reopen this

Flutter shipping a masonry sliver of its own, or a maintained package
that does masonry *and* reordering. Either would make the adapter
deletable; the geometry model would stay, because the reordering needs
it. On the web, nothing reopens: a browser that could not lay out a
column flow would be a browser this app does not run on.

## What happens if the adapter misbehaves

The fallback on the phone is not a dependency and not a render object:
the same `MasonryLayout` drives a `Stack` of `Positioned` children
inside a scroll view. That loses lazy building and keeps everything
else, and it is correct rather than approximate because the geometry is
already exact. That asymmetry — the durable asset is the model, the
sliver is a replaceable adapter — is the reason this shape was chosen.

## Relations

Depends on [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md),
which is the cut this record sits astride: rule state is the core's and
layout is the shell's, and a list is a projection handed out in windows.
Reverse that and there is one client again, and one layout question
rather than two.

Depends on
[ADR-0034](0034-attachments-are-a-list-on-the-note-record.md): a
picture's dimensions ride on the note's own record, which is what lets a
card reserve the exact box its collage will fill before a single byte of
it is fetched. Without them a card's height would change when a download
finished.

Depends on [ADR-0010](0010-toolchains-pinned-in-repo.md), which is the
reason a Flutter internal may be mirrored at all.

It refines [ADR-0015](0015-ordering-via-rank-strings.md) by constraining
it: the manual reordering that decision defers needs to know where each
card is, and on the phone `MasonryLayout` is what will answer that from
a value rather than from the render tree.

## Revisions

- **2026-09-22** — Rewritten for the core and its two shells, and back
  to `accepted`. ADR-0038 superseded this record on the grounds that
  "layout is a shell's" — true, and it left the half that is *not* a
  shell's unrecorded: what a card shows is one answer both shells read,
  and it is the core's. So the record now decides three things where it
  decided one — the `Card` as the shared model, the phone's predicted
  masonry over windows of a projection, and the browser's DOM layout —
  and ADR-0038 no longer supersedes it. What carried over is why the
  phone predicts rather than measures: the scroll position, an exact
  extent, no layout thrash, and a packing that survives being fed a
  window at a time. What went is everything that was about the Dart
  client — drift, the AppFlowy document behind the preview, and a card
  model each client built for itself. `F107` shaped the card and `F112`
  shipped the packing, which is the open question `F100` left here.

- **2026-09-16** — Superseded by ADR-0038. Layout is a shell's: the
  browser lays cards out in the DOM and the Flutter shell may keep this
  masonry when it is re-plumbed, fed windows of a projection in order.
  What was no longer decided is that *the client* computes a layout,
  since there are two clients and one of them is a web page.

- **2026-08-25** — `F057` gave a card the note's own formatting, and
  took the preview out of *What it costs*. It is no longer described
  twice: the metric works out a preview plan — which rows are drawn, how
  many lines each may take, and how tall they come to — and hands it to
  the card, which draws it and measures nothing. The rest of the card,
  title and chips and gaps, is described twice as before.

  Nothing decided then was overturned. The prediction gained styled
  runs, headings, blank lines and checklists as matrix cases and is
  still asserted exactly; the packing, the delegate and the geometry
  rule were not opened.
