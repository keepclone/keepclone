---
applyTo: "**"
---

# keepclone

An offline-first, self-hosted notes app (a Google Keep alternative).

```
mobile/     The client: a Flutter shell on Android, over the core
            (ADR-0038)
core/       Rust core every shell consumes (ADR-0038)
backend/    Sync server (Spring Boot + Kotlin + Postgres)
frontend/   A frozen historic reference for the transition: not built,
            not tested, removed when the maintainer chooses
```

The tools this repository is worked with are not in it. `cairn` reads its
records and `roady` its board; both are on the `PATH`, and where they are
installed is deliberately not written down here. The board itself is a
sibling directory — `roady roadmap store` prints it. A checkout without
any of them still builds, and the pre-commit hook says so rather than
blocking.

Stack-specific rules live in `mobile/CLAUDE.md`, `backend/CLAUDE.md`
and `core/CLAUDE.md`. Those load when you open files in those directories
— read the relevant one before working there rather than assuming this
file is the whole story.

## The one property everything rests on

**The server never reads note content** (ADR-0001). It stores, orders and
distributes opaque blobs: `content_json` is ciphertext, to be handed back
verbatim and never parsed, validated, transformed, indexed or logged.
Anything that needs the plaintext — search, merge, a preview, a migration —
belongs on the client.

## Start here

- **`cairn context <path>`** — everything that governs the file you are
  about to change: its slice and what that slice may reach, the
  decisions that bind it, the traps aimed at it, and the unfinished
  tasks already in it. Run it first; the pages below are what it names
- `README.md` — what this is and an index of where to find what
- `doc/adr/` — decisions that are settled, and why (start at its README)
- `doc/principles/` — the frames decisions fall out of; few, and binding
- `doc/design-notes/` — thinking that has not settled; each note ends in
  the principles, decisions and tasks it produced, and what stayed open
- `doc/architecture.md` — the system: data model, sync protocol, wire
  contract. An index; each scope has its own file under `doc/architecture/`
- `doc/prototype.md` — product scope, and what is deliberately out of it
- `doc/security.md` — the threat model and what the server can learn
- `doc/encryption.md` — the key hierarchy, and what wraps what
- `doc/recovery.md` — how an account survives a lost device
- **the store** — the single backlog, and in its `instructions.md` the
  workflow it runs on. `roady roadmap store` says where it is;
  `roady roadmap status` says what is on it
- `mobile/doc/architecture.md`, `backend/doc/architecture.md`,
  `core/doc/architecture.md` — how each
  component is built; each is an index into an `architecture/` folder
  beside it

Cross-cutting design lives at the repo root because nearly every decision
here spans both sides of the wire; the sync model is described once, in
`doc/architecture.md`. Component docs cover only what is local to that
stack.

## Commands

Each side has its own toolchain; the component `CLAUDE.md` files carry the
rest. From the repo root:

```bash
cd backend  && ./gradlew test        # unit + integration; needs a Docker daemon
cd mobile   && fvm dart format .
cd mobile   && fvm flutter analyze   # must be clean before a change is done
cd mobile   && fvm flutter test      # unit + widget tests; no core library
cd mobile   && fvm flutter test tool/measure   # the real core, on the host
cd core     && cargo fmt --check
cd core     && cargo clippy --all-targets -- -D warnings   # must be clean
cd core     && cargo test
```

`doc/toolbox.md` is the full list — every command run here, the question
it answers and who reaches for it. A toolchain command without a row
there is not shipped. The page covers this repository's own toolchain
and by-hand checks: `cairn` and `roady` carry their own toolbox pages,
and a shell tool like `grep` needs no row.

A `PreToolUse` hook refuses a Bash call that runs the toolchain any other
way; cairn's own `doc/reference/guard.md` says what it refuses and what
it does not.

The full stack comes up from the repository root with
`docker compose up --build -d` — Postgres and the API on `:8080`; nothing
listens on `:9090` until the browser's client (F099) exists —
and it is machine-wide: every worktree shares it, so rebuilding it replaces
everybody's. `backend/README.md` says how to bring up one of your own
instead. Three checks run by hand against a running stack and belong to
no test task: `backend/tool/smoke_test.py` over HTTP,
`mobile/tool/golden_path_check.py` on a connected device, and the core's
`live_sync` tests for the sync engine against the wire (`doc/toolbox.md`).

## Interaction

- **The user is an experienced developer.** Skip the basics. Explain language
  mechanics only where they bear on the code.
- **Write plainly.** Literal words, no metaphors, no internal name without a
  short explanation, few words, one idea per sentence. This holds for
  everything an agent writes: chat, tasks, results and docs.
