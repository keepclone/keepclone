# The two bindings

One facade, two ways in. Both binding crates depend on `keepclone-core`
alone and mirror it function for function, so a vector that fails
through either names the same primitive it would name through `cargo
test`.

```yaml
bindings/wasm:      wasm-bindgen; crate-type cdylib; bytes as Uint8Array,
                    errors as JsError, camelCase js_name; openStorage is
                    async and installs the OPFS VFS itself
bindings/flutter:   flutter_rust_bridge 2.13.0; crate-type cdylib +
                    staticlib; api.rs is what the generator reads,
                    frb_generated.rs what it wrote; the Dart half is
                    mobile/packages/keepclone_core/lib/src/rust/
```

## What is committed, and why

Both generated halves — `frb_generated.rs` and the four Dart files — are
tracked, unlike `frontend/lib/_gen/`. `cargo test` and the package's
`fvm flutter test` then need no generator installed, and the pin lives
in the generated headers where a mismatch is visible in a diff. The
cost is a gate line: a task that touches `api.rs` proves regenerating
changes nothing by hashing the five files before and after (`md5sum`,
because `git status` cannot see a change inside an untracked path).
`pkg/`, wasm-pack's output, is ignored: it is a build, not a seam.

## How each is built and checked

```yaml
wasm:
  build:  cd core && wasm-pack build bindings/wasm --release --target web
          # pkg/keepclone_wasm.js, keepclone_wasm_bg.wasm (~1.8 MB, wasm-opt)
  check:  node core/bindings/wasm/check/check.mjs --browser firefox
          node core/bindings/wasm/check/check.mjs --browser chromium
  faster: cd core && cargo build --target wasm32-unknown-unknown \
              -p keepclone-wasm
          cd core && cargo clippy --target wasm32-unknown-unknown \
              -p keepclone-wasm -- -D warnings
flutter:
  build:  cd core && cargo build -p keepclone-flutter
          # core/target/debug/libkeepclone_flutter.so
  test:   cd mobile/packages/keepclone_core && fvm flutter test
          # opens the .so through ExternalLibrary.open; KEEPCLONE_CORE_LIB
          # names another file; fails, not skips, when it is not built
  regen:  cd mobile/packages/keepclone_core \
              && flutter_rust_bridge_codegen generate
  phone:  cd core && ANDROID_NDK_HOME=… cargo ndk -t arm64-v8a -t x86_64 \
              -o ../mobile/android/app/src/main/jniLibs \
              build --release -p keepclone-flutter
  lint:   cd core && ANDROID_NDK_HOME=… \
              cargo ndk -t x86_64 clippy -p keepclone-flutter -- -D warnings
          # the only line that compiles src/android.rs at all
```

**The crate has an Android-only half.** `src/android.rs` is behind
`#[cfg(target_os = "android")]` — the JNI entry point that hands
`rustls-platform-verifier` a `JNIEnv` and the app `Context`
(ADR-0042) — and no host line reaches it: `cargo clippy --all-targets`
compiles it out and `cargo fmt` does not walk it. Its dependencies,
`jni` and `rustls-platform-verifier`, are declared under the same `cfg`
and are the one thing this crate names that is not the facade. Lint it
with the `lint:` line above, or a warning in it surfaces for the first
time in a cross build somebody runs later.

The native `cargo` lines never see the wasm target: `cargo clippy
--all-targets` compiles every binding crate for the host, so the Flutter
crate's `api.rs` has to compile natively (it does; `install_web_storage`
does not exist there) and the wasm crate's `lib.rs` too — but only the
`wasm-pack` line proves the target-gated half of the storage crate still
builds. `doc/toolbox.md` has a row for each line.

## The browser check

`check.mjs` serves `pkg/`, `check/` and the vector files from a Node
server on `127.0.0.1` with every `add_header` line **parsed from
`frontend/nginx.conf`** — never copied, so the check and the deployment
cannot drift apart — launches the browser headless on a throwaway
profile, waits for the page to POST one JSON result, prints it as YAML
and exits 0 only when every field of its verdict passed. A timeout prints
what arrived, so the output names the step that died.

`index.html` spawns a module worker in `full` mode, terminates it, spawns
a fresh one in `storage` mode and combines the two reports. `worker.js`
is the reference for driving a vector file through a binding: init,
`openStorage` on OPFS, migrate, bump a counter row, then each vector
file through the wasm module — the aad-mismatch entry expected to refuse,
the wrong secret expected to be `WrongSecret` and nothing more — and
`performance.now()` around the settled-cost unlock.

