# Working over the bridge: what a day on the shell looks like, measured

- **Area**: client
- **Date**: 2026-09-20
- **Occasion**: `U008` — one slice of the app driven through
  `flutter_rust_bridge` before `F100`'s units are written down

## The question

[The cut note](2026-09-20-shell-over-the-core-the-cut-and-the-order.md)
takes the three-kinds cut and the message-shaped API on an argument. Four
of its costs are asserted rather than measured, and all four are about
what it is like to work there:

1. do typed models survive the crossing, or does a field become a string
   key;
2. do stream-driven widgets and `flutter_bloc` survive it;
3. what does the context switch between Dart and Rust cost, per change;
4. what happens to a refactor that crosses the line.

A throwaway slice was built to answer them with code and numbers: a list
from a windowed projection, a note opened, text typed, and a second
device's edit landing in the open note without a reopen. It is on branch
`doc/U008-bridge-proof-one-slice-through-the-core` and it is not coming
back. What comes back is this page.

## What was built

```text
CD  the spike, one process                    (║ = thread boundary)

 frontend/spike_bridge/ (Flutter, Linux)      core/spike/bridge/
 ┌────────────────────────────────┐           ┌──────────────────────────┐
 │ note_editor.dart      166      │           │ api.rs          337      │
 │ notes_list.dart       101      │           │  free fns over ids +     │
 │   │                            │           │  plain data; one         │
 │ note_editor_cubit.dart  89     │   frb     │  StreamSink<CoreEvent>   │
 │ notes_list_cubit.dart  113     │ ┄┄┄┄┄┄┄▶  │            │             │
 │   view state only              │  2.13.0   │  OnceLock<Sender<Cmd>>   │
 │   │                            │           │            ║             │
 │ core_client.dart      123      │           │  actor.rs       271      │
 │   ├── bridge_core_client  92 ──┼──────────▶│   tokio current_thread   │
 │   └── FakeCoreClient           │           │   devices.rs    706      │
 │         (in the test file)     │           │    Account A ─┐          │
 │                                │           │    Account B ─┴FakeServer│
 │ core_bindings.dart     18      │           │    (Rc, !Send: hence the │
 │   the one file that names      │           │     thread)              │
 │   lib/src/rust/                │           └──────────────────────────┘
 └────────────────────────────────┘
   generated: 3 518 lines            generated: frb_generated.rs 2 002
```

Hand-written: 610 lines of Dart in `lib/`, 263 of Dart test, 1 333 of
Rust. Generated and committed: 3 518 lines of Dart, 2 002 of Rust.

## How you work here, for the three changes that matter

### A layout change — Dart only, 0.26 s

Changing how a styled line draws touches one file and no toolchain but
Flutter's. This is the whole of it, and nothing above it parses anything:

```dart
// frontend/spike_bridge/lib/note_editor.dart
for (final span in line.spans)
  TextSpan(
    text: span.text,
    style: base?.copyWith(
      fontWeight: span.marks.bold ? FontWeight.bold : null,
      fontStyle: span.marks.italic ? FontStyle.italic : null,
      decoration: span.marks.underline
          ? TextDecoration.underline
          : null,
    ),
  ),
```

`span.marks.bold` is a `bool` field on a generated Dart class, reached
with a dot. There is no map, no key and no cast anywhere in the slice's
Dart — `foo["bar"]` does not appear in it, and could not: the generator
writes `class SpanDto { final String text; final MarksDto marks; }` from
the Rust struct.

The test for this change is a widget test over a hand-written fake, and
it loads no library:

```dart
// frontend/spike_bridge/test/note_editor_test.dart
final core = FakeCoreClient()
  ..noteIs(lines: [line([span('oat ', bold: true), span('milk')])]);
…
check(runs.map((run) => run.text).toList()).deepEquals(['oat ', 'milk']);
check(runs.first.style!.fontWeight).equals(FontWeight.bold);
```

`fvm flutter test` passes with no `.so` present and no `KEEPCLONE_CORE_LIB`
set. The fake is 60 lines implementing `CoreClient`, in the test file, as
this project's fakes already are.

**Cost of this change: one hot reload.** Measured on the Linux runner
over a real edit: `Reloaded 1 of 895 libraries in 256ms`.

### A new field on a card — two languages, one direction

Adding `colour` to what a list card shows is three files in Rust, one
command, one file in Dart:

