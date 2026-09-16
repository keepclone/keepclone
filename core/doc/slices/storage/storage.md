# storage — the database, on a phone and in a browser worker

```text
src/lib.rs          Storage: open, migrate, schema_version, get, set,
                    close, vfs_name; StorageError
src/migrations.rs   the ordered steps; PRAGMA user_version is the cursor
src/native.rs       rusqlite with SQLite compiled in; the platform's VFS
src/web.rs          rusqlite over sqlite-wasm-rs; the OPFS pool VFS,
                    installed once per worker before the first open
```

## The rule that makes it a slice

**It knows the schema's shape and nothing about what the rows mean.**
`meta` is the one table so far, and it is the schema's own bookkeeping,
not a probe; later tasks add tables beside it through `migrations.rs`,
and a step once committed is never edited.

## Where the cut runs

`rusqlite` on both targets, so the SQL and the `Connection` are one code
path. Only two things are target-gated: which crate compiles the C
(`bundled` natively, `sqlite-wasm-rs` on wasm) and where the file lives —
the platform's file system, or the origin private file system behind a
VFS that exists only in a dedicated worker. Both are in
[`../../architecture/storage.md`](../../architecture/storage.md), with
the machine prerequisite the wasm build has that no pin carries.