```yaml
verdict:                    # what exit 0 means
  pageIsolated: true          crossOriginIsolated on the page
  workerIsolated: true        and inside the worker
  bothWorkersFinished: true
  onOpfsVfs: true             vfs: "opfs-sahpool"
  migratedToLatest: true     migratedTo: 2, the storage crate's
                              LATEST_VERSION, pinned in check.mjs
  rowSurvivedWorkerReload: true   counterBefore: 1, counterAfter: 2
                                  in the second worker
  everyVectorFilePassed: true
  unlockTimed: true           unlockMs at m=65536 t=2 p=1
```

Playwright is not the driver — stock Firefox cannot be driven by it, and
`firefox --headless <url>` plus `chrome --headless=new <url>` need none.
It is used for one thing, fetching a Chromium build, and the script takes
`--browser firefox|chromium [--executable <path>]`. Firefox 153 headless
on a fresh profile ran a module worker and OPFS with no pref set;
Chromium is launched with `--no-sandbox`. The measured unlock — about
0.1 s in both browsers, twenty-fold under the Dart→JS build's 3.1 s — is
recorded beside the old number in
[`doc/adr/0037-web-is-a-supported-target/unlock-measurement.md`](../../../doc/adr/0037-web-is-a-supported-target/unlock-measurement.md).

## `flutter_rust_bridge` is one exact version on three sides

```yaml
trap:
  binds:
    - core/bindings/flutter/Cargo.toml
    - mobile/packages/keepclone_core/pubspec.yaml
    - mobile/packages/keepclone_core/pubspec.lock
```

The generator, the `flutter_rust_bridge` crate in
`core/bindings/flutter/Cargo.toml` (`=2.13.0`) and the pub package in
`mobile/packages/keepclone_core/pubspec.yaml` (`2.13.0`, no caret) have
to agree, and the library refuses to start at run time when the Dart and
Rust halves differ — so a caret on either side is a future failure the
analyzer cannot see. The number is tied to the Flutter pin through the
Dart package's SDK constraint: 2.13.0 needs Dart `>=3.9.2`, which Flutter
3.41.9 (`mobile/.fvmrc`, ADR-0010) ships and 3.32.0 did not — the pin
moved to 2.13.0 with that Flutter bump. A bump moves all three in one
commit, regenerates both halves, and follows — never precedes — a
Flutter bump.

