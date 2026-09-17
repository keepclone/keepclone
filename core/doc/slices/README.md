# How the core is cut

Seven slices, each a directory here holding a `meta.yml` a program reads
and a page a person reads. The format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root; `cairn arch check` says whether this registry is
still true, and the pre-commit hook runs it.

What the core *is* — one boundary, two bindings — is
[`../architecture.md`](../architecture.md). This page is the cut.

| Slice | Owns | What it is |
|---|---|---|
| [`crypto`](crypto/crypto.md) | `crates/keepclone-crypto/` | `aead-1`: the primitives, the keyring and its wraps, record ids, and the vectors the Dart client produced |
| [`document`](document/document.md) | `crates/keepclone-document/` | a note as a CRDT document: the model, every editing operation, local undo, and the bytes a sync layer carries |
| [`storage`](storage/storage.md) | `crates/keepclone-storage/` | one `Storage` over SQLite, the migration list, a backend per target |
| [`application`](application/application.md) | `crates/keepclone-core/` | the facade — the only crate a binding sees |
| [`bindings-flutter`](bindings-flutter/bindings-flutter.md) | `bindings/flutter/`, `frontend/packages/keepclone_core/` | the `flutter_rust_bridge` crate and the Dart package generated from it |
| [`bindings-wasm`](bindings-wasm/bindings-wasm.md) | `bindings/wasm/` | the `wasm-bindgen` crate, and the page and worker that check it in a browser |
| [`playground`](playground/playground.md) | `playground/` | the note document in a page for review, and the driver that runs the maintainer's scenarios headless |

A slice is a crate. The cut is Cargo's, which is what makes it the one
component whose registry is a map rather than a rule: `cairn arch check`
opens `.dart` and `.kt` files and no others, so nothing here reads a `use`
line. `may_depend_on` records what `Cargo.toml` already enforces — a crate
cannot reach one its manifest does not name — and a reader gets the graph
without opening seven manifests.

## The edges

```text
bindings-flutter ──▶ application                    a binding sees the facade
bindings-wasm    ──▶ application                    and nothing behind it
application      ──▶ crypto storage                 the facade composes both
crypto           ──▶ (nothing)
document         ──▶ (nothing)                      no shell reaches it yet
playground       ──▶ document                       a developer tool over it
storage          ──▶ (nothing)
```

Every edge goes `via` the reached crate's `src/lib.rs`, because that is
what a crate exports: Rust has no `domain/**` surface to name, and the
public items of `lib.rs` are the whole port. **The bindings re-export
nothing of the inner crates.** A shell that needs a primitive gets it
from the facade, function for function, which is why the facade carries
the `aead-1` primitives one by one and not only the unlock — the vectors
have to pass through both bindings, and a binding sees only the facade.

**`crypto` and `storage` do not know each other**, and the facade is the
only place they meet. Nothing the keyring does needs a table and nothing
the schema does needs a key; the day something needs both, it is the
facade's, not a third edge.

## What is owned and not opened

The registry's source roots hold `.rs`, `.js`, `.html` and `.toml`
alongside the generated `.dart`. All of it is owned — a file landing in
a place no slice claims is the finding worth having — and only the Dart
is read. The Dart under `frontend/packages/keepclone_core/lib/` is
generated and imports `package:flutter_rust_bridge` alone, so the scan
finds no crossing there either.

## Why the Dart package is here and not in the client's registry

`frontend/packages/keepclone_core/` sits under `frontend/` because `fvm`
runs only there. It is the binding's Dart half, generated from
`bindings/flutter/src/api.rs`, and nothing under `frontend/lib` imports
it; the client's registry claims `frontend/lib` and `frontend/test`, and
this package is neither. It is `bindings-flutter`'s for the same reason
`frb_generated.rs` is: two halves of one generated seam.
