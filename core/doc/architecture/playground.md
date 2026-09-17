# The document playground

`core/playground/` puts the note document in a page: two panes, a Phone
and a Web, each a `Session<LoroDocument>` of its own, each able to go
offline, exchanging deltas when both are online. **It is for reviewing
the core's editing behaviour** — by hand, the way the maintainer
reviewed F097's rounds against Google Keep, and headless, through the
scenarios a review settled. The specification it is read against is
[`document.md`](document.md).

```text
CD  the playground, and what reaches what

  driver/scenarios.mjs ──(Playwright, keyboard and mouse)──▶ the page
  www/index.html, www/app.js ──▶ www/pkg/ (wasm-pack's output, ignored)
  src/lib.rs  Pane, seed: wasm-bindgen over Session<LoroDocument>
                  │
                  ▼
  crates/keepclone-document          the crate under review
```

## How to run it

Three rows of [`doc/toolbox.md`](../../../doc/toolbox.md): build, serve,
drive. The page needs a server because a module script and its wasm
are not loaded from `file://`.

```sh
(cd core && wasm-pack build playground --release --target web --out-dir www/pkg)
python3 -m http.server 8765 --bind 127.0.0.1 --directory core/playground/www
(cd core/playground/driver && npm ci)
node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/
```

The page is at `http://127.0.0.1:8765/`. Each pane has the markup row,
"show checkboxes", undo and redo, and an "online" switch: switched off,
a pane keeps its edits until it is switched back on, which is how two
devices editing concurrently are staged. `reset` seeds both panes from
one history; `window.playground` exposes the reset, the online switch, a
caret, the model's lines and the rendered rows for a script.

**The driver** runs every scenario, or one with `--only <id>`, through
the page's own keyboard, mouse and handle drags, and prints for each
what it reproduces, what it observed and PASS or FAIL. It exits 0 only
when every scenario passed and the page logged no error. The scenarios
are the maintainer's examples: the Keep merge experiment, Bug 6, a
family nested on one device and dragged on the other, a nested row
dragged alone after a family nest, the X on a parent and its undo,
unticking a nested item of a ticked item and its undo, an item ticked
on one device while the other adds under it, a return on a ticked
parent, renumbering (B4.2), Enter Enter Backspace (B4.1), a return inside a
heading (B5.1), an empty line above a heading (B5.2), forward delete at
a row's end, a return at a parent's end (C), and the first item typed
on two devices (G).

The Chromium is the newest Playwright fetched into
`~/.cache/ms-playwright`, found the way the wasm binding's browser check
finds it; `--executable` names another. `playwright-core` is pinned to
exactly 1.63.0, the version whose Chromium build (1243) that check's row
fetches.

## What it does not prove

- **It is not the web shell.** `app.js` maps `beforeinput` and key
  events to operations well enough to review them; composition, a
  soft keyboard, spellcheck and selection across checklist rows are
  exactly what it does not handle, and a shell copying its mapping
  would inherit that.
- **There is no storage and no sync layer.** The panes exchange whole
  deltas inside the page, in memory, in the order the online switches
  release them. Nothing here says what the sync engine's wire, a
  checkpoint cut at the horizon or a device behind it does
  ([`sync.md`](sync.md)).
- **It is not a test suite.** A scenario that passes shows the crate
  does what the maintainer asked in that one staging; the claim is the
  crate's named test (`core/crates/keepclone-document/tests/`). Peer
  ids are fixed (Phone 1, Web 2), so where Loro's order picks a winner,
  the page shows one of the two outcomes the tests run.
- **It says nothing about Keep.** What Keep does is recorded where the
  maintainer checked it: ADR-0039's
  [`one-text.md`](../../../doc/adr/0039-a-note-is-a-crdt-document-of-our-own/one-text.md)
  and [`doc/differences-from-keep.md`](../../../doc/differences-from-keep.md).

## Why a workspace member

The playground is a member of the core's workspace, as the bindings
are, rather than a crate with a `[workspace]` of its own: `cargo fmt`,
`cargo clippy --all-targets` and `Cargo.lock` then cover it, it breaks
on the commit that changes the document's API, and its `wasm-bindgen`
is the version the lock pins for `wasm-pack`. It builds natively as
well, which is what lets clippy read it; only the page runs it.

Its release profile skips `wasm-opt`: a module for a local review loads
as fast unoptimised, and the build then fetches no binaryen.
