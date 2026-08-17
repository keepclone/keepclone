---
id: ADR-0007
kind: decision
title: Checklists are a view over one content model, not a second note kind
area: client
status: accepted
built: none
decided: 2026-07-31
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
alternatives:
  - name: Two note kinds, a note and a checklist
    rejected_because: >-
      It splits the data model over a presentation concern, and inline
      formatting would not survive the toggle in either direction.
# Reverse edges are derived, never written:
#   bin/cairn adr graph ADR-0007
binds:
  - frontend/lib/notes/domain/note_content.dart
  - frontend/lib/notes/presentation/note_editor/**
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
