# The shell, on Android

The Flutter app over the Rust core (ADR-0038). It is Android only: there
is no `linux/`, `web/` or `ios/` in this tree, and no plan to add one
while nothing needs it — iOS is its own task, and a desktop runner is one
`fvm flutter create --platforms=linux .` away for anybody who wants to
look at the app on a laptop, ignored rather than tracked.

An index. Each page below is the whole of its scope.

| Page | What it covers |
|---|---|
| [`architecture/android-build.md`](architecture/android-build.md) | how the app is built and run: what packs the core's `.so`, the TLS verifier's two halves, and what the emulator does that looks like a bug |
| [`slices/README.md`](../doc/slices/README.md) | how the shell is cut, and why the binding package is the core's and not this registry's |

What is *not* here, deliberately:

```yaml
the sync model, the wire, the data model:
  doc/architecture.md at the repository root — it spans both sides of
  the wire and is described once
the core itself, and the bridge:
  core/doc/architecture.md, core/doc/architecture/bindings.md
the client that is being replaced:
  frontend/doc/architecture.md — a read-only reference until it goes
```

## The shape today

```text
lib/main.dart
  ├─ RustLib.init(ExternalLibrary.open('libkeepclone_flutter.so'))
  └─ KeepcloneApp → CoreVersionScreen → version()

packages/keepclone_core/       the generated Dart half of the binding
android/app/src/main/jniLibs/  what `cargo ndk` writes; build output
android/…/MainActivity.kt      loads the library, then hands the TLS
                               verifier a JNI context
```

One screen, one call. What replaces it — the note list, the editor, the
sync engine behind them — arrives a unit at a time; a screen written
before its feature is a screen the next task deletes.
