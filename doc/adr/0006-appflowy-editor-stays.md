# ADR-0006: AppFlowy Editor stays

- **Status:** Accepted, built
- **Decided:** 2026-07-31
- **Detail:** [`frontend/doc/architecture.md`](../../frontend/doc/architecture.md)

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