## An opaque type crossing frb must be `Sync`

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
```

The generator shares an opaque value between threads behind a lock that
needs `Sync`, and `rusqlite::Connection` is `Send` and not `Sync`. That
is why `api.rs` wraps the facade's `Storage` in
`Mutex<Option<keepclone_core::Storage>>` with `&self` methods:
`close(&self)` takes the inner out, and a call afterwards is
`StorageErrorKind::Closed`. Handing the generator a `Connection`-holding
type directly fails the build sixteen ways that all say the same thing.

## The generator expands the whole crate, not just `rust_input`

```yaml
trap:
  binds:
    - core/bindings/flutter/Cargo.toml
    - core/bindings/flutter/src/**
```

`flutter_rust_bridge_codegen generate` does not read `api.rs`. It runs
`cargo expand --lib` over the crate `rust_root` names — every module in
it, whether or not `rust_input` reaches it — and parses the result with
`syn`. So a macro *anywhere* in the crate can stop generation, and `syn`
accepts less than `rustc` does: `std::pin::pin!` expands to `super let`,
which `rustc` parses and `syn` 2 does not.

What that looks like is one line with no file, no item and no position:

```text
Error: unexpected token, expected `;`
```

`generate --dump-all` writes what the generator actually parsed to
`<rust_root>/target/frb_dump/source/cargo_expand.rs`, and feeding that
file to `syn::parse_file` names the line. Keep a module whose expansion
the generator cannot read out of the crate rather than out of
`rust_input` — moving it behind a `#[cfg]` or a private module does not
help, because `cargo expand` inlines it either way.

A failed `generate` leaves a partially written `frb_generated.rs`, so
the next `cargo build` fails on the previous attempt's leftovers rather
than on the current source. Restore it from git before re-running.

## An enum with fields in `api.rs` demands `freezed`

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
```

frb turns an enum with data into `freezed` classes and refuses to
generate without `freezed` in the package's `dev_dependencies`, which
would put `build_runner` and a second generated layer into a package
whose point is that it needs no generator to test. So every error the
binding exposes is a struct with a plain `kind` enum and a `message` —
`UnlockError{kind}`, `CryptoError{kind}`, `StorageError{kind}`,
`StretchError{message}` — and each becomes a Dart class implementing
`FrbException` that a caller switches on. `usize` crosses as `BigInt`
unless the 64-bit option is on, so `hkdf_sha256` takes `length: u32`.

## `flutter_rust_bridge` turns a failing Dart callback into a Rust panic

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
```

An `impl Fn(T) -> DartFnFuture<U>` argument is assumed infallible. When
the Dart side throws — or cannot answer because the isolate is going
away, which happens on every app exit — the Rust future does not get an
`Err`; it panics, and the caller sees `PanicException(Dart throws
exception but Rust side assume it is not failable: …)`.

Any callback that can fail has to carry its own result type in `U` and
be mapped on the Rust side. It is half of why the core's `Http` port is
not filled from Dart on a phone (ADR-0042): a port whose only failure is
`Unreachable` cannot absorb a panic.

## The bridge drops a callback written as a fully-qualified path

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
```

`flutter_rust_bridge_codegen` matches `DartFnFuture` by name. Written as
`flutter_rust_bridge::DartFnFuture<String>` the parameter is not
recognised, and the generator **silently omits the whole function** from
both halves — no warning, no error, an exit code of 0, and a missing
Dart method discovered at the call site. `use
flutter_rust_bridge::DartFnFuture;` and the bare name is the fix.

## The generated Rust needs `unsafe`, and the workspace forbids it

```yaml
trap:
  binds:
    - core/bindings/flutter/Cargo.toml
    - core/bindings/flutter/src/lib.rs
```

`frb_generated.rs` carries `#[unsafe(no_mangle)]` and `unsafe {}` blocks
for the C ABI, and a workspace-level `forbid(unsafe_code)` cannot be
allowed back for one module. The crate therefore does not take `[lints]
workspace = true`: it carries its own table — `unsafe_code = "deny"`,
`unwrap_used`/`expect_used` denied, the same rule for every hand-written
line — and `lib.rs` puts `#[allow(unsafe_code, clippy::unwrap_used,
clippy::expect_used)]` on `mod frb_generated;` alone. It also declares
`unexpected_cfgs` with `check-cfg = ['cfg(frb_expand)']`, or `-D
warnings` fails on the `frb` macro's cfg probe.

## `rustfmt`'s style edition has to match the crates' edition

```yaml
trap:
  binds:
    - core/rustfmt.toml
```

The generator formats `frb_generated.rs` with a bare `rustfmt`, which
without a style edition sorts imports the 2015 way, while `cargo fmt`
follows the crates' 2024 edition. The regenerated file then differs from
the committed one by three `use` lines and the regeneration gate is never
a no-op. `core/rustfmt.toml` sets `edition` and `style_edition = "2024"`
so both write the same bytes.

## The generated default loader path is not the workspace's target dir

```yaml
trap:
  binds:
    - mobile/packages/keepclone_core/**
```

`RustLib.kDefaultExternalLibraryLoaderConfig` points at
`../../../core/bindings/flutter/target/release/`, a crate-local target
directory a workspace never writes — the build lands in `core/target/`.
The package's test passes the path explicitly through
`ExternalLibrary.open`, and the shell's loader configuration has to as
well. `ExternalLibrary` itself is not exported by
`package:flutter_rust_bridge`'s public entry in 2.13.0, only by
`flutter_rust_bridge_for_generated.dart`; the package's barrel re-exports
it so a caller needs one import.

## The wasm bundle carries no Loro until a caller reaches the account

```yaml
trap:
  binds:
    - core/bindings/wasm/Cargo.toml
    - core/bindings/wasm/src/**
    - core/crates/keepclone-core/Cargo.toml
```

`keepclone-sync` is an unconditional dependency of the facade and it
depends on `keepclone-document`, so Loro is in the browser build's
dependency graph whether or not anything there calls it. Reading the
graph, the natural conclusion is that the bundle carries it. It does not:
`keepclone_wasm.wasm` contains **no Loro symbol at all**, because nothing
reachable from the binding's exports calls into the crate and the linker
drops the code. Measured by attributing each function body in the wasm
name section to the crate that wrote it: of the 1910 KiB code section,
roughly 1500 KiB is SQLite and 80 KiB is `keepclone-crypto`.

What the graph costs is compile time, not bytes. What *does* cost bytes
is the first browser caller that reaches the account: a module linking
`Account` measures 2986 KiB of Loro, 53.6 % of its code section, taking
the module from 1733 KiB to 5049 KiB after `wasm-opt` (551 KiB to
1389 KiB brotli). Budget that against the account arriving in the
browser, not against the dependency being declared.
