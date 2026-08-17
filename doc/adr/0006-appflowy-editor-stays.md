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
alternatives:
  - name: super_editor
    rejected_because: >-
      Finer per-line control, and worth a spike only when the checklist
      experience fights us — not before.
  - name: flutter_quill
    rejected_because: >-
      A Delta model close to Keep's line model, and the same timing: a
      spike when checklists fight us, not a swap now.
# Reverse edges are derived, never written:
#   bin/cairn adr graph ADR-0006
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

The checklist experience (drag-to-reorder, checked items graying out and
sinking) fights us. Spike `super_editor` (finer per-line control) or
`flutter_quill` (Delta model, close to Keep's line model) then — not before.