```rust
// core/spike/bridge/src/api.rs — the shape
pub struct CardDto {
    pub id: String,
    pub title: String,
    pub preview: String,
    pub pinned: bool,
    pub colour: Option<String>,
    pub label_count: u32,
    pub shows_checkboxes: bool,
}

// core/spike/bridge/src/devices.rs — what fills it
colour: match note.meta.get(&MetaKey::Colour) {
    Some(MetaValue::Text(colour)) => Some(colour.clone()),
    _ => None,
},
```

then `flutter_rust_bridge_codegen generate`, `cargo build`, restart the
app, and `card.colour` is an `String?` in the widget.

**The rename claim holds, and here is the output.** `preview` was renamed
to `snippet` in `api.rs`, regenerated, and `fvm flutter analyze` said:

```text
error • The getter 'preview' isn't defined for the type 'CardDto'
      • lib/notes_list.dart:97:45 • undefined_getter
error • The getter 'preview' isn't defined for the type 'CardDto'
      • lib/notes_list.dart:98:55 • undefined_getter
error • The getter 'preview' isn't defined for the type 'CardDto'
      • tool/measure/slice_over_bridge_test.dart:54:25 • undefined_getter
```

Three call sites named with file and line, from a rename in Rust. That is
the property a string-keyed model does not have.

**What the IDE does and does not follow.** Go-to-definition from
`card.colour` lands in `frontend/spike_bridge/lib/src/rust/api.dart`, on
a generated class that carries the Rust doc comment verbatim:

```dart
/// What a list draws. The body never crosses for a card: the preview is
/// cut in Rust.
class CardDto {
```

It stops there. It does not continue into `api.rs`, there is no
find-usages from a Rust field to its Dart readers, and a rename refactor
started in Dart edits generated files and is undone by the next
`generate`. **A refactor that crosses the line is: edit Rust, regenerate,
let the analyzer name the Dart call sites, fix them.** It is a compiler
loop rather than an IDE gesture, and it is complete — the analyzer finds
every reader — but it is two commands slower and it is not interactive.

### A behaviour bug — Rust only, never a widget

"Trashed notes appear in the list" is a bug in one function, and the test
for it is a `cargo test`:

```rust
// core/spike/bridge/src/devices.rs
impl ViewFilter {
    fn admits(self, note: &Note) -> bool {
        let trashed = note.meta.contains_key(&MetaKey::TrashedAt);
        let archived = matches!(
            note.meta.get(&MetaKey::Archived),
            Some(&MetaValue::Bool(true))
        );
        match self {
            Self::Active => !trashed && !archived,
            Self::Archived => !trashed && archived,
            Self::Trashed => trashed,
        }
    }
}
```

No Flutter, no device, no emulator, no fake widget tree. The five Rust
tests in the spike crate run in 0.05 s. This is the half of the bargain
that is unambiguously better than what the Dart client has today, where
the same question needs `TestServices` pumped over an in-memory drift
database.

**Cost of this change: `cargo build -p keepclone-bridge-spike`, 2.7 s
median, plus an app relaunch, 5.8 s.** A hot restart does not do it — see
below.

### Streams and cubits survive, unchanged

A `StreamSink<CoreEvent>` in `api.rs` is a Dart `Stream<CoreEvent>`, and
the cubit over it is an ordinary `flutter_bloc` cubit:

```dart
// frontend/spike_bridge/lib/notes_list_cubit.dart
NotesListCubit(this._core, this._events) : super(const NotesListState()) {
  _subscription = _events.listen(_onEvent);
}

Future<void> _onEvent(CoreEvent event) async {
  if (event.kind != CoreEventKind.viewChanged) return;
  if (event.viewId != state.viewId) return;
  await _reload(event.from ?? 0, (event.to ?? 0) - (event.from ?? 0));
}
```

The state it holds is the selected set, the window that has arrived, and
the view's name — not which notes the view holds. `flutter_bloc`,
`BlocProvider`, `BlocBuilder` and `StreamBuilder` all work as they do
over drift's `watch` today. **Nothing about the state library is lost.**

## The numbers

Linux host, `x86_64`, Flutter 3.41.9, `flutter_rust_bridge` 2.13.0. The
machine was shared with other work during the run, which is why ranges
are given as well as medians.

### One keystroke

`edit(note_id, InsertText)` on an open note, 200 operations after a
20-operation warm-up, each reading on a note of its own. Median of five
runs, range in brackets, microseconds per operation:

```yaml
release .so (10.7 MB):
  asynchronous, the generator's default:  787  [739 – 995]
  the same call, #[frb(sync)]:            522  [469 –  638]
  the same operation, inside Rust:        348  [322 –  388]
debug .so (193 MB):
  asynchronous:                          4991 [4475 – 6326]
  #[frb(sync)]:                          4715 [4269 – 6976]
  inside Rust:                           3795 [3354 – 4866]
```

The three readings had to be taken on separate notes. `edit_note` writes
the whole document to storage on every operation
(`core/crates/keepclone-core/src/account/notes.rs`), so an operation
costs more the longer the note already is, and a first attempt that ran
all three against one note reported the last one as the slowest by a
factor of two. That is a measurement trap and also the headline finding
below.

### What the bridge itself costs

The keystroke number is mostly not the bridge. A call that does nothing
prices the crossing on its own — 500 calls, release, microseconds per
call:

```yaml
asynchronous, nothing behind it:            129.3
#[frb(sync)], nothing behind it:             12.1
asynchronous, plus the actor's channel:     158.0
#[frb(sync)], plus the actor's channel:      24.7
```

So: **the bridge costs about 12 µs blocking and about 130 µs
asynchronous, and the actor thread's channel round trip adds about 13 µs
to either.** The gap between those and the keystroke numbers above —
about 170 µs for the blocking path — is the SSE encoding of
`OperationDto` in and `EditDto` out, which an empty call does not pay.

### Reading the keystroke number

```yaml
what the core costs:      348 µs   the document write, not the bridge
what #[frb(sync)] adds:   174 µs
what async adds:          439 µs
a frame at 60 Hz:      16 667 µs
a frame at 120 Hz:      8 333 µs
```

**A text field can be driven from the core.** Even the asynchronous
reading is 4.7 % of a 60 Hz frame and 9.4 % of a 120 Hz one, and the
blocking reading is 3 %. Nothing here forces `#[frb(sync)]`.

And `#[frb(sync)]` should not be taken anyway, for a reason the
measurement exposes rather than settles: the spike's state lives on an
actor thread because nothing opaque may cross, so a "synchronous" call
blocks the UI isolate on a channel round trip to another thread. At
25 µs that is harmless; at the first call that waits on the database
behind a lock somebody else holds, it is a frozen frame with no way to
see it coming. **Take the asynchronous default. It costs 0.44 ms per
keystroke and it cannot stall the UI thread.**

The debug numbers are the other caution: a debug `.so` is ten times
slower and nineteen times larger, so **no performance claim may be made
against a debug build**, and a developer who tries the app against one
will think the editor is broken.

### Iteration, by kind of change

Medians of three, each over a real edit to a real file:

```yaml
Dart only:
  hot reload:                                      0.26 s
Rust, not api.rs:
  cargo build -p keepclone-bridge-spike:            2.7 s  [1.8 – 3.9]
  app relaunch:                                     5.8 s
  total:                                           ~8.5 s
api.rs:
  flutter_rust_bridge_codegen generate, no freezed:14.9 s  [14.2 – 15.0]
  the same, with freezed in the app, warm:         20.5 s  [20.0 – 21.9]
  the same, first run after freezed was added:       83 s
  cargo build:                                     ~2 – 8 s
  app relaunch:                                     5.8 s
  total:                                           ~28 – 34 s
```

**A hot restart does not reload the `.so`.** It re-runs Dart `main` in a
process that still holds the loaded library and the Rust thread — 0.51 s,
and pointless for a Rust change. The mechanism that makes this safe
rather than silent is frb's content hash, which is what a stale library
actually looks like:

```text
Bad state: Content hash on Dart side (-1716511373) is different from
Rust side (1261264404), indicating out-of-sync code. This may happen
when, for example, the Dart code is hot-restarted/hot-reloaded without
recompiling Rust code.
```

That message is worth more than it looks: `jniLibs/` going stale is the
trap `U007` records for the phone, and this check turns it from a
mystery into a sentence.

The other thing a hot restart does is call `start()` a second time on a
core that is already running. The spike answers the second call by
replacing the event sink rather than refusing it
(`core/spike/bridge/src/actor.rs`); without that, every Dart-only
iteration ends in an unhandled exception. **The real API needs the same
property, and it is not obvious from the phone.**

