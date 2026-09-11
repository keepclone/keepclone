# Testing

**Widget tests here are sociable, and that is a decision.** A screen is
pumped over the real cubits, the real services and a real in-memory
database, with fakes only at the wire — where the common ecosystem style
stubs the cubit (`MockBloc`/`whenListen`) and never has a database under a
widget test at all. Sociable tests are what this repo's testing rules ask
for — drive the real boundary, hand-written fakes over mocking frameworks —
and they catch what solitary ones cannot: provider wiring, record-handler
binding, the query behind the screen. The price is that the whole slice
runs on `testWidgets`' fake clock, which is Flutter's standard widget-test
contract, met here on every test rather than rarely. Two rules follow, both
learned the expensive way; the traps below have the detail, starting with
[the one that deadlocks a widget
test](#await-servicewatchsomethingfirst-deadlocks-a-widget-test):

- **Pump; never await real async.** A drift *future* resolves under the
  fake clock, a drift *stream*'s emission does not. Assert through the
  widget tree or await a future read; a stream's own contract belongs in a
  VM test, where the clock is real.
- **Write widget tests with `testWithHarness`**
  (`test/support/test_harness.dart`). It builds the harness and owns the
  teardown — which must run in-body, last, with any open editor closed
  first — so no test carries that ordering by hand. It forwards a
  `variant`, which is how a test says which platform it means: a test host
  reports Android whatever it runs on
  ([below](#a-test-host-reports-targetplatformandroid)).
- And if something is stuck anyway, it fails in 30 seconds with its own
  name (`test/flutter_test_config.dart`) rather than hanging until somebody
  kills the runner.

`fvm flutter test` covers the database, the four feature services,
`Transactor`, `EditorSession`, `RecordGateway`, `SyncEngine`,
`SyncScheduler`, `SyncModule`, `HttpSyncTransport`, `SyncCodec`,
`AuthService`, `AuthModule`, `PassphraseService`, and the screens. The two sync components are
driven directly, with hand-written fakes and `fake_async` for the timer and
no widget tree at all — which is the point of their having been extracted. Label resolution has tests of its own (`label_index_test.dart`,
`label_merge_test.dart`) because its failures are silent — a filter that
skips resolution returns fewer notes rather than an error — and HKDF is
checked against RFC 5869's vectors rather than against itself.
`button_names_test.dart` walks what each screen carrying icon-only
controls publishes and fails on a button that reaches the semantics tree
with an empty name — which is what keeps the on-device check below able to
ask for one by name.

`tool/golden_path_check.py` drives the real app on a connected
device or emulator via `adb`, walking the golden path in the order a new
user meets it: enrol on a real server, create a note, edit it, format it,
label it, restart the app, delete it to the trash, and sync each of those.
It asserts twice over — once against what the screens publish, and once
against the on-device SQLite file, which is where the heading node, the
`note_labels` row, the `trashed_at` stamp and the draining outbox are. It
needs a running backend, because enrolment is against a real server, and it
is run by hand rather than as part of `fvm flutter test`.

Every control it reaches for is found by the name that control publishes.
Three things about driving this app through `adb` are worth knowing before
changing the check or writing another one, and each of them fails by
looking like the app did nothing:

- **The editor's bottom bar sits behind the soft keyboard rather than above
  it**, while the dump still reports it at its unshifted position — so the
  check puts the keyboard away before reaching for that bar, exactly as a
  user has to.
- [ENTER does not split a
  line](#input-keyevent-enter-does-not-split-a-line), so a typed note is
  one paragraph that looks like many.
- [A sideways swipe near the note's gutter is the system's back
  gesture](#a-sideways-swipe-near-the-notes-gutter-is-the-systems-back-gesture),
  so it never reaches the app at all.

`test_live/live_backend_sync_test.dart` runs the real sync stack against a
real backend, driving two simulated devices through push and cross-device
pull. It's the only check that catches the client and server disagreeing
about the wire format, since everything else stubs the network out — and it
is deliberately not in this suite. It lives outside `test/`, which is the
only directory `flutter test` collects, so it runs when somebody asks for
it (`cd frontend && fvm flutter test test_live/`) and fails rather than
skips when the stack it needs is missing or older than the branch.

## `await subscription.cancel()` never resumes under a fake clock

```yaml
trap:
  binds:
    - frontend/test/**
    - frontend/lib/sync/domain/sync_scheduler.dart
    - frontend/lib/notes/domain/editor_session.dart
```

With nothing to unwind, `cancel()` returns Dart's shared pre-completed
future, which belongs to the *root* zone — so the continuation is scheduled
on the real microtask queue, which `fake_async` (and therefore every widget
test) never turns. `SyncScheduler`'s teardown hung on exactly this, and so
did `EditorSession._showWhatArrived`: one awaited cancel in the middle of it
made the swap `ADR-0030` performs unreachable from any widget test, and the
only sign of it was the session being used after its screen was gone. The
cancel itself takes effect synchronously, so do not await it. The same trap
sits behind `Future<void>.value()` as a "nothing to wait for" placeholder:
`EditorSession` holds `Future<void>?` and skips the await instead.

## `await service.watchSomething().first` deadlocks a widget test

```yaml
trap:
  binds:
    - frontend/test/**
```

And nothing says so. Not a drift quirk but the fake clock's general
contract: nothing that rides a real timer resolves by awaiting inside
`testWidgets`. Drift schedules a watched query's emissions on timers, only
`pump` turns that clock — and the body that would pump is the thing blocked
on the await. Nobody breaks the circle. Assert through the widget tree, or
await a *future* read (`getNote`, a plain select) — those complete on
microtasks, which the fake clock drains itself. A stream's own contract
belongs in a VM test, where the clock is real. And `tester.runAsync` is not
the way out: it delivers a drift *future* but hangs on a drift *stream*,
because the emission timer sits in the fake zone's queue, which `runAsync`
steps outside of rather than turns. `readWatched`, a helper built on the
belief that it was (`B011`), timed out on its first caller (`F011`) and was
deleted.

## A hung widget test used to look identical to a slow one

```yaml
trap:
  binds:
    - frontend/test/flutter_test_config.dart
```

The binding's default timeout is ten minutes: no output, no name, nothing to
read. `test/flutter_test_config.dart` sets it to 30 seconds for the whole
suite, which is more than thirty times the slowest test here, so anything
reaching it is stuck rather than slow — and the runner names it.

## A backgrounded app does not finish a route transition

```yaml
trap:
  binds:
    - frontend/test/support/**
    - frontend/test/app_test.dart
```

After `handleAppLifecycleStateChanged(hidden)`, a `pageBack()` in `app_test`
leaves the editor exactly where it was; the tree then comes down in the
binding's own cleanup, *after* the test body has closed the database. So a
screen still on screen at the end of a test settles against a database that
is gone, and — because `App.dispose` unbinds the record handlers first —
against a gateway that no longer routes its kind. `EditorSession._settle`
logs rather than throws for that reason, which is safe: `scheduled_snapshots`
still owes whatever snapshot it missed
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).
`testWithHarness` closes an open editor before teardown for every test —
through the navigator, not the back button, since an editor mounted as
`home` has neither a button nor anything to pop — and `app_test` does the
same in its own fixture.

## A widget that animates forever makes `pumpAndSettle` time out

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/**
```

`pumpAndSettle` pumps until no frame is scheduled, so a screen holding a
`CircularProgressIndicator` — or any other indefinite animation — never
settles, and every test that reaches that screen fails with the same bare
"pumpAndSettle timed out" and no clue which widget is spinning.

It is the obvious thing to write for a waiting state, which is why it is
worth writing down. The attachment viewer draws a flat fill while a blob's
bytes are on their way for exactly this reason, and it costs nothing: a blob
is read from this device first, so the spinner would mostly have been a flash
([`attachment-grid.md`](attachment-grid.md)).

## Decoding an image needs `tester.runAsync`

```yaml
trap:
  binds:
    - frontend/test/notes/**
    - frontend/test/support/**
```

`ui.decodeImageFromPixels` and `ui.ImmutableBuffer.fromUint8List` complete on
the real event loop, which a widget test's fake clock never turns. So
`await createTestImage()` written straight into a `testWidgets` body hangs
until the suite's 30-second timeout, and so does anything drawing a real
`ImageProvider` — including this app's `BlobImage`.

Both belong inside `tester.runAsync`, and the pump that shows the decoded
frame belongs there too: `await tester.runAsync(() async { ...pumpWidget,
then a real Future.delayed... })`, and only then an ordinary `pump` outside
it. A provider that never completes needs none of this, which is why most of
`attachment_grid_view_test.dart` uses one.

## `flutter_test` hides a widget test's real network calls

```yaml
trap:
  binds:
    - frontend/test/**
```

It does not prevent them. `TestWidgetsFlutterBinding` installs an
`HttpOverrides` whose client answers 400 to everything, so a widget test
that reaches for the network neither fails nor connects — it quietly asserts
against a 400 nobody wrote. `app_test.dart` signs in with a real session, so
once the lifecycle callback began asking for a push (`F039`) it was doing
exactly that. The fix is a seam, not a note: `App` takes an optional
`AuthenticatedApiClientFactory`, `null` in `main.dart` and a fake transport
in the test. Configuring `Session.serverUrl` is not the same thing — the
address is still dialled for real.

## The binding's `HttpOverrides` reaches every file in the suite

```yaml
trap:
  binds:
    - frontend/test/**
    - frontend/test_live/**
```

Not only the widget tests. `test/flutter_test_config.dart` initialises the
binding for all of them, to set the timeout above, and the binding installs
the override in its constructor — so a plain VM test under `test/` gets it
too, whether or not it ever pumps a widget. Every request it makes is
answered 400 by a client nobody wrote.

That is why it cost so much to notice: the live backend check used to sit
in `test/integration/`, where it read the 400 as "no backend" and skipped
itself, indistinguishable from a machine that never started one — silence,
from the only check that catches the client and server disagreeing about
the wire (`F011`). It was shielded there by a `flutter_test_config.dart` of
its own that initialised nothing, since the tool takes the *nearest* config
walking up and stops at the first it finds.

**The shield is now the address rather than a file.** That check lives in
`test_live/`, and the walk from there reaches `pubspec.yaml` without
passing a config at all, so nothing installs a binding and real HTTP works
(`T021`). Read the two consequences together before adding either kind of
file: a `flutter_test_config.dart` at `frontend/`'s root would be found
from *both* trees and would put the override back over the live check,
and a VM test that needs the network is in the wrong tree if it is under
`test/`.

## A tag excluded in `dart_test.yaml` cannot be run from the command line

```yaml
trap:
  binds:
    - frontend/test/**
    - frontend/test_live/**
```

The obvious way to keep a check out of the default suite is `@Tags(['live'])`
on the file and `exclude_tags: live` in a `dart_test.yaml`. It does not work
here, and it fails in the direction that wastes the most time: the exclusion
takes, and then nothing can lift it.

`flutter test` does read `dart_test.yaml` — it hands its arguments to
`test_core`, which loads the file from the invocation directory. But it
exposes no `--configuration`, so the file cannot be swapped for a run; and
`Configuration.merge` combines `excludeTags` by **union**, so the
command line can only ever add to what the file excluded. `--tags live`
narrows the include selector and leaves the exclusion standing. The check
becomes unrunnable rather than opt-in.

What does work is the directory. `flutter test` with no path scans `test/`
and only `test/`, taking files that end `_test.dart`; a path given outright
is passed through whatever it is called, because `test_core` applies its
filename glob only when expanding a directory. That is why the live check
lives in `test_live/` (`T021`) — and why `integration_test/` is not an
option for it, since flutter reads that name as device-driven tests and
would try to run them on a device.

## Argon2id never completes inside `testWidgets`, at any `p`

```yaml
trap:
  binds:
    - frontend/test/**
    - frontend/lib/core/crypto/**
```

It yields through real timers, and a widget test's clock is fake, so the
await simply never returns — the test hangs until the runner kills it rather
than failing with anything to read. That is a second, separate reason not to
reach for the real crypto from a widget test: `passphrase_screen_test.dart`
drives a hand-written `PassphraseService` and leaves the derivation to
`passphrase_service_test.dart`, which is an ordinary VM test.

## The test host always builds AppFlowy's desktop selection service

```yaml
trap:
  binds:
    - frontend/test/notes/**
```

Whatever `defaultTargetPlatform` says. `SelectionServiceWidget` picks its
service with `PlatformExtension.isDesktopOrWeb`, which resolves through
`universal_platform` to `dart:io` — so `fvm flutter test` always builds the
desktop service, bug-free by construction. Anything about mobile selection
or the IME is verified on a device and guarded in tests by the widgets this
repo owns, not by the editor's behaviour.

## A test host reports `TargetPlatform.android`

```yaml
trap:
  binds:
    - frontend/test/**
```

On Linux as much as anywhere: `defaultTargetPlatform` checks for
`FLUTTER_TEST` in the environment and answers Android whatever the OS is. So
a platform-gated branch is *not* exercised on both sides by running the
suite twice on different machines, and a test that means desktop has to say
so — with `TargetPlatformVariant`, which `testWithHarness` forwards. It has
to be that and not an assignment to `debugDefaultTargetPlatformOverride`:
the binding asserts foundation's debug variables are unset the moment the
test body returns, which is *before* any `addTearDown` callback runs.

## A widget test measures a card against the test window, not against itself

```yaml
trap:
  binds:
    - frontend/test/notes/**
```

`Align` inside `MaterialApp.home` hands its child the screen's 600 pixels,
so a card that wants 630 is squeezed to 600 and the failure reads as a
`RenderFlex` overflow of exactly 30 — which looks like a wrong prediction
and is not one. Measuring a widget's natural height needs an unbounded main
axis: a `SingleChildScrollView` around the `Align` is enough.

## `input keyevent ENTER` does not split a line

```yaml
trap:
  binds:
    - frontend/tool/golden_path_check.py
```

Typing a note through `adb` is not typing a note. `input text` hands its
characters to the keyboard, which holds them as a *composition* rather than
committing them, and a hardware ENTER arriving over a composition commits
that composition — as a newline **inside** the paragraph, not as the block
split the editor's own Enter handler makes. Twenty typed lines come out as
one paragraph carrying nineteen newlines: one node, one handle, one
checkbox, and a screenshot that is indistinguishable from twenty lines.

`input keyevent SPACE` before the ENTER commits the composition, and the
ENTER then splits. The trailing space it leaves behind is cheaper than the
alternative in every check written so far.

Assert the lines rather than assuming them, and assert them on something a
line *has*: the handles or the boxes, one per block, and never the words on
screen — the failure's whole shape is that the words are all there.

## A sideways swipe near the note's gutter is the system's back gesture

```yaml
trap:
  binds:
    - frontend/tool/golden_path_check.py
```

Gesture navigation claims a strip along each side of the screen, and the
checklist's drag handle stands about 84 pixels in on a 1080-wide device —
inside it. So an `input swipe` from a handle towards the middle of the note
never reaches the app: it leaves the screen, and the next dump is of the
notes list, which reads as the gesture having done nothing. Nothing about
the app is wrong, and no amount of aiming at the handle helps.

Three-button navigation for the length of the run, and back afterwards:

```sh
adb shell cmd overlay enable  com.android.internal.systemui.navbar.threebutton
adb shell cmd overlay disable com.android.internal.systemui.navbar.gestural
```

Only sideways gestures are affected; the golden path itself taps and
scrolls, which is why it has never met this.
