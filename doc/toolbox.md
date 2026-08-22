# The toolbox

Which command answers which question in this repository: the toolchains,
and the by-hand checks. What it is for, who reaches for it, and one or
two invocations you would actually type.

**The tools are not in this repository.** The records this project keeps
— its decisions, its slice registries, its traps, and what governs a
path — are read by [`cairn`](../../cairn/README.md), and its board by
[`roady`](../../cairn/roady/README.md). Both are sibling checkouts, and
each has a toolbox page of its own:

| Question | Where |
| -------- | ----- |
| What should I work on, and where does everything stand? | [roady](../../cairn/roady/doc/toolbox.md) |
| Where is that task, and how do I make or move one? | [roady](../../cairn/roady/doc/toolbox.md) |
| Is the board still honest? | [roady](../../cairn/roady/doc/toolbox.md) |
| This task is reviewed: finish it | [roady](../../cairn/roady/doc/toolbox.md) |
| Where is the board, and which task procedure do I follow? | [roady](../../cairn/roady/doc/toolbox.md) |
| What will the harness refuse before it runs? | [cairn](../../cairn/doc/toolbox.md) |
| What governs this path, and who else is in it? | [cairn](../../cairn/doc/toolbox.md) |
| What governs this file, and what does this decision rest on? | [cairn](../../cairn/doc/toolbox.md) |
| Which slice is this, and what may it reach? | [cairn](../../cairn/doc/toolbox.md) |
| What got in the way, and has nobody judged it yet? | [cairn](../../cairn/doc/toolbox.md) |
| Which design or audit procedure do I follow? | [cairn](../../cairn/doc/toolbox.md) |

Every one of those is run as `cairn <group> …` or `roady <group> …`.
Both are on the `PATH` and find this repository by walking up for
`.cairn/`, the way git finds `.git`, so where they are installed is not
something this page has to know. A procedure is asked for by name the
same way — `roady skills list`, `cairn skills list` — and never by a
path into a checkout that may have moved. The pre-commit hook runs the
three checks that guard these records.

What is left is this repository's own, and nothing checks that a row
here is still true but a reader:

| Question |
| -------- |
| [Is the code still good?](#is-the-code-still-good) |
| [Does the running stack actually work?](#does-the-running-stack-actually-work) |

---

## Is the code still good?

`fvm` runs from inside `frontend/` and nowhere else, which is why each
line below carries its own `cd`; the shortened form is what
`cairn guard bash` exists to refuse. These are the lines
[`CLAUDE.md`](../CLAUDE.md) carries, and it carries them because they
were got wrong twice
([P003](../../cairn/doc/principles/P003-repeated-violation-becomes-a-guard.md)).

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

A stack that is up but *older than the branch* is the third state, and
the one that costs: the suite goes red with failures that have nothing
to do with the change under test. The stack is machine-wide — the
compose file fixes `name: keepclone`, so every worktree shares one, and
rebuilding it to fix your run replaces everybody else's. Establish the
baseline before the first edit rather than reading the failures as
yours.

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

It is also the first thing to run in a worktree that has just been
switched. `lib/_gen/` is gitignored and therefore per-worktree: a
long-lived worktree carries whatever the last session there generated,
so a branch cut from a newer `main` opens with analyzer errors about
columns nothing in it touched. Regenerating is not a change — the output
is ignored, so it crosses no boundary and enters no diff.

```sh
cd frontend && fvm dart run build_runner build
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

**Who** both · **Reference** [`cairn/README.md`](../../cairn/README.md#tests)

`cairn`'s own suite, standard library only. It carries the backstops
the two hooks cannot give: a commit made with `--no-verify` and a clone
where nobody ran the install line both slip past the pre-commit hook, and
this suite runs the same checks over this repository anyway. Every one of
them reads.

```sh
python3 -m unittest discover -s bin/tests
```

---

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
