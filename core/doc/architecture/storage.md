# Storage on two targets

`keepclone-storage` is one `Storage` over SQLite: `open`, `migrate`,
`schema_version`, `get`/`set` on the `meta` table, `transaction`,
`close`, `vfs_name`.
The same type on a phone and in a browser worker; what differs is where
the file lives, and that is settled before `open` is called.

```text
CD  one crate, two backends                    (cfg on target_family = wasm)

               Storage ── rusqlite::Connection ── SQL, transactions,
                 │                                 PRAGMA user_version
      ┌──────────┴──────────┐
  native.rs               web.rs
  rusqlite "bundled"      rusqlite over sqlite-wasm-rs 0.5
  SQLite compiled in      SQLite compiled for a target without libc
  the platform's VFS      sqlite-wasm-vfs 0.2 sahpool: the file in the
  ("unix" / "win32")      origin private file system, "opfs-sahpool"
```

## `rusqlite` on both targets

The plan expected two backends — `rusqlite` natively, raw
`sqlite-wasm-rs` on wasm — and the storage spike found one. `rusqlite`
0.40's own default feature `ffi-sqlite-wasm-rs` swaps `libsqlite3-sys`
for `sqlite-wasm-rs` on `wasm32-unknown-unknown`, so the SQL, the
`Connection` and the migration code are one path and only two things are
target-gated: which crate compiles the C (`bundled` natively), and the
VFS. Raw `sqlite-wasm-rs` is `unsafe` FFI, which the workspace forbids;
going through `rusqlite` is what keeps `#![forbid(unsafe_code)]` true in
this crate on both targets.

## A freed page is given back zeroed

`Storage::open` sets `PRAGMA secure_delete = ON`, on both targets. A record
that cuts its history shrinks, and SQLite frees the pages the old bytes sat
in without overwriting them by default, so the name a user deleted for good
would stay readable in the file itself
([`doc/architecture/history.md`](../../../doc/architecture/history.md)). The
pragma is a property of the **connection**, not of the file: no migration
can set it, every `open` must, and a shell that opens the database any
other way loses it. It is proven on the `meta` table, where a value can be
written, overwritten and looked for in the file's bytes — the record
documents are Loro's encoding and are shown clean by decoding them, not by
searching the file.

## The schema grows through one list

`migrations.rs` is an ordered list of SQL batches; step `n` brings a file
from `user_version` `n - 1` to `n` inside its own transaction, and
`LATEST_VERSION` is the list's length. A file ahead of the build is
refused (`SchemaAhead`), never rewritten. Migration 0001 creates
`meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)` — not a probe to be
deleted later: a schema needs a place for its own bookkeeping, and the
tables that follow land beside it. Migration 0002 is the sync engine's
four tables (`sync_records`, `sync_outbox`, `sync_quarantine`,
`sync_cursor`), 0003 what records as documents need, 0004 the two
columns a cut needs (`sync_records.cut_due`, `sync_outbox.cuts_history`),
and 0005 a note's pictures (`blobs`, `blob_contents`, `blob_deletes`);
their SQL is here so one `user_version` orders every
step, and what their columns mean is `keepclone-sync`'s
([`sync.md`](sync.md),
[`attachments.md`](attachments.md#the-bytes-live-in-sqlite-on-both-targets)).
A blob's bytes are a row rather than a file beside the database, so that
a row and its bytes are written and removed in one transaction and one
code path serves both targets. Another crate writes its tables through
`Storage::transaction`, which hands it a `rusqlite` connection inside one
transaction. A step once committed is never edited, only followed by
another.

## The OPFS VFS exists only in a dedicated worker

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/src/web.rs
    - core/crates/keepclone-core/src/storage.rs
    - core/bindings/wasm/**
```

The pool VFS keeps the database in the origin private file system
through `FileSystemSyncAccessHandle`, which a page's main thread has not
got: it is a worker-only API, and acquiring the pool's handles is
asynchronous. So installing the VFS is a separate, awaited step —
`install_vfs().await`, once per worker, before the first `open` — and an
`open` without it is `VfsNotInstalled`, not a database on the in-memory
default by accident: `web.rs` names the VFS explicitly. Code that opens a
database on the main thread, or forgets the install in a second worker,
fails at run time in a browser and nowhere else; the native build has no
such step. The browser check never opens a database on the page for
this reason, and a shell that spawns a fresh worker installs again.

## What the browser check proved

Both browsers, headless, served with the headers parsed from
`frontend/nginx.conf`: `crossOriginIsolated: true` on the page and in
the worker, the VFS `opfs-sahpool`, migrated to `LATEST_VERSION`, and a counter row
written by one worker read back at the old value plus one by a fresh
worker after the first was terminated. Firefox 153.0.4 and Chromium
153.0.8010.12; Safari was not run, as `F090` did not run it. The command
and what the YAML says are on [`bindings.md`](bindings.md).

**The fallback was not taken.** The plan allowed a second backend — the
core reaching the official sqlite-wasm build through JavaScript interop —
if `sqlite-wasm-rs` did not compile or a row did not survive a reload.
Neither happened, so ADR-0038 r5's wording stands and there is one
storage backend.

## A wasm build needs `getrandom`'s backend chosen in `.cargo/config.toml`

```yaml
trap:
  binds:
    - core/crates/keepclone-crypto/src/random.rs
    - core/crates/keepclone-crypto/Cargo.toml
    - core/.cargo/config.toml
```

`getrandom` 0.4 has no default source on `wasm32-unknown-unknown`. It
needs two things at once: the `wasm_js` feature on the dependency
(target-gated in the crypto crate's `Cargo.toml`) and
`--cfg getrandom_backend="wasm_js"` in the target's `rustflags`, which
`core/.cargo/config.toml` carries. Either alone fails the wasm build in
`random.rs` with an error naming the crate's backend; the native build
never notices. cargo reads that file from the directory it is started
in, which is one of the two reasons every toolbox row is `cd core && …`.

## The C in `sqlite-wasm-rs` needs a system clang that targets wasm32

```yaml
trap:
  binds:
    - core/crates/keepclone-storage/**
    - core/.cargo/config.toml
```

`sqlite-wasm-rs` compiles SQLite and a musl shim with `cc`, through
whatever `clang` is on the machine. No Rust pin carries a C compiler, so
this is the one prerequisite ADR-0010's pins cannot travel with: a clang
of at least 14 with the wasm32 backend. The shim uses the C23
`[[noreturn]]` attribute, which clang 14 refuses in its default `gnu17`
mode; `-std=c2x` gets past that and then loses musl's `off_t` (strict
ISO defines `__STRICT_ANSI__`, so musl's `features.h` defines no
`_BSD_SOURCE`); `-std=gnu2x` builds. It is set as
`CFLAGS_wasm32_unknown_unknown` under `[env]` in `core/.cargo/config.toml`,
scoped to the target so the native `bundled` build is untouched. A wasm
build failing on `[[noreturn]]` is that line missing or a clang older
than 14 — a compiler flag, not the fallback trigger.
