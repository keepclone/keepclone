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

Unit and widget tests, and the only gate on this page whose answer
depends on nothing but the tree. It reaches no network and no container:
the one check that talks to a real server lives outside `test/` and is
[run on purpose](#cd-frontend--fvm-flutter-test-test_live), so which
containers a developer happens to have running cannot move this result.

A green suite therefore does not mean the wire was checked. It never
did; the difference is that it no longer means the opposite either.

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

### `cd frontend && fvm flutter build web`

**Who** both · **Reference**
[`frontend/README.md`](../frontend/README.md#the-web-build)

Compiles the client for a browser, which is a supported target
([ADR-0037](adr/0037-web-is-a-supported-target.md)). It is the only line
on this page that can see a `dart:io` import reaching the web half:
`analyze` and `test` both run on the VM, where `dart:io` is simply there,
so without this row a web-only compile break stays invisible until
somebody opens a browser.

**`--no-web-resources-cdn` is not optional here.** Without it the page
fetches CanvasKit from `https://www.gstatic.com`, so a self-hosted
install on a network with no internet never starts, and the image that
serves the build sends `Cross-Origin-Embedder-Policy: require-corp`,
which blocks a cross-origin fetch outright
([ADR-0037](adr/0037-web-is-a-supported-target.md) r4). The flag emits
`"useLocalCanvasKit":true` into `flutter_bootstrap.js` and a `canvaskit/`
directory beside it, which is how to check a build has it.

JavaScript, and no `--wasm`: that target was settled on the first web
build. The cross-origin isolation a wasm build needs is served now, so
what stands against it is the decision and no longer the headers.

```sh
cd frontend && fvm flutter build web --no-web-resources-cdn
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

### `docker compose up --build -d`

**Who** both · **Reference** [`backend/README.md`](../backend/README.md#run-it)

Postgres, the backend on `:8080` and the app on `:9090` — three services
from one file at the repository root, schema migrated on startup
([`doc/architecture/deployment.md`](architecture/deployment.md)). That is
the whole deployment, and it is also the precondition for every check
below. Once per clone in the sense that matters: everything that talks to
a server needs this first.

`--build` builds the client too, in an image of its own, so the first
build on a machine downloads a Flutter SDK and takes minutes; after that
the layer is cached and a backend-only change does not re-run it. Bring up
the backend alone with `docker compose up --build -d backend`, which never
touches that image.

**It is machine-wide.** The compose file fixes `name: keepclone`, so every
worktree on this machine shares one stack and whichever session started it
last decides which revision it is. Rebuilding it to fix your own run
replaces everybody else's; where that matters, bring up
[a stack of your own](#web_portport-backend_portport-docker-compose--p-project-up---build--d)
instead.

```sh
docker compose up --build -d
curl localhost:8080/actuator/health
curl -sI localhost:9090/
```

### `cd frontend && fvm flutter test test_live/`

**Who** both · **Reference**
[`frontend/README.md`](../frontend/README.md#testing)

The only check that catches the client and the server disagreeing about
the wire format: the real client sync stack, two simulated devices, push
and cross-device pull against a running backend. Everything else in the
client stubs the network out.

**Run it whenever a change touches the wire contract** — an endpoint, a
payload shape, the version header, what a push claims. Nothing else will:
it is not in `fvm flutter test`, which collects `frontend/test` and only
that, and `test_live/` is deliberately outside it.

It fails rather than skips on every state that is not "the wire agrees",
including a stack that answers but predates the branch. Where the stack on
`:8080` is not built from your branch, give it one of its own rather than
rebuilding the shared one.

**A full account needs a second run, against a bounded stack.** Every other
case would meet the ceiling first, so the run that is told a limit checks
what a full account does and nothing else, and the ordinary run checks the
rest. Each asserts the stack it was pointed at is the kind it was told, so
a run against the wrong one fails instead of passing on nothing. The limit
goes in twice — the stack's own variable, and the define that tells the
check — and has to be the same figure.

```sh
cd frontend && fvm flutter test test_live/
cd frontend && fvm flutter test test_live/ \
    --dart-define=KEEPCLONE_SERVER_URL=http://localhost:8091

KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES=4096 WEB_PORT=9092 BACKEND_PORT=8092 \
    docker compose -p keepclone-bounded up --build -d
cd frontend && fvm flutter test test_live/ \
    --dart-define=KEEPCLONE_SERVER_URL=http://localhost:8092 \
    --dart-define=KEEPCLONE_STORAGE_LIMIT_BYTES=4096
```

### `WEB_PORT=<port> BACKEND_PORT=<port> docker compose -p <project> up --build -d`

**Who** both · **Reference**
[`backend/README.md`](../backend/README.md#a-stack-of-your-own)

A stack that is nobody else's. The compose file fixes `name: keepclone`, so
the stack above is machine-wide: every worktree shares it, and rebuilding it
to suit one branch replaces the one everybody else is running against. `-p`
overrides that name — containers, network and database volume all separate —
and both published ports are already variables, `${BACKEND_PORT:-8080}` and
`${WEB_PORT:-9090}`.

Move both, not one: the two URL variables default from the two ports, so a
stack with only the backend moved would serve an app pointed at the shared
stack's API and a backend allowing the shared stack's origin.

Reach for it when a check has to run against *this* branch's server, which
is most often the live sync check above. Every check that talks to a server
takes an address: `--base-url`, `--web-url`, `--server-url`,
`--dart-define`. Take it down with the same project name, and `-v` so its
database goes too.

```sh
WEB_PORT=9091 BACKEND_PORT=8091 \
    docker compose -p keepclone-mine up --build -d
docker compose -p keepclone-mine down -v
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

**It drives both images.** `--base-url` is the API and `--web-url` the
app; the last two sections check what the web image serves — the isolation
and cache headers, `config.json`, the wasm type — and that the API answers
a browser's preflight from that origin and from no other. Point both at a
stack of your own when it is not the shared one.

```sh
cd backend && python3 tool/smoke_test.py
cd backend && python3 tool/smoke_test.py \
    --base-url http://localhost:8091 --web-url http://localhost:9091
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

### `cd frontend && fvm flutter run -d chrome`

**Who** both · **Reference**
[`frontend/README.md`](../frontend/README.md#the-web-build)

The app in a real browser, on a dev server. It is the counterpart of the
on-device check above for the web target, and the only thing that sees
what only a browser has: which storage drift landed on, whether the
origin survives a reload, and how long the Argon2 unlock actually holds a
frame. The build row proves the target compiles; this one proves it runs.

**This is the dev loop, not the deployment.** `flutter run` serves the
build from a dev server on a port of its own, which is an origin the
backend's CORS policy does not name — it names one, `KEEPCLONE_WEB_URL`
([ADR-0037](adr/0037-web-is-a-supported-target.md) r4). So a run that has
to reach the server either starts the browser with its web security off —
a by-hand flag that ships nothing — or is met by a stack brought up with
`KEEPCLONE_WEB_URL` set to the dev server's own address. The app as a user
gets it is served by the web image, and is
[the row below](#the-app-in-a-browser-against-the-image-that-serves-it).
A dev server is also not cross-origin isolated, so the storage drift lands
on here is not the storage a served origin gets.
`CHROME_EXECUTABLE` picks which browser answers to `-d chrome`.

A debug run is the only one whose log lines are readable: `dart:developer`
is an empty function on the web, so a release build writes nothing to the
console and `--release` answers only what the browser itself can be asked —
how long a frame was held, which storage the origin got.

```sh
cd frontend && fvm flutter run -d chrome
cd frontend && fvm flutter run -d chrome \
    --web-browser-flag=--disable-web-security
cd frontend && fvm flutter run -d chrome --release \
    --web-browser-flag=--disable-web-security
```

### The app in a browser, against the image that serves it

**Who** both · **Reference**
[`doc/architecture/deployment.md`](architecture/deployment.md)

The deployment as a user meets it: the app on the web port, calling the
API on the other one ([ADR-0037](adr/0037-web-is-a-supported-target.md)
r4). It is the only check that sees what a served origin has and a dev
server does not — that the page is cross-origin isolated, and therefore
which storage drift lands on — and the only one that can watch a cold load
and say what left the origin.

**Nothing does**, measured on a cold load against this branch: every byte
the app is made of comes from the origin, Roboto included — the family is
bundled, and a family of that name in the asset manifest is what stops the
engine fetching one
([`frontend/doc/architecture/typography.md`](../frontend/doc/architecture/typography.md)).
`--no-web-resources-cdn` governs CanvasKit itself and never covered the
font, which is why bundling it was a separate change.

**One request is still possible**, and it is the engine's glyph fallback:
a code point no bundled face carries is fetched from `fonts.gstatic.com`
when it is first drawn. That is emoji and non-Latin scripts, and also `→`
and `☑`, which are outside Roboto. A note with only Latin text in it draws
without asking anyone.

**A reload is not a cold load.** The build registers a service worker, so
a second visit to an origin already seen is answered from its cache: the
page comes up as the previous build, down to the asset manifest, and the
request log shows what that build asked for rather than what this one
does. Load an origin the browser has never had — `127.0.0.1` or `[::1]`
beside `localhost`, all three of which this stack answers on — and the
log is the deployment's own.

Most of what the image owes is answerable without a browser, and `curl`
is what answers it: the isolation and cache headers, the `config.json` the
entrypoint rendered, the wasm type, and the preflight pair the API replies
to. Those are the lines below, and `tool/smoke_test.py --web-url` is the
same set as a check that fails.

What is left needs a browser and nothing automates it. Bring up
[a stack of your own](#web_portport-backend_portport-docker-compose--p-project-up---build--d)
with `--build`, open the web port, and check by hand: the app loads, the
server field is already the API's address, enrolling and writing a note
syncs, and the network panel shows the preflight and the call beside it on
the API's origin. The two the console answers are
`crossOriginIsolated` and which storage the database opened on — a release
build logs nothing itself
([the run row](#cd-frontend--fvm-flutter-run--d-chrome) says why), so ask
the browser rather than the app.

```sh
WEB_PORT=9091 BACKEND_PORT=8091 \
    docker compose -p keepclone-mine up --build -d
curl -sI http://localhost:9091/ | grep -iE 'cross-origin|cache-control'
curl -s  http://localhost:9091/config.json
curl -sI http://localhost:9091/sqlite3.wasm | grep -i content-type
curl -sI -X OPTIONS http://localhost:8091/sync/push \
    -H 'Origin: http://localhost:9091' \
    -H 'Access-Control-Request-Method: POST' \
    -H 'Access-Control-Request-Headers: authorization,keepclone-api-version'
"$CHROME_EXECUTABLE" http://localhost:9091/
# in the console:
#   crossOriginIsolated
#   (await navigator.storage.getDirectory()) && 'opfs is reachable'
docker compose -p keepclone-mine down -v
```
