---
id: ADR-0037
kind: decision
title: Web is a supported target, best-effort by construction
area: client
status: accepted
built: partial
built_note: >-
  the app runs in a browser and keeps everything in the origin; the backend
  does not serve the build yet (F092), a closing tab is not held (F091), and
  the wide-screen layout this record puts out of scope is F093
decided: 2026-09-15
revised: [2026-09-15]
rationale:
  - id: r1
    kind: preference
    owner: user
    claim: >-
      Web is a supported target, not a development one. Google Keep is
      used from a browser as much as from a phone, and a client that
      runs on Android and Linux only is not on par with it.
  - id: r2
    kind: logical
    claim: >-
      A browser has no keychain and no filesystem. Everything the client
      keeps lives in the origin, which the browser may evict, and the
      host that serves the client code can serve anything. That ceiling
      is already accepted, so web is best-effort by construction, and a
      wiped origin is a new device that enrols again.
  - id: r3
    kind: logical
    claim: >-
      One storage on web: drift over sqlite3 compiled to wasm, in the
      origin private file system, with attachment bytes as a table in
      the same database. Web holds only what something draws, so the
      cache is small and a second store would add an eviction story for
      nothing.
  - id: r4
    kind: logical
    claim: >-
      The backend serves the web build at its root. A self-hosted
      install is then one URL, the API is same-origin so no CORS policy
      exists, and the trust boundary does not move: the host that serves
      the code is the host that already holds the ciphertext.
  - id: r5
    kind: logical
    claim: >-
      A closing tab gets no exit grace, and `beforeunload` is
      synchronous, so it cannot push. It can block: while work is
      pending or a sync is running, the tab asks before it closes, in
      the browser's own fixed wording, and the ordinary loop delivers
      while the user waits. Mobile browsers skip it; it is a
      desktop-browser answer.
  - id: r6
    kind: empirical
    claim: >-
      There are no isolates on web, and the browser Argon2 path of
      `package:cryptography` yields to the event loop every 500 blocks.
      The unlock therefore keeps the page responsive and only stutters,
      for the length of one chunk, once per device. How long a chunk
      takes in a browser has not been measured.
    evidence: ../design-notes/2026-09-15-web-as-a-supported-target.md
  - id: r7
    kind: preference
    owner: user
    claim: >-
      The passphrase unlock stays on the main thread, chunked, and is
      measured in a browser at the settled cost before the web build is
      called supported. A Web Worker running the same Dart code is the
      named fallback, taken at the threshold the maintainer sets. A
      second Argon2 implementation is not.
alternatives:
  - name: An online-only web client with no local database
    rejected_because: >-
      It is a second client. Everything here rests on the local
      database, and Keep's own web app works offline.
  - name: IndexedDB for attachment bytes beside the drift database
    rejected_because: >-
      A second storage system with its own eviction, for a cache that
      holds only what was drawn.
  - name: A separate static host for the build, with CORS on the API
    rejected_because: >-
      Two things to deploy and a CORS policy to maintain, for a trust
      boundary that is the host's either way.
  - name: A Web Worker for the unlock, now
    rejected_because: >-
      A second compile target in the toolchain for good, taken against
      an unmeasured number on a screen seen once per device. It stays
      the fallback.
  - name: A JavaScript or wasm Argon2 in a worker
    rejected_because: >-
      A dependency from outside the Dart toolchain, pinned by hand, and
      a second implementation of the same primitive to keep in step,
      which is the trade ADR-0020 refused for sodium.
  - name: sendBeacon or a service worker for the exit push
    rejected_because: >-
      A beacon's response is unreadable and the outbox retires a row only
      on the ack, so every row would stay queued. A service worker would
      be a second outbox in another runtime, for a window the
      confirmation already covers.
refines:
  - ADR-0008
  - ADR-0014
  - ADR-0020
  - ADR-0021
