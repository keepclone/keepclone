---
id: ADR-0006
kind: decision
title: AppFlowy Editor stays
area: client
status: accepted
built: full
decided: 2026-07-31
rationale:
  - id: r1
    kind: empirical
    claim: >-
      It is integrated and working, and it covers Keep's formatting —
      roughly h1/h2, bold, italic, underline, clear-formatting — with
      room to grow.
  - id: r2
    kind: logical
    claim: >-
      It is heavier than needed, and that is affordable because the sync
      layer does not depend on it: what crosses the network is a snapshot
      the server never parses, so swapping editors later is a
      client-local migration rather than a protocol change.
  - id: r3
    kind: empirical
    claim: >-
      The checklist was this record's own predicted breaking point, and it
      did not break: the drag to reorder, a ticked line graying out and
      sinking, and one level of nesting all shipped at app layer. No
      packaged service was replaced and nothing was forked; the one
      constraint the editor did impose -- that the view order be the
      document order -- was absorbed rather than worked around.
    evidence: ../../frontend/doc/architecture/editor-screen.md
alternatives:
  - name: super_editor
    rejected_because: >-
      Finer per-line control than AppFlowy gives. It was held for a spike
      if the checklist forced one; the checklist shipped without one, so
      the case for it now has to come from the trigger below.
  - name: flutter_quill
    rejected_because: >-
      A Delta model close to Keep's line model, and the same standing: a
      spike if the trigger below fires, not a swap now.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0006
binds:
  - frontend/lib/notes/presentation/note_editor/**
  - frontend/doc/architecture/editor.md
detail:
  - frontend/doc/architecture.md
---

# ADR-0006: AppFlowy Editor stays

## Why

It is integrated and working, and it covers Keep's formatting (roughly
h1/h2, bold, italic, underline, clear-formatting) with room to grow.

It is arguably heavier than needed, but the sync layer does not depend on
it — since what crosses the network is a snapshot the server never parses
([ADR-0002](0002-notes-sync-as-whole-snapshots.md)), swapping editors later
is a client-local migration, not a protocol change.

## Revisit when

**The trigger this record was written with is spent.** The checklist
experience — drag-to-reorder, checked items graying out and sinking — was
named here as the thing most likely to force a swap, and all of it was built
without touching the editor
([ADR-0007](0007-checklists-are-a-view.md), and
[`editor-screen.md`](../../frontend/doc/architecture/editor-screen.md) for
the mechanism). The editor imposed one constraint on the shape — the order
the reader sees has to be the order the document holds — and that was
absorbed into the model rather than paid for in a swap.

**The live question is the other half of `r1`.** AppFlowy was kept partly
for room to grow, and what a note can hold today is not a choice anybody
made: it is `standardBlockComponentBuilderMap`, inherited by a spread. `F062`
is the task that cuts that set back to what Keep has and what the toolbar
offers, and it is the pass that says what the room is actually for. Read
this record again then — an editor kept for a range it is deliberately no
longer allowed to cover is a different trade from the one argued here.

Spike `super_editor` (finer per-line control) or `flutter_quill` (a Delta
model, close to Keep's line model) if that re-reading goes against AppFlowy
— not before.
