# bindings-wasm — the core in a browser worker

```text
src/lib.rs        wasm-bindgen over the facade; camelCase js_name;
                  openStorage(location) is async and installs the VFS
check/worker.js   the reference for how a vector file is driven through
                  a binding, and the storage steps in order
check/index.html  spawns a worker, terminates it, spawns a fresh one
check/check.mjs   serves pkg/, check/ and the vectors with the headers
                  parsed from frontend/nginx.conf; launches the browser
pkg/              wasm-pack's output; ignored
```

## The rule that makes it a slice

**It is meant to be loaded in a dedicated worker and nowhere else.**
Storage rests on OPFS synchronous access handles, which a page's main
thread has not got, and the settled-cost unlock must not hold the page
(ADR-0038 r5). The check page therefore never opens a database itself;
the DOM shell that follows will talk to this module by messages.

## What the check is, and is not

It is the one line that proves the workspace still compiles for
`wasm32-unknown-unknown` and behaves in a real browser: cross-origin
isolated, on the OPFS VFS, migrated, a row surviving a worker reload,
every vector file passed, the unlock timed. It is not a test suite —
it runs by hand, against Firefox and a Playwright-fetched Chromium, and
Safari is recorded as not run — and it is not the shell: `worker.js`
drives the binding the way a shell will, without being one.

## The headers are parsed, never copied

`check.mjs` reads every `add_header` line from `frontend/nginx.conf` and
sends exactly those. A copy would let the check pass with headers the
deployment stopped sending; the done gate greps the script for the
header values and expects nothing.