### The `linux/` runner: it does not earn its keep

```yaml
this slice, Linux host:   cargo build 2.7 s + relaunch 5.8 s  ≈  8.5 s
U007, Android device:     cargo ndk 4.1 s + flutter build apk 5.5 s
                          + adb install 0.6 s                 ≈ 11 s
                          (borrowed from U007's result; release, one ABI)
```

Two and a half seconds. The runner buys no meaningful iteration speed
over a connected device, and the argument for keeping one has to be
something else.

It is not testing either. Everything this spike produced as evidence —
the widget tests, the end-to-end run against the real library, and every
number above — ran under `fvm flutter test`, which needs no `linux/`
directory at all:

```sh
cd core && cargo build -p keepclone-bridge-spike --release
cd frontend/spike_bridge && KEEPCLONE_CORE_LIB=… \
  fvm flutter test tool/measure
```

The runner was used for exactly one thing: looking at the app, and timing
a hot reload. Against that, a kept runner is 19 generated CMake and C++
files that track the Flutter pin, and `frontend/linux/flutter/ephemeral/`
is already stale at 3.32.0 while `.fvmrc` pins 3.41.9 — the failure mode
is real and it is in this repository today.

**Recommendation: do not keep a `linux/` runner in the shell's tree.**
`fvm flutter create --platforms=linux .` regenerates one in a single
command when somebody wants to look at the app on a desktop, and it is
`.gitignore`d rather than tracked. What does earn its keep is the
`tool/measure/` root: a test root outside `test/` that opens the host
`.so` by path, which is how the shell's contract gets exercised against
the real core without a device.

## The five questions

### Events against polling — answered: events, and they name a range

The core has no change notification of any kind today. The spike gave it
one `StreamSink<CoreEvent>` and the shell asks for the range the event
names rather than reloading the list. The second device's edit reaching
an open note without a reopen is the whole point, and it is proven twice:
in Rust, and over the real bridge.

```rust
// core/spike/bridge/src/devices.rs — the test, in Rust
devices.open_note(&id).unwrap();
devices.type_over_there(&id, 0, "oat ".to_owned()).unwrap();
let (_, events) = devices.sync_pass(Device::Here).unwrap();
assert_eq!(plain(&devices.note(&id).unwrap()), "oat milk");
assert!(events.iter().any(|event| {
    event.kind == CoreEventKind::NoteChanged
        && event.note_id.as_deref() == Some(id.as_str())
}));
```

**What an event has to name.** A projection and the range of it that
moved, computed by diffing the view's previous order against its new one:

```rust
/// The first index that differs and the last, or `None` when the order
/// is the one the view last answered.
fn moved_range(before: &[String], after: &[String]) -> Option<(u32, u32)> {
```

One thing the spike got wrong, and the proposal fixes: **the event says
what moved, not who moved it.** Every local keystroke comes back as a
`NoteChanged` indistinguishable from a remote landing, and the editor
cubit had to count its own edits in flight to tell them apart. That
counter is a workaround in the wrong place.

### `#[frb(sync)]` — answered: do not take it

Measured above. The blocking path is 12 µs against 130 µs, both far
inside a frame, and the blocking path's risk is unbounded while its
saving is not worth having.

### `freezed` — answered: take it, at the application API

Both readings of the same event were written and both were generated.
Here is the same routing decision against each, from
`frontend/spike_bridge/lib/two_readings.dart`:

```dart
/// Reading A — a struct with a `kind` and five nullable fields.
void routeStruct(CoreEvent event, Redraw redraw) {
  switch (event.kind) {
    case CoreEventKind.viewChanged:
      redraw.window(event.viewId!, event.from!, event.to!);
    case CoreEventKind.noteChanged:
      redraw.note(event.noteId!);
    case CoreEventKind.statusChanged:
      redraw.status();
  }
}

/// Reading B — an enum with fields, which frb writes as freezed classes.
void routeSignal(CoreSignal signal, Redraw redraw) {
  switch (signal) {
    case CoreSignal_ViewChanged(:final viewId, :final from, :final to):
      redraw.window(viewId, from, to);
    case CoreSignal_NoteChanged(:final noteId):
      redraw.note(noteId);
    case CoreSignal_StatusChanged():
      redraw.status();
  }
}
```

