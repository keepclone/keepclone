# bindings-flutter — two halves of one generated seam

```text
core/bindings/flutter/
  src/api.rs               hand-written: the facade's surface as the
                           generator wants it
  src/frb_generated.rs     generated, committed
  src/lib.rs               `mod api`; the one `allow` on the generated module
frontend/packages/keepclone_core/
  lib/src/rust/*.dart      generated, committed
  lib/keepclone_core.dart  the barrel: the api, RustLib, ExternalLibrary
  test/                    every vector file through the bridge, on the host
  flutter_rust_bridge.yaml the generator's config; points back at the crate
```

## The rule that makes it a slice

**Both halves are one thing**, generated from `api.rs` by one tool at one
version, and they are committed together so that `cargo test` and the
package's `fvm flutter test` need no generator installed. A change to
`api.rs` is not done until both halves are regenerated, which the done
gate of a task checks by hashing them before and after.

## Why the Dart package is under `frontend/`

`fvm` runs only inside `frontend/`, and the package is a Dart package
with a native test, not yet a plugin: the Android and iOS build glue
comes with the task that re-plumbs the shell. Nothing under
`frontend/lib` imports it until then.

## What is hand-written, and the shape the generator forces on it

`api.rs` and the test. The rest of what makes this crate unlike the
others — its own `[lints]` table, the `Mutex` around `Storage`, errors
as a struct with a `kind` enum — is the generator's doing, and each is a
trap on [`../../architecture/bindings.md`](../../architecture/bindings.md).
