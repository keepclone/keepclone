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