Four `!` against none. In reading A every field is `T?` whatever the kind
is, so each arm re-asserts what the kind already promised, and the
analyzer is content either way — an event whose kind says `viewChanged`
and whose `from` is null is a value the type system allows. That is a
test in the spike, and it passes:

```dart
check(() => routeStruct(
  const CoreEvent(kind: CoreEventKind.viewChanged, viewId: 'view-1'),
  _Recorder(),
)).throws<TypeError>();
```

The same shape shows up on the way in, and worse. `OperationDto` — one
editor command without an enum with fields — is a `kind` plus six
nullable fields, and the Rust that unpacks it is thirty lines of
`ok_or_else(missing("at"))`. The facade's own `NoteOperation` has
twenty-seven variants. **A struct-with-`kind` command surface is the
string-keyed map in typed clothing: the fields are typed, and which ones
are meaningful is not.**

**What it costs, measured**: `freezed` and `build_runner` in the shell's
`dev_dependencies` (`freezed_annotation` in `dependencies` too — the
generator asks for them one at a time), one extra generated file
(`api.freezed.dart`, 348 lines, committed like the rest), and **+5.6 s on
every `api.rs` change once warm; 83 s the first time.**

**Recommendation: take `freezed`, in the shell, and leave the trap on
`bindings.md` standing for `keepclone_core`.** The two are different
packages answering different questions. `keepclone_core` exists so that
conformance vectors can be driven through the binding with no generator
installed, and its surface is crypto primitives whose errors genuinely
are a `kind` and a message. The application API is a command set and an
event stream, which is what sum types are for. The trap's reasoning is
correct and its scope is the package it is written about.

### The tokio runtime — answered: the actor thread owns it

`sync.md`'s trap says awaiting `Account::sync_pass` outside a tokio
runtime panics with "there is no reactor running". The spike's actor
thread builds a current-thread runtime with `enable_all()` and every pass
is `runtime.block_on(account.sync_pass())`. The fake server needs no
reactor, so the slice alone proves nothing — the proof is its own test,
against a socket opened in the test:

```rust
let runtime = tokio::runtime::Builder::new_current_thread()
    .enable_all().build().unwrap();
runtime.block_on(NativeHttp::new().send(Request { … }))
// → 204
```

`cargo test -p keepclone-bridge-spike`, green. **Who owns the runtime:
the thread that owns the account, and nobody else needs to know it
exists.**

### The `linux/` runner — answered above: no

## The `Sync` trap never fired, and that is a finding

`bindings.md` records that an `#[frb(opaque)]` type must be `Sync`, which
`rusqlite::Connection` is not. The spike could not have taken an opaque
`Account` even if it wanted one: `FakeServer` is `Rc<RefCell<…>>` and so
is `!Send`, one step worse.

Nothing opaque crosses. The state lives on one thread, every call is a
message with a reply channel, and the bridge carries plain data only:

```rust
// core/spike/bridge/src/actor.rs
static COMMANDS: OnceLock<Mutex<Sender<Command>>> = OnceLock::new();

fn call<T>(build: impl FnOnce(Reply<T>) -> Command) -> Answer<T> {
    let (reply, answer) = mpsc::channel();
    post(build(reply))?;
    answer.recv()
        .map_err(|_| SpikeFailure("the core thread stopped".to_owned()))?
}
```

**The message-shaped rule and the `Sync` trap point the same way.** What
ADR-0038 r5 asks for so the browser can consume the same API is also the
only shape the Flutter bridge takes without a fight. There is no trade
here to weigh: the constraint the web imposes is free on the phone.

## The proposed application API

What `F100` unit 2 builds, and what `U010` checks through a worker. It is
a proposal; the shapes below are the spike's, corrected where the spike
was wrong.

### The rule

```yaml
rule: nothing in the application API that a postMessage cannot carry
means:
  - plain data in and out; ids, never a handle per note or per view
  - a view is opened, sized, and answered for a range; its id is data
  - one event enum, carried by a StreamSink on frb and by messages in a
    worker
  - every command is asynchronous; the shell never blocks on the core
```

### Commands in

```yaml
# the session
start(sink) -> ()            # idempotent: a second call re-subscribes
status() -> Status

# views: a projection the core owns, named by an id
open_view(sort, filter) -> ViewId
close_view(view_id) -> ()
view_count(view_id) -> u32
view_window(view_id, offset, count) -> [Card]

# notes
create_note() -> NoteId
open_note(note_id) -> ()
close_note(note_id) -> ()
note(note_id) -> Note
edit(note_id, operation) -> Edit
anchor(note_id, at) -> Anchor
resolve(note_id, anchor) -> u32

# sync
sync_pass() -> PassOutcome
flush_on_exit() -> PassOutcome
```

