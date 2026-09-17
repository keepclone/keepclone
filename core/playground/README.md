# Document playground

Try the core's note editor in a browser. The page holds two simulated
devices, a Phone and a Web, each editing its own copy of one note
through the core's document crate; switch a device's **online** toggle
off, edit on both, switch it back on, and watch the two merge.

From the repository root:

```sh
(cd core && wasm-pack build playground --release --target web --out-dir www/pkg)
python3 -m http.server 8765 --bind 127.0.0.1 --directory core/playground/www
# open http://127.0.0.1:8765/
```

To run the maintainer's scenarios headless against that page:

```sh
(cd core/playground/driver && npm ci)
node core/playground/driver/scenarios.mjs http://127.0.0.1:8765/
```

Each command has a row in [`doc/toolbox.md`](../../doc/toolbox.md). What
the playground is for, and what it does not prove, is
[`core/doc/architecture/playground.md`](../doc/architecture/playground.md).
