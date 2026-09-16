# application — the facade

```text
src/lib.rs       version(); the re-exports that are the whole surface
src/crypto.rs    unlock, stretch_passphrase, the primitives; CryptoError,
                 UnlockError, StretchError — strings and byte slices
src/storage.rs   Storage over keepclone_storage::Storage; StorageError;
                 install_web_storage (wasm32 only)
tests/           the facade against the vectors, and a file that survives
                 a close and a reopen
```

## The rule that makes it a slice

**A binding sees this crate and nothing behind it.** Both bindings
depend on `keepclone-core` alone, so what this crate does not re-export
does not exist for a shell. The surface is what the shells need and no
more; the document, the wire and the five ports arrive with the tasks
that have a caller for them.

## Why the primitives are here and not only the unlock

The vectors have to pass through both bindings, and a binding sees only
the facade. Exposing the unlock alone would test six primitives through
one call, and a failing vector would then not say which one moved.

## What crosses, and how

Strings and byte slices in, owned `Vec<u8>` and `String` out; errors are
enums a binding matches on, with a message for the person behind the
shell. `install_web_storage` is `cfg(wasm32)` only: the Flutter binding
must not reference it, because `cargo clippy --all-targets` compiles that
crate natively and the function does not exist there.
