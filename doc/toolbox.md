# The toolbox

Which command answers which question. Every command this repository is
run with has a row here: what it is for, who reaches for it, and one or
two invocations you would actually type.

> **This page says what exists and why you would reach for it.
> `bin/doc/*.md` says how it works.**

Two tools are on it. `bin/roady` holds the work records — what is
planned, what is being worked on, what is done. `bin/cairn` holds the
project's own records — the decisions, the slice registries, the traps,
and what governs a path. They ship separately and a project may adopt
either alone; where they meet, cairn asks roady a question over the
command line.

So no row enumerates a flag. Parameters appear only inside an example you
could paste, and a reader who needs to know what a flag does follows that
row's reference. The six reference pages are
[`bin/doc/roadmap.md`](../bin/doc/roadmap.md),
[`bin/doc/task.md`](../bin/doc/task.md),
[`bin/doc/adr.md`](../bin/doc/adr.md),
[`bin/doc/arch.md`](../bin/doc/arch.md),
[`bin/doc/context.md`](../bin/doc/context.md) and
[`bin/doc/guard.md`](../bin/doc/guard.md);
[`bin/README.md`](../bin/README.md) covers the tool itself — what to
install, the command tree, the exit codes.

**A command without a row here is not shipped.**
`bin/tests/test_toolbox.py` and `bin/roady_tests/test_toolbox.py` hold
both halves of that, one parser tree each: every command in the real
tree has a row, and every `bin/cairn` or `bin/roady` invocation on this
page names a command that exists. They check that a row is there. They
run nothing — whether an example still works, and whether the rows that
are neither tool's still do, is the reader's judgement and no test's.

The rows marked **agent** are as much the point of this page as the rest
([P001](principles/P001-tool-narrows-agent-argues.md)): a command is
deterministic, fast and costs no tokens, and working the same answer out
by reasoning is none of the three. Those rows say what the agent would
otherwise be doing by hand.

Both tools need Python 3 and PyYAML. [`CLAUDE.md`](../CLAUDE.md) keeps
the toolchain lines it has always carried, because that is the file an
agent loads every turn; they are repeated below with the rest.

