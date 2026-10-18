# Core Architecture

How the Rust core is built. **The sync model is not described here** —
it spans both sides of the wire, so it lives once in
[`doc/architecture.md`](../../doc/architecture.md) at the repo root, with
the reasoning in [`doc/adr/`](../../doc/adr/README.md). This covers only
what is local to the core: the boundary a shell sees, the two bindings
over it, and what is proven on each target.

> **What is built.** The workspace, the crypto suite against one vector
> set, SQLite on both targets with a migration mechanism, and a facade
> both bindings expose — the two claims ADR-0038 could sink on, proven.
> The note document is a crate of its own, specified in
> [`core/doc/architecture/document.md`](architecture/document.md), and
> the sync engine another ([`architecture/sync.md`](architecture/sync.md)):
> every record as sealed deltas and checkpoints, proven live with the
> settings record through the facade's native `Account`, which no binding
> exposes yet. A note's pictures ride beside it as sealed blobs, with a
> transfer pass of their own, measured by the shell that picked them
> ([`architecture/attachments.md`](architecture/attachments.md)). The
> list a screen draws is the core's as well, and so is the editor: one
> command vocabulary, views a shell opens and windows, cards it sizes
> without reading a body, one event per open view saying which range
> moved, and a session a screen edits a note through — every pass seals
> what one holds open. When a pass is due and how a sync status reads
> are the core's too: the shell holds the timer and feeds lifecycle
> events back. And the account's own lifecycle is that same vocabulary
> over a session with three explicit phases, so one `dispatch` carries
> a device from a server address to an open account
> ([`architecture/application-api.md`](architecture/application-api.md)).
> Notes sync through the engine, and the Android shell drives it
> through the Flutter binding. The browser's fetch adapter and the web
> shell come with F099.

```text
CD  the workspace                                 (dashed: generated)

 bindings/flutter ─────┐          ┌───── bindings/wasm
   api.rs              │          │        lib.rs, check/
   frb_generated.rs ┄┄┄┼┄┄┐       │
                       ▼  ┆       ▼
                crates/keepclone-core            the facade: unlock,
                 │     │  ┆       │  │           stretch, the primitives,
                 │     │  ┆       │  │           Storage; natively the
                 │     │  ┆       │  │           Account (records, sync) 
                 │  ┌──┘  ┆       └──┼───────┐
                 │  ▼     ┆          ▼       ▼
                 │ crates/keepclone-crypto  crates/keepclone-storage
                 │   aead-1, keyring, record  rusqlite on both targets;
                 │   ids, envelope, padding   OPFS VFS in a browser worker
                 ▼            ▲                  ▲
 crates/keepclone-sync ───────┴──────────────────┘
   the engine: rows sealed,    ──────┐
   pulled, pushed; NativeHttp        ▼
                          crates/keepclone-document
 mobile/packages/         a note as a CRDT document: model, editor,
 keepclone_core/lib/src/  undo; an account record as a map
 rust/ ┄┄ the Dart half of        ▲
 the Flutter binding,             │
 generated, committed      playground/   the document in a page, for
                             src/lib.rs, www/, driver/   review; a
                                                         developer tool
```

