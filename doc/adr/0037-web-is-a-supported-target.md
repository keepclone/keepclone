---
id: ADR-0037
kind: decision
title: Web is a supported target, best-effort by construction
area: client
status: superseded
built: partial
built_note: >-
  the app runs in a browser, keeps everything in the origin and holds a
  closing tab while work is undelivered; the wide-screen layout this
  record puts out of scope is F093
decided: 2026-09-15
revised: [2026-09-15, 2026-09-16, 2026-09-16]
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
      origin private file system where the page is cross-origin isolated
      and in IndexedDB where it is not, with attachment bytes as a table
      in the same database. Web holds only what something draws, so the
      cache is small and a second store would add an eviction story for
      nothing.
  - id: r4
    kind: preference
    owner: user
    claim: >-
      The web client is an image of its own beside the backend's, in one
      compose stack on two ports, and the backend knows nothing of it.
      Each side learns the other from one environment variable: the
      client the backend's URL, the backend the one origin it allows.
      Behind a reverse proxy both layouts work, two subdomains or one
      domain with a path prefix.
  - id: r5
    kind: logical
    claim: >-
      A closing tab gets no exit grace, and `beforeunload` is
      synchronous, so it cannot push. It can block: while this device
      holds an edit the server has not got, buffered, queued or being
      uploaded, or a picture whose bytes have not gone up, the tab asks
      before it closes, in the browser's own fixed wording. A download alone does not hold it, since a pull
      cut short loses nothing, and neither does a row the server has
      refused for good, since staying would deliver nothing. Nothing is
      delivered while the question is up, since the browser blocks the
      page for it; the loop delivers the moment the user stays. Mobile
      browsers skip it; it is a desktop-browser answer.
  - id: r6
    kind: empirical
    claim: >-
      There are no isolates on web, and the browser Argon2 path of
      `package:cryptography` yields to the event loop every 500 blocks.
      The unlock therefore keeps the page responsive. Measured on the
      release build at the settled cost: about three seconds busy with
      no frame held longer than 22 ms, once per device. The debug build
      is six times slower and is not the shipped figure.
    evidence: 0037-web-is-a-supported-target/unlock-measurement.md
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
  - name: The backend serves the web build at its root
    rejected_because: >-
      Built once (F092) and taken out: it threads a client's file list
      through the security chain and the version filter, and makes the
      backend image build the client, so a backend-only developer builds
      a Flutter SDK. One origin bought only the absence of a CORS block,
      which is configuration, while the coupling was code.
  - name: A wildcard CORS origin
    rejected_because: >-
      Costs no security here, since the token is a bearer any client
      sends by hand, but the maintainer prefers the one origin named,
      and the variable that names it is the same shape as the one the
      client needs anyway.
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
  - frontend/Dockerfile
  - frontend/lib/core/network/api_client.dart
  - docker-compose.yml
  - backend/src/main/kotlin/com/keepclone/backend/config/SecurityConfig.kt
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
over sqlite3 compiled to wasm, in the origin private file system where the
page is cross-origin isolated and in IndexedDB where it is not, with the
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
so no push can complete inside it. What it can do is block: while this
device holds an edit the server has not got, the tab asks before it
closes. The predicate is *undelivered*, not *syncing*, because offline
nothing runs and the edit is still undelivered; it counts an edit still
buffered before its snapshot is taken, a queued row the loop can deliver,
and an upload in flight. A download alone does not count, since a pull
cut short loses nothing, and neither does a row the server has refused
for good, since staying would deliver nothing. The wording is the browser's own, fixed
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

The web client is an image of its own, built from `frontend/` with the
SDK `.fvmrc` pins and served by nginx, beside the backend image in one
compose stack at the repository root, on two ports the compose file takes
from variables. The backend knows nothing of it: no client path reaches
the security chain or the version filter, and the backend image builds no
Flutter SDK. Two environment variables join the two: the web image writes
the backend's URL into a `config.json` the client reads at startup to
prefill its server field, and the backend allows exactly the web client's
origin in its CORS policy. A cross-origin call is preflighted once per URL
and cached, which the five-second loop never notices. The isolation and
cache headers are nginx's to set, so the origin private file system stays.

Behind a reverse proxy, two subdomains work with the two variables set to
them, and one domain with a path prefix works because the proxy makes the
two one origin; the client joins its paths onto the server URL's base path
rather than replacing it, so a prefix survives.

This reverses what F092 built, by the maintainer's call, and the
alternative below says what it cost.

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

