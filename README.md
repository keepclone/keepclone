# keepclone

An offline-first, open-source notes app (a Google Keep-style clone) — a
single client for mobile, web, and desktop, syncing across your own
devices without a vendor in the loop.

## Layout

```
frontend/   Flutter client (Android, web, Linux desktop). Working prototype.
backend/    Sync server (Spring Boot + Kotlin + Postgres). Working v1.
```

## Start here

- [`doc/architecture.md`](doc/architecture.md) — the system: why the server
  never reads your notes, why it stores whole snapshots rather than edits,
  and how that keeps end-to-end encryption possible
- [`doc/adr/`](doc/adr/README.md) — every settled decision, and the
  reasoning that settled it
- [`doc/prototype.md`](doc/prototype.md) — product scope: what's working,
  what's planned, what's explicitly out
- [`doc/security.md`](doc/security.md) — threat model: what a host can and
  cannot learn, and what is deliberately not defended against
- [`frontend/README.md`](frontend/README.md) — build/run/test the client, and
  [`frontend/doc/architecture.md`](frontend/doc/architecture.md) for how it's built
- [`backend/README.md`](backend/README.md) — run the server (`docker compose
  up`), and [`backend/doc/architecture.md`](backend/doc/architecture.md) for
  how it's built

## Status

Working prototype, end to end. The client works fully offline (create,
edit, pin, label, undo/redo, persists across restarts), and now signs in
to a real backend and pushes its queued changes there, where other devices
on the same account can pull them.

Sync now works in both directions: a note edited on one device is pushed,
pulled by another, and applied there, with deletions converging through the
trash. Both sides implement the model in
[`doc/architecture.md`](doc/architecture.md) — one snapshot per note, a
blind per-account log, explicit purge.

Labels sync too, as their own record, so one created on your phone shows up
on your laptop before any note carries it. Notes reference labels by id, so
a rename is one write rather than a rewrite of every note
([ADR-0018](doc/adr/0018-records-on-the-wire.md)).

The gaps worth knowing: **encryption is designed but not built** (the
envelope is in place, key management is not); a remote edit landing on a note
open in the editor is currently lost; search is a shell; and trash, manual
ordering and version history exist in the data model without any UI on top
of them. The client list is
[`frontend/doc/next-iteration.md`](frontend/doc/next-iteration.md).
