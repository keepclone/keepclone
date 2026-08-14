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
fvm dart run build_runner build --delete-conflicting-outputs
```

Run it:

```bash
fvm flutter run -d linux   # or: -d chrome, -d <android-device-id>
```

## Project layout

```
lib/
  core/           cross-cutting utilities (logging)
  data/           Drift database, tables, repositories
  domain/         Note/Document domain logic, EditorSession, sync engine
  presentation/   screens, widgets, cubits
test/             unit + widget tests, mirroring lib/
tool/             golden_path_check.py -- scripted on-device golden-path check
doc/              architecture and product documentation
```

## Testing

```bash
fvm flutter test           # unit + widget tests
fvm flutter analyze        # static analysis
```

`test/integration/live_backend_sync_test.dart` additionally drives the real
sync stack against a running backend, and is the only test that catches the
client and server disagreeing about the wire format. Start the backend
(`cd ../backend && docker compose up -d`) and it runs as part of the suite
above; without one, it skips itself.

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
fvm dart run build_runner build --delete-conflicting-outputs
```

Generated files live under `lib/_gen/`, mirroring the source tree (see
`build.yaml` for how that's wired up).
