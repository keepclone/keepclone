# ADR-0007: Checklists are a view over one content model, not a second note kind

- **Status:** Accepted, not built
- **Decided:** 2026-07-31

In Keep, "show checkboxes" is a toggle over the same note: every line gains
a checkbox, and inline formatting (bold, italic, per-character) survives
toggling it either way. Model it that way — one note kind, one document
model, a rendering/interaction mode on top.

## Why it's written down

The intuitive design is two note types, and it is wrong. It would split the
data model over what is a presentation concern, and break formatting across
the toggle.
