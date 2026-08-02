# Product Notes

> Current version. See [history/prototype-v1.md](history/prototype-v1.md) for the original
> brainstorm this was built from. This tracks what's actually built vs.
> still planned.

## What this is

A self-hosted, open-source Google Keep alternative. The original
motivation (from v1): full control, no vendor lock-in, sync across web and
Android without giving up ownership of your notes.

## Status: architecture prototype

The current codebase is deliberately scoped to proving the *architecture*
out — offline-first storage, a clean editor/sync boundary — rather than
shipping every feature below. See [architecture.md](architecture.md) for
how it's built.

## Feature checklist

### Working today
- [x] Basic note: title + rich text (bold/italic/headings/checkboxes, via
      AppFlowy Editor)
- [x] Pin notes
- [x] Archive notes
- [x] Labels
- [x] Offline-first: works fully with no server, survives app restart
- [x] Local undo/redo, scoped to the current editing session
- [x] Outgoing sync queue, draining to a real backend over HTTP
- [x] Real backend: self-hosted sync server (`backend/`), API-key auth with
      per-device tokens, per-account isolation, `docker compose up`
- [x] Authentication (enrol once per device with an API key; token in the OS
      keychain), plus a devices screen that names and revokes them
- [x] Android + Linux desktop verified; web scaffolded

### Planned, not built yet
- [ ] Applying pulled changes locally — the client fetches remote changes
      but doesn't yet write them into local state, so sync is effectively
      one-directional today
- [ ] Conflict resolution (last-write-wins over document snapshots is the
      intended v1 policy; the algorithm isn't written)
- [ ] Live delivery (WebSocket/SSE + push wake-up); clients poll every 5s
- [x] End-to-end encryption, on for every account — see
      [`encryption.md`](encryption.md). Sharing and key rotation are specified
      there and deliberately still unbuilt.
- [ ] Trash / soft-delete (7-day bin, Keep's window)
- [ ] FTS search
- [ ] Drag-to-reorder (notes and checkbox items)
- [ ] Background colors/images
- [ ] Dark mode toggle (system theme already works; no manual override yet)
- [ ] iOS (nice-to-have, not a priority)

### Explicitly out of scope (from v1)
Voice memos, drawings/canvas, reminders, sharing, collaborative editing,
Google Keep import. Scale isn't a goal — this is built for one person's
notes, synced across their own devices.

## Backend (built)

Lives in [`backend/`](../backend/README.md): self-hosted Spring Boot +
Kotlin + Postgres, API-key auth, `docker compose up`. Intended to
run inside a private WireGuard network rather than exposed publicly. It
satisfies the client's `SyncTransport` contract
(`lib/sync/domain/sync_transport.dart`) — `push()` and `pull()` — which is
what `HttpSyncTransport` implements against it.

The defining decision, explained in
[`architecture.md`](architecture.md): the
server never reads note content. It stores, orders, and distributes opaque
blobs, which is what keeps the hosted/e2e-encrypted option below open
instead of foreclosing it.

## Business model (unchanged musings from v1)

- Self-hosted: consider a lightweight one-time supporter badge (à la
  Immich); open to revisiting.
- Hosted: would need e2e encryption, real authN/authZ, and the ops burden
  that comes with running a service for other people. Not currently
  planned — but the backend was deliberately built blind to content so
  that encryption stays a client-side addition rather than a rewrite.
