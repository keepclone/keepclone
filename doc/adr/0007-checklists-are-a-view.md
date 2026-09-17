---
id: ADR-0007
kind: decision
title: Checklists are a view over one content model, not a second note kind
area: client
status: superseded
built: full
decided: 2026-07-31
revised: [2026-08-25, 2026-09-16, 2026-09-17]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      In Keep, "show checkboxes" is a toggle over the same note: every
      line gains a checkbox, and inline formatting survives toggling it
      either way.
  - id: r2
    kind: logical
    claim: >-
      The intuitive design is two note types and it is wrong. It would
      split the data model over what is a presentation concern, and break
      formatting across the toggle.
  - id: r3
    kind: logical
    claim: >-
      The box is additive: a line keeps its own block type and its own
      delta and gains a box in front of it. Nothing converts, which is
      why formatting survives the toggle rather than being restored
      across it -- there is no lossy step to restore from.
  - id: r4
    kind: logical
    claim: >-
      Four attributes carry the whole feature and all four sit inside the
      document -- `checkboxes` on the root, and `checked`, `indent` and
      `order` on a line. They round-trip through `content_json` like any
      other part of the note, so there is no wire change, no schema
      change and nothing a blind server could read.
  - id: r5
    kind: empirical
    claim: >-
      The order the reader sees has to be the order the document holds.
      The editor resolves a tap by binary-searching the root's children
      on the assumption that their rectangles rise with the index, and
      its selection service is constructed by the editor itself with no
      seam to replace it through. So a ticked line sinking below the
      unticked ones is a real move of nodes.
    evidence: ../../frontend/doc/architecture/editor-screen.md
  - id: r6
    kind: logical
    claim: >-
      Once the sink is a real move, the document order no longer records
      where an unticked line belongs, so the note carries a canonical
      order of its own: a rank per line, minted lazily. A note nobody has
      ticked a line in carries no ranks at all, because until then the
      document order is the note's order.
  - id: r7
    kind: logical
    claim: >-
      Nesting is a flat `indent` attribute on a line that is always a
      child of the root, not node depth. A ticked child leaves its parent
      for the checked lines, so it cannot be that parent's child in the
      tree: the structure the sink demands and the structure a tree gives
      are not the same structure.
  - id: r8
    kind: empirical
    claim: >-
      A heading and a quote do not render their children. Under a mode
      that boxes every line, node depth would therefore swallow a line
      nested under either of them without an error. It is a second reason
      the indent is flat, and it is independent of the first.
    evidence: ../../frontend/doc/architecture/editor-screen.md
  - id: r9
    kind: empirical
    claim: >-
      Hiding the boxes drops the ticks and the indentation, and showing
      them again brings back neither. That is Keep's behaviour, tested on
      2026-08-21.
    evidence: ../../frontend/test/notes/checklist_view_test.dart
  - id: r10
    kind: preference
    claim: >-
      Hiding moves no line: every line stays where the sinking put it,
      because the order the reader last saw is the order they keep. Keep
      was not observed here -- it is a call about which of two surprises
      is the smaller one.
    owner: user
alternatives:
  - name: Two note kinds, a note and a checklist
    rejected_because: >-
      It splits the data model over a presentation concern, and inline
      formatting would not survive the toggle in either direction.
  - name: Converting a line to AppFlowy's `todo_list` node
    rejected_because: >-
      The node replaces the line's own block type, so a heading could not
      stay a heading under the toggle and turning the mode off could not
      give the line back what the conversion took. It offers the box for
      free and charges the line's identity for it.
  - name: A rendering order over an unchanged document
    rejected_because: >-
      It is the cheap way to sink a ticked line and the caret does not
      survive it: every tap in a note with a sunk line would resolve
      against the order the document still holds, and the service that
      resolves it cannot be replaced from outside.
  - name: Nesting as node depth
    rejected_because: >-
      A ticked child has to leave its parent, and two block types render
      no children at all. It would also make every move a re-parenting
      rather than a change of index.