| Question |
| -------- |
| [What should I work on, and where does everything stand?](#what-should-i-work-on-and-where-does-everything-stand) |
| [Where is that task, and how do I make or move one?](#where-is-that-task-and-how-do-i-make-or-move-one) |
| [Is the board still honest?](#is-the-board-still-honest) |
| [This task is reviewed: finish it](#this-task-is-reviewed-finish-it) |
| [What will the harness refuse before it runs?](#what-will-the-harness-refuse-before-it-runs) |
| [What governs this path, and who else is in it?](#what-governs-this-path-and-who-else-is-in-it) |
| [What governs this file, and what does this decision rest on?](#what-governs-this-file-and-what-does-this-decision-rest-on) |
| [Which slice is this, and what may it reach?](#which-slice-is-this-and-what-may-it-reach) |
| [Is the code still good?](#is-the-code-still-good) |
| [Does the running stack actually work?](#does-the-running-stack-actually-work) |

---

## What should I work on, and where does everything stand?

### `bin/roady roadmap next`

**Who** both · **Reference**
[`bin/doc/roadmap.md`](../bin/doc/roadmap.md#roadmap-next)

Ranks the whole board — milestone order, then lifecycle status, then the
milestone's own sequence, then ICE — drops every task with a dependency
that is not `done`, and names the skill that moves the winner on. An
agent asked to pick something up otherwise opens every `00-meta.yml` and
ranks them itself, which is slower and disagrees with the board.

```sh
bin/roady roadmap next
bin/roady roadmap next --json
```

### `bin/roady roadmap status`

**Who** both · **Reference**
[`bin/doc/roadmap.md`](../bin/doc/roadmap.md#roadmap-status)

The whole board, one line per task — milestone, id, status, holder,
title — so filtering is `grep` and counting is `awk`, and the answer
costs one command rather than a walk over a hundred `00-meta.yml` files.
The holder column is derived from branch names across every worktree, so
"is somebody already on this?" is answered from `main`, before the work
is merged and without a claim anyone has to remember to release — which
is not a question this checkout can answer on its own at all.

```sh
bin/roady roadmap status | grep '^v1 '     # the milestone being worked
bin/roady roadmap status -d | grep '⚠'     # a prerequisite planned too late
```

### `bin/roady roadmap overview`

**Who** maintainer · **Reference**
[`bin/doc/roadmap.md`](../bin/doc/roadmap.md#roadmap-overview)

Writes every task's metadata and its whole description to `gen/tasks.csv`
for the passes a spreadsheet is better at: re-scoring a milestone, or
reading fifty abstracts in a row. It is the one command in this group
that writes, and it writes only under `gen/`.
`bin/roady roadmap task-overview` is the same command under the name it
had as a script.

```sh
bin/roady roadmap overview
bin/roady roadmap overview --output gen/v1.csv
```

---

## Where is that task, and how do I make or move one?

### `bin/roady task new`

**Who** both, and **agent** especially · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-new)

Allocates the next free id against every working tree, every local branch
and every remote-tracking ref, then writes the two files in the shape
`schema.yml` declares, with every field that needs judgement left empty.
Three worktrees share one `.git` here, so an id worked out by listing the
directory you are standing in collides with one worked out next door —
and the collision stays invisible until the branches meet. It is the half
of creating a task that has one right answer.

```sh
bin/roady task new --type B --slug trash-restores-twice \
    --title "Restore from trash runs twice"
bin/roady task new --type B --slug trash-restores-twice \
    --title "Restore from trash runs twice" --dry-run
```

### `bin/roady task touching <path>`

**Who** agent · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-touching)

Who else is already in this code. It reads what every unfinished task
*says* — its description and its plan — rather than a field somebody
would have had to keep true, so it needs no backfill and is honest
today. Where it is wrong it over-returns, which costs a read rather
than hiding a collision.

This is the one question cairn asks roady:
`bin/cairn context <path>` prints the answer as its `tasks` section, by
running this command. Asked by hand it is the same answer without the
four other sections.

```sh
bin/roady task touching frontend/lib/notes
bin/roady task touching frontend/lib/notes backend/src --json
```

### `bin/roady task deriving <ID>`

**Who** agent · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-deriving)

What came out of a decision or a principle. Only the forward half of
that edge is ever written down — the task carries
`derives_from: [P001]` and the record carries nothing — so the reverse
is a question about the work records. `bin/cairn adr graph <id>` prints
it beside the edges it computes itself, by running this command.

```sh
bin/roady task deriving P001
bin/roady task deriving ADR-0012 --json
```

### `bin/roady task path <ID>`

**Who** both, and **agent** especially · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-path)

The task's directory, one line and nothing else, so it composes into the
next command. A task moves tier twice in its life — into the working set
when it is prepared, into the archive when it is accepted — while its id
never changes, so an agent that remembers a path is remembering something
with a short life, and one that guesses a tier guesses wrong. Referencing
a task by its path is also a finding: see `bin/roady task check` below.

```sh
bin/roady task path D011
cat "$(bin/roady task path D011)"/10-description.md
```

### `bin/roady task place <ID>`

**Who** both · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-place)

A task's milestone is one line in its `00-meta.yml`, and its position is
one line in that milestone's `tasks:` list. Editing either by hand leaves
the other behind and the two then disagree silently. The position is the
half that outranks every score — it is where the plan overrides ICE — so
a milestone given without one is refused rather than appended.

```sh
bin/roady task place F014 --milestone v2 --after F026
bin/roady task place F014 --first        # reorder where it already is
```

### `bin/roady task organize`

**Who** both · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-organize)

Puts every task in the tier its status implies, with `git mv`, so the
move is staged alongside the status edit that caused it and lands in one
commit. Both directions are the same command, because the tier is a
function of the status rather than of a direction of travel. An agent
that moves the directory itself gets the rename unstaged and the commit
refused.

```sh
bin/roady task organize          # every task that is out of place
bin/roady task organize F059     # only this one, in either direction
```

---

## Is the board still honest?

### `bin/roady task check`

**Who** both · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-check)

Four rules in one pass: a tracked file naming a task by its path, a task
outside the tier its status implies, an id two directories claim anywhere
in the repository, and a task and a milestone that contradict each other.
Every finding names the command that repairs it. The pre-commit hook runs
this same check, so running it yourself only moves a refusal earlier,
where it is cheap — which is the whole reason an agent should run it
before proposing a commit rather than after one is refused.

```sh
bin/roady task check
```

### `bin/roady task check --install-hook`

**Who** maintainer, once per clone · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#the-hook)

Points `core.hooksPath` at the tracked `.githooks/`, where `pre-commit`
runs the check above. Turning it on is per clone because that setting is
git config rather than repository content, so a fresh clone has the hook
script and not the hook. Worktrees sharing one `.git` are turned on
together, and running it twice is safe.

```sh
bin/roady task check --install-hook
```

---

## This task is reviewed: finish it

### `bin/roady task accept <ID>`

**Who** maintainer · **Reference**
[`bin/doc/task.md`](../bin/doc/task.md#task-accept)

The one transition that touches three things at once: `review → done` in
`00-meta.yml`, the directory into `tasks/archive/`, and both folded onto
the commit that did the work. The status edit is the one that gets
forgotten, and by the time it is noticed the branch has usually been
merged — which costs an interactive rebase plus a hard reset across the
other worktrees. Every reason it would refuse is answered before the
first write, so a branch it will not accept is left exactly as it found
it. The merge is printed rather than run, and nothing here pushes.

Accepting is the maintainer's step and deliberately has no skill, which
is why `bin/roady roadmap next` reports `human-review` for a task sitting
in `review`.

```sh
bin/roady task accept F060
bin/roady task accept F060 --dry-run
```

---

## What will the harness refuse before it runs?

### `bin/cairn guard bash`

**Who** both, though the harness is what calls it · **Reference**
[`bin/doc/guard.md`](../bin/doc/guard.md)

Claude Code runs this before every Bash call an agent makes. It refuses
`fvm` outside `frontend/`, and `flutter` or `dart` unpinned anywhere, and
every refusal carries the command to send instead — so an agent that
reads the refusal corrects itself in one turn instead of retrying. Doubt
counts as a refusal: `cd $TARGET` in front of `fvm` leaves the directory
unknown. It refuses what would run and never what is merely mentioned, so
grepping the docs for `flutter test` passes.

It is inert until the maintainer approves the project hook, per worktree;
`/hooks` lists what a session actually loaded. Run by hand it answers
what a call would do without spending a turn finding out:

```sh
echo '{"tool_name":"Bash","cwd":"'"$PWD"'","tool_input":{"command":"fvm flutter test"}}' \
  | bin/cairn guard bash
```

---

## What governs this path, and who else is in it?

### `bin/cairn context <path>`

**Who** both, and **agent** especially · **Reference**
[`bin/doc/context.md`](../bin/doc/context.md)

The first command to run before changing a file. It answers four
questions at once — which slice this is and what that slice may reach,
which decisions and principles bind it, which traps are aimed at it, and
which unfinished tasks are already in it — where an agent would
otherwise open the architecture index, then a component page, then the
ADR index, then the traps, and hope the right ones were among them. The
fourth question is not answerable by reading at all: nothing but this
says who else is in the code.

The query does not have to exist, which is the main case — you are about
to create the file. It names what to open next rather than inlining it,
and it over-returns rather than miss one.

```sh
bin/cairn context frontend/lib/notes/presentation/notes_list.dart
bin/cairn context frontend/lib doc/security.md --json
```

---

## What governs this file, and what does this decision rest on?

Thirty-five records, seven areas, 82 `binds` globs. Narrowing them to
the four that bind a path is a set operation over typed fields; deciding
whether those four allow what you are about to write is not
([P001](principles/P001-tool-narrows-agent-argues.md)). These commands
do the first half. None of them writes a record.

### `bin/cairn adr for <path>`

**Who** both, and **agent** especially · **Reference**
[`bin/doc/adr.md`](../bin/doc/adr.md#adr-for)

Which decisions and principles bind a file or a directory. The failure
this prevents is not a slow search: an agent does not grep for something
whose existence it does not suspect, and then writes code that quietly
contradicts a settled decision. The query does not have to exist yet,
which is the main case — you are about to create the file. It
over-returns rather than miss one.

```sh
bin/cairn adr for frontend/lib/notes
bin/cairn adr for backend/src/main/kotlin/com/keepclone/backend/sync
```

### `bin/cairn adr graph <id>`

**Who** both, and **agent** especially · **Reference**
[`bin/doc/adr.md`](../bin/doc/adr.md#adr-graph)

What a record refines, depends on, supersedes and derives from — and
what does each of those to it. Reverse edges are never written down, so
this is the only thing that can answer the second half: reading the file
tells you what it points at and nothing about what leans on it. For a
principle it also names the roadmap tasks carrying `derives_from`.

```sh
bin/cairn adr graph ADR-0012
bin/cairn adr graph P001
```

### `bin/cairn adr rests-on <id>#<claim>`

**Who** both · **Reference**
[`bin/doc/adr.md`](../bin/doc/adr.md#adr-rests-on)

What is built on one claim, so that invalidating a measurement finds
everything that has to be re-read. Typed edges and prose mentions come
back separately, because one is a relationship a tool can traverse and
the other is a sentence somebody wrote.

```sh
bin/cairn adr rests-on ADR-0001#r1
```

### `bin/cairn adr check`

**Who** both · **Reference**
[`bin/doc/adr.md`](../bin/doc/adr.md#adr-check)

Dangling references, cycles, a superseded record something still rests
on, a missing field, an unknown claim kind, a `binds` glob matching
nothing. The pre-commit hook runs it after `task check`, so running it
yourself only moves a refusal earlier, where it is cheap. It reads its
vocabulary from `doc/adr/schema.yml` and `doc/areas.yml`, so the schema
stays the one place a field is declared.

```sh
bin/cairn adr check
```

### `bin/cairn adr list`

**Who** both · **Reference**
[`bin/doc/adr.md`](../bin/doc/adr.md#adr-list)

Every record as one line, and with `--table` the index table
`doc/adr/README.md` carries — printed to stdout for the maintainer to
paste, never written. Adding a decision otherwise means editing the
record and then editing the index to say the same thing again, which is
the pair that drifts.

```sh
bin/cairn adr list | grep ' none '   # settled, and nothing implements it
bin/cairn adr list --table
```

---

## Which slice is this, and what may it reach?

The boundaries the code is built on are data rather than prose:
[`frontend/doc/slices/`](../frontend/doc/slices/README.md) and
[`backend/doc/slices/`](../backend/doc/slices/README.md), one directory
per slice, against the schema they share in
[`doc/architecture/slices/`](architecture/slices/README.md).

### `bin/cairn arch check`

**Who** both · **Reference**
[`bin/doc/arch.md`](../bin/doc/arch.md#arch-check)

Whether the registries still describe the code: a field the schema does
not allow, two slices claiming one path, a path under `frontend/lib`,
`frontend/test` or `backend/src` that no slice owns, a port that names
nothing, an exception with no reason — and an import under `frontend/lib`
or `backend/src/main` crossing a boundary `may_depend_on` does not permit.
The pre-commit hook runs it after `adr check`, so running it yourself only
moves a refusal earlier, where it is cheap. Over-permission — a port
nothing goes through any more — prints as a notice and leaves the exit
code alone.

```sh
bin/cairn arch check
```

---

### `bin/cairn arch usage`

**Who** both · **Reference**
[`bin/doc/arch.md`](../bin/doc/arch.md#arch-usage)

How heavily each permitted port is actually used: per edge and per `via`,
how many imports go through it and which files write them. That is what
says whether forbidding a port would cost one line or thirty, which is
the question to answer before proposing a boundary — and no rule reports
it, because a count is not a finding.

```sh
bin/cairn arch usage
bin/cairn arch usage --json
```

---

## Is the code still good?

`fvm` runs from inside `frontend/` and nowhere else, which is why each
line below carries its own `cd`; the shortened form is what
`bin/cairn guard bash` exists to refuse. These are the lines
[`CLAUDE.md`](../CLAUDE.md) carries, and it carries them because they
were got wrong twice
([P003](principles/P003-repeated-violation-becomes-a-guard.md)).

### `cd frontend && fvm flutter analyze`

**Who** both · **Reference** [`frontend/CLAUDE.md`](../frontend/CLAUDE.md)

Static analysis over the client, and a gate rather than an opinion: a
change is not done while this is not clean. It catches the unused import,
the dead null check and the deprecated call that no test will ever fail
on.

```sh
cd frontend && fvm flutter analyze
```

### `cd frontend && fvm flutter test`

**Who** both · **Reference**
[`frontend/README.md`](../frontend/README.md#testing)

Unit, widget and integration tests. One of them,
`test/integration/live_backend_sync_test.dart`, drives the real sync
stack against a running backend and is the only test that catches client
and server disagreeing about the wire format — and it skips itself when
no backend is up. So a green suite on its own does not mean the wire was
checked; bring the stack up first if the change touches it.

```sh
cd frontend && fvm flutter test
```

### `cd frontend && fvm dart format .`

**Who** both · **Reference** [`frontend/CLAUDE.md`](../frontend/CLAUDE.md)

Formats the client. Run it before analyze and before proposing a commit,
so the diff is about the change rather than about whitespace.

```sh
cd frontend && fvm dart format .
```

### `cd frontend && fvm dart run build_runner build`

**Who** both · **Reference**
[`frontend/README.md`](../frontend/README.md#code-generation)

Regenerates `lib/_gen/` after any `@freezed` or Drift `@DriftDatabase`
change. The analyzer errors that follow such an edit are usually codegen
that has not run yet rather than code that is wrong, so this is the first
thing to try when a freshly edited model does not compile.

```sh
cd frontend && fvm dart run build_runner build --delete-conflicting-outputs
```

### `cd backend && ./gradlew test`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#develop)

Unit and integration tests. The integration half runs against a real
Postgres in Testcontainers, so it needs a Docker daemon — a failure that
reads like a connection error is usually a daemon that is not running,
not a broken test. The build downloads and pins its own JDK, so there is
nothing else to install.

```sh
cd backend && ./gradlew test
```

### `python3 -m unittest discover -s bin/tests`

**Who** both · **Reference** [`bin/README.md`](../bin/README.md#tests)

`bin/cairn`'s own suite, standard library only. It carries the backstops
the two hooks cannot give: a commit made with `--no-verify` and a clone
where nobody ran the install line both slip past the pre-commit hook, and
this suite runs the same checks over this repository anyway. Every one of
them reads.

```sh
python3 -m unittest discover -s bin/tests
```

---

## Does the running stack actually work?

### `cd backend && docker compose up --build -d`

**Who** both · **Reference** [`backend/README.md`](../backend/README.md#run-it)

Postgres plus the backend on `:8080`, schema migrated on startup. That is
the whole deployment, and it is also the precondition for the two checks
below and for the frontend's live sync test. Once per clone in the sense
that matters: everything that talks to a server needs this first.

```sh
cd backend && docker compose up --build -d
curl localhost:8080/actuator/health
```

### `cd backend && python3 tool/smoke_test.py`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#check-it-end-to-end)

Drives every endpoint over HTTP against a running stack: account
creation, two-device enrolment, key material, push and pull, deletion and
both purges, key management, account isolation and version negotiation.
It belongs to no task's done gate, because it needs a stack that no test
task brings up — which is exactly why it is worth running by hand after a
change to the wire.

```sh
cd backend && python3 tool/smoke_test.py
```

### `cd frontend && python3 tool/golden_path_check.py`

**Who** maintainer, or an agent with a device attached · **Reference**
[`frontend/README.md`](../frontend/README.md#testing)

Drives the whole golden path on a connected device or emulator — enrol,
create a note, edit it, format it, label it, trash it, and sync each of
those — reading the screens through `adb` and the results out of the
on-device database. It needs a device *and* a running backend. It is the
only check that sees what a person sees, which is the class of defect the
widget tests structurally cannot reach.

```sh
cd frontend && python3 tool/golden_path_check.py
```
