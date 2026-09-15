# Web as a supported target: what a browser can and cannot hold

- **Area**: client
- **Date**: 2026-09-15
- **Occasion**: the maintainer asking that web be supported, because a
  Keep alternative without it is not one; `U006` had carried the question
  since August without a position

## The question

Whether web is a target, and if it is, what the tree has to become for a
browser to run it: storage, the keychain that is not there, who serves the
build, the tab that closes with no grace, and an Argon2 unlock on a
platform without isolates.

## What is there now

Read from the code rather than from the registry, because the seams are
below slice level.

```text
CD  the composition root, and where dart:io enters
main.dart
  |-- AppDatabase(executor)        executor resolved inside app_database.dart:
  |                                NativeDatabase on a path_provider file
  |-- BlobBytes (port)             FileBlobBytes(directory), one file per hash
  |-- SecureSessionStore           flutter_secure_storage: compiles on web
  |-- SecureKeyringStore           same
  |-- CryptoSuite                  XChaCha20, Argon2id p=1, HKDF, X25519: pure Dart
  |-- http client                  BrowserClient on web; CORS unless same-origin
  '-- exit push                    `hidden` (F039); a closing tab gives nothing
```

Two seams carry every `dart:io` import: the database executor and the blob
bytes. Both are ports already. The notes list has a masonry, but its column
count is a user toggle of one or two, not a function of width. Attachments
already branch on `kIsWeb` and fetch on demand. No toolbox row builds web,
so a web-only compile break is invisible.

## What a browser cannot do

```yaml
keychain:   none. Origin storage under a WebCrypto key; a hostile host is fatal anyway
filesystem: none. OPFS or IndexedDB, and the browser may evict either
exit grace: none. beforeunload is synchronous; it can warn, not push
isolates:   none, under dart2js or dart2wasm; compute() is the main thread
```

## The forks

**Storage.** Drift over sqlite3 wasm in OPFS, with blob bytes as a table in
the same database, against IndexedDB beside it, against no local database
at all. One storage won: the web cache holds only what was drawn, and a
second store is a second eviction story.

**Who serves the build.** The backend at its root, against a static host
with CORS on the API. Same origin won: one URL for a self-hoster, and the
trust boundary is the host's either way.

**Eviction.** Ask for persistent storage; a wiped origin is a new device.
The five-second flush bounds what is lost.

**The tab that closes.** Block on *pending or syncing*, in the browser's
fixed wording, on the strength of the sync indicator that shows why.
`sendBeacon` cannot read the ack the outbox needs; a service worker is a
second outbox.

**The wide screen.** A product question, and a desktop one as much as a
web one. Taken out of the web record and into a task of its own.

**The unlock.** The maintainer asked whether a Web Worker could keep the UI
from blocking. Reading the library answered half of it first.

```text
SD  passphrase unlock on web, as the tree stands
PassphraseScreen   KeyringVault   CryptoSuite   Argon2id(no-ffi)   browser event loop
      |                |              |               |                    |
      |- unlock ------>|              |               |                    |
      |                |- stretch --->|               |                    |
      |                |              |- deriveKey -->|                    |
      |                |              |               | loop ~262 chunks   |
      |                |              |               | [500 blocks, main thread]
      |                |              |               |- delayed(1µs) ---->|  setTimeout, clamped
      |                |              |               |<- frame, input ----|  the spinner paints
      |                |              |<- - 32 bytes -|                    |
      |<- - keyring - -|              |               |                    |
```

`package:cryptography` selects its Argon2 implementation by
`dart.library.ffi`. Without ffi there is no isolate code, and each segment
awaits a one-microsecond `Future.delayed` every 500 blocks. At m=64 MiB,
t=2 that is 65536 blocks twice, about 262 yields, each a timer the browser
clamps to four milliseconds once nested. So the page is responsive and the
unlock stutters for the length of one chunk; how long a chunk takes in a
browser is unmeasured. The `testWidgets` trap in
`frontend/doc/architecture/testing.md` is the same timers seen from a fake
clock.

Options, as variants of the picture:

- **A.** Main thread, chunked, as it stands. Stutters once per device.
- **B.** A Web Worker running the same Dart code: a second entry point
  compiled with `dart compile js` into `web/argon2_worker.js`, reached
  through the existing `stretchPassphrase` port on web. No stutter, no
  clamped timers; a compile target and a toolbox row for good, and an
  implementation only the browser check exercises.
- **C.** A JavaScript or wasm Argon2 in a worker. Fastest, bit-compatible,
  and a second implementation of the same primitive from outside the
  toolchain: the sodium trade again.
- **D.** Threads in a wasm build. Not available.

The crossing was named: a worker's cost to the toolchain was offered as a
reason to accept a stutter on a once-per-device screen. The maintainer took
A, measured, with B as the fallback at a threshold that is theirs.

## Outcome

```yaml
decisions:
  - web is a supported target, best-effort by construction — ADR-0037
  - one storage on web: drift over sqlite3 wasm in OPFS, blobs a table in it
  - the backend serves the build at its root; same origin, no CORS
  - a wiped origin is a new device; persistent storage is asked for
  - a closing tab is held while work is pending or a sync is running
  - the unlock stays on the main thread, chunked and measured; a worker
    running the same Dart code is the fallback, a second Argon2 is not
  - the wide-screen layout is product work of its own, for desktop and web

adr_revisions:
  - ADR-0008 — the web's ceiling for the keychain, stated
  - ADR-0020 — the web caveat is now a decision
  - ADR-0021 — the exit question it left to U006 is answered

tasks:
  - F090  run the app in a browser, with its storage in the origin;
          the measurement, and the worker if it fails the threshold   v2
  - F091  hold a closing tab while work is undelivered                 v2
  - F092  serve the web build from the backend                         v2
  - F093  lay the notes out for a wide screen, the way Keep does       v4
  - U006  deprecated in favour of the four

still_open:
  - the unlock's measured chunk length and total in Chrome, Firefox and
    Safari at the settled cost; F090 takes it. The threshold at which the
    stutter is refused is the maintainer's and is not yet stated
  - which drift storage implementation each browser lands on, and whether
    Safari's OPFS is one of them
  - whether the client compiles to wasm or JavaScript; wasm needs
    cross-origin isolation headers, which F092 would set
  - what F093 takes from Keep: the rail, the list toggle, the inline
    composer, the note opened over the grid. Product call, not yet asked
  - a mobile browser: the close blocker does not fire there and the
    storage is more readily evicted; supported on the same terms or not
    at all is not decided
```
