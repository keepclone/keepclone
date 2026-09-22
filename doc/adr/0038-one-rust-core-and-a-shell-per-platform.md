---
id: ADR-0038
kind: decision
title: One Rust core, a DOM shell for the browser and desktop, a Flutter shell for phones
area: client
status: accepted
built: partial
built_note: >-
  The workspace, the crypto suite against one vector set, SQLite on both
  targets and a facade both bindings expose are built (F096); the note
  document and the sync engine behind the facade's account with them; and
  the account's lifecycle — enrol, unlock, passphrase, recovery, devices —
  over the `SecureStore` port a shell fills (F103), beside the `Http` and
  `Clock` the engine already had; and the application API a shell drives
  it through — the list, the editor session, the sync surface with its
  schedule, status, settings, labels and devices, and that lifecycle as
  a command vocabulary over a session with three explicit phases in
  front of it, so one `dispatch` carries the whole path from a server
  address to an open account (F107, F108, F109, T026). Not built:
  search, the DOM shell, the re-plumbed Flutter shell, and the deletion
  of the Dart underside.
decided: 2026-09-16
revised: [2026-09-16, 2026-09-17, 2026-09-20, 2026-09-21, 2026-09-22]
rationale:
  - id: r1
    kind: preference
    owner: user
    claim: >-
      The web client is a web page, not a Flutter canvas, and the desktop
      client is that web page installed. Flutter ships Android and iOS,
      which is what still justifies it. React Native is refused on the
      maintainer's own experience of it.
  - id: r2
    kind: logical
    claim: >-
      Rust is the one core both shells consume natively: a Flutter shell
      through flutter_rust_bridge over FFI, a DOM shell through
      wasm-bindgen. Logic written once is then a property of the build,
      not of a specification two clients are kept in step with.
  - id: r3
    kind: empirical
    claim: >-
      The cut already exists in the Dart client. 58% of its 44,800 lines
      are not presentation, and outside presentation only 16 files import
      Flutter, for ValueNotifier, kIsWeb and ThemeMode. What moves to the
      core is the domain, data, sync, crypto and database layers, and a
      part of what today is called presentation but is state logic.
    evidence: ../design-notes/2026-09-16-one-core-thin-shells.md
  - id: r4
    kind: logical
    claim: >-
      The core exposes application state, not repositories: the state a
      screen draws and the commands it accepts. A list is a projection
      the core hands out in windows, never a list, because a browser
      loads cards as the user scrolls and a phone holds more; layout
      stays in the shell, fed windows in order. What the core holds is
      rule state. A screen's own view state and the platform glue under
      it stay in the shell, in its platform's state library.
  - id: r5
    kind: logical
    claim: >-
      In the browser the core runs in a Web Worker: the origin private
      file system's synchronous access handles exist only there, and the
      passphrase unlock must not block the page. Both need the
      cross-origin isolation headers the web image already sends.
  - id: r6
    kind: preference
    owner: user
    claim: >-
      The DOM shell is React with Vite in TypeScript, a single-page app
      installable as a PWA, with URLs from the first screen. No
      server-side rendering framework, since an offline-first app gains
      nothing from it. Tauri is not built until a native need appears.
  - id: r7
    kind: logical
    claim: >-
      The order is core, then the Flutter shell, then the DOM shell.
      Nothing has shipped and the Dart client does not speak the core's
      wire, so re-plumbing the phone shell is the shortest way back to a
      working app, and it exercises the core through use rather than
      through tests. The core is proven without a shell: the sync engine
      runs live against a backend, including every row of the
      convergence table, and the document is driven in its playground.
      What the Dart client knows about Keep is written down in the
      core's own pages and in its tests, so its underside is deleted
      when the shell is re-plumbed. The phone build chain — the Android
      cross build, the C in `reqwest`'s TLS, the iOS framework — is the
      least proven part of the plan, and its problems are cheaper found
      early. Whichever shell runs first shapes the facade and the other
      may move it; moving a facade is core work with tests behind it,
      redoing a user interface is not.
