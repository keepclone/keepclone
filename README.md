# keepclone

An offline-first, open-source notes app (Google Keep-style),
with a self-hostable backend for syncing across your devices
without a vendor in the loop.

## Layout

```
mobile/     The client: a Flutter shell on Android over the core.
core/       Rust core every shell consumes (ADR-0038): notes, sync, crypto
            and SQLite, on native and in a browser worker.
backend/    Sync server (Spring Boot + Kotlin + Postgres).
frontend/   A frozen historic reference for the transition: not built,
            not tested, removed when the maintainer chooses.
```

`frontend/` is a Dart client over the same product, kept to be read for
how it solved something: nothing outside it builds, tests or binds it,
and its own `CLAUDE.md` says so at the top.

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
- [`doc/differences-from-keep.md`](doc/differences-from-keep.md) — where
  keepclone behaves differently from Google Keep on purpose, and what
  belongs on that list
- [`doc/security.md`](doc/security.md) — threat model: what a host can and
  cannot learn, and what is deliberately not defended against
- [`doc/encryption.md`](doc/encryption.md) — how keys are made, stored and
  recovered, specified so another client could reimplement it
- [`doc/recovery.md`](doc/recovery.md) — what to do when a device, a kit or a
  passphrase is lost, in plain language
- **the board** — the single backlog, a sibling directory that
  `roady roadmap store` prints: every open task, the release it sits in,
  and `roady roadmap next` for what to pick up
- [`doc/toolbox.md`](doc/toolbox.md) — which command answers which question:
  every command this repository is run with, what it is for, and who for
- [`mobile/doc/architecture.md`](mobile/doc/architecture.md) — how the
  shell is built and run, and [`mobile/CLAUDE.md`](mobile/CLAUDE.md) for
  its commands
- [`backend/README.md`](backend/README.md) — run the server, and
  [`backend/doc/architecture.md`](backend/doc/architecture.md) for how it's built
- [`core/doc/architecture.md`](core/doc/architecture.md) — the Rust core:
  the boundary a shell sees, the two bindings over it, what is proven
  on each target, and the one machine prerequisite its wasm build has;
  [`core/CLAUDE.md`](core/CLAUDE.md) for its commands
- [`doc/architecture/deployment.md`](doc/architecture/deployment.md) — the
  deployment itself: `docker compose up` at this root brings up the API and
  the database, and this is what a browser's client will need from both

## Working in this repository

The tools are not in it. Two are installed and on the `PATH`, and the
board they read is a sibling directory:

```text
cairn                 the records: decisions, slices, traps, context
roady                 the board: what is planned, in progress, done
roady roadmap store   where this project's board actually is
```

They are separate products, and this repository is one of the projects
they are run on. Install the two and put them on the `PATH`; the board
is the one path this repository declares, in `.cairn/cairn.yml` and
`.cairn/roady.yml`, and it resolves from every working tree of this
repository — which is why every working tree is a sibling of it. Once
per clone:

```sh
pip install pyyaml                              # they need Python 3 and PyYAML
git config core.hooksPath .githooks             # run the checks before each commit
```

The procedures an agent follows come from the same cairn checkout, as a
Claude Code plugin. Registering it is once per machine; enabling it is
already done for this repository, in the tracked `.claude/settings.json`,
so every clone and every working tree inherits it:

```sh
claude plugin marketplace add <the cairn checkout>   # once per machine
claude plugin install cairn@cairn --scope project    # a formality; already enabled here
```

A skill is then typed under the plugin's name — `/cairn:task-create`,
`/cairn:task-prepare` — and read from the cairn checkout in place, so
`git pull` there is the upgrade and nothing has to be re-installed. The
guard that refuses an unpinned `flutter` or `dart` comes with the plugin
rather than from a hook copied into each working tree.

The cross-links from this repository's documentation into cairn's and
roady's own pages are written as sibling paths. They resolve where the
two are checked out beside this one; where they are installed somewhere
else, `cairn skills path`, `roady roadmap store` and the toolbox pages
are the answers those links were standing in for.

That turns on the tracked `.githooks/pre-commit`, which refuses a commit
naming a task by its directory instead of its id, one that breaks the
decision graph, or one where a registry has stopped describing the code.
Without the tools beside you it says so and lets the commit through.

The second guard needs no install line: `.claude/settings.json` is
tracked, and it runs `cairn guard bash` before every Bash
call an agent makes, refusing one that would run `fvm` outside
`mobile/` or `flutter` or `dart` without it. Claude Code approves a
project hook once per worktree — `/hooks` shows whether a session loaded
it — and until then the guard is inert. What it refuses and what it
cannot see is in
cairn's own `doc/reference/guard.md`.

Everything either of you would run here — both toolchains, the three
suites and the two checks that need a running stack — has a row in
[`doc/toolbox.md`](doc/toolbox.md) saying what it answers, who reaches
for it, and how it is used day to day; the tools' own commands have a
row in cairn's and roady's own `doc/toolbox.md`.

## License

Copyright (C) 2026 Robert Heim

`AGPL-3.0-or-later`: free software under the GNU Affero General Public
License as published by the Free Software Foundation, either version 3 of
the License or (at your option) any later version. The full text is in
[`LICENSE`](LICENSE).