depends_on:
  - ADR-0020#r5
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0037
binds:
  - frontend/lib/database/app_database.dart
  - frontend/lib/main.dart
  - frontend/lib/sync/domain/blob_bytes.dart
  - frontend/lib/core/crypto/crypto_suite.dart
  - frontend/lib/core/lifecycle/**
  - frontend/web/**
  - doc/security.md
---

# ADR-0037: Web is a supported target, best-effort by construction

The app runs in a browser, and that build is supported: it enrols, unlocks,
edits offline, syncs and shows attachments, the way the Android and Linux
builds do. What a browser cannot give it, it does without, and this record
says what that is so nobody reads parity into it.

## Why

Google Keep is used from a browser as much as from a phone, and a
self-hosted alternative that runs on Android and Linux only is not one.
Until now no document said whether web was a target: `prototype.md` called
it scaffolded, `security.md` called the hostile-host case fatal, and
ADR-0020 called it best-effort in a caveat. The code had already decided in
one place, by fetching attachments on demand under `kIsWeb` (ADR-0014 r13),
and in another it could not compile for a browser at all.

## What a browser cannot hold, and what follows

**No keychain.** The token and the keyring sit in origin storage under a
WebCrypto key, which is where `flutter_secure_storage` puts them on the
web. ADR-0008 wanted the keychain for the token, and this is the web's
ceiling for that decision rather than a new one: a host that serves the
client can exfiltrate the key whatever the storage, and `security.md`
already calls that fatal. On a self-hosted install that host is the user.

**No filesystem, and storage that can be evicted.** The database is drift
over sqlite3 compiled to wasm, in the origin private file system with the
IndexedDB fallback drift provides, and attachment bytes are a table in that
database rather than files. The web build keeps only what something draws
(ADR-0014 r13), so the cache is small and one storage is enough. The app
asks the browser for persistent storage and accepts the answer. **A wiped
origin is a new device**: it enrols with an API key and opens the account
with the passphrase or the recovery kit, exactly as a new phone does. The
five-second flush keeps the unsynced window small, and nothing better
exists on a browser.

**No exit grace.** ADR-0021 left the web's exit to this record. A closing
tab gets no `hidden` worth waiting on, and `beforeunload` is synchronous,
so no push can complete inside it. What it can do is block: while work is
pending or a sync is running, the tab asks before it closes. The predicate
is *pending or syncing*, not *syncing*, because offline nothing runs and
the edit is still undelivered. The wording is the browser's own, fixed
since 2016, and it is not quite true here, since the change is saved
locally and merely undelivered; there is nowhere to put a better one. The
sync indicator (ADR-0032) is what makes the block fair, because it shows
the reason. It fires only after the user has interacted with the page and
unreliably on mobile browsers, which is accepted.

**No isolates.** ADR-0020 r5 pinned Argon2id's parallelism to 1 because the
library runs lanes on spawned isolates, and web has none. This record rests
on that finding: on the web the library takes its no-ffi path, which spawns
nothing and yields to the event loop every 500 blocks. The unlock is
therefore not a frozen page but a stuttering one, for the length of one
chunk at a time, on a screen seen once per device. The unlock stays on the
main thread, and the first web build measures it at the settled cost. If
the stutter is past what the maintainer accepts, the fallback is a Web
Worker running the same Dart code through the same port, compiled by the
same SDK. What is refused either way is a second Argon2 implementation, for
the reason ADR-0020 refused sodium.

## Who serves it

The backend serves the web build at its root. A self-hosted install is one
URL, the API is same-origin so there is no CORS policy to write or get
wrong, and the trust boundary is where it already was: the host that holds
the ciphertext is the host that serves the code. A wasm build of the client
would need cross-origin isolation headers, and serving the build ourselves
is what makes those ours to set.

## What supported does not mean

A phone layout in a browser window. Keep on a wide screen fills the width
with fixed-width columns, offers a list view, keeps a rail on the left and
opens a note over the grid. That is a wide-screen question, and Linux
desktop has it today as much as web will; it is product work of its own
and this record does not settle its shape.

## To change

Making web a development target again costs nothing in code and reverses
r1, which is the maintainer's. Adding a second storage, a separate static
host or a worker is a revision of the matching claim above, at the cost its
alternative names.

## Relations

Refines ADR-0008 by stating the web's ceiling for the keychain, ADR-0014 by
placing the on-demand bytes it already decided, ADR-0020 by turning its web
caveat into a decision, and ADR-0021 by answering the exit question it left
here. Depends on ADR-0020 r5: the no-isolate finding is why the unlock is
chunked rather than parallel, and a library that gained isolates on the web
would reopen r6.

## Revisions

- **2026-09-15** — `F090` built the browser half: the executor and the
  attachment bytes are handed in by the composition root, the database is
  drift over sqlite3 wasm in the origin, and `built` moves from `none` to
  `partial`. Nothing above is edited. What that run measured, on one Linux
  machine at m=64 MiB, t=2, p=1, in Brave 151.1.93.136:

  | | debug build | release build |
  | --- | --- | --- |
  | the passphrase stretch | 19.7 s | ~3.1 s |
  | longest frame held | 159 ms | 22 ms |
  | typical chunk | 68 ms | under the 50 ms threshold |
  | tasks over 50 ms | 258, 18.1 s of the 19.7 | none |

  **The release figure is the one r7 asks for**, and the debug figure is
  beside it only because the debug run is what produced the app's own
  measurement and would otherwise be quoted alone. The two are read
  differently: the debug number comes from a `Stopwatch` in
  `KeyringVault`, logged at `INFO`; the release build writes no log a
  browser can show, so its numbers are the browser's own —
  `requestAnimationFrame` gaps for the frames, Chrome's `ScriptDuration`
  counter for the 2.2 s of main-thread JavaScript inside those 3.1 s.

  So r6 holds, and more comfortably than it claimed: on the build that
  ships, the unlock does not stutter at all — no frame in it is held longer
  than a frame the notes list itself drops — and the page is simply busy
  for about three seconds, once per device. What r6 left unmeasured is now
  measured. **The threshold in r7 is still the maintainer's to state**, and
  the worker is not built: this is the number to state it against.

  Two things the run found that this record did not anticipate. Drift
  landed on `sharedIndexedDb` rather than the origin private file system,
  because OPFS needs either a shared worker that can spawn a dedicated one
  (Firefox only) or cross-origin isolation, which is the `Cross-Origin-
  Opener-Policy` / `Cross-Origin-Embedder-Policy` pair that F092 would be
  the one to set — so *who serves it* decides the storage as well as the
  URL. And the browser **refused** persistent storage on a fresh profile,
  which is r2's case working as written: the origin can be evicted and a
  wiped one enrols again.

- **2026-09-15** — The maintainer read the release figure and accepted it:
  about three seconds with no frame held, once per device, is the unlock
  the web build ships. That states r7's threshold by example, the Web
  Worker fallback stays unbuilt, and no task carries it. A browser or a
  library that moved the number past that would reopen r7, not r6.
