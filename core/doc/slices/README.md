# How the core is cut

Eight slices, each a directory here holding a `meta.yml` a program reads
and a page a person reads. The format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root; `cairn arch check` says whether this registry is
still true, and the pre-commit hook runs it.

What the core *is* — one boundary, two bindings — is
[`../architecture.md`](../architecture.md). This page is the cut.

| Slice | Owns | What it is |
|---|---|---|
| [`crypto`](crypto/crypto.md) | `crates/keepclone-crypto/` | `aead-1`: the primitives, the keyring and its wraps, record ids, the record envelope and its padding, and the vectors that pin them |
| [`document`](document/document.md) | `crates/keepclone-document/` | a note as a CRDT document: the model, every editing operation, local undo; an account record as a map; and the bytes a sync layer carries |
| [`storage`](storage/storage.md) | `crates/keepclone-storage/` | one `Storage` over SQLite, the migration list, a transaction another crate writes its tables through, a backend per target |
| [`sync`](sync/sync.md) | `crates/keepclone-sync/` | the sync engine: every record as sealed deltas and checkpoints, the outbox, the quarantine, the pass, against a server behind a port |
| [`application`](application/application.md) | `crates/keepclone-core/` | the facade — the only crate a binding sees |
| [`bindings-flutter`](bindings-flutter/bindings-flutter.md) | `bindings/flutter/`, `mobile/packages/keepclone_core/` | the `flutter_rust_bridge` crate and the Dart package generated from it |
| [`bindings-wasm`](bindings-wasm/bindings-wasm.md) | `bindings/wasm/` | the `wasm-bindgen` crate, and the page and worker that check it in a browser |
| [`playground`](playground/playground.md) | `playground/` | the note document in a page for review, and the driver that runs the maintainer's scenarios headless |

A slice is a crate, and the cut is Cargo's: `cairn arch check` reads the
core's edges from its manifests, not its source. Every path or
`workspace = true` dependency in a `Cargo.toml` — `[dev-dependencies]`
aside — is a crossing to the crate it names, written at the manifest's
line; no `.rs` file is opened, so nothing here reads a `use` line. A crate
cannot reach one its manifest does not name, which is what makes the
manifest the record. `may_depend_on` is the rule over it — a dependency
no edge permits is an error, an edge no manifest carries a notice — and a
reader gets the graph without opening eight manifests.

## The edges

```text
bindings-flutter ──▶ application                    a binding sees the facade
bindings-wasm    ──▶ application                    and nothing behind it
application      ──▶ crypto document storage sync   the facade composes them
crypto           ──▶ (nothing)
document         ──▶ (nothing)
playground       ──▶ document                       a developer tool over it
storage          ──▶ (nothing)
sync             ──▶ crypto document storage        the engine seals, merges
                                                    and stores
```

Every edge goes `via` the reached crate's `src/lib.rs`, because that is
what a crate exports: Rust has no `domain/**` surface to name, and the
public items of `lib.rs` are the whole port. **The bindings re-export
nothing of the inner crates.** A shell that needs a primitive gets it
from the facade, function for function, which is why the facade carries
the `aead-1` primitives one by one and not only the unlock — the vectors
have to pass through both bindings, and a binding sees only the facade.

**`crypto` and `storage` do not know each other.** Nothing the keyring
does needs a table and nothing the schema does needs a key; what needs
both — the facade, and the sync engine, which seals rows and stores them
— reaches each through its own edge, and neither of the two gains one.

## What is owned and not opened

The registry's source roots hold `.rs`, `.js`, `.html` and `.toml`
alongside the generated `.dart`. All of it is owned — a file landing in
a place no slice claims is the finding worth having — and only the Dart
and each crate's `Cargo.toml` are read. The Dart under `mobile/packages/keepclone_core/lib/` is
generated and imports `package:flutter_rust_bridge` alone, so the scan
finds no crossing there either.

## Why the Dart package is here and not in the shell's registry

`mobile/packages/keepclone_core/` sits under `mobile/` because `fvm` runs
only where the Flutter pin is. It is the binding's Dart half, generated
from `bindings/flutter/src/api.rs`; the shell's registry claims
`mobile/lib`, `mobile/test` and `mobile/tool/measure`, and this package
is none of them. It is `bindings-flutter`'s for the same reason
`frb_generated.rs` is: two halves of one generated seam.

The shell importing `package:keepclone_core` is therefore not a crossing
the check can see. Each registry's `package:` prefixes are built from its
own source roots, and a prefix it does not own resolves to nothing — the
crate graph is what holds this edge, as it does every other one here.
