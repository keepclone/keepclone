# mobile

The keepclone shell on Android: a Flutter app over the Rust core in
`core/` (ADR-0038). Android is the only platform generated here — there
is no `linux/`, `web/` or `ios/`; iOS is its own task and a desktop
runner is regenerated on demand rather than tracked.

```text
lib/                  the app
packages/keepclone_core/   the Dart half of the binding, generated from
                      core/bindings/flutter/src/api.rs
test/                 unit and widget tests; they need no core library
tool/measure/         a test root outside test/ that opens the host
                      library by path and drives the real core
android/              the Gradle project: what packs the core's .so and
                      initialises the TLS verifier (doc/architecture/)
```

Flutter is pinned with [fvm](https://fvm.app/) in `.fvmrc`, so every
command runs through it from this directory:

```bash
cd mobile && fvm flutter analyze
cd mobile && fvm flutter test
cd mobile && fvm flutter test tool/measure
cd mobile && fvm dart format .
```

`doc/architecture.md` beside this file is how the app is built and run,
and `doc/toolbox.md` at the repository root is every command with the
question it answers. `CLAUDE.md` here carries the rules for working in
this tree.