alternatives:
  - name: Keep Flutter web and make its shell web-shaped
    rejected_because: >-
      A wide layout and URLs are fixable in Flutter; find in page, native
      text selection, password managers, extensions and a multi-megabyte
      canvas load are not, and those are what "not web-like" meant.
  - name: A second client in TypeScript sharing only the specification
    rejected_because: >-
      The sync engine, the outbox gate, the format rungs, the crypto and
      the document format written twice, and a second Argon2, which is
      the trade ADR-0020 refused for sodium.
  - name: A pure-Dart core consumed from TypeScript through dart2js interop
    rejected_because: >-
      Drift streams and cubits across a js_interop boundary, two
      debuggers, and an editor that still has to be written in
      TypeScript; a third thing to maintain for a weaker share.
  - name: Kotlin Multiplatform, one language with the backend
    rejected_because: >-
      It does not bind to Flutter, so the mobile UI would be Compose and
      the browser reached through Kotlin/JS with a weaker SQLite story;
      it shares less with the DOM shell than Rust does.
  - name: React Native for the phones
    rejected_because: the maintainer's experience with it; a preference, recorded.
  - name: One web stack everywhere, wrapped by Capacitor or Tauri on phones
    rejected_because: >-
      A web view is not what a phone's users expect, and it gives up the
      one shell that already exists.
  - name: Tauri for the desktop now
    rejected_because: >-
      A third shell to build and test for a desktop the installed web
      app already serves; it stays the step if a tray, files or a
      keychain are wanted.
  - name: Svelte for the DOM shell
    rejected_because: >-
      Smaller and a good fit for a worker-driven state model, but the
      editor bindings and the agents' fluency favour React; the shell is
      thin enough that this is the smaller decision.
refines:
  - ADR-0009
  - ADR-0010
  - ADR-0020
  - ADR-0021
supersedes:
  - ADR-0022
  - ADR-0037
