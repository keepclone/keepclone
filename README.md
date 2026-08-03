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
- [`doc/encryption.md`](doc/encryption.md) — how keys are made, stored and
  recovered, specified so another client could reimplement it
- [`doc/recovery.md`](doc/recovery.md) — what to do when a device, a kit or a
  passphrase is lost, in plain language
- [`doc/roadmap/`](doc/roadmap/ROADMAP.md) — the single backlog: every open
  task, the release it sits in, and `bin/roadmap.py next` for what to pick up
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

Accounts have no email and no password. A device enrols with an API key, trades
it for a token it keeps in the OS keychain, and throws the key away
([ADR-0019](doc/adr/0019-api-keys-not-passwords.md)). You can see every device
on the account, name it, and disconnect it — and the names never reach the
server, because they sync as an encrypted record like everything else.

**Notes are end-to-end encrypted, always** — no switch, no per-note choice
([ADR-0005](doc/adr/0005-end-to-end-encryption-is-always-on.md)). Nothing is
asked of you to get that: the account's keys are generated when it is created,
and the recovery code that opens them on your next device is part of the
recovery kit. The server stores the wrapped keyring without being able to read
it, and holds nothing that can recover your notes — which is the trade the
recovery kit exists to make honest
([`doc/recovery.md`](doc/recovery.md)).

The gaps worth knowing: **sharing and key rotation are designed but not
built**, and so is the biometric lock — a device that cannot read its keys is
sent back to enrolment rather than syncing on in the dark. A remote edit
landing on a note open in the editor is currently lost; search is a shell; and
trash, manual ordering and version history exist in the data model without any
UI on top of them. The whole backlog, both sides of the wire, is
[`doc/roadmap/`](doc/roadmap/ROADMAP.md) — the gaps named here are tasks
`U001`, `F021`, `F007`/`F011`, `F026` and `F028`.
