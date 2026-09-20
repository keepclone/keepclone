# A shell over the core: where the cut runs, and the order to build it in

- **Area**: client
- **Date**: 2026-09-20
- **Occasion**: `F100` before its preparation — one task holding the
  phone shell, its build chain, iOS and the deletion of the Dart
  underside, with an acceptance criterion that names a directory

## The question

Three, answered in one frame:

1. What does the Flutter shell stand on today, and what is missing
   between it and the core?
2. What does "no Dart outside presentation" mean, and what may a shell
   keep without carrying a rule?
3. In which order is the work built so that the web client (`F099`)
   does not pay for any of it twice?

## What is there now

Read from the code. Line counts are `frontend/lib/` without `_gen/`.

```text
CD  what F100 stands on                                  (✗ = not built)

 Flutter app (frontend/)                   core/
 ┌─────────────────────────────┐          ┌──────────────────────────────┐
 │ presentation     18.8k  42% │          │ bindings/flutter, api.rs:    │
 │  4 cubits, 23 Stateful-     │   frb    │   crypto + Storage only      │
 │  Widgets, 12 notifiers      │ ┄┄┄┄┄┄┄▶ │   no Account, no stream      │
 │ domain, data, …  26.2k  58% │ package  │ bindings/wasm: the same,     │
 │  speaks AppFlowy and drift, │ exists,  │   Account cfg'd out          │
 │  and a wire the backend     │ not a    ├──────────────────────────────┤
 │  no longer answers          │ depend-  │ facade Account, native only: │
 │ tests: ~42k of ~51k lines   │ ency of  │  ✓ notes(): every note, whole│
 │  test the 58%; the 36       │ the app  │  ✓ edit_note, 28 operations, │
 │  widget tests pump the real │          │    undo, anchors             │
 │  services over drift        │          │  ✓ labels, settings by       │
 │ ios/: absent                │          │    string key, status,       │
 └─────────────────────────────┘          │    fork notices, bootstrap   │
                                          │  ✗ a view in windows, a card │
 build chain: rust-toolchain pins         │  ✗ any change notification   │
 wasm32 only; no cargo-ndk, no            │  ✗ enrol, keyring creation,  │
 Android or iOS target; reqwest           │    passphrase change,        │
 brings rustls over aws-lc-rs (C),        │    recovery code             │
 never cross-built                        │  ✗ blobs: no table, no       │
                                          │    operation, no transfer    │
                                          │  ✗ SecureStore, Lifecycle,   │
                                          │    Image (Http, Clock exist) │
                                          │  ✗ a sync schedule           │
                                          └──────────────────────────────┘
```

Three facts from the drawing carry the rest.

**The application API is a third body of work.** The document and the
sync engine are proven; what
[ADR-0038](../adr/0038-one-rust-core-and-a-shell-per-platform.md) r4
calls "the state a screen draws and the commands it accepts" is not
begun. `notes()` answers with every note in full, nothing tells a shell
that a pull changed an open note, and an account cannot be created
through the facade. `F100` reads as a re-plumbing and `F099` as a page;
both rest on this, and it is shared between them in full.

**The state logic that moves is not in the cubits.** Three of the four
cubits combine streams and delegate. What holds rules is
`EditorSession`, `NoteService`, `sync_scheduler` and
`sync_status_tracker`, which are notifiers and services under `domain/`.

**The test suite goes with the code it tests.** The widget tests that
survive pump `TestServices`, the real Dart domain over an in-memory
drift database, so they need a new footing as well.

## Fork 1: what "no Dart outside presentation" means

[P001](../principles/P001-one-core-and-a-shell-per-platform.md) r3 asks
one question of a piece of logic: is it drawing or reading input? Two
answers leave a third kind of state unplaced, and a path-based
criterion then pushes it into Rust, where it becomes a state container
library written again.

```yaml
rule_state:       # the core's; the same on every platform; cargo test
  - which notes a view holds, in what order, and what a card shows
  - the trash window, a label's state, a setting's meaning
  - every editor operation, undo, a remote edit merged into an open note
  - a fork and its copy, held and quarantined records
  - how a sync status is classified, and when a pass is due
view_state:       # the shell's, in its platform's own state library
  - selection mode and the selected set, the open sheet, a scroll offset
  - a drag in flight, focus, an animation
  - the text controller, the composing region, UTF-16 offsets
  - several core streams combined into one screen's state
platform_glue:    # the shell's, and not presentation
  - keychain, lifecycle observers, pickers, theme, the composition root
  - the hand-written interface in front of the bindings, and its fakes
```

