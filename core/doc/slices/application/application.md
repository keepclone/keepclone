# application — the facade

```text
src/lib.rs       version(); the re-exports that are the whole surface
src/crypto.rs    unlock, stretch_passphrase, the primitives; CryptoError,
                 UnlockError, StretchError — strings and byte slices
src/storage.rs   Storage over keepclone_storage::Storage; StorageError;
                 install_web_storage (wasm32 only)
src/account.rs   Account<H, C> (native only): open over the ports, the
                 settings record, bootstrap, a pass, the exit flush,
                 status; PassOutcome, AccountStatus, AccountError — the
                 engine's types restated here
src/account/notes.rs   notes: create, list, a session opened and closed,
                 NoteOperation, anchors; open notes refreshed after a pass
src/account/labels.rs  labels (purge strips notes), device names,
                 ForkNotice
tests/           the facade against the vectors, a file that survives a
                 close and a reopen, the account offline,
                 account_sync.rs against the engine's FakeServer, and
                 live_sync.rs and live_convergence.rs against a
                 server over live_support/ (every test ignored)
```

## The rule that makes it a slice

**A binding sees this crate and nothing behind it.** Both bindings
depend on `keepclone-core` alone, so what this crate does not re-export
does not exist for a shell. The surface is what the shells need and no
more. The account is its first caller of the document and sync crates:
it restates the engine's outcomes and status in its own types, so a
binding matches on the facade's enums and not on the engine's. The note
model a shell renders (`Note`, `Line`, `Edit`, `MetaKey`, `LabelEntry`)
is re-exported as the document crate defines it: plain values with
nothing behind them. The browser's side of the account arrives with the
task that has a caller for it.

**A note is edited through a session the account holds.** A shell opens
a note, sends `NoteOperation`s and closes it; every operation's result is
stored at once, and after a pass each open session imports what arrived,
so a caret anchored before the pass resolves after it and the repair a
session writes on an import is stored and pushed like any edit.

**The ports are generic, the defaults a shell's.** `Account::open` is
`reqwest` and the system clock; `Account::open_with` takes any `Http` and
`Clock`, which is how `tests/account_sync.rs` drives the facade over the
engine's `FakeServer` (included from `keepclone-sync/tests/support/` by
path, so both crates test against one fake).

**`Account` is native only.** The engine sends through `reqwest`, which
does not build for `wasm32-unknown-unknown`; the browser's `fetch`
adapter is F099's. Its async methods must be awaited inside a tokio
runtime, because `reqwest` drives its connections on tokio's reactor.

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
