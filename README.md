# keepclone

An offline-first, open-source notes app (Google Keep-style),
with a self-hostable backend for syncing across your devices
without a vendor in the loop.

## Layout

```
frontend/   Flutter client (Android, web, Linux desktop). Working prototype.
backend/    Sync server (Spring Boot + Kotlin + Postgres). Working v1.
```

## Start here

- [`doc/prototype.md`](doc/prototype.md) — product scope: what's working,
  what's planned, what's explicitly out
- [`doc/architecture.md`](doc/architecture.md) — the system: why the server
  never reads your notes, why it stores whole snapshots rather than edits,
  and how that keeps end-to-end encryption possible
- [`doc/adr/`](doc/adr/README.md) — every settled decision, and the
  reasoning that settled it
- [`doc/principles/`](doc/principles/README.md) — the frames those
  decisions fall out of
- [`doc/design-notes/`](doc/design-notes/) — the thinking that has not
  settled yet, dated, each ending in what became of it
- [`doc/security.md`](doc/security.md) — threat model: what a host can and
  cannot learn, and what is deliberately not defended against
- [`doc/encryption.md`](doc/encryption.md) — how keys are made, stored and
  recovered, specified so another client could reimplement it
- [`doc/recovery.md`](doc/recovery.md) — what to do when a device, a kit or a
  passphrase is lost, in plain language
- [`doc/roadmap/`](doc/roadmap/ROADMAP.md) — the single backlog: every open
  task, the release it sits in, and `bin/cairn roadmap next` for what to pick up
- [`frontend/README.md`](frontend/README.md) — build/run/test the client, and
  [`frontend/doc/architecture.md`](frontend/doc/architecture.md) for how it's built
- [`backend/README.md`](backend/README.md) — run the server (`docker compose up`),
  and [`backend/doc/architecture.md`](backend/doc/architecture.md) for how it's built