derives_from:
  - P001
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0038
binds:
  - mobile/lib/**
  - mobile/doc/architecture.md
  - frontend/lib/**
  - frontend/doc/architecture.md
  - frontend/Dockerfile
  - docker-compose.yml
  - doc/architecture/deployment.md
  - core/**
  - mobile/packages/keepclone_core/**
detail:
  - doc/design-notes/2026-09-16-one-core-thin-shells.md
  - core/doc/architecture.md
---

# ADR-0038: One Rust core, a DOM shell for the browser and desktop, a Flutter shell for phones

The client is rebuilt as one Rust core and two shells. The core holds
every rule about notes, labels, settings, keys and sync, the document and
its editing, search, and the SQLite database. The browser gets a
TypeScript shell over the core compiled to wasm, and that page installed
is the desktop client. Android and iOS get a Flutter shell over the core
linked natively. Flutter web and Flutter Linux are dropped.

```text
CD  the shape                                   (dashed: a generated binding)

 browser, and desktop as the installed page      Android, iOS
   DOM shell: React, one editable body as input    Flutter shell: widgets, text fields
   router, PWA, WebCrypto-wrapped origin store     over the body, keychain, pickers, lifecycle
        ┆ postMessage to a Web Worker                    ┆ flutter_rust_bridge
        ▼ wasm-bindgen                                   ▼ .xcframework, .so per ABI
 ┌────────────────────── keepclone-core (Rust) ──────────────────────┐
 │ document · notes · labels · settings · auth · search              │
 │ sync: gateway, engine, outbox, rungs, quarantine, rejoin, blobs   │
 │ crypto: XChaCha20-Poly1305, Argon2id, HKDF, X25519                │
 │ storage: SQLite, rusqlite natively, sqlite-wasm-rs with OPFS      │
 │ ports the shell fills: SecureStore, Clock, Http                   │
 └───────────────────────────────────────────────────────────────────┘
```

## Why

The question was why the web build did not feel like a web page. Half of
it was fixable inside Flutter: a phone layout stretched, no URLs. The
other half is structural to painting into a canvas and does not go away:
Ctrl+F finds nothing, selection and copy are the app's rather than the
browser's, password managers and extensions see a semantics tree, and the
first load is a multi-megabyte runtime. The maintainer wants a web page.

Once the browser is a DOM client, the question becomes what is written
twice, and [P001](../principles/P001-one-core-and-a-shell-per-platform.md)
answers it: pixels and input, nothing else. Dart cannot be that core for a
TypeScript shell without an interop layer that costs more than it shares,
and TypeScript cannot be it for Flutter. Rust is consumed natively by both,
and the Rust ecosystem carries the pieces the core needs: the crypto
primitives ADR-0020 chose, SQLite, an HTTP client that runs on both
targets, and the CRDT
[ADR-0039](0039-a-note-is-a-crdt-document-of-our-own.md) picks.

## Where the boundary sits

The core does not expose repositories with watch streams and leave the
state logic to each shell. It exposes what a screen draws and what a
screen may do: the cards of a list, one editor session, the trash window,
the two-axis sync status, the review of a copy, and the commands each
accepts. A chunk of what the Dart tree calls presentation is state logic
of this kind and moves down. The rule the root `CLAUDE.md` states as a
lint, that presentation carries no business logic, becomes a language
boundary.

**Three kinds of state, not two.** *Rule state* is the core's: which
notes a view holds and in what order, what a card shows, every editor
operation and undo, a remote edit merging in, how a sync status is
classified and when a pass is due. *View state* is the shell's, in its
platform's own state library: selection, an open sheet, a scroll
offset, focus, the text controller, and several core streams combined
into one screen's state — so a Flutter cubit and a React hook each stay
what they are, and what neither may hold is a rule. *Platform glue* is
the shell's as well and is not presentation: the keychain, lifecycle
observers, pickers, the theme, the composition root, and the
hand-written interface in front of the bindings with its fakes. Read
with two kinds only, view state is unplaced, and a criterion drawn from
directories then pushes it into the core, where it becomes a state
container library written a second time.

**A list is a projection.** The core opens a view, reports its size, and
answers for a range of it; it tells the shell which ranges changed. A card
is what a card draws, not the document. The browser asks for the next
window as the user scrolls, the phone asks for more at once, and the
masonry each draws is its own, fed windows in order.

## The browser

The core runs in a Web Worker, and the page talks to it by messages. This
is not a preference: synchronous access handles on the origin private
file system exist only in a worker, and the Argon2 unlock must not block
the page. Both need the isolation headers the web image already sends.
Storage and crypto therefore never touch the main thread, which is what
[ADR-0037](0037-web-is-a-supported-target.md) measured its way around.

What ADR-0037 settled about the browser and this record keeps: web is a
supported target and best-effort by construction; a browser has no
keychain, so the token and keyring sit in origin storage under a WebCrypto
key; a wiped origin is a new device that enrols again; the web client is
an image of its own beside the backend's, joined by two variables and one
allowed origin; a closing tab is held while work is undelivered. What it
drops: drift over sqlite3 wasm, and the unlock on the main thread.

## The phones

The Flutter shell keeps its screens' knowledge and loses its underside:
the Dart domain, data, sync and crypto are deleted when the shell is
re-plumbed. Widget tests fake a hand-written Dart interface in front of
the generated bindings, so the fakes stay fakes. iOS is a target for the
first time; the keychain is a port the shell fills, and the picker is
the shell's own — it hands the core the bytes it picked with the size
its platform decoder measured, so nothing calls back into a shell.

## Toolchains

Rust stable with `cargo-ndk` and the bridge's code generator, the
`wasm32` target with `wasm-bindgen`, Node with Vite, beside `fvm` and
Gradle. All pinned in the repository as
[ADR-0010](0010-toolchains-pinned-in-repo.md) requires, each with a row in
`doc/toolbox.md`. Five toolchains against two is the recurring cost of
this decision; the rewrite is the one-off.

## Cost accepted

The client is restarted. The Dart domain is rewritten in Rust, the
Flutter presentation is re-plumbed and partly emptied, and a DOM shell is
built from nothing. What is carried over: the backend and its wire, which
change only as the sync decisions they carry do
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)), the
design at the repository root, and what the Dart client knows about Keep,
which the core's own pages and tests carry.

## To change

Adding a shell, a Tauri desktop or a second DOM framework, is a matter of
consuming the core and is cheap. Putting a rule into a shell is refused by
P001, not by this record. Replacing the core's language is the decision
over again.

## Relations

Refines [ADR-0009](0009-no-router-until-needed.md): the DOM shell has a
router and URLs from its first screen, which is the trigger that record
named, while the Flutter shell keeps its rule. Refines
[ADR-0010](0010-toolchains-pinned-in-repo.md) with three toolchains to pin.
Refines [ADR-0020](0020-key-management.md): the primitives it chose are now
implemented once in Rust, and its no-isolate finding stops mattering because
the unlock runs in a worker. Refines
[ADR-0021](0021-foreground-sync-and-best-effort-delivery.md): the lifecycle
events it relies on are a port each shell fills.

Supersedes [ADR-0022](0022-features-are-modules.md), whose modules were the
Flutter tree's wiring; the core has crates and the shells have components.
Supersedes [ADR-0037](0037-web-is-a-supported-target.md) as said above,
keeping what a browser cannot hold and dropping how the Flutter build
worked around it.

## Revisions

- **2026-09-22** — This record no longer supersedes
  [ADR-0031](0031-a-card-from-the-core-a-layout-per-shell.md). "Layout
  is a shell's" was the right half of it and the reason it was
  superseded, and it left the other half — what a card shows, which is
  one answer both shells read from the core's `Card` — with no record
  at all. ADR-0031 is rewritten around the cut this record draws rather
  than replaced by it, and rests on it.

- **2026-09-21** — Three ports, not four: the `Lifecycle` port is gone.
  A port is a trait the core calls *out* through, and this one is the
  shell telling the core — so it is a plain-data command,
  `Lifecycle { Foreground | Background | GoingAway }`, and the core
  decides what each of the three means, the flush on the way out
  included. What a browser and a phone do differently is the timer that
  sends it, which was never the core's; `F109` built it, and
  [`application-api.md`](../../core/doc/architecture/application-api.md)
  carries the argument.

- **2026-09-21** — Four ports, not five: the `Image` port is gone. The
  shell measures a picked picture with its platform's decoder and hands
  the numbers in as plain fields on the attach command, so the core
  calls back into no shell for a picture. The platform's decoder is the
  one that knows HEIC and the camera's orientation tag, and a
  message-shaped command has no failing-callback path; `F108` built it,
  and [`attachments.md`](../../core/doc/architecture/attachments.md)
  carries the argument.

- **2026-09-20** — r4 says which state stays in a shell: rule state is
  the core's, view state and platform glue are the shell's. Drawing the
  cut for `F100` found that two kinds leave a screen's own state
  unplaced; the argument is in
  [`2026-09-20-shell-over-the-core-the-cut-and-the-order.md`](../design-notes/2026-09-20-shell-over-the-core-the-cut-and-the-order.md)
  and in
  [`2026-09-20-working-over-the-bridge.md`](../design-notes/2026-09-20-working-over-the-bridge.md),
  which drove one slice across the bridge.

- **2026-09-17** — r7 puts the Flutter shell (`F100`) ahead of the DOM
  shell (`F099`): the phone shell is the shortest way back to an app
  that runs, and its build chain is the least proven part of the plan,
  while the core is proven by `F101`'s and `F098`'s live runs and
  specified by its own pages rather than by the Dart client.

- **2026-09-17** — The core gained its sync engine and the facade an
  account over it (`F101`), speaking ADR-0040's wire at API version 1; the
  Dart client stops syncing until the Flutter
  shell is re-plumbed (`F100`), which r7's order already allows.

- **2026-09-16** — `F096` stood the core up and proved the two claims it
  could sink on. r5 held as written: SQLite runs in a Web Worker over the
  origin private file system through `rusqlite` over `sqlite-wasm-rs`,
  a row survives a worker reload in Firefox and Chromium, and the
  fallback the task allowed — a second storage backend through
  JavaScript interop — was not needed. The crypto suite passes one
  vector set, produced by the Dart client, natively and through both
  bindings. The settled-cost unlock in the worker took about 0.1 s
  against the 3.1 s ADR-0037 measured on the main thread; the number and
  why the two differ are in
  [`0037-web-is-a-supported-target/unlock-measurement.md`](0037-web-is-a-supported-target/unlock-measurement.md).
  `built` moves to `partial`; what is described is in
  [`core/doc/architecture.md`](../../core/doc/architecture.md).
