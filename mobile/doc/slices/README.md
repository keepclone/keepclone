# How the shell is cut

One slice, for now. Each is a directory here holding a `meta.yml` a
program reads and a page a person reads; the format is
[`doc/architecture/slices/schema.yml`](../../../doc/architecture/slices/schema.yml)
at the repository root, and `cairn arch check` says whether this registry
is still true.

| Slice | Owns | What it is |
|---|---|---|
| [`app`](app/app.md) | `lib/`, `test/`, `tool/measure/` | the entry point, the one screen it shows, and the checks over both |

**One slice is the honest answer today**, not a placeholder shape. The
tree holds an entry point that opens the core's library and a screen that
shows what the core answers; there is no second concern to put a boundary
between. The cut this app grows into is the client's — feature-first,
`notes/`, `auth/`, `sync/`, each with `data/ domain/ presentation/` —
and a slice per feature lands with the feature, not before it.

## Why the Dart binding package is not here

`packages/keepclone_core/` sits under this tree because `fvm` runs only
where the Flutter pin is, and it belongs to the **core's** registry all
the same: it is the generated Dart half of
`core/bindings/flutter/src/api.rs`, two halves of one seam
([`core/doc/slices/bindings-flutter/`](../../../core/doc/slices/bindings-flutter/bindings-flutter.md)).
This registry claims `mobile/lib`, `mobile/test` and
`mobile/tool/measure`, and the package is none of them.

A `package:keepclone_core/...` import from `lib/` therefore crosses no
boundary this registry can see: the check builds each registry's
`package:` prefixes from that registry's own source roots, and a prefix
it does not own resolves to nothing.
