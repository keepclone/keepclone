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
  task, the release it sits in, and `bin/roady roadmap next` for what to pick up
- [`doc/toolbox.md`](doc/toolbox.md) — which command answers which question:
  every command this repository is run with, what it is for, and who for
- [`frontend/README.md`](frontend/README.md) — build/run/test the client, and
  [`frontend/doc/architecture.md`](frontend/doc/architecture.md) for how it's built
- [`backend/README.md`](backend/README.md) — run the server (`docker compose up`),
  and [`backend/doc/architecture.md`](backend/doc/architecture.md) for how it's built

## Working in this repository

[`bin/cairn`](bin/README.md) is one entry point over the project's own
records — what to work on next, where a task lives, and the checks that
keep those records honest. Once per clone:

```sh
pip install pyyaml                     # cairn needs Python 3 and PyYAML
bin/roady task check --install-hook    # run the checks before each commit
```

That turns on the tracked `.githooks/pre-commit`, which today refuses a
commit naming a task by its directory instead of its id — a directory
that moves twice in a task's life, while its id never changes.

The second guard needs no install line: `.claude/settings.json` is
tracked, and it runs `bin/cairn guard bash` before every Bash call an
agent makes, refusing one that would run `fvm` outside `frontend/` or
`flutter` or `dart` without it. Claude Code approves a project hook once
per worktree — `/hooks` shows whether a session loaded it — and until
then the guard is inert. What it refuses and what it cannot see is in
[`bin/doc/guard.md`](bin/doc/guard.md).

Everything either of you would run here — `bin/cairn`, both toolchains,
the three suites and the two checks that need a running stack — has a row
in [`doc/toolbox.md`](doc/toolbox.md) saying what it answers, who reaches
for it, and how it is used day to day.