`close_view` is not in the spike and has to be: a view is state the core
holds, opened by a screen, and a screen that never closes it leaks one
projection per navigation.

### One event out

An enum with fields, on the `freezed` decision above:

```yaml
CoreEvent:
  ViewChanged  { view_id, from, to, origin }   # a range of a projection
  NoteChanged  { note_id, origin }             # an open note's content
  StatusChanged{ }                             # the two-axis status
  NoticeRaised { notice }                      # a fork, a held row

Origin:
  Local  { command_id }   # the answer to a command this shell issued
  Remote                  # a pass brought it in
```

**`origin` is the spike's correction.** Without it the editor cannot tell
its own keystroke coming back from another device's edit, and the shell
ends up counting its own commands — which the spike does, in
`NoteEditorCubit._ownEditsInFlight`, and which is wrong the moment two
screens are open on one note.

`from`/`to` are a half-open index range into the view's order. A shell
redraws that range and asks for nothing else.

### The data

```yaml
Card:   id, title, preview, pinned, colour, label_count,
        shows_checkboxes, attachment_count
Note:   id, title, lines[], shows_checkboxes, updated_at, labels[]
Line:   spans[], heading, checked, indent
Span:   text, marks
Marks:  bold, italic, underline
Edit:   changed, automatic, caret
```

A card carries a cut preview, never the body: the core decides what a
card shows, which is the point of the cut, and it also keeps a ten
thousand note list from crossing the wire.

`Operation` is a sum type — `InsertText { at, text }`,
`ToggleMark { from, to, mark }`, `SetChecked { line, checked }` and the
rest, one variant per editor operation, as `NoteOperation` already is.
That is what `freezed` buys and it is the strongest case for it.

### What is unsure, and belongs to the gate

```yaml
ranges:
  the facade's NoteOperation carries std::ops::Range<usize> on six
  variants; the spike wrote `from`/`to` pairs rather than finding out
  whether frb carries a Range. Somebody has to try it before unit 2
  commits to a shape.
positions:
  the spike counts Unicode scalar values, as NoteOperation does. Whether
  the text field needs UTF-16 offsets is U009's, and the answer decides
  whether the conversion lives in the core or in the shell.
usize:
  crosses as BigInt unless the 64-bit option is on — `timeEditInRust`
  answers `Future<BigInt>` in the spike. Every count and offset in the
  real API should be u32 or i64 for that reason.
back-pressure:
  a burst of events during a large pull has no bound in the spike. What a
  shell should do when a thousand ViewChanged events arrive in one pass is
  undecided; coalescing them in the core is the obvious answer and is not
  proven.
views and lifetime:
  whether a view survives a hot restart, and what happens to view ids the
  shell no longer knows about. The spike leaks them.
errors:
  the spike has one failure type with a message. The real API needs the
  facade's variants, as structs with a `kind` or — once freezed is in —
  as an enum. Not settled here.
the second device:
  `type_on_second_device` is a spike fixture and no part of the proposal.
  How two accounts are driven in a test of the real API is unsolved.
```

### What it costs the browser

Nothing that was measured. Every message above is plain data, and the
one thing frb carries that a worker cannot — an opaque handle — is
already excluded, not by discipline but because the `Sync` bound refuses
it. The event stream becomes `postMessage` from the worker; the commands
become messages with a reply id, which is what the actor's reply channel
already is, spelled differently. `U010` should be able to reuse this
page's shapes unchanged; if it cannot, the reason is a finding worth a
note of its own.

## What `F100`'s acceptance criteria should say

The cut note proposed replacing "no Dart file outside `presentation/`"
with a dependency-based check. The spike confirms it and sharpens two
lines:

```yaml
confirmed:
  - the shell's pubspec carries no drift, http, cryptography or
    appflowy_editor
  - no Dart file parses a record, holds a key, or decides which notes a
    view holds
  - a cubit may exist; none holds a rule (reviewed, not grepped)
amended:
  - "exactly one slice imports package:keepclone_core" becomes
    "exactly one Dart file names the generated output directory, and it
    exports the generated value classes". The spike's is 18 lines
    (`lib/core_bindings.dart`). The generated classes are the interface's
    vocabulary and are reached everywhere; what must be reached in one
    place is `RustLib`, `ExternalLibrary` and the generated free
    functions.
added:
  - the shell's widget tests pass with no core library present. It is one
    line to check and it is what "the fake is the seam" means in practice.
  - `flutter_rust_bridge` is pinned without a caret on all three sides,
    and the generated halves are committed.
```

**The amendment matters.** A criterion reading "no Dart outside
presentation touches a generated type" would force a second set of models
with a converter between them — the mapping layer the typed bridge exists
to remove, and the one thing that would actually turn `note.title` into
`foo["bar"]`. The spike refused it deliberately and says so in the file
that would have held it.

## Does ADR-0038 r4 need a revision?

**No.** r4 says the core holds "the state a screen draws and the commands
it accepts", and everything this slice moved behind the bridge is that:
which notes a view holds, what a card shows, the editor's operations.
Nothing in the slice contradicted it and nothing needed it stretched. The
phrase in `F100` that overshoots — "the cubits' state logic" — is `F100`'s
to fix, and the cut note already fixed it.

One clarification is worth adding **if** the gate is revising r4 anyway,
and it is about the API rather than the cut: *the core's surface is
commands and one event stream, and it hands out ids rather than
handles.* That is ADR-0038 r5's rule read forward, and it is now load
bearing on both platforms rather than only in the browser.

## Where the cost is real

Four things, none of them fatal and none of them free.

**1. Every Rust change costs a rebuild and a restart — 8.5 s here, 11 s
on a device.** Hot reload does not reach it and hot restart does not
reload it. A day of layout work is unaffected; a day of behaviour work
runs at eight seconds a turn instead of a quarter of a second. The
mitigation is not a desktop runner — that saves 2.5 s — it is that
behaviour work belongs in `cargo test`, where the loop is 0.05 s and no
app is involved at all.

**2. An `api.rs` change costs half a minute and cannot be merged twice.**
`generate` is 15 to 21 s before `cargo build` and the restart, and the
committed generated halves — 5 500 lines across two languages — conflict
badly. The cut note already calls unit 4 a serial point; the numbers say
it is a serial point for the whole project's life, not only during the
port. Two people adding a field to the application API in the same week
will merge generated code.

**3. Refactoring across the line is a compiler loop, not an IDE
gesture.** It is complete and it names every call site, but it is not
interactive, it does not work in the other direction, and a Dart-side
rename is silently reverted by the next `generate`. Somebody will lose
work to that once.

**4. The debug library is 193 MB and ten times slower.** Every
measurement, every demo and every "is this fast enough" conversation has
to name which build it is about, or it is worthless.

And one that is smaller than feared: **the context switch itself.** The
three changes above touch one language each, except the new-field case,
which touches two in a fixed order with a compiler between them. Nobody
has to hold both in their head at once. What is genuinely two-language
work is the application API, and that is one file on each side.

## Outcome

```yaml
principles: none
decisions: none — F100's gate owns them; this page is its evidence
proposals:
  - take freezed in the shell package, not in keepclone_core; the trap on
    bindings.md stands for the package it is written about
  - take the generator's asynchronous default; do not take #[frb(sync)]
  - the application API is commands in, one event enum out, projections
    in windows with changed ranges, ids not handles — drawn above
  - the event carries an origin, so a shell can tell its own echo from a
    remote landing without counting its commands
  - no linux/ runner in the shell's tree; a test root outside test/ that
    opens the host .so is what earns its keep
  - F100's dependency-based criteria confirmed, with the one-file
    amendment above
  - ADR-0038 r4 stands; no revision needed
tasks:
  - F100  unit 2 builds the API above; unit 4 stays a serial point
  - U010  the same shapes through a Web Worker
  - U009  UTF-16 against scalar offsets, left open here
records:
  - a trap on core/doc/architecture/bindings.md: the generator expands
    the whole crate, so a macro anywhere in it can stop generation with
    no file and no line
still_open:
  - whether frb carries std::ops::Range, which decides the operation
    shape unit 2 commits to
  - back-pressure on the event stream during a large pull
  - a view's lifetime across a hot restart, and who closes one
  - the error type the real API answers with
  - how two devices are driven in a test of the real API, now that
    `type_on_second_device` goes away with the spike
```