- **Answer in structure, not in prose.** YAML blocks, tables and short lists
  read faster than paragraphs; keep prose for what structure cannot carry —
  a trade-off, a diagnosis, a "why not". They read YAML and code fluently.
- **Draw, and say which language you are drawing in.** A diagram is a wire
  format, not an artifact: ASCII in the terminal beats a generated file.
  Tag it with its type — CD, OD, SD, SC — so it is clear what it claims.
- **Present real decisions as decisions.** Where a fork has genuine
  trade-offs, give 2-4 options with honest pros and cons plus a clear
  recommendation, rather than choosing silently. Where there is an obvious
  default, take it and say so.
- **Ground product claims in how Google Keep actually behaves**, since that
  is the reference this app is measured against.
- **Ask when a request is ambiguous**, particularly about intended behavior.
- **Explain what a new dependency buys** — and what it costs — before adding
  it.

## Code quality

- **Vertical slices.** Reduce complexity by proper scoping and reduced
  cross-cutting dependencies (think DDD) and inside a slice by layering.
  Which slices there are, what each owns and the port every dependency
  goes through is data, not prose: `mobile/doc/slices/`,
  `backend/doc/slices/` and `core/doc/slices/`, checked by
  `cairn arch check`.
- **Separation of concerns.** UI logic out of business logic, business logic
  out of storage.
- **Meaningful names, no abbreviations.** One concept keeps one name across
  layers, from database column to wire field.
- **Simple over clever.** Clever code bills the next reader.
- **Short, single-purpose functions**, ideally under 20 lines.
- **80-character lines**, both Dart and Kotlin.
- **Handle errors; never fail silently.** Decide what should happen. Being
  offline is an expected state in this project, not an error to surface.
- **Immutable by default.**
- **Build for testability.** Inject dependencies so they can be faked; a
  class that reaches for a global cannot be tested.

## Testing

- **Arrange-Act-Assert** (or Given-When-Then).
- **Prefer hand-written fakes over mocking frameworks.** Both sides of this
  repo do; match it.
- **Name tests after the behavior**, not the method: "a replayed push stores
  nothing new", not "testPush2".
- **Test the contract, not the internals.** Prefer driving the real boundary
  — an HTTP endpoint, a widget — over calling private methods.
- Cover domain logic, data access, and state management well.
- **Run the tests before claiming something works**, and report failures
  with their output rather than summarizing them away.

## Documentation

- **Funnel information.** Instead of single huge files, prefer dedicated scoped
  files that are indexed and that allow finding and retrieving relevant context.
- **Explain WHY, not WHAT.** The code already shows what it does; a comment
  earns its place by giving the reason or the constraint.
- **Document the surprise.** If something took real effort to work out, put
  that where the next person will look for it: a heading stating the claim
  on the page its subject already has, a `trap:` block naming the code paths
  it is about, then the prose. `doc/architecture/traps/schema.yml` is the
  format and `cairn context <path>` is what hands it to the next
  reader.
- **Write for the next reader, not the reviewer.** Never leave comments that
  narrate the change ("now uses X", "fixed to handle Y") — they are noise
  the moment they merge.
- **Keep docs true.** When behavior changes, fix the doc describing it in
  the same pass. A confidently wrong doc is worse than none.
- Document public APIs: what they expect, return, and throw.

## Decisions (ADRs)

Settled decisions live in `doc/adr/`, one numbered file each, indexed in
`doc/adr/README.md`; `doc/principles/` is where a frame this project's
decisions fall out of would go, and holds none yet. Read the index
before starting work — every change has to leave the recorded decisions
intact, whatever part of the system it touches.

- **`doc/adr/00-RULES.md` governs both directories** — how a record is
  edited and what that obliges elsewhere, the four edges, the rule that a
  reverse edge is never written, and what an agent may change on its own.
  Read it before writing a decision down, not before reading one.
- **`doc/adr/schema.yml` is the record format**, and `doc/areas.yml` the
  `area` vocabulary both directories and the design notes share.
- **`cairn adr for <path>` says which decisions bind a path**, so the
  ones governing the file you are about to change are a command rather
  than a search; `adr graph <id>` adds the edges in both directions.

## Roadmap

The board is not in this repository. It is a sibling directory, read and
written by roady — single and shared, never a branch of the thing it
describes. Ask where it is rather than writing the path down:

```bash
roady roadmap status
roady roadmap next
roady roadmap store
roady task path F048
```

