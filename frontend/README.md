# keepclone

An offline-first, open-source notes app (a Google Keep-style clone), built
with Flutter, [AppFlowy Editor](https://github.com/AppFlowy-IO/appflowy-editor)
for rich text, and [Drift](https://drift.simonbinder.eu/) for local storage.

This is an **architecture prototype**: the goal is a clean, extensible
foundation for offline-first editing and multi-device sync, not a
feature-complete app yet. See [doc/architecture.md](doc/architecture.md) for
how it's built and [../doc/prototype.md](../doc/prototype.md) for the product
roadmap.

It works fully offline on its own. To sync, it needs the server in
[`../backend`](../backend/README.md) (`docker compose up --build`); the app
asks for that server's address when you sign in.

## Getting started

This project pins its Flutter version with [fvm](https://fvm.app/).

```bash
fvm install                # installs Flutter 3.32.0 if you don't have it
fvm flutter pub get
fvm dart run build_runner build
```

Run it:

```bash
fvm flutter run -d linux   # or: -d chrome, -d <android-device-id>
```

## The web build

A browser is a supported target
([ADR-0037](../doc/adr/0037-web-is-a-supported-target.md)), best-effort by
construction: there is no keychain, the origin's storage can be evicted,
and a closing tab gets no grace.

```bash
fvm flutter build web      # compiles the target: JavaScript, no --wasm
fvm flutter run -d chrome  # the app in a browser, on a dev server
```

The build is the only check that sees a `dart:io` import reaching the web
half — `analyze` and `test` both run on the VM, where `dart:io` is there.

**Nothing this app logs reaches a browser console.** `AppLogger` forwards to
`dart:developer`, whose web implementation is an empty function, so a log
line is discarded in a release build and surfaces under
`fvm flutter run -d chrome` only because the debug service relays it. A
browser-only question is answered with the debug run, or with the browser's
own tools.

Storage is drift over sqlite3 compiled to wasm, in the origin private file
system where the browser allows it. `web/sqlite3.wasm` and
`web/drift_worker.js` are committed release artefacts pinned to the
versions in `pubspec.lock`, and upgrading drift or sqlite3 owes both files
a refresh — [`doc/architecture/persistence.md`](doc/architecture/persistence.md)
says from where. Attachment bytes are a table in that same database rather
than files.

Until the backend serves the build at its root (F092), the dev server and
the stack are different origins and the backend disables CORS on purpose,
so a browser run that has to reach the server is started with the
browser's web security off:

```bash
fvm flutter run -d chrome --web-browser-flag=--disable-web-security
```

## Project layout

Feature-first: a feature owns its screens, its logic and its tables, and
`lib/_gen/` mirrors the whole tree with the generated code.

```
lib/
  main.dart       entry point
  app.dart        composition root: wiring, the auth gate
  core/           shared plumbing: the Module interface, logging, http,
                  theme, util, crypto, app lifecycle
  database/       AppDatabase and the migration history
  notes/          data/ domain/ presentation/  (notes, labels, editor,
                  trash)
  auth/           data/ domain/ presentation/  (enrolment, keyring,
                  devices)
  settings/       data/ domain/ presentation/
  sync/           data/ domain/ presentation/
test/             unit + widget tests, mirroring lib/
web/              the page that hosts the web build, and the two pinned
                  drift assets it opens its database through
tool/             golden_path_check.py -- scripted on-device golden-path
                  check; argon2_benchmark.dart
doc/              architecture and product documentation
```

Each feature is a module that wires itself; `app.dart` constructs them in
dependency order and does not implement any of them
([ADR-0022](../doc/adr/0022-features-are-modules.md)). See
[doc/architecture.md](doc/architecture.md) for how that fits together.

## Testing

```bash
fvm flutter test           # unit + widget tests
fvm flutter analyze        # static analysis
```

`test_live/live_backend_sync_test.dart` drives the real sync stack against
a running backend, and is the only check that catches the client and server
disagreeing about the wire format. It is not in the suite above — that is
what `test_live/` means, since `fvm flutter test` collects `test/` and
nothing else — so run it yourself when a change touches the wire:

```bash
cd ../backend && docker compose up --build -d
fvm flutter test test_live/
```

It fails, rather than skipping, when no stack answers or the one that does
predates the branch. Where the machine-wide stack on `:8080` is not built
from your branch, give this one a stack of its own instead of rebuilding
that one — [`backend/README.md`](../backend/README.md#a-stack-of-your-own)
— and point the check at it:

```bash
fvm flutter test test_live/ \
    --dart-define=KEEPCLONE_SERVER_URL=http://localhost:8091
```

What a full account does needs a stack that bounds every account, and a
second run told the same figure; that run checks the full account and
nothing else, and each run fails against the other kind of stack
([`doc/toolbox.md`](../doc/toolbox.md#cd-frontend--fvm-flutter-test-test_live)):

```bash
cd ../backend && KEEPCLONE_ACCOUNT_STORAGE_DEFAULT_BYTES=4096 BACKEND_PORT=8092 \
    docker compose -p keepclone-bounded up --build -d
cd ../frontend && fvm flutter test test_live/ \
    --dart-define=KEEPCLONE_SERVER_URL=http://localhost:8092 \
    --dart-define=KEEPCLONE_STORAGE_LIMIT_BYTES=4096
```

For a real on-device check, see `tool/golden_path_check.py`. It drives the
whole golden path on a connected device or emulator — enrol on a real
server, create a note, edit it, format it, label it, delete it to the trash,
and sync each of those — reading the screens through `adb` and the results
out of the on-device database. It needs a device *and* a running backend:

```bash
cd ../backend && docker compose up -d
cd ../frontend && python3 tool/golden_path_check.py
```

## Code generation

Anything using `@freezed` or Drift's `@DriftDatabase` needs codegen after
you change it:

```bash
fvm dart run build_runner build
```

Generated files live under `lib/_gen/`, mirroring the source tree (see
`build.yaml` for how that's wired up).