A cubit is view state's container and stays; `flutter_bloc` on the
phone and hooks in the page are each platform's library doing its job.
What a cubit may not hold is a rule. `notes_list_cubit` keeps its
selection and loses its filter, its sort and its label view.

What the cut costs and what it does not:

| Concern | What happens |
|---|---|
| Models as string-keyed maps | Not on Flutter: the bridge generates typed Dart classes from Rust structs, so `note.title` is a field and a rename in Rust is a Dart compile error after regeneration |
| Refactoring across the boundary | Stops at the generated file: no IDE rename and no go-to-definition from Dart into Rust |
| Stream-driven widgets | Kept: a `StreamSink` in `api.rs` is a Dart `Stream`, and the hand-written interface hands it to a `StreamBuilder` or a cubit as drift's `watch` is today |
| Typed models in the page | `wasm-bindgen` alone is weaker; the TypeScript types come from a generator over the same Rust structs |
| A new rule or field | Two languages, one direction: Rust, regenerate, the Dart interface and its fake, the widget |
| Iteration speed | Hot reload for Dart only; a Rust change is a rebuild and a restart, and on a device a `cargo-ndk` build. `linux/` kept as an unshipped dev runner over the host library is the mitigation to measure |

What is Dart-only work after the cut: layout, theming, gestures,
accessibility, a new sheet — against fakes, with no Rust toolchain. A
behaviour bug is reproduced in `cargo test` and never in a widget.

The acceptance test follows the dependencies, not the directories:

```yaml
instead_of: "no Dart file outside presentation/, the theme, …"
check:
  - pubspec carries no drift, http, cryptography or appflowy_editor
  - exactly one slice imports package:keepclone_core, and
    `cairn arch check` holds that
  - no Dart file parses a record, holds a key, or decides which notes a
    view holds
  - a cubit may exist; none holds a rule (reviewed, not grepped)
```

**Taken: the three-kinds cut.** It is a reading of ADR-0038's body —
"the cards of a list, one editor session, the trash window, the
two-axis sync status, the review of a copy, and the commands each
accepts" — not a change to it. `F100`'s phrase "the cubits' state
logic" is what overshoots. Whether r4 gets a clarifying revision is
decided with the bridge spike's evidence.

## Fork 2: the API is shaped as messages

The browser reaches the core by `postMessage` to a worker (ADR-0038
r5), so whatever crosses there is plain serialisable data. The Flutter
bridge can carry richer things — an opaque handle per object, a
callback — and a facade shaped by that freedom is one the page cannot
consume.

```yaml
rule: nothing in the application API that a message cannot carry
means:
  - plain data in and out; ids, never a handle per note or per view
  - a view is opened, sized, and answered for a range; its id is data
  - one event enum: a view's ranges changed, an open note changed,
    the status changed, a notice was raised
  - frb carries the events as a StreamSink, the worker as messages
```

**Taken.** It is what keeps `F099` from moving the facade rather than
consuming it, and the cheap proof is the same vertical slice driven
through the wasm binding in a worker before the API is reviewed.

## Fork 3: strangle in place, or a new tree

```yaml
in_place:
  for:     one tree, history follows each file
  against: the analyzer and the slice registry stay red or lenient for
           the whole run; ~42k test lines break piecemeal; widget tests
           keep pumping drift services until the last screen moves
new_tree:
  for:     clean analyzer and registry from the first commit; a screen
           is ported with its widget test re-based on a fake; the old
           tree stays readable as the reference for Keep's phone UX
  against: two trees for a while; paths in records move
```

**Taken: the shell is built in `mobile/`, and `frontend/` is a
read-only reference until the closing task deletes it.** It answers
`F100`'s open question on the directory's name. What follows from it:
ADR-0038's `binds` paths name `frontend/`; the `keepclone_core` package
lives under `frontend/packages/` and the core's registry owns it; and
with Flutter web dropped, `:9090` in the compose stack serves nothing
until `F099` has an image.

## The spikes, and the gate behind them

Three questions can change the plan, so each is answered before the
work it would change is written down as tasks.

