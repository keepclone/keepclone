# storage — the database, on a phone and in a browser worker

```text
src/lib.rs          Storage: open, remove, migrate, schema_version, get,
                    set, clear_account_data, transaction,
                    transactions_begun (a count tests read), checkpoint,
                    close, vfs_name; StorageError; the rusqlite it
                    links, re-exported
src/migrations.rs   the ordered steps; PRAGMA user_version is the cursor
src/native.rs       rusqlite with SQLite compiled in; the platform's VFS
src/web.rs          rusqlite over sqlite-wasm-rs; the OPFS pool VFS,
                    installed once per worker before the first open
```

## The rule that makes it a slice

**It knows the schema's shape and nothing about what the rows mean.**
`meta` is the schema's own bookkeeping, not a probe. Step 0002 adds the
sync engine's four tables beside it — `sync_records`, `sync_outbox`,
`sync_quarantine`, `sync_cursor` — whose meaning is `keepclone-sync`'s
`src/store.rs`; that crate writes them through `transaction`, which runs
its work on the connection and commits only when the work returns `Ok`.
Every table's SQL is in `migrations.rs`, so one `user_version` orders
them all, and a step once committed is never edited.

## Where the cut runs

`rusqlite` on both targets, so the SQL and the `Connection` are one code
path. Only two things are target-gated: which crate compiles the C
(`bundled` natively, `sqlite-wasm-rs` on wasm) and where the file lives —
the platform's file system, or the origin private file system behind a
VFS that exists only in a dedicated worker. Both are in
[`../../architecture/storage.md`](../../architecture/storage.md), with
the machine prerequisite the wasm build has that no pin carries.
