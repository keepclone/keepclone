# One core, thin shells: a web page, a Rust core, and a note that merges

- **Area**: client
- **Date**: 2026-09-16
- **Occasion**: the maintainer asking why the web build does not feel like
  a web page, whether the web client should be built on another stack,
  and how to keep domain logic, models and storage from being written
  twice. Nothing has shipped; the client is still being worked out.

## The question

Four questions, asked in sequence and answered in one frame:

1. Which stack for a web client that behaves like a web page?
2. What is shared across platforms, and how, so that only the UI is
   written more than once?
3. With the core rewritten anyway, should sync be a CRDT?
4. If it is: history, undo, snapshots or changes on the wire, and a
   history view for the user.

## What is there now

Read from the code, since the seams are below slice level. Line counts
are `lib/` without `_gen/`.

```text
CD  the Dart client by layer, and what each layer imports

 ┌──────────────────────────────────────────────────────────────┐
 │ presentation                                     ~18.8k  42% │  flutter/material, appflowy_editor
 │  notes 15.2k · auth 1.9k · sync 1.3k · settings 0.3k         │
 └──────────────┬───────────────────────────────────────────────┘
                │ context.read<Cubit/Service>
 ┌──────────────▼───────────────────────────────────────────────┐
 │ domain                                           ~16.7k  37% │  pure Dart, except 5 files:
 │  sync 8.1k · notes 6.4k · auth 1.6k · settings 0.6k          │   foundation.dart (ValueNotifier, kIsWeb)
 ├──────────────────────────────────────────────────────────────┤   ThemeMode in settings
 │ data                                              ~4.8k  11% │  drift, http, json_serializable
 ├──────────────────────────────────────────────────────────────┤
 │ core · database · app · modules                   ~4.5k  10% │  crypto (pure Dart), theme, lifecycle,
 └──────────────────────────────────────────────────────────────┘   flutter_secure_storage, path_provider
          │ ports already there: DatabaseExecutor, BlobBytes, SecureStore, http.Client, stretchPassphrase
          ▼
   platform_storage_native.dart / platform_storage_web.dart      the only fork per platform today
```

Three facts from the drawing carried the session. 58% of the client is
not UI and imports Flutter in 16 files, for `ValueNotifier`, `kIsWeb` and
`ThemeMode`; the cut exists, unenforced. The note body is AppFlowy's
document JSON ([ADR-0006](../adr/0006-appflowy-editor-stays.md)), a
package's format with no block identity in it. And the crypto is
deliberately one implementation
([ADR-0020](../adr/0020-key-management.md),
[ADR-0037](../adr/0037-web-is-a-supported-target.md)).

## What "not web-like" meant

Split before any option, because half of it is fixable in Flutter and
half is structural to painting into a canvas:

```yaml
fixable_in_flutter:
  - a phone layout stretched: rail, width-driven columns, a note over the grid   # F093
  - no URLs; browser back does nothing useful                                     # ADR-0009's trigger
  - hover, cursor, density, scrollbars, keyboard shortcuts
structural_to_canvas:
  - Ctrl+F finds no note text
  - selection and copy are the app's, not the browser's
  - right-click, link hover, "open in new tab" re-implemented, never native
  - password managers and extensions see a semantics tree, not a DOM
  - a multi-megabyte runtime on first load; no HTML renderer remains
  - screen readers through a generated semantics tree
```

The maintainer wanted the second list. That decided the web client is a
DOM client, and turned the question into what is written twice.

## Fork 1: the stack

Four variants of the drawing:

- **A. Flutter everywhere, web-shaped shell.** F093 plus a router. Nothing
  twice; the structural list stays.
- **B. A second client in TypeScript sharing the spec.** Wire, encryption
  and document docs as the shared artefact, a conformance suite to keep
  two cores honest. Roughly the 26k non-UI lines again, a second crypto,
  a second editor bound to a Flutter package's format.
- **C. A pure-Dart core, shells on top.** Cheap to carve out; C1 is A with
  the boundary made physical; C2, TypeScript over dart2js interop, shares
  the engine at the cost of a third thing to maintain and still no editor.
- **D. One web stack everywhere.** A rewrite, and a web view on phones.

None of these puts one core under both a DOM and a Flutter shell. Rust
does: `flutter_rust_bridge` over FFI on phones, `wasm-bindgen` in the
browser. The maintainer proposed it; the argument confirmed it is the one
shape where "written once" is a property of the build rather than of a
spec kept in step. Kotlin Multiplatform was named and refused (does not
bind to Flutter; weaker in the browser), React Native refused on
experience, Tauri deferred until a native need appears.

Two of the maintainer's inputs reshaped the target more than the Rust
question did: nothing has shipped, so there is no freeze to avoid and the
Dart client becomes the core's specification; and with a DOM client,
desktop is that page installed, so Flutter ships Android and iOS only.

