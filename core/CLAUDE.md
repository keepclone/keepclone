---
applyTo: "core/**"
---

# Rust core rules

Applies to everything under `core/`. General rules for the whole repo are
in the root `CLAUDE.md`; settled decisions are in `doc/adr/` at the repo
root. ADR-0038 is the shape — one core, a shell per platform — and
ADR-0020 what the crypto crate implements. `doc/encryption.md` is the
specification, and the committed vectors under
`crates/keepclone-crypto/vectors/` are the reference the crate is held
to (`doc/architecture/crypto.md`).

## Commands

Every line runs from `core/`, because `rust-toolchain.toml` is read
from the directory cargo is started in and that is what pins the
toolchain (ADR-0010).

```bash
cd core && cargo fmt --check
cd core && cargo clippy --all-targets -- -D warnings   # must be clean
cd core && cargo test
```

They build into this checkout's own `core/target`. A target borrowed
from another checkout serves that checkout's compiled code as if it
were this one's; `doc/toolbox.md` says why ("A cargo target serves one
checkout") and how to build another commit without a cold target.

`cargo test` touches no network. The live sync tests are `#[ignore]`d
and run against a backend of your own (`doc/toolbox.md`,
`doc/architecture/sync.md`).

The wasm build, the browser check and the Flutter binding's build, test
and regeneration each have a row in `doc/toolbox.md`, and
`doc/architecture/bindings.md` beside this file says when each is the
question. The document crate's test run on wasm32 has a row there too,
and `doc/architecture/document.md` says why it exists. None is part of
the three lines above.

## Layout

```text
crates/keepclone-crypto    aead-1: the primitives, the keyring, record ids,
                           the record envelope and its padding
crates/keepclone-storage   one Storage over SQLite; a backend per target
crates/keepclone-document  a note as a CRDT document, its editor and undo;
                           an account record as a map
crates/keepclone-sync      every record as sealed deltas and checkpoints:
                           the engine, its ports, the native HTTP adapter
crates/keepclone-core      the facade a shell sees; depends on the crates
bindings/                  one crate per shell, over keepclone-core only
playground/                the note document in a page, for review, and
                           the driver that runs its scenarios headless
doc/                       architecture.md (the index), architecture/,
                           slices/ (the registry `cairn arch check` reads)
```

Dependencies point one way: a binding sees the facade and nothing
behind it; the facade sees the crates; no crate sees another unless
`Cargo.toml` says so. Cargo's crate graph is what enforces the slice
registry here, since `cairn arch check` does not open `.rs` files.

## Style

* `#![forbid(unsafe_code)]` in every crate, through the workspace lints.
  The one exception is the Flutter binding crate, whose generated module
  needs `unsafe` for the C ABI: it denies it for every hand-written line
  and allows it on `mod frb_generated;` alone (`doc/architecture/bindings.md`).
* **Errors are types, not strings.** `thiserror` enums per crate; a
  message is for a person and a variant is for a caller. The one that
  matters most says least: a `DecryptionFailure` does not say why,
  because on the unlock path the answer is always "wrong secret" and
  telling bad key from corrupt blob only helps an attacker.
* **No `unwrap` or `expect` outside tests.** The workspace lints deny
  both; a test module opts back in with `#![allow(clippy::unwrap_used)]`.
* **Key material is zeroized** on drop: `Zeroizing<[u8; 32]>` and
  `#[derive(Zeroize, ZeroizeOnDrop)]`, not a plain `Vec<u8>`.
* **Parameters are read from the data, never compiled in.** The Argon2id
  cost comes from the wrap that carries it; the crate has no default
  cost and refuses nothing about `p` (`doc/encryption.md`).
* **80-character lines**, rustfmt defaults otherwise; `max_width` is set
  in `rustfmt.toml`.
* Tests are named after the behaviour, read the vector files rather
  than inlining hex, and use no mocking crate.