- **A task is a directory**, `<id>-<slug>/`, in one of three tiers under
  `tasks/`: the working set at the top, `backlog/`, and `archive/` for
  what is finished. The status lives in its `00-meta.yml` and the tier
  follows from it — `roady task organize` moves the directory in the
  same commit as the status edit. Reference a task by its id, never by
  its path.
- **The store carries its own rules.** `00-RULES.md` governs the board
  itself and `instructions.md` the workflow it runs on; both are in the
  store, beside the schema every record there is read against. Read
  `instructions.md` before creating, preparing or finishing a task.
- **`roady roadmap` is read-only by design** (`status`, `next`). It
  reports the board and never writes it.
- **Follow the skill that matches the activity.** A skill is referred
  to by its **name**, never by a path: `roady skills list` has one per
  task activity — `task-create`, `task-prepare`, `task-execute`,
  `task-review`, `task-split`, `task-update` — beside `milestone-lead`
  for a session that drives a milestone through subagents and
  `rfc-review` for a question put to the maintainer (`roady rfc`), and
  `cairn skills list` the sessions
  upstream of them, of which `design-sparring` is the one a task
  usually comes out of. `skills path <name>` prints the file. What puts
  them in front of a session here is the cairn plugin, which is why one
  is typed `/cairn:task-create` and not `/task-create`.
  Accepting a task is the maintainer's step and has no skill.
- **Fold in small findings; file only what matters.** A finding in code
  the task already touches, fixable with its own test inside the task's
  boundaries, is fixed in the task and named in one line of its result.
  One that loses data, freezes the app or blocks a task of the working
  milestone is filed there. Any other real one is filed with
  `--milestone none`, saying where it should go. A nit gets one line
  under "Noticed" in the result, not a task.
- **A filed task is written for its main stakeholder** — the person
  using the app, or the maintainer or a developer for docs, tooling and
  tests. The title says the effect in plain words; the abstract says
  what goes wrong, for whom and why it matters, in at most three
  sentences, with a small example where it helps.
- **Long-term knowledge leaves the task.** ADRs, architecture and
  developer docs in *this* repository hold what outlives the work; the
  plan, log and result stay in the task directory, in the store.
- **A change spanning two repositories is one commit in each.** The one
  carrying most of the change takes the `Closes <ID>` footer; the others
  name the id in the body without a keyword, so a footer scan finds
  exactly one.

## Friction

Where the workflow, the tooling or the instructions got in the way.
Record it; never judge it. You are deep in one task, you cannot see
whether this recurs, and you have an interest in moving on — it is
judged later, across several tasks, by the `workflow-retro` skill.

```bash
cairn friction store    # where a report goes
cairn friction list     # what is waiting to be judged
```

- **One file per activity that hit it**, `<skill>-<origin>.md` under the
  store's `reports/`: the skill that was running, and the task id it was
  about — a date where there was none. A second session on the same pair
  appends to the file it finds. The store is outside every checkout, so
  ask the command where it is.
- **No report when there was no friction.** An agent required to file
  something finds something, and a manufactured item hides the recurring
  one.
- **Say in chat which it was**, at the end of every session that ran a
  skill: `friction: none`, or the path it wrote. That line is what
  prompts the next pass.
- **Observation, never a proposal.** What happened — the rule that was
  ambiguous, the check that could not fail, the file that was not where
  the instruction said — not what to do about it.
  `cairn friction store` finds the store, and the `00-RULES.md` beside
  cairn's own `doc/friction/` is the shape — the only place it is
  written down.

## Commits

Keep the commit message short. Do not commit unless the maintainer has given
permission in this session; without it, propose a commit message. A session
with that permission — a lead, for example — may pass it on to the agents it
launches, for this repository and the roadmap store. You MUST NOT git push.

```yml
commits:
  commit: with-permission
  push: never
  propose_commit_message: true
  format: '<type>(<scope>): <subject><\n\n<body>\n\n<footer>'
  type_format: singular
  type:
    - feat
    - fix
    - refactor
    - test
    - style
    - chore
    - doc
  scope:
    - sync
    - notes
    - editor
    - auth
    - labels
    - settings
    - mobile
    - frontend
    - backend
    - roadmap
    - adr
    - '...'
  subject:
    lowercase: true
    voice: >
      as the docs: say what the change does for the reader, not which class it added;
      "give the trash a screen, and a way out of it", not "add TrashScreen".
  body:
    content: reasons and what was wrong before
    rules:
      line_length_max: 76
      concise: true
  footer:
    render: recommended
    when: task_context
    format: "<keyword> <task-id>[, <keyword> <task-id>]*"
    keyword_semantics_source: task.status
    examples:
      - 'Closes F001'
      - 'Closes F001, Creates T020, Deprecates R001'
```