```text
CD  deployment, after                                   (dashed = generated binding)

 browser ─────────────┐    desktop = the same web app, installed as a PWA
   web UI (TS)        │
   ProseMirror view   │
        ┆ postMessage │
   Web Worker         │
     core.wasm ───────┤ wasm-bindgen
     SQLite + OPFS    │
                      ▼
            ┌──────────────── keepclone-core (Rust) ────────────────┐
            │ document   model, ops, undo, checklist, serialization  │
            │ notes · labels · settings · auth · search (FTS5)       │
            │ sync       gateway, engine, outbox, quarantine, rungs, │
            │            rejoin, attachments                         │
            │ crypto     XChaCha20-Poly1305, Argon2id, HKDF, X25519  │
            │ storage    SQLite: rusqlite native, sqlite-wasm-rs web │
            │ ports      SecureStore, Clock, Http, Lifecycle, Image  │
            └──────────────────────────────┬─────────────────────────┘
                                           ┆ flutter_rust_bridge
 Flutter ── Android, iOS ──────────────────┘
```

## Fork 2: where the boundary sits

```yaml
option_1_repository_api:    core exposes CRUD and watch streams; shells keep cubits,
                            EditorSession, conflict review, sync-status axes; ~60% shared
option_2_application_api:   core exposes what a screen draws and the commands it accepts;
                            shells keep layout, gestures, theming, the editor's input layer;
                            a chunk of today's "presentation" turns out to be state and moves down
```

Option 2, taken. It is where "presentation carries no business logic"
stops being a lint. The maintainer added that a browser loads cards as
the user scrolls where a phone holds more, which fixed the list API as a
projection handed out in windows:

```text
SD  scrolling the notes grid in the browser

  web UI            worker: core                     SQLite
    |-- open(view: Notes, sort) ->|                    |
    |<- - projection p, size 412 -|                    |
    |-- slice(p, 0..40) --------->|-- SELECT ... LIMIT |
    |<- - 40 NoteCards - - - - - -|<- - - - - - - - - -|
    |   ...user scrolls near 30   |                    |
    |-- slice(p, 40..80) -------->|                    |
    |                             |<- pull applied a note
    |<- - changed(p, 12..13) - - -|                    |
    |-- slice(p, 12..13) -------->|                    |
```

Layout stays per shell: the DOM's masonry over the window, and Flutter's
predicted-height masonry ([ADR-0031](../adr/0031-a-card-from-the-core-a-layout-per-shell.md))
fed windows in order, which is all sequential packing needs.

## Fork 3: the editor

The maintainer does not need AppFlowy and would accept an editor backend
in Rust. Keep's range is one rich-text run with two headings and three
marks, or a checklist with one indent level, and the title is one line of
plain text. Small enough for a backend that owns every operation.

```yaml
document_model:            # both options share this
  blocks: [paragraph, heading1, heading2, list_item(indent 0|1), check_item(checked, indent 0|1)]
  inline: text runs with {bold, italic, underline}
  title:  plain text, one line
option_a_backend_owns_editing:        # taken
  core:    every op, selection mapping, undo/redo, "backspace undoes the auto marker"
  web:     ProseMirror as the input layer only; transactions map to core ops
  flutter: a column of block widgets over the model, as Keep's Android editor is built
  cost:    two models on web kept in step by a small mapping; one editing logic
option_b_per_shell_editors:
  core:    the model, validation, serialization; no interactive ops
  cost:    editing rules written twice; two editors drift in what they accept
```

The crossing was named: option a was recommended on architecture
grounds and constrains the product, since a shell cannot have a behaviour
the core cannot express. For Keep's range that is cheap. What no option
shares is the input layer; contenteditable, composition and soft
keyboards stay per shell whatever the backend does.

The web stack: React with Vite in TypeScript, an SPA installable as a
PWA, a router from day one; Svelte second. The shell is thin, so the
editor library and the worker plumbing matter more than the framework.

## Fork 4: a CRDT, now

The [2026-09-07 assessment](2026-09-07-crdt-assessment.md) said no under
its scope and named its costs. The rewrite removes three of four:

```yaml
sep_7_costs:
  no_stable_block_ids:      gone; a model we define carries them from day one
  rust_per_platform:        gone; it is now the architecture
  editor_binding_4_8_weeks: collapses; the editor backend's ops are the CRDT's ops
  tombstones_vs_ADR_0016:   still there; answered in fork 5
sep_7_undercounted:
  the same note open in a laptop tab and on a phone is ordinary single-user use,
  and ADR-0030 holds the editor for it; that is the frequent case
```

The strongest argument was not the merge but timing: a CRDT is the
document, not a layer over one, and the document was about to be
designed. Later means a second editor backend and a migration of shipped
data. From the user's side:

| what happens | A snapshots, keep-both | B block merge | C CRDT document |
|---|---|---|---|
| pin on the phone while typing on the laptop | conflict copy | merges | merges |
| two lines added on one, another line edited on the other, offline | conflict copy | merges | merges |
| the same line edited on both, offline | conflict copy | conflict copy | merges |
| the note open on both, one types, the other watches | editor held until closed | other lines live, that line held | live, as Keep |
| the checklist reordered on both | conflict copy | last drag wins | both moves kept |
| sharing later (F032) | invite plus keep-both | invite plus block merge | real collaboration |