- **2026-09-16** — Superseded by
  [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md), which keeps
  r1, r2, r4 and r5 — web supported and best-effort, no keychain and a
  wiped origin is a new device, an image of its own beside the backend
  joined by two variables and one origin, a held tab — and drops r3, r6 and
  r7: the storage is SQLite in the Rust core, in a Web Worker, and the
  unlock runs there too, so nothing is chunked on the main thread and no
  fallback is owed. The measurement stays as evidence of what the Flutter
  build did. The web client is a web page rather than a Flutter canvas,
  which is the half of "supported" this record put out of scope.

- **2026-09-15** — `F090` built the browser half: the executor and the
  attachment bytes are handed in by the composition root, the database is
  drift over sqlite3 wasm in the origin, and `built` moves from `none` to
  `partial`. Nothing above is edited. What that run measured, and
  how, is in
  `0037-web-is-a-supported-target/unlock-measurement.md`, which r6 now
  names as its evidence.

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

- **2026-09-15** — `F091` built the exit r5 describes: one `beforeunload`
  listener in the browser half of `core/lifecycle/`, asked through
  `SyncModule.hasUndeliveredWork()` — an edit still buffered or being
  written down, a queued row no fault is holding, or bytes already on
  their way up. `built` stays `partial`: F092 and F093 are still out. r5
  and the exit paragraph are reworded the same day to the predicate as
  built, and `built_note` drops its clause. Bytes whose note has already
  gone are outside it, and `F094` carries that.

  One thing the browser run found that r5 does not say: **nothing is
  delivered while the confirmation is up.** Chromium blocks the page's
  main thread for as long as the dialog shows — over one held open for
  9 s, a 50 ms ticker recorded a single 9.1 s gap and no request reached
  the server — so "the ordinary loop delivers while the user waits"
  describes what happens once the user has stayed, not the question
  itself. Nothing rests on the difference: the edit is durable before the
  tab is asked anything, and a user who leaves anyway finds it queued on
  the next visit. r5 is reworded to say so, the same day; the
  behaviour is written out in
  `frontend/doc/architecture/outbox.md`.

- **2026-09-15** — r4 reversed, the same day: the backend serving the
  build coupled its security chain and version filter to a client's file
  list and made a backend-only developer build a Flutter SDK, and the
  maintainer would rather deploy two plain images. r4 is now their
  preference for that, the rejected alternative records what the
  serving cost, and `F095` takes F092's backend half out again, adds the
  web image, the root compose file, the two variables and the CORS
  policy, and joins client paths onto a base path so a prefix survives.
  `built_note` says what is built until it lands.

- **2026-09-15** — `F092` built the serving half of r4 as it then read. The image builds
  the client in a stage of its own with the SDK `frontend/.fvmrc` names
  and copies it into the runtime image; the server hands it out at its
  root, past one list of paths that both the security chain and the
  version floor read; the API is same-origin, and no CORS policy exists
  anywhere in the codebase. The enrolment screen on the web offers the
  origin the page came from, so one URL is what a self-hoster actually
  types. `built` stays `partial`: the wide-screen layout this record puts
  out of scope is F093.

  **r3 is reached.** The chain sends `Cross-Origin-Opener-Policy:
  same-origin` and `Cross-Origin-Embedder-Policy: require-corp`, and on
  the served origin drift opens the origin private file system rather
  than the `sharedIndexedDb` the F090 entry above recorded — measured on
  two fresh browser profiles against a stack of this branch: OPFS holds
  `drift_db`, a 312 KiB SQLite file, and IndexedDB holds nothing but
  drift's own `drift_mock_db` probe. *Who serves it* decided the storage,
  as that entry said it would, and the answer is now the one r3 names.

  Isolation costs the build one flag. `--no-web-resources-cdn` is what
  keeps CanvasKit in the origin; without it the page fetches it from
  gstatic, which `require-corp` blocks and a private network cannot reach
  in the first place.

  `doc/security.md` needed nothing. "Serve modified client code (web) —
  fatal" is already its row for a host that serves the code, and this
  puts the code on the host that already holds the ciphertext, which is
  r4's own argument rather than a new exposure.

- **2026-09-16** — The bytes r5's exit could not see are in it now (task
  `F094`).

  The 2026-09-15 entry above handed attachment bytes to `F094`, saying a
  picture whose note had already gone was outside the question. That is no
  longer true: the status carries a fact of its own for a picture this
  device still holds the only copy of, and
  `SyncModule.hasUndeliveredWork()` reads it with the rest
  ([ADR-0032](0032-what-the-app-says-about-sync.md), 2026-09-16). So the
  indefinite case — attach online, lose the link, close the tab — now asks.

  r5 and the exit paragraph still say "an edit", which is narrower than
  what the code asks; rewording a claim is the maintainer's, and nothing
  here edits one.
