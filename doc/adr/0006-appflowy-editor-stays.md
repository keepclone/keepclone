---
id: ADR-0006
kind: decision
title: AppFlowy Editor stays
area: client
status: superseded
built: full
decided: 2026-07-31
revised: [2026-08-25, 2026-09-16]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      It is integrated and working, and it covers Keep's formatting —
      roughly h1/h2, bold, italic, underline, clear-formatting. What a
      note may carry is now a decided range rather than the package's
      default: paragraphs, two heading levels, the three character
      styles, and list markers that are text on the line. Everything
      else the package ships was taken back in `F062`.
    evidence: ../../frontend/doc/architecture/editor.md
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
  - id: r4
    kind: empirical
    claim: >-
      Narrowing what a note may carry cost no fork and no replaced
      service either. The block map, `characterShortcutEvents`,
      `commandShortcutEvents` and `registerInterceptor` were enough to
      cut the set back to Keep's and to build a list marker that is text
      on the line -- including the backspace that undoes an automatic
      edit, which a soft keyboard delivers by a route the app's own
      shortcut list never sees.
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
  - frontend/lib/notes/domain/list_marker.dart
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

## What the room to grow turned out to be for

The argument above kept a heavy editor partly for room to grow. `F062` spent
that room by *narrowing*, and the trade is worth stating plainly, because it
is not the one the first version of this record implies.

**What a note may carry is now decided.** Paragraphs, H1 and H2, bold,
italic and underline — what the toolbar offers — plus a bulleted or numbered
marker that is characters in the line's own delta. The quote, the divider,
the image, the table, the `todo_list` and the two list block types are gone,
as are every inline markdown shortcut and every keyboard command that made
markup no button could remove. None of that set was ever chosen: it was
`standardBlockComponentBuilderMap` inherited by a spread, and an editor
handed no `commandShortcutEvents` falling back to the package's whole list
([`editor.md`](../../frontend/doc/architecture/editor.md)).

**So the editor is no longer being paid for a range of block types.** What
it is being paid for is a document model, a caret, an IME, a delta and the
seams around them — and `r4` is the measurement that the narrowing itself
took none of those apart. That is a *better* trade than the one argued in
2026-07, not a worse one: the surface this app depends on got smaller, and
the part of the package that is hard to replace is the part still in use.

**A remark on [ADR-0007](0007-checklists-are-a-view.md).** Its `r8` — a
heading and a quote do not render their children, so node depth would
swallow a nested line — now holds on its heading half alone, because a note
cannot hold a quote. That half carries it: of the two block types a note may
carry, one draws no children. `r7` was always the independent reason and is
untouched. This is a remark, not a re-measurement of that record.

## Revisit when

**Both triggers this record was written with are spent.** The checklist
experience — drag-to-reorder, checked items graying out and sinking, one
level of nesting — was named as the thing most likely to force a swap and
was built without touching the editor (`r3`). The other was the question
above, and it is now answered.

What would force a re-reading from here is different in kind: a *line-level*
demand the package cannot serve — a marker the caret has to treat as one
unit, per-line layout the block model cannot express, or an IME behaviour
its text input service gets wrong on a device this ships to. The marker
built in `F062` came close enough to name the shape: it needed the delete a
soft keyboard sends, which the package's own shortcut list never sees, and
the published interceptor was there.

Spike `super_editor` (finer per-line control) or `flutter_quill` (a Delta
model, close to Keep's line model) if such a demand arrives — not before.

## Revisions

- **2026-09-16** — Superseded by
  [ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md). AppFlowy goes
  with the Flutter underside it sat on
  ([ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md)); the document
  model is the project's own and the core is its editor. r1 to r4 were
  right about the package and stay as the record of what it took to bend
  it to Keep's range, which is the range the new model starts from.

- **2026-08-25** — Revised by `F062`, which cut what a note may carry back
  to Keep's set. `r1`'s "room to grow" becomes a decided range and gains
  `editor.md` as its evidence; `r4` records that the narrowing cost no fork
  and no replaced service; the *Revisit when* trigger is replaced, because
  the one it named has now fired and been answered. `list_marker.dart` joins
  `binds`, since a marker being text rather than a block type is this
  record's range and not the checklist's model.