Keep does the C column. C was recommended, behind a `Document` trait so
the crate is swappable, with Loro pinned (rich text with marks, a movable
list whose concurrent moves converge, shallow snapshots, timestamps,
wasm-first) and yrs as the fallback (mature, but a move duplicates under
concurrency, no timestamps, gc off to keep history). The maintainer
confirmed C. `prototype.md`'s exclusion of collaborative editing was set
aside as an early draft.

## Fork 5: history, undo, and the wire

**History and undo.** A CRDT document carries every operation by peer and
time and renders any past version locally, to a compaction horizon.
Undo is local undo: this device's last operation reverted, another
device's edits in between left alone, per session, as Keep's is.
Restoring an old version is a forward edit and merges.

**Snapshots or changes.** Full state per push grows with edit count and
is re-sent every five seconds, and ADR-0016 would retain each. Changes
with checkpoints were taken: the payload is the encrypted delta since
the last push, and every so often the full state, marked by one
plaintext `kind` the server reads to answer a fetch with one checkpoint
and its tail and to compact behind it.

```text
SD  push and pull with deltas; no compare-and-swap needed

  phone core                 server                     laptop core
    |-- push(delta d1) ------>| append 42                |
    |                         |<------- push(delta d2) --| append 43; nothing refused
    |-- pull(cursor 41) ----->|                          |
    |<- - [42, 43] - - - - - -|                          |
    | import d2: commutes     |                          |
    |                         |<------- pull(cursor 41) -|
    |                         |- - [42, 43] - - - - - - >| import d1: same state
```

**The retention tension**, open since September 7, resolved in two
moves: retention for notes shrinks to a recovery window because a CRDT
loses no write, and the client compacts before a horizon, ninety days by
default, with a device behind the horizon forking into the keep-both
path that already exists. One number, one rule, one test.

**Padding.** Deltas leak the shape of an edit where snapshots leaked only
the note's length: a checkbox tick is one constant length. The cost was
asked and answered: a 512-byte floor and Padmé above it costs about
100 bytes a second while typing, at most 12% on a checkpoint, twenty
lines and a conformance vector. Taken for every note payload.

## Outcome

```yaml
principle:
  - P001  the client is one core and a shell per platform; only pixels and input are written twice

decisions:
  - ADR-0038  one Rust core; a DOM shell (React, Vite, PWA) for browser and desktop; a Flutter
              shell for Android and iOS; the core in a Web Worker; the list a windowed projection;
              order core → web → Flutter with the Dart client as the spec
  - ADR-0039  a note is a CRDT document of our own; the core is its editor; Loro behind a
              Document trait, yrs the fallback; checklists a block kind; the title plain text
  - ADR-0040  notes sync as encrypted deltas with checkpoints on the unchanged blind log; no CAS
              for notes; keep-both as the horizon fallback; retention a window; history in the doc
  - ADR-0041  note payloads padded to a 512-byte floor and Padmé above it

superseded:
  - ADR-0002 snapshots, ADR-0006 AppFlowy, ADR-0007 checklists as a view, ADR-0011 one snapshot
    per note, ADR-0022 features are modules, ADR-0030 the held version, ADR-0031 the list's
    own layout, ADR-0037 web as a Flutter target (its browser facts carried into ADR-0038)
revised:
  - ADR-0009, ADR-0010, ADR-0016, ADR-0020, ADR-0027, ADR-0028, ADR-0034; edges re-pointed on
    ADR-0018, ADR-0023, ADR-0025, ADR-0027, ADR-0034

tasks:
  - F096  the Rust core workspace, crypto first, SQLite on native and in a worker (the spike)
  - F097  the document model and the editor backend in the core
  - F098  sync as deltas and checkpoints, padded; the server's kind, fetch and compaction
  - F099  the web client
  - F100  the Flutter shell over the core: Android, then iOS; the Dart underside deleted
  - F093  deprecated: its wide-screen layout is the web client's
  - F089  its shape changes under ADR-0040; a note added, not yet re-scoped

still_open:
  - the milestone these five belong in; placed in v2 last as a holding position, and a
    milestone of their own is the likelier home
  - the checkpoint policy's numbers (every N deltas, or a size ratio) and the horizon, ninety
    days as the default the maintainer named
  - a measured Loro state size for a note at Keep's character limit after a realistic history,
    in wasm, against ADR-0035's bound; the gate before ADR-0039 counts as passed
  - SQLite compiled into the Rust wasm module with OPFS: F090 and F092 proved the browser half
    (sqlite3 in wasm, OPFS under the headers); what is unproven is the Rust build path, and the
    fallback is JS interop to the same sqlite-wasm, a second storage backend
  - which of Keep's wide-screen surfaces the web client takes first; F093's open questions,
    now F099's
  - whether the padded length also applies to labels and settings rows, which are single
    checkpoints of their own
  - `doc/areas.yml` defines `client` as the Flutter client; it now names two shells and a core,
    and the wording is the maintainer's to change
  - `doc/prototype.md` is an early draft the maintainer set aside; it still declares
    collaborative editing out of scope and Flutter web scaffolded
  - `frontend/CLAUDE.md`, the slice registry and the component docs describe the tree being
    replaced; they stay true until the shell is re-plumbed and go with it
```
