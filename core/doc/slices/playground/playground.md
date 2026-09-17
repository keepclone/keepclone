# playground — the note document in a page, for review

```text
README.md         how to try it: build, serve, open, drive
Cargo.toml        a workspace member: fmt, clippy and Cargo.lock cover it
src/lib.rs        wasm-bindgen over Session<LoroDocument>: Pane, seed
www/index.html    two panes, a toolbar each, the checklist's rows
www/app.js        input to operations, the crate's state to the DOM, the
                  deltas between the panes; window.playground for scripts
www/pkg/          wasm-pack's output (ignored)
driver/           package.json pinning playwright-core, its lock, and
                  scenarios.mjs: the maintainer's examples, headless
```

## The rule that makes it a slice

**It is a tool for reviewing the document crate, and nothing reaches
it.** No shell code, no storage, no network beyond `127.0.0.1`: the two
panes exchange deltas inside the page. It depends on `document` through
that crate's `src/lib.rs` and on no other slice; a shell that copied from
it would be copying a developer tool.

`cairn arch check` does not open `.rs` or `.js` files. Cargo's graph holds
the edge, and `grep -rl loro core/playground --include=Cargo.toml`
returning nothing is what keeps the CRDT behind the document crate.

What it is for, how to run it and what it does not prove is
[`../../architecture/playground.md`](../../architecture/playground.md).
