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

Both generated halves — `frb_generated.rs` and the Dart files under
`lib/src/rust/` — are tracked. `cargo test` and the package's
`fvm flutter test` then need no generator installed, and the pin lives
in the generated headers where a mismatch is visible in a diff. The
cost is a gate line: a task that touches `api.rs` or `keepclone-core`'s
`application/messages.rs`, a doc comment there included, proves
regenerating changes nothing by hashing the generated files before and
after (`md5sum`, because `git status` cannot see a change inside an
untracked path).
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
  phone:  cd core && cargo ndk -t arm64-v8a -t x86_64 \
              -o ../mobile/android/app/src/main/jniLibs \
              build --release -p keepclone-flutter
  lint:   cd core && cargo ndk -t x86_64 \
              clippy -p keepclone-flutter -- -D warnings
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
server on `127.0.0.1` with the cross-origin isolation pair
(`ISOLATION_HEADERS`, the two
[`doc/architecture/deployment.md`](../../../doc/architecture/deployment.md)
names) — launches the browser headless on a throwaway
profile, waits for the page to POST one JSON result, prints it as YAML
and exits 0 only when every field of its verdict passed. A timeout prints
what arrived, so the output names the step that died.

`index.html` spawns a module worker in `full` mode, terminates it, spawns
a fresh one in `storage` mode and combines the two reports. `worker.js`
is the reference for driving a vector file through a binding: init,
`openStorage` on OPFS, migrate with the file's `schemaVersion()` read
on either side, bump a counter row, time a hundred
committed writes, then each vector file through the wasm module — the
aad-mismatch entry expected to refuse, the wrong secret expected to be
`WrongSecret` and nothing more — and `performance.now()` around the
settled-cost unlock.

```yaml
verdict:                    # what exit 0 means
  pageIsolated: true          crossOriginIsolated on the page
  workerIsolated: true        and inside the worker
  bothWorkersFinished: true
  onOpfsVfs: true             vfs: "opfs-sahpool"
  migratedToLatest: true      the file, read back with schemaVersion():
                              0 before the first worker's migrate(), at
                              migrate()'s answer after it, and already
                              there when the second worker opens it
  rowSurvivedWorkerReload: true   counterBefore: 1, counterAfter: 2
                                  in the second worker
  everyVectorFilePassed: true
  unlockTimed: true           unlockMs at m=65536 t=2 p=1
  writeTimed: true            write.medianMs over 100 metaSet calls
  logEmptied: true            checkpoint() emptied the write-ahead log
```