depends_on: [ADR-0006]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0007
binds:
  - frontend/lib/notes/domain/note_content.dart
  - frontend/lib/notes/domain/checklist_view.dart
  - frontend/lib/notes/domain/checklist_order.dart
  - frontend/lib/notes/domain/document_preview.dart
  - frontend/lib/notes/domain/note_preview.dart
  - frontend/lib/notes/presentation/note_editor/**
  - frontend/lib/notes/presentation/preview/**
detail:
  - frontend/doc/architecture/editor-screen.md
---

# ADR-0007: Checklists are a view over one content model, not a second note kind

In Keep, "show checkboxes" is a toggle over the same note: every line gains
a checkbox, and inline formatting (bold, italic, per-character) survives
toggling it either way. Model it that way — one note kind, one document
model, a rendering/interaction mode on top.

## Why it's written down

The intuitive design is two note types, and it is wrong. It would split the
data model over what is a presentation concern, and break formatting across
the toggle.

The record originally stopped there, and the rest of this is what that model
turned out to cost. Three of the shapes below were **forced rather than
chosen** — the sink, the rank it needs and the flat indent — because the
editor would not let an embedder do them the other way, or because the sink
it forced would not. They are recorded here because a reader who does not
know they were forced reads them as taste and tries to simplify them. The
one genuine choice among the costs is what hiding leaves behind, and it is
marked as one.

`frontend/doc/architecture/editor-screen.md` carries the mechanism — the
slots, the wrapper, the traps. This record carries the decision.

## The box is additive, and that is the whole trick

A line keeps its own block type and its own delta and gains a box in front
of it. An H1 line stays H1-sized with a box; a bulleted line keeps its
bullet; inline bold is untouched. **Nothing converts**, and that is what
makes the toggle lossless in both directions — not a careful restoration,
but the absence of anything to restore.

This is why AppFlowy's `todo_list` node is not used anywhere in this client,
although the editor ships it and AppFlowy's own app is built on it. That
node *replaces* the line's block type, which is exactly the behaviour Keep
does not have: it would offer the box for free and charge a heading its
heading. The four character shortcuts that produce one — `[] `, `-[] `,
`[x] `, `-[x] ` — went with it, because a line does not opt into being a
checklist item by being typed a certain way.

## Four attributes, and none of them reaches the wire

`checkboxes` on the document root says the mode is on. `checked` on a line
says it is ticked, `indent` that it is nested one level, and `order` is its
place in the note's own order. Each is absent rather than false or zero when
it has nothing to say, so a note nobody has toggled carries no mention of
any of them.

All four are attributes *inside the document*, so they round-trip through
`content_json` like the text does. There is no wire change, no schema
change, no migration and nothing a blind server could read
([ADR-0001](0001-server-never-reads-note-content.md),
[ADR-0011](0011-one-snapshot-per-note.md)). The same holds for dragging a
line to a new place: its position is node order inside that document, so a
reorder is an ordinary edit to the note and the account learns about it the
way it learns about a typed word.

## The view order has to be the document order

This is the first of the three forced calls, and it decides the other two.

The editor resolves a tap by binary-searching the root's children, on the
assumption that their rectangles rise with the index. Its selection service
is constructed by the editor itself, and there is no seam an embedder can
replace it through. So the obvious design — leave the document alone and
render the ticked lines lower — puts the caret in the wrong line on every
tap in a note that has one.

**A ticked line therefore really moves.** Every command that changes what is
ticked moves the lines in the same transaction, so one undo takes the tick
and the move back together.

This is the record's dependency on
[ADR-0006](0006-appflowy-editor-stays.md), and it is the reason for the edge
rather than a remark beside it: reverse that decision and this constraint
disappears with the editor that imposes it. A client built on an editor
whose selection is replaceable could sink a line in the rendering and leave
the document alone.

## The note carries an order of its own

The sink is a move, so the document stops recording where an unticked line
belongs: once a line has sunk, the place it came from is not in the document
any more. *Put it back where it was* therefore needs somewhere to keep where
it was, and that is a rank on each line. The document is kept sorted by
unticked before ticked, then by rank.

**Ranks are minted lazily.** Until the first line is ticked, the document
order *is* the note's order — so showing the boxes still writes one
attribute, and a note nobody has ticked a line in carries no ranks at all.
The first command that has to sort gives every rankless line one, in the same
transaction.

## Nesting is flat, for two independent reasons

One level of nesting, checkbox lines only. It is an attribute on a line that
is always a child of the root — never a child node of the line above.

The first reason is structural. A ticked child leaves its parent and lands
among the checked lines, so at the moment it matters most it is *not* under
that parent. The structure the sink demands and the structure a tree gives
are not the same structure, and a model that has to break its own invariant
to render a common case is the wrong model.

The second is the editor again, and it stands on its own: a heading and a
quote render no children at all. Under a mode that boxes every line, node
depth would let a reader nest a line under a heading and then quietly not
draw it. Losing a line is worse than not offering the gesture.

Which line a nested one belongs to is positional — the nearest unindented
line before it, in the note's own order — so nothing stores the relationship
and no move has a parent link to maintain.

## What hiding costs

Hiding drops the ticks and the indentation, and showing the boxes again
brings back neither: every line comes back with an empty box at level zero.
That is Keep, tested on 2026-08-21, and it is the price of the mode being a
mode — there is nowhere off to the side to keep a tick that the note itself
is not carrying.

What hiding does **not** do is put the lines back. Every line stays where
the sinking left it, which is the maintainer's call rather than an
observation: the order the reader last saw is the order they keep, and
restoring an order they have not looked at since would be the larger
surprise of the two.

**This amends what `F008` was accepted on.** That task's criterion read
*"turning the mode off leaves every line exactly as it was"*, and it was
true when there was no nesting and no order to lose. It holds for text and
formatting, and it stops holding for indentation and order — which is a
change to a finished task's contract, and is recorded here because the task
is archived and this is where the next reader will look.

## Relations

A line's rank is minted by `rankBetween`, the same function the notes list
is ordered with — a reuse of the mechanism, and not an instance of
[ADR-0015](0015-ordering-via-rank-strings.md). That record governs a rank on
a *record*: one the server orders by, and one whose rebalance it lists as
unbuilt. A line's rank is an attribute inside `content_json` that no server
sees, and a note has tens of lines rather than thousands, so the rebalance
is not owed here. There is deliberately no edge to ADR-0015: the two share a
function, and an edge would need reasoning this record does not make.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md). A check item is
  a block kind in a model of our own, and the view order is the document
  order because there is one list and a sink is a move. The reasoning here
  describes the seam AppFlowy did not have, and the four attributes it kept
  inside `data` become fields of the block.

  Revised the same day: ADR-0039 now holds a note's body as one text with
  attributes per line, so the paragraph above describes a model that was
  built once and then replaced. A checklist is again a mode over lines,
  a register on the note; a tick sets an attribute and moves nothing, and
  the checked section is a view, so the rank this record needed has no
  job there either.

  Revised on 2026-09-17: ADR-0039 gives each checklist line a rank
  again, for another job than this record's. A drag rewrites ranks and
  never the text, so the same item dragged on two devices comes out
  once and an edit stays with it; `order` returns as `rank`.

- **2026-08-25** — Written up from what `F008`, `F009` and `F010` actually
  built. The record settled the model and said nothing about the shape it
  took. Three of those shapes turned out to be forced rather than chosen —
  the sink, the rank it needs, and the flat indent — and what hiding leaves
  behind is the one real choice among them. `built` moves from `none` to
  `full`, and `depends_on: [ADR-0006]` records the dependency the sink
  created.

  Worth knowing that this **amends what `F008` was accepted on** — see *What
  hiding costs*. Its "turning the mode off leaves every line exactly as it
  was" holds for text and formatting and stops holding for indentation and
  order.

- **2026-08-25** — `F057` gave the view a **second renderer**. A card now
  draws Keep's checklist card: a box in front of every unticked item, nested
  where the line is nested, a row saying items were dropped and a row
  counting the ticked ones. `binds` gains the projection that derives it
  (`domain/document_preview.dart`), the value it produces
  (`domain/note_preview.dart`) and the widgets that draw it
  (`presentation/preview/**`).

  Nothing decided here is overturned, and the renderer is deliberately not
  the editor's. The four attributes are unchanged, no node type was added,
  and the card reads the document order this record keeps rather than
  sorting anything. What does *not* cross over is everything a card has no
  business offering: the collapse toggle, the section header and the drawn
  parent are controls, and a card has none — the box on a card is a glyph.
  The parity that matters is the numbers, and those moved to one place
  (`frontend/lib/notes/presentation/note_text_styles.dart`) so the editor's
  box and the card's are the same box at two sizes.
