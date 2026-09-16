# The passphrase unlock on the web, measured

Taken by `F090` on 2026-09-15, on one Linux machine, in Brave
151.1.93.136, at the settled Argon2id cost: m=64 MiB, t=2, p=1.

| | debug build | release build |
| --- | --- | --- |
| the passphrase stretch | 19.7 s | ~3.1 s |
| longest frame held | 159 ms | 22 ms |
| typical chunk | 68 ms | under 50 ms |
| tasks over 50 ms | 258, 18.1 s of the 19.7 | none |
| main-thread JavaScript | — | 2.2 s of the 3.1 |

**The release figure is the one that ships**, and the one ADR-0037 r6 and
r7 rest on. The debug figure is kept beside it because `flutter run -d
chrome` is a debug build and a number taken there, quoted alone, would be
six times the truth.

The two were taken differently. The debug number came from a stopwatch
around the stretch in the app, logged at `INFO`. The release build writes
no log a browser can show, so its numbers are the browser's own:
`requestAnimationFrame` gaps for the frames held, Chrome's `ScriptDuration`
counter for the JavaScript seconds, and a `longtask` observer that recorded
nothing across the whole unlock. A re-take after a browser or library
update is done the same way, with browser tools on a release build; no
instrument stays in the tree for it.

What the same run found about storage: drift landed on `sharedIndexedDb`
rather than the origin private file system, because OPFS needs either a
shared worker that can spawn a dedicated one or cross-origin isolation,
the `Cross-Origin-Opener-Policy` and `Cross-Origin-Embedder-Policy` pair
that the serving side sets (`F092`). And the browser refused persistent
storage on a fresh profile.

## The same unlock in a Rust worker, measured

Taken by `F096` on 2026-09-16, on the same kind of Linux machine, at the
same settled cost — m=64 MiB, t=2, p=1 — but through the Rust core
(ADR-0038): RustCrypto's `argon2` compiled to `wasm32-unknown-unknown`
with the `1.98.1` toolchain, built by `wasm-pack 0.15.0 --release`
(`wasm-opt` on), and called inside a dedicated Web Worker by
`core/bindings/wasm/check/check.mjs`, which is the check that re-takes it.

| headless, release build | Firefox 153.0.4 | Chromium 153.0.8010.12 |
| --- | --- | --- |
| the passphrase unlock (`unlockMs`) | 135 ms | 108 ms |
| the recovery-code unlock | 138 ms | 111 ms |
| the bare stretch, first call in the worker (`stretchMs`) | 173 ms | 140 ms |
| main thread held | never | never |

The number is `performance.now()` around one call, inside the worker,
on a fresh throwaway profile; `stretchMs` is the first 64 MiB the worker
allocates and carries the memory growth, which is why it sits above the
unlock that follows it. Two runs each moved the figures by under 40 ms.

**The main thread is never held** because the work is a worker's: the
page spawns it, the worker runs the stretch, and the page draws
meanwhile. The frame numbers of the table above have no counterpart
here — there is no frame to hold.

**The 3.1 s above and the 0.1 s here are not the same code.** The first
is `package:cryptography`'s Argon2 compiled by Flutter to JavaScript on
the main thread; this is a native Rust implementation compiled to wasm in
a worker. Moving threads bought the responsiveness; changing the
implementation bought the twenty-fold speed. Neither reopens ADR-0037's
r6 or r7, which ADR-0038 superseded; the figure is recorded beside the
old one because the old one is what the decision rested on.

Safari was not run, as `F090` did not run it either.