**Two of those are timings the verdict only checks were taken**, since a
bound in milliseconds on somebody else's machine is a check that fails
for the wrong reason. The write is one row in one committed
transaction, which is what an editor operation writes, so it is the
browser's half of what a keystroke waits for
([`storage.md`](storage.md#what-a-keystroke-waits-for)).

**The check holds no schema version of its own.** `migrate()` answers
the storage crate's `LATEST_VERSION` whatever the file reached, so
comparing it with a number in the check proves only that someone moved
the number with the last migration step. Reading the file's
`user_version` around it proves the claim instead: a fresh origin store
reaches the version this build knows, on OPFS, and keeps it across a
worker reload.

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
generate without `freezed` in the package's `dev_dependencies`. The
command vocabulary *is* enums with data, so the package carries
`freezed_annotation` as a dependency and `freezed` and `build_runner` as
dev-dependencies, and `messages.freezed.dart` is committed beside the
rest. **The package still needs no generator to be tested** — every
generated file, freezed's included, is tracked — and needs
`flutter_rust_bridge_codegen` plus `build_runner` only to be
*regenerated*. That is the whole of what the generator costs a caller
here.

The binding's own errors stay structs with a plain `kind` enum and a
`message` all the same — `CoreUnlockError{kind}`, `CoreCryptoError{kind}`,
`CoreStorageError{kind}`, `CoreStretchError{message}` — because a `kind`
a caller switches on reads better at a call site than a sum type with one
field, not because freezed is unavailable. `usize` crosses as `BigInt`
unless the 64-bit option is on, so `hkdf_sha256` takes `length: u32`.

## A type's bare name has to be unique across everything scanned

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
    - core/crates/keepclone-core/src/lib.rs
    - mobile/packages/keepclone_core/flutter_rust_bridge.yaml
```

**`flutter_rust_bridge` 2.13 keys every struct and enum on its bare name
across every crate and namespace it scanned, takes an arbitrary one of
two, and says so only at `INFO`.** The key is `x.name.name` in
`merge_duplicate_transformer`; the path is not part of it. When a key
still holds two items the generator logs

```text
There are still multiple objects with same key after merging, thus
randomly pick one. This is an issue only if the object is indeed used.
(key="HeldRow", objects={"name":"keepclone_core/HeldRow",…},
                        {"name":"keepclone_core::application::messages/HeldRow",…})
```

and carries on. It bound `Reply::HeldRows` to the account's five-field
`HeldRow` rather than the vocabulary's six-field one, with `can_retry`
simply absent from the generated Dart class — no warning, exit code 0.
Here the Rust build caught it; two types that happened to be
structurally identical would compile and be wrong.

So no bare name at `keepclone-core`'s root names a different type from
one in `application::messages`, where the shells' names live. The types
the vocabulary restates are reached through a module off the root: the
account's own through `keepclone_core::account_api` (`AccountState`,
`HeldRow`, `HoldReason`, `PassOutcome`, `QuarantinedRow`, `RecordKind`,
`RowKind`), and the document's note through
`keepclone_core::document_api` (`Note`, `Line`, `Heading`, `Mark`,
which the vocabulary restates as the editor's view). The
binding's own wrappers carry a `Core` prefix — `CoreStorage`,
`CoreSealed`, `CoreIdentityKeyPair`, `CoreCryptoError`,
`CoreStretchError`, `CoreUnlockError`, `CoreStorageError` — so that
`use crate::api::*;` and `use keepclone_core::*;`, which the generator
emits side by side, name nothing twice. **This is not a Flutter-only
rule**: `tsify` on the web side emits by bare name too.

`doc/toolbox.md` has the gate line. It does not assert zero collisions:
four names are reported that are one item reached by two `pub use`
paths, where picking either picks the same thing. What it asserts is
that no reported collision holds two *different* namespaced names.

**The gate line does not see a name the root re-exports from another
crate.** The generator does not follow `pub use keepclone_document::…`,
so the document's `Note` at the root beside the vocabulary's would
report nothing, and bind wrongly the day a generator version or a
`rust_input` change lets it see both. `keepclone-core`'s
`tests/root_names.rs` is the check for that. It reads `lib.rs` and
`messages.rs` as text, and fails while a root name is a different item
from the vocabulary type of the same name. It lets an item taken from
`application` under its own name pass, and judges a rename by the item
it names. It refuses any `pub use …::*` at the root, because a text
reading cannot see what a glob brings. It does not read a nested group
(`a::{b::{C}, D}`) or a `pub use` written inside a macro call; `lib.rs`
has neither.

## The crate in `rust_input` is named with dashes

```yaml
trap:
  binds:
    - mobile/packages/keepclone_core/flutter_rust_bridge.yaml
```

`rust_input` takes namespace prefixes, and for a third-party crate the
first segment is handed **verbatim** to `cargo expand -p` while a second
copy has `-` replaced by `_` to match namespaces
(`rust_path_parser.rs`). So the entry is
`keepclone-core::application::messages`, with the dash the `Cargo.toml`
name has, and the Rust-looking `keepclone_core::…` fails on the first
run:

```text
error: package ID specification `keepclone_core` did not match any packages
help: a package with a similar name exists: `keepclone-core`
Error: cargo expand returned empty output
```

## A third-party enum with data is opaque unless an override says not

```yaml
trap:
  binds:
    - core/bindings/flutter/src/third_party/**
```

A struct or enum from a crate that is not the generator's own is forced
opaque when any of its fields is not `pub`
(`structure_compute_default_opaque`), and for an enum that test runs over
every variant's fields. **A Rust enum variant's fields never carry a
visibility qualifier** — writing one is a syntax error — so the test is
false for all of them and *every* foreign enum with a data-carrying
variant becomes a handle. It has nothing to do with what the variant
holds: `ViewSort`, whose fields are three `bool`s, went the same way as
`Command`.

The way out is frb's third-party override folder, which is why
`core/bindings/flutter/src/third_party/` exists.
`crate::third_party::<crate>::<path>` has that prefix stripped and its
**attributes merged onto the real expanded items**, so an empty stub
enum carrying `#[frb(non_opaque)]` is enough and nothing in
`keepclone-core` is touched:

```rust
// core/bindings/flutter/src/third_party/keepclone_core/application/messages.rs
#[frb(non_opaque)]
pub enum Command {}
```

The stubs are inhabited by nothing and compiled into the crate; only
their attributes are ever read. One is needed per enum the vocabulary
declares, including the ones whose variants carry no data — those would
cross anyway, and listing them all is what keeps the file mechanical.

## A struct carrying a `SecretString` crosses as a handle unless an override says not

```yaml
trap:
  binds:
    - core/bindings/flutter/src/third_party/**
    - core/crates/keepclone-core/src/application/messages.rs
```

A `SecretString` is opaque on the Dart side: its one field is private,
so the rule above makes it a handle, which is what keeps the plaintext
out of a Dart string. A **struct** with a handle among its fields goes
the same way, though every field of its own is `pub`: `UploadOrder`,
whose `authorization` is a `SecretString`, came out of the generator as
`RustOpaqueInterface` with a getter and a setter per field, and the
generator said so only at `INFO` (`auto_accessor_checker`). An enum
carrying a secret in a variant, `Command::Enrol` among them, stays plain
because its stub already says `non_opaque`. So such a struct gets a stub
too, `#[frb(non_opaque)] pub struct UploadOrder {}`, and
`tests/vocabulary_stubs.rs` requires one for every `pub struct` in
`messages.rs` whose body names a `SecretString`. A generator run whose
log names `auto_accessor_checker` is the sign that a handle crept in
some other way.

## The generator writes a third-party crate's Dart to its own directory

```yaml
trap:
  binds:
    - mobile/packages/keepclone_core/lib/src/rust/third_party/**
```

The scanned crate's types land in
`lib/src/rust/third_party/<crate>/<module>.dart`, not in `api.dart`
beside the functions that take them, and `messages.freezed.dart` beside
them is the largest file in the repository. The package's barrel
re-exports both, so a caller still needs one import.

`flutter_rust_bridge_codegen generate` also shells out to `fvm install`,
which **strips the trailing newline from `mobile/.fvmrc`**. The file is
committed without one, so that the "regenerating moves nothing" gate
line is a no-op rather than failing once on every fresh checkout.

## A doc comment in `messages.rs` is copied into the committed Dart

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/messages.rs
```

The generator scans `keepclone-core::application::messages` and copies
the `///` comments of what it translates into the Dart it writes. **An
edit to one sentence there is a regeneration**, exactly as an edit to
`api.rs` is, and the "regenerating moves nothing" gate line applies to
it. The regeneration row in `doc/toolbox.md` has the commands.

At frb 2.13.0 the copies land in
`lib/src/rust/third_party/keepclone_core/application/messages.dart`:

- the `///` on a struct and on an enum without data (`ChecklistRow`,
  `Activity`);
- the `///` on a variant (`Command::Start`);
- the `///` on a field, which also lands in `messages.freezed.dart`
  (`Reply::Counted`'s `archived_count`).

The `//!` module header, plain `//` comments and the `///` above an
enum with data (`Command`, `Reply`) are not copied. That list is the
generator's behaviour and can move with a version bump; the rule does
not depend on it — regenerate after any `///` edit in `messages.rs`.

It is missed because nothing fails: `cargo test` and the package's
`fvm flutter test` stay green on a stale Dart half. The mismatch shows
up later, as an unrelated diff in the next task that regenerates.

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

## A call is synchronous only because it is pure

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
    - core/crates/keepclone-core/src/lib.rs
    - mobile/lib/core/core_client.dart
```

Every function in `api.rs` answers a `Future` on the Dart side, the
generator's default, except two that carry `#[frb(sync)]`. A text field
asks each inside the keyboard's report, and has to draw the answer in
the frame the keyboard's own value would be drawn in; no `Future`
answers before that frame.

```yaml
removed_by_return(line) -> u32:
  asks:  does a return on this line end a list, and how many characters
         go?
  page:  mobile/doc/architecture/editor.md, "A return that ends a list
         is drawn as the core will write it"
title_insertion(title_length, text) -> TitleInsertion:
  asks:  what does a title insert write — folded to one line, cut to
         the room below 999 characters — and was it cut?
  page:  mobile/doc/architecture/editor.md, "A title insert is drawn as
         the core will write it"
```

**Each is the rule the operation applies, not a copy of it.**
`split_line` asks `marker::removed_by_return` and `title_insert` asks
`editor::title_insertion`, so the answer a shell draws and the text the
core writes cannot disagree. `TitleInsertion` is restated in `api.rs`
and kept off `keepclone_core`'s root, which returns the document
crate's type ("A type's bare name has to be unique across everything
scanned", above).

**A call may be synchronous only if it is pure**: no account, no
session, no storage, no lock and no network, answered from its
arguments alone. Such a call runs on the calling thread for as long as
a Dart function over the same arguments would, and needs the library
loaded and no started core. Anything that reads the account is a
`Command` through `dispatch`, answered by the actor
(`application-api.md`, "every command: asynchronous"): a synchronous
call that took the actor's lock or waited for its answer would hold
the UI thread for a commit, 11–17 ms, or for a pass.

**The browser shell needs the same calls in the page.** The core runs
there in a worker (ADR-0038), and an answer within a frame cannot come
back from one, so F099 has to load both functions into the page as
well. `keepclone_core::removed_by_return` and
`keepclone_core::title_insertion` are native-only until then, like the
rest of the document crate's reach.

**`theme()` is pure and asynchronous.** It answers the app's colours —
the two schemes and the note palette — from constants, with no started
core, and a shell reads it once before its first frame, as it reads
`version()`; nothing asks it within a frame, so it keeps the
generator's default. `keepclone_core::theme` has no `cfg`, so the wasm
lint line compiles it; `keepclone-wasm` exports it with the browser
shell (F099), which needs it in the page before its first frame too.
What a note's colour paints needs no call there: every card and note a
worker answers carries its fills (`application-api.md`, "What a shell
paints for a note's colour"). One caution for that shell: the readable
search compares contrast with `f64::powf`, which on `wasm32` is not the
platform's `libm`, so a colour at the exact edge of 4.5:1 could land a
search step apart from the phone's.

## The actor thread owns the runtime, and the session never leaves it

```yaml
trap:
  binds:
    - core/bindings/flutter/src/actor.rs
    - core/bindings/flutter/src/api.rs
```

`Session` holds `rusqlite` through `Storage` and is therefore `!Send`,
and a pass awaited outside a tokio runtime panics with "there is no
reactor running" (`sync.md`). Both facts land on one thread:
`actor.rs` spawns it, builds a **current-thread** runtime with
`enable_all()` on it, constructs the session there, and never hands
either out. `dispatch` is a mailbox message and nothing else; what
crosses the channel is a `Command` and a `Reply`, both plain data.

`enable_all()` is not optional and not cosmetic — it is why
`tokio`'s `net` and `time` features are declared in `Cargo.toml`.
Without them the builder enables nothing, and the first `SyncPass` that
reaches `reqwest` panics on a thread the shell cannot see, which
presents as a command that never answers.

**The loop waits at its inbox, never at the network.** The mailbox is a
tokio unbounded channel (`sync`), whose `send` is synchronous, so a
`dispatch` on frb's async runtime and a `start` on frb's thread pool
both post into it without the actor's runtime. A dispatch then awaits
its answer on a tokio oneshot, which crosses from the actor's
current-thread runtime to frb's multi-thread one as any channel does.
The loop runs on a `LocalSet` over the runtime: it awaits the next
envelope, awaits the session's `serve`, pushes the events and answers. A
`SyncPass` or a `TransferPass` answers `Accepted` and leaves a call
behind (`Session::take_call`); a `Devices`, a `RevokeDevice`, an
`AttachmentBytes` that has to download, and a passphrase, recovery kit
or API key command answer `Later`, parked on their call, and the loop
keeps each reply channel by the parked id. The loop
spawns each call with `spawn_local` beside itself and serves the next
envelope. When a call comes back it posts `Envelope::Arrived` into the
same inbox, behind whatever was queued first, and the loop hands it to
`Session::arrived`, which takes the pass's next step and answers its
events for the sink, then answers every parked command whose reply
came (`Session::take_answers`) on the channel it kept. A record pass
between two pieces of its seal leaves a call that sends nothing and
resolves at once; spawned the same way, its `Arrived` lands behind the
keystrokes already queued, which is what keeps one piece the most a
keystroke waits for (`sync.md`, "A step may also end with no call").

```yaml
the call is 'static:
  it owns a clone of the Http port and its request and nothing of the
  session, so the session stays a plain &mut of the loop's and a borrow
  held across the wait does not compile — the check is the compiler's,
  not a rule the loop has to keep (ADR-0038, "One writer, and what it
  serialises")
every await is under the LocalSet:
  the inbox's and a command's own, so a call spawned beside the loop
  makes progress — and its bound runs — while the exit flush waits
  inside its command
the loop holds its calls by ticket:
  after every envelope it asks calls_in_flight; a held call whose
  ticket is not among them is a cancelled pass's, and is aborted,
  which drops the request
a parked command's reply channel is held by its parked id:
  a sign-out or the server's drop answers it Refused { NoAccount }, so
  no Dart future waits on a call whose account is gone
the call posts through a weak sender:
  so a call in flight does not keep the inbox open once every handle on
  the actor has gone
```

`serve` is generic over what it serves (`Served`): the session in the
app, and in `actor.rs`'s own tests a stand-in whose pass calls, parked
device list and parked downloads the test holds, because the session's
passes need an open account and that needs a server to enrol on. The
session's own held-call tests are the core's
(`tests/application_record.rs`, `tests/application_transfer.rs`).

## A call that panics ends what waits on it, refused

```yaml
trap:
  binds:
    - core/bindings/flutter/src/actor.rs
    - core/crates/keepclone-core/src/application/calls.rs
```

A call spawned with `spawn_local` that panics ends its own task and
nothing else: tokio keeps the panic in the `JoinHandle`, the loop goes
on serving, and no answer is ever posted. Whatever waited on the call
then waits for the rest of the session. A record pass counts as in
flight until the app is left, so every `SyncPass` and *Sync now* is
coalesced into it and no next pass is scheduled; a transfer moves no
picture; a device list, a revocation or a key command never answers;
and two lost picture downloads hold both drawing places. A panic there
needs a bug in what the call runs — `reqwest`, `hyper`, `rustls`, the
adapter — and none has been seen.

So `actor.rs`'s `caught` wraps each poll of the call in
`catch_unwind`, and drops the call inside one too once it has resolved
or panicked, so a panic in its clean-up does not end the task before
it posts. A call that panics posts `Envelope::Lost(ticket)` in
place of its answer, and the loop hands the ticket to
`Session::call_lost`, which routes it as `arrived` routes an answer
(`calls.rs`):

```yaml
record pass:    the engine is told as for a cancel — what the steps
                committed stays, the rest stays owed and goes again on
                the next pass under the same change ids — and the pass
                ends PassFinished Refused { Internal }, after the
                status, recorded as a failed attempt on this device
                (AccountError::CallLost), offline left as it was. The
                log says "failed (lost call)" at error level
transfer pass:  the same, in the transfer's slot
parked command: answered Refused { Internal }, no event. A picture's
                download frees its place for the next picture and puts
                no wait on its own: the panic says nothing about the
                server, and the tile's next ask downloads again
anything else:  a ticket nothing waits on writes nothing
```

**Not offline**: offline is an expected state the app does not report,
and a panic is a defect. Read as offline, a panic on every pass would
show "offline" for ever and never reach the at-risk headline that a
fault on this device earns after a day (ADR-0032).

**What it panicked with goes nowhere.** `caught` drops the payload
unread, and `call_lost` takes a ticket and nothing else, so no reply,
event or log line can carry it: a message from the HTTP stack may name
the server's address, which the log never carries (`pass_log.rs`,
`doc/security.md`). Rust's default panic hook still writes it to the
process's standard error, as it does for every panic.

**It needs unwinding.** No profile here sets `panic = "abort"`; one
that did would turn every caught panic back into the process's end.

**A call that never ends needs nothing more.** The adapter bounds every
phase of every request (`sync.md`, "Every request is bounded by
phase"), so such a call needs a bug in the adapter. No outer limit is
put on a call here: a picture download's body has no bound on the
whole by design, and an upload's bound grows with its bytes (about
53 minutes for 50 MiB at the 16 KiB/s floor), so any outer limit would
either cut a slow picture or never fire for anything else.

**A panic in a call awaited inside a command is the thread's**: the
exit flush, and `Session::dispatch`'s inline drive, await their call
on the actor thread itself. That panic ends the thread, every command
answers `Stopped`, and the next `start()` spawns a fresh one ("One
`start()` over a thread that died", below).

A panic can leave state the call shares broken — the HTTP client's
pool is shared by every clone of the port — so every later call may
panic too. Each pass then ends refused every five seconds rather than
hanging, the log collapses the run into two lines, and the status
reaches the at-risk headline after a day. The browser's worker
(`F099`) spawns its calls the same way and needs the same catch.

`actor.rs`'s
`a_record_pass_whose_call_panics_ends_refused_and_the_next_one_runs`
and `a_parked_command_whose_call_panics_is_refused_and_the_loop_serves_on`
are the binding's checks, over a stand-in whose held call panics when
the test says, and
`a_call_whose_drop_panics_still_hands_back_its_answer_or_its_loss` is
`caught`'s own. The routing's are the core's `*_lost_*` tests in
`tests/application_record.rs` and `tests/application_transfer.rs`, and
`tests/session.rs`'s
`a_lost_call_ends_its_pass_and_answers_its_parked_command_refused` for
the session's link the app goes through.

## Two `dispatch` calls are not ordered by frb

```yaml
trap:
  binds:
    - core/bindings/flutter/src/actor.rs
    - mobile/lib/core/bridge_core_client.dart
```

The actor serves one envelope at a time, but it serves them in the
order they reached its mailbox, and frb does not keep the order they
were sent in. `dispatch` is a `pub async fn`, generated as
`wrap_async`. Three layers, read in frb 2.13.0 and tokio:

```yaml
1 Dart to the runtime, ordered:
  every step from the generated call to the task being spawned runs
  synchronously on the calling isolate
  (flutter_rust_bridge src/handler/implementation/handler.rs:114-133,
  wrap_async -> executor.rs:104-137, execute_async ->
  async_runtime.spawn).
2 the runtime to the mailbox, not ordered:
  frb_generated_default_handler!()'s async runtime is
  SimpleAsyncRuntime, a tokio multi-thread Runtime::new()
  (flutter_rust_bridge src/rust_async/io.rs:17-23), one worker per
  core. A task spawned from outside it enters the shared injection
  queue and any idle worker polls it, so tasks k and k+1 are polled at
  once and either can reach actor.rs's post first: spawn order is not
  poll order.
3 the mailbox to the reply, faithful to layer 2:
  the mailbox's channel delivers in the order the sends happened, and
  each reply goes back on its own call's port from whichever worker
  polled it to its end, so replies race the same way.
```

Without an order kept above the bindings, two unawaited edits can be
applied in either order and answered in either order. The reading is
the proof; a race that is not seen is not one that is closed.

**The Flutter shell orders them, in `BridgeCoreClient`**: it hands the
bindings a command only once the previous one's reply has completed,
so the lane's commands cross all three layers in the order they were
sent. A screen can send without awaiting and count on the order, which
the editor does on every keystroke. The commands the core parks on a
call — `Devices`, `RevokeDevice`, `AttachmentBytes` and the eight on
the passphrase, the repair, the recovery kit and the API keys, which
`answeredByItsCall` in `lib/core/core_client.dart` names — are handed
over once the lane before them has answered, and nothing after them
waits for their reply, which comes when the network does. It has one
rule: nothing the core does may wait on a
command the shell sends later, or both wait for ever; the core calls
out only to the secure store, which sends none. The web binding needs
no such queue — its worker serves its mailbox in `onmessage` order
(`doc/design-notes/2026-09-20-the-same-slice-through-a-worker.md`).

**A command waiting behind another lives as long as the isolate, not
the process.** One handed to frb is a task on its runtime and is served
while the process lives; one still queued in `BridgeCoreClient` is Dart
memory and goes with the isolate. On Android 11 and below, back at the
root finishes the activity and its engine while the process and the
actor thread run on: a pin made from the list and then back, the pin
and the `Background` and `GoingAway` that `sync_running.dart`'s
lifecycle sends are queued behind whatever command was still being
answered and are lost with the isolate if it outlives it. The editor's
own edits are not among them — its leave awaits `CloseNote`'s answer.
Neither pass holds the lane: each is answered `Accepted` at once, so
nothing queues behind a pull page or an upload. A handler inside the
binding that spawned every `dispatch` on one thread in order would
keep the order and the process lifetime both; a one-worker thread pool
would not, since `dispatch` is not a pool job.

**A parked command holds no thread while it waits.** `dispatch` is
`async`: it posts its envelope and awaits the oneshot the loop answers
on, so a command the core parks on its call is a future on frb's
runtime until the network answers, not a worker blocked on a channel.
A screen of tiles whose pictures are not on this device parks as many
asks as it draws, more than the phone has cores, and the lane's
next command is still polled at once and answered as soon as the
actor has served it. While `start()` holds the actor's slot across a
re-subscribe, a dispatch that reached the lock would block a runtime
worker on it. None did in 62 measured hot restarts: the previous
isolate's dispatches take the lock long before a hot restart's
`start()` runs, and the new isolate's client hands over none before
`start()` has answered ("`start()` is idempotent", below). `actor.rs`'s
`a_keystroke_is_answered_while_more_downloads_park_than_threads` is
the check: four downloads parked on a two-worker runtime, and a
keystroke answered while none of them has been. Nothing here limits
how many downloads are out at once: the core's `take_call` hands out at
most two drawings' downloads, the last asked first, and the rest wait
in the application, holding no thread
([`attachments.md`](attachments.md#a-drawings-downloads-go-two-at-a-time-the-last-asked-first)).
The actor's tests drive a stand-in, so they say nothing of that limit.

**The shell hands over no command before `start()` has answered.**
`start` is a job on frb's thread pool (`frb_generated.rs`,
`wrap_normal`), apart from the runtime `dispatch` runs on, so frb does
not order it against the first `dispatch` either. A `Command.start`
handed over at once could reach the actor first: on a re-subscribe it
would raise the phase, the status and every unacknowledged notice into
the sink being dropped, and on a cold start it would find the slot
empty and be refused `NotStarted`. `actor::start` returns only once
the new sink is installed or the slot is filled, and
`#[frb(stream_dart_await)]` on `start` makes the Dart call a `Future`
that answers then (below). `BridgeCoreClient` starts its lane from
that future, so every command, those beside the lane included,
reaches the bindings after it. `test/core/core_client_test.dart` holds
`start()`'s answer and is the check.

## `start()` is idempotent, and a hot restart is what makes it so

```yaml
trap:
  binds:
    - core/bindings/flutter/src/actor.rs
    - core/bindings/flutter/src/api.rs
    - core/bindings/flutter/src/secrets.rs
    - mobile/lib/core/bridge_core_client.dart
```

A Dart-only hot restart throws away the isolate holding the event sink
and the three store closures, and keeps the process, the actor thread,
the runtime and the open database. So `start()` called a second time
**re-subscribes instead of refusing**: it installs the new sink,
**drops the previous one** — which is how a stream is closed in 2.13,
there being no `close()` — and swaps the closures inside the
`Arc<Mutex<..>>` the `SecureStore` impl holds, so the store type does
not change under the session. `database_path` and `mover` — who sends
a picture's upload, the core itself or the shell from the orders the
core hands out (`attachments.md`, "Two movers") — are read only by a
call that starts the thread: one process holds one session. The Dart
shell passes `UploadMover.core()` from `GeneratedCoreBindings.start`,
and its `CoreBindings` interface does not carry the choice.

A shell that did not do this would leak a sink per restart and raise an
unhandled exception on the first event after one. What it costs is that
a second `Command::Start` drops every open view, so a shell holding view
ids reopens them.

**A re-subscribe holds the slot's lock for what the mailbox serves
first, and no command met it in 62 hot restarts.** `start()` keeps the
slot's guard while `resubscribe` waits for the core thread to serve its
envelope. The mailbox serves in order, so the wait is the rest of the
envelope in flight and every envelope queued before the re-subscribe.
Each of those is one command or one step of a pass, never a pass's
wait for the network, which happens outside the mailbox:

```yaml
how long start() held the lock, per hot restart:
  both runs: emulator-5554, debug Dart over the release core library,
           the app's own sync running against a backend on the host;
           taken by a probe in actor.rs, not committed (T052)
  run 1, typing stopped before the swap, 20 restarts:
    what it did: open a new note, type into it for 3 s, send the
           restart, stop typing 0.3 s later. The swap came 1.1 s or
           more after the signal, so no key was being typed when
           start() ran.
    holds: median 0.16 ms, longest 0.38 ms
    dispatches meeting the lock while start() held it: 0
    longest any dispatch waited for the lock: 0.2 ms, with start()
           not holding it
  run 2, typing through the swap, 42 restarts, host load about 9:
    what it did: type into one note without stopping, through each
           restart. 9 restarts went so. Then Android showed its
           not-responding dialog, and from then on input was lost:
           the 33 restarts after it had little or no typing.
    holds: longest 11.9 ms
    dispatches meeting the lock while start() held it: 0
  why run 1 stopped typing: a key event still in flight when the
    isolate is swapped is never answered. Android waits 5 s for it and
    then reports the app as not responding, as in run 2.
  so a dispatch the old isolate sends while it is torn down was
    measured in 9 restarts only, those of run 2 before the dialog
where a longer hold would come from:
  390 ms: the slowest keystroke's wait behind the step that sealed 500
  owed notes (application-api.md, "A command waits behind one step of
  a record pass"); an account command still holds the mailbox for a
  network round trip (F152)
```

No command met that lock in 62 restarts, and the timing leaves no
room for one in practice, for three reasons:

- **The new isolate sends none.** `BridgeCoreClient` hands the
  bindings no command before `start()` has answered, those beside the
  lane included (above).
- **The old isolate's commands are past it.** frb spawns a `dispatch`
  on its runtime when Dart calls it (`wrap_async`), and the task takes
  the lock within microseconds. The new `start()` runs only once the
  old isolate is gone and the new `main()` has run; each restart took
  1.1 s or more on the emulator. This is an order in time, not a
  guarantee.
- **No other isolate calls the bindings.**

**Freeing the lock would answer no command sooner.** A dispatch past
the lock posts its envelope behind the one the re-subscribe waits for,
and the mailbox serves in order, so it waits there instead. All a held
lock costs a dispatch that met it is a runtime worker blocked for the
hold. So `start()` keeps the guard: freeing it would add a window in
which the slot can change under a waiting `start()`, for no answer
that arrives earlier.

**One `start()` over a thread that died starts a fresh one.** A panic
on the core thread drops its inbox, and every command from then on
answers `Stopped`. `start()` sees the closed inbox before it posts the
re-subscribe, and spawns a fresh thread over the path, sink and store
of this call, as a first call does. If the database refuses that
start, the call answers the refusal and leaves the slot empty, so the
next command answers `NotStarted`. The fresh session is not a silent
one: the shell asked for a start, and every command it sent since the
death answered `Stopped`.

One window is left. If the thread dies after the re-subscribe was
posted and before it was served, the sink and store went down with the
inbox, and there is nothing to hand a fresh thread. `start()` then
answers `Stopped` and leaves the slot empty, and the next `start()`
spawns.

`actor.rs`'s tests drive `start_in` and `dispatch_in`, the code
`start()` and `dispatch()` run over the process's slot, over a slot the
test owns, so none of them leaves the process's slot filled.
`one_start_over_a_dead_actor_starts_a_core_that_serves_its_sink`,
`a_start_over_a_live_actor_keeps_its_session_and_opens_nothing` and
`a_fresh_start_the_database_refuses_answers_that_and_leaves_no_actor`
are the checks. The window above is not tested.

**A `dispatch` made before the first `start()` has returned answers
`CoreUnavailable { NotStarted }`** rather than waiting for it, because
the slot is filled only once `start()` returns (`actor.rs`'s
`a_command_before_the_first_start_is_core_unavailable`). The Flutter
shell makes no such call: its lane starts once `start()` has answered.

## `start()` answers a `Future` of its `Stream`, and throws its refusal

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
    - mobile/lib/core/bridge_core_client.dart
    - mobile/lib/core/core_bindings.dart
```

`start` takes a `StreamSink<CoreEvent>`, and the generator turns the
whole Dart signature inside out for it: the sink becomes what the call
answers. Left at that, the Dart `start` answers a `Stream` at once and
hands the Rust call to frb **unawaited**. There is then nothing to wait
on, and the `Err` half of `Result<(), CoreUnavailable>` completes that
unawaited future with an error: an uncaught async error, not an event on
the stream (`flutter_rust_bridge_codegen` 2.13.0,
`generator/wire/dart/spec_generator/misc/api_impl_body.rs`).

`#[frb(stream_dart_await)]` on `start` makes the generator await the
call instead:

```dart
Future<Stream<CoreEvent>> start({required String databasePath, …});
Future<Reply>             dispatch({required int commandId, required Command command});
```

The future answers once the Rust `start` has returned, and its `Err` is
thrown from it as `CoreUnavailable`, generated as a `FrbException` with
`kind` and `message`, as `dispatch`'s refusal is. Its `kind` is
`CannotOpen` for any database or runtime that would not open, with
three exceptions a shell says apart, because each has its own cure:

```yaml
JournalModeRefused: the storage will not carry the write-ahead log;
  clearing the database would not cure it
  (storage.md, "What a keystroke waits for")
SchemaAhead: a newer core wrote the database; installing that build
  again opens it
DeviceFull: the device has no room for the database; freeing space
  cures it
```

The open and the session's own start both map the database's refusal
this way: `SchemaAhead` and `DeviceFull` are met by the migrate inside
`Session::new`, not by `Storage::open`. `message` keeps the core's
text whatever the kind, for the log; a shell shows a sentence of its
own. The stream exists
before the call returns and buffers from then (`RustStreamSink`,
`listenAndBuffer`), so an event raised between the answer and the first
listener is not lost. The attribute changes the Dart half only:
`frb_generated.rs` is the same with it and without it.

**The shell absorbs that refusal at the seam, and on purpose.**
`BridgeCoreClient` logs it once and keeps it, so `CoreClient.events`
carries events and never an error: a start that failed closes it. A
stream that can carry an error is one every screen has to remember an
`onError` for, and the one that forgets raises an unhandled async
error beside the refusal it is already drawing. Each command after a
failed start throws the start's own refusal and is not handed to
`dispatch`, which would answer only `NotStarted`, since the slot stayed
empty.

## `start_over()` holds the slot, and waits on Dart from a thread of its own

```yaml
trap:
  binds:
    - core/bindings/flutter/src/actor.rs
    - core/bindings/flutter/src/api.rs
    - mobile/lib/core/bridge_core_client.dart
```

`start_over(database_path, read, write, remove)` is what a shell calls
after a `start()` refused with the database: it removes the file and its
side files and binds a new one to the account from the secret store's
kept entries ([`account.md`](account.md#a-start-over-replaces-the-database-and-keeps-every-entry)).
It is not a command, because there is no session to serve one.

**It holds the slot's guard for the whole call**, as `start()` does.
Over a live actor it answers `CoreStartOverError { CoreRunning }` and
removes nothing: deleting a database a session holds open is the one
way it could break a working account. While it runs, no `start()` can
spawn a session over files that are going. A dead actor is not live; it
stays in the slot for the next `start()` to replace.

**The work runs on a short-lived thread with a current-thread runtime of
its own, and the pool job waits for its answer.** The secret store's
reads are Dart callbacks, and their answers have to reach a runtime
that is polling them — the shape the actor thread already has. An
`async fn` on frb's runtime cannot do it: a `std` guard cannot be held
across an await, and dropping it would let a `start()` in. A thread
that panics answers `Database` rather than leaving the job waiting.

`CoreStartOverError` is a `kind` and a `message`, in `CoreUnlockError`'s
shape: `CoreRunning`, `Keystore` (the store would not answer; nothing
removed) and `Database` (a file would not go, the new one would not be
written, or the thread was lost; calling again finishes it). `actor.rs`
proves the guard and the order with no Dart
(`a_start_over_while_a_core_runs_is_refused_and_removes_nothing`,
`no_start_spawns_while_a_start_over_holds_the_slot`,
`a_start_refused_over_a_broken_file_starts_after_a_start_over`);
`mobile/tool/measure/start_over_test.dart` proves the callbacks answer
over the real bridge.

## `api.rs` and the two generated halves are a serial merge point

```yaml
trap:
  binds:
    - core/bindings/flutter/src/api.rs
    - core/bindings/flutter/src/frb_generated.rs
    - mobile/packages/keepclone_core/lib/src/rust/**
```

The hand-written half is small and the committed generated half is not:
`frb_generated.rs` plus the Dart under `lib/src/rust/` is hundreds of
kilobytes, `messages.freezed.dart` alone over 400 KB. Two branches that
both add a message to the vocabulary do not conflict in
`application/messages.rs`; they conflict in generated files no one can
merge by reading.

So a change here lands **alone**. What makes that cheap is that a new
message costs zero lines in `api.rs` — a variant in `keepclone-core`, a
regeneration, and a hand-written Dart extension method — so the serial
step is a regeneration and a commit, not a design discussion.

## A field renamed in Rust is a Dart analyzer error at every call site

```yaml
trap:
  binds:
    - core/crates/keepclone-core/src/application/messages.rs
    - mobile/lib/core/**
```

This is the property the typed bridge exists for, and it was checked
rather than assumed. Renaming `Reply::ViewOpened`'s `view_id` to
`opened_view_id` in `application/messages.rs`, regenerating, and running
`cd mobile && fvm flutter analyze`:

```text
error • The getter 'viewId' isn't defined for the type 'Reply_ViewOpened' • lib/core/core_views.dart:17:31 • undefined_getter
error • The named parameter 'openedViewId' is required, but there's no corresponding argument • test/core/core_client_test.dart:46:31 • missing_required_argument
error • The named parameter 'viewId' isn't defined • test/core/core_client_test.dart:46:48 • undefined_named_parameter
error • The named parameter 'openedViewId' is required, but there's no corresponding argument • test/support/golden_path.dart:127:19 • missing_required_argument
error • The named parameter 'viewId' isn't defined • test/support/golden_path.dart:127:36 • undefined_named_parameter
5 issues found.
```

Five errors, and every call site is among them: the reader in `lib/`,
the value a test builds, and the fixture decoder. Both directions are
named — the getter a reply is read through, and the named parameter one
is constructed with, the second of which also reports the field that is
now missing rather than only the one that is gone.

The rename was reverted and nothing of it landed. What it proves is that
carrying the vocabulary as sum types — rather than as a JSON string,
which was the alternative considered — turns a core-side rename into a
compile error in the shell instead of a run-time surprise. Note also
what it does **not** reach: the walks under `fixtures/golden-path/` spell
the field in JSON, so a rename leaves them wrong and the Rust replay is
what catches it.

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