| Page | What you will find there |
|---|---|
| [How the core is cut](slices/README.md) | Eight slices — five crates, two bindings and the playground — what each owns, the edges Cargo enforces and the registry maps, and why the Dart package under `mobile/` is the core's |
| [The crypto crate](architecture/crypto.md) | `aead-1` against `doc/encryption.md`: the surface and how it mirrors the Dart suite, the six vector files and where they come from, what the vectors forced on the Rust API, and the pin on `p` restated for Rust |
| [Storage on two targets](architecture/storage.md) | One `rusqlite` on both, where the file lives on each, the OPFS pool VFS and why it exists only in a worker, the migration list, the two build-time facts a wasm build fails on, and the fallback that was not taken |
| [The note document](architecture/document.md) | The specification of a note and every edit on it: the model as built, how it sits in Loro and why, each operation and its rule, undo, what two devices converge to and the anomalies accepted, the sync surface, and the decisions taken with it |
| [The account's lifecycle](architecture/account.md) | Everything between a server address and an open account: where the things a device holds live, the ladder an enrolment climbs and every branch of it, what a rejoin keeps and a move clears, how a start over replaces a database that will not open, how a sign-out differs from a revocation, why the passphrase changes no key, the three phases a session puts in front of the ladder, the device list the server keeps no names in, and the live run |
| [A note's pictures](architecture/attachments.md) | How an attachment is carried: the blob envelope's offsets, the three SQLite tables and why the bytes are rows, why the shell measures and the core decides, the two caps, the facade's commands, the transfer pass against the deletes that are not in it and the budget that ends it, the two movers and an upload handed to the shell as an order, a horizon copy's re-seal and what it costs, and the live tests |
| [The sync engine](architecture/sync.md) | `keepclone-sync`: the sealed body and its header, the tables, the pass and the exit flush, the checkpoint rule, the horizon and local compaction, the fork a device behind it makes, bootstrap and the account records' pointers, a full account, how a status is classified, the native adapter, its runtime and the bounds on each request, and the live tests |
| [The document playground](architecture/playground.md) | Two sessions of the note document in a page and a headless driver for the maintainer's scenarios: how to build, serve and drive it, what it does not prove, and why it is a workspace member |
| [The application API](architecture/application-api.md) | What a shell says to the core and what comes back: the one command vocabulary and its refusals, what a `Start` drops and what it re-announces, the card a list draws and sizes without a body, the four filters and orders, the trash's fixed seven days and the emptying on the core's clock, the projection — one event per open view per command or pass, its range computed by diffing cards — the editor session with the pass that seals an open note, the sync surface (when a pass is due, the status on its two axes with its ladder and remedies, the rows that are held or quarantined, the copies a fork kept and the one command that writes a copy's content onto its note, and typed settings, labels and devices), and the session in front of it all: three phases a shell routes on, what each refuses, and why a secret is a type here too |
| [The two bindings](architecture/bindings.md) | `wasm-bindgen` and `flutter_rust_bridge` over one facade, what is committed and why, how each is built and checked, the browser check and what it proves, and the version pins that have to agree |

## The boundary

**A shell sees `keepclone-core` and nothing behind it.** Both binding
crates depend on the facade alone; the crypto and storage crates are not
re-exported. What the facade does not expose does not exist for a shell,
and today it exposes the unlock, the stretch a shell times, the `aead-1`
primitives one by one, a `Storage` handle, a version string and —
natively only — the `Account` that edits notes, labels, device names and
settings and syncs them. In front of all of it the account's lifecycle:
the `SecureStore` a shell fills, the facts a device keeps about itself,
the `Enrolment` that gets from an address to an open account, and the
`Session` that drives it as commands
([`architecture/account.md`](architecture/account.md)). The
primitives are there so the conformance vectors pass through each
binding and a failing one names what moved, not because a shell seals
anything itself.

**Everything crosses as strings and byte slices**, errors as enums with
a message for the person behind the shell. The one asymmetry is the
browser's: `install_web_storage` exists only for `wasm32` and the
`wasm` binding folds it into an asynchronous `openStorage`, because the
OPFS VFS has to be installed in the worker before the first open.

## The pins

```yaml
core/rust-toolchain.toml:  channel 1.98.1, target wasm32-unknown-unknown;
                           read from the directory cargo starts in, so
                           every toolbox row is `cd core && …`
core/Cargo.lock:           every crate — rusqlite 0.40, sqlite-wasm-rs 0.5,
                           sqlite-wasm-vfs 0.2, wasm-bindgen 0.2.128,
                           flutter_rust_bridge =2.13.0 among them
wasm-pack 0.15.0:          installed outside the repository; fetches the
                           wasm-bindgen CLI at the version Cargo.lock names
flutter_rust_bridge:       2.13.0 exactly, on three sides — the generator,
                           the crate, the pub package (bindings.md)
playwright 1.63.0:         only to fetch a Chromium; the version names the
                           build (Chrome for Testing 153.0.8010.12)
clang >= 14, wasm32 target: a machine prerequisite no pin carries; the C
                           in sqlite-wasm-rs needs it (storage.md)
```

**A fresh checkout needs one thing the pins do not install: a system
`clang`, version 14 or newer, able to target `wasm32`.** Only the wasm
build of the core needs it — `sqlite-wasm-rs` compiles SQLite's C
through it — so `cargo test` and the Flutter binding build without it.
A wasm build that fails on `[[noreturn]]` is a clang older than 14, or
the `CFLAGS_wasm32_unknown_unknown` line missing from
`core/.cargo/config.toml`; the detail is under its own heading on
[`architecture/storage.md`](architecture/storage.md).

Every command has a row in [`doc/toolbox.md`](../../doc/toolbox.md);
[`core/CLAUDE.md`](../CLAUDE.md) carries the stack rules.

**The traps are on the pages their subjects are on**, each under a
heading that states the claim and carrying the paths it is about:
`getrandom` and the C compiler on [`storage.md`](architecture/storage.md),
the generator's demands on [`bindings.md`](architecture/bindings.md),
a checkpoint without a pull, the behind-checkpoint retry, local bytes
and the adapter's runtime and request bounds on
[`sync.md`](architecture/sync.md),
the two caps, a 507 that is not a 5xx, a `Completed` transfer that
leaves pictures owed, a stalled download's put-off, the free's read
and the re-seal inside the pull's transaction on
[`attachments.md`](architecture/attachments.md),
the device list's two ids and the wasm build that proves the port on
[`account.md`](architecture/account.md),
the card diff that keeps a list fresh, the insertion at the head that
reports the whole tail, the pass that seals an open note and the two
name folds
that must not be confused on
[`application-api.md`](architecture/application-api.md),
the pin on `p` on [`crypto.md`](architecture/crypto.md), Loro's marks,
undo, maps, cursors, merge intervals and checkpoints on
[`document.md`](architecture/document.md). `cairn context
<path>` is what finds them, and
[`doc/architecture/traps/schema.yml`](../../doc/architecture/traps/schema.yml)
is the format.