```yaml
build_chain:
  question: does the Flutter binding cross-build for Android, and with
            which TLS?
  compare:
    - rustls over aws-lc-rs through cargo-ndk: cmake and C per ABI
    - rustls over ring
    - the Http port filled from Dart: the platform's TLS and trust
      store, no C TLS in the core on phones, the same shape as the
      browser's fetch adapter; every request crosses the bridge
  trap:     rustls-platform-verifier needs a JNI initialisation and a
            bundled Android component before it can read the trust store
  also:     what of iOS can be settled without macOS
bridge:
  slice:    a list from a windowed view, open a note, type, a second
            device's edit lands
  proves:   the Account behind the bridge and its runtime, events as a
            stream, typed models with spans, which calls must be
            synchronous for a keystroke
  shows:    the hand-written interface, a fake, a cubit over it, one
            widget test, and measured rebuild and restart times
editor_input:
  needs:    a real Android device and its keyboard
  question: does one text field over the body (ADR-0039 r12) survive
            composition and autocorrect, a remote edit landing
            mid-composition, styled spans, UTF-16 against scalar
            offsets, and a field per line with checkboxes shown?
gate:       the TLS decision, ADR-0038 r4 clarified or left, ADR-0039
            r12 kept or revised, F100's criteria rewritten
```

```text
SC  order and parallelism         (║ parallel, ◆ the maintainer's gate)

 build chain ║ bridge
       └──┬──┘
     editor input ──◆
                    │
  ┌─────────────────┼──────────────────────┐
 1 build chain     2 core: application    3 core: account lifecycle
   productised:      API — events, views    enrol, keyring, unlock to
   pins, Gradle,     in windows, cards,     open, passphrase, recovery,
   a library per     note and trash         devices, SecureStore
   ABI               commands, typed
                     settings, status,
                     the sync schedule
  └─────────────────┼──────────────────────┘
        4 the bridge, the hand-written interface, its fakes,
          the widget-test harness over them
                    │
  ┌─────────┬───────┼────────┬──────────────┬──────────────┐
 5 account 6 list,  7 editor: 9 sync         10 pictures:
   screens   cards,   the text  surface:        blobs and the
             labels,  body      indicator,      Image port in the
             trash,   │         held rows,      core, then the
             settings 8 editor: the copy        shell
                        check-  notice
                        lists
  └─────────┴───────┼────────┴──────────────┴──────────────┘
       11 close: frontend/ deleted, the component docs and the
          registry describe a shell, the golden path on Android
          reads the core's SQLite file
                    │
       12 iOS
```

Units 2, 3 and the core half of 10 are Rust alone, reviewed through
`cargo test`, and are `F099`'s as much as `F100`'s. Unit 4 is a serial
point by construction: `api.rs` and the committed generated files merge
badly, so the contract lands once and units 5 to 10 run against its
fakes. Units 3 and the core half of 10 depend on no spike.

**iOS is last, and `F100` closes on Android.** An iOS build needs macOS
and none is available to this project yet; the unit absorbs `F037` and
waits there without holding the rest.

## Outcome

```yaml
principles: none
decisions: none — the TLS record and any revision of ADR-0038 r4 or
           ADR-0039 r12 are the gate's, on the spikes' evidence
tasks:
  - U007  the phone build chain for the core, and its TLS (spike)
  - U008  one slice of the app through the bridge, and how working
          there feels (spike)
  - U009  one text field over the core's body on an Android keyboard
          (spike; after U007 and U008)
  - U010  the same slice through a Web Worker: is the API
          message-shaped (spike; F099's, after U008)
  - F103  the account's lifecycle in the core; depends on no spike
  - F104  a note's pictures in the core; depends on no spike
  - F100  kept as the umbrella: the map, the gate, the units written
          after it
  - F037  the Flutter shell on iOS, after F100
  - F099  pointed at U010, F103, F104 and the message-shaped contract
  - F021  noted: search belongs in the core
still_open:
  - what the gate decides: the TLS path on phones, whether r4 is
    clarified, whether one text field holds
  - who owns the sync schedule's timers on each target; the rule of
    when a pass is due is the core's either way
  - an enum with fields across the bridge: `freezed` in the package,
    against the trap on `bindings.md`, or a struct with a plain `kind`
  - whether `linux/` stays as an unshipped dev runner, on the measured
    rebuild times
  - search is no part of this: the screen searches nothing today, and
    `F021` is re-scoped to the core
  - `doc/areas.yml` still defines `client` as the Flutter client
```
