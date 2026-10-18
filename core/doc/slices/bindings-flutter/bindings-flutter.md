# bindings-flutter — two halves of one generated seam

```text
core/bindings/flutter/
  src/api.rs               hand-written: the facade's surface as the
                           generator wants it, and the functions the
                           application API crosses through
  src/actor.rs             hand-written: the thread that owns the
                           Session, its current-thread runtime and its
                           mailbox; events onto the sink, then the reply;
                           a transfer's call spawned beside the loop and
                           its answer posted back into the mailbox; and
                           the start over, under the same slot
  src/secrets.rs           hand-written: SecureStore over the three Dart
                           closures, swappable so a second start() can
                           re-install them
  src/third_party/         hand-written: attribute stubs, one empty enum
                           per enum the vocabulary declares, so a foreign
                           enum with data crosses as a sum type
  src/frb_generated.rs     generated, committed
  src/lib.rs               the modules; the one `allow` on the generated one
  examples/second_device/  device B for mobile/tool/measure and for the
                           toolbox's by-hand check: one process holds one
                           session, so the other device is a process of
                           its own
    main.rs                the process: the environment, the database,
                           the session over the platform's ports, the
                           line it prints
    script.rs              the steps, from enrolment to the pass
  tests/second_device.rs   the same steps against the engine's fake
                           server, by note id and by title
  tests/vocabulary_stubs.rs  the two directions of the stub guard
mobile/packages/keepclone_core/
  lib/src/rust/*.dart      generated, committed
  lib/src/rust/third_party/  the vocabulary's Dart, freezed's output beside
  lib/keepclone_core.dart  the barrel: the api, RustLib, ExternalLibrary
  test/                    every vector file through the bridge, on the
                           host, and that no secret renders its plaintext
  flutter_rust_bridge.yaml the generator's config; points back at the crate
```

## The rule that makes it a slice

**Both halves are one thing**, generated from `api.rs` by one tool at one
version, and they are committed together so that `cargo test` and the
package's `fvm flutter test` need no generator installed. A change to
`api.rs` is not done until both halves are regenerated, which the done
gate of a task checks by hashing them before and after.

## Why the Dart package is under `mobile/`

`fvm` runs only where a Flutter pin is, and `mobile/` is the tree that
has one and consumes the package. It is a Dart package with a native
test, not a plugin: the Android glue that packs the `.so` and starts the
TLS verifier is the shell's, in `mobile/android/`, and this package
carries none of it.

## What is hand-written, and the shape the generator forces on it

`api.rs` and the test. The rest of what makes this crate unlike the
others — its own `[lints]` table, the `Mutex` around `Storage`, errors
as a struct with a `kind` enum — is the generator's doing, and each is a
trap on [`../../architecture/bindings.md`](../../architecture/bindings.md).
