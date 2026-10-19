# app — the composition root, and what it routes on

```text
lib/main.dart          builds the log on the phone, opens the core's
                       packed library, reads the theme mode and the
                       log's level, starts the core over the keystore
                       and a database path, forwards the core's log
                       lines, and routes on the phase; it owns the
                       starts, and the ones sent again on their own
lib/start_screen.dart  what the route draws before there is a phase:
                       the start running, a stopped start's sentence,
                       and the start over question
lib/app_theme.dart     the app's light and dark, built once from the
                       core's theme(), and the note palette they carry
lib/app_logging.dart   the root logger's level and the one listener
                       every Logger writes through, to logcat and to
                       the log on the phone
test/                  the routing, the theme mode and the log's two
                       places, over the shared fake and a fake keystore
```

## What it owns and why the boundary is where it is

The entry point and the widgets directly under it. Everything that talks
to the core is [`core`](../core/core.md)'s, and this slice reaches it
through `lib/core/**` and nowhere else: no crate is named here, no
database is opened here, and nothing here talks to a server.

The slices this tree grows — `notes`, `auth`, `sync`, `settings`,
mirroring the client's — arrive with the features they are for, and each
reaches `core` through the same port this one does.

## The theme mode is read before the first frame, and held above the route

`main()` awaits the stored mode beside the support directory, before
`runApp`, so the first frame of any phase — the start screen, the
welcome, the sign-in — is already in the chosen mode; the read gives up
after a second and answers system, though the keystore does not stop
serving it then
([the trap below](#the-theme-read-dart-gave-up-on-still-holds-the-keystore)).
`KeepcloneApp` holds the `ThemeChoice`
above `PhaseRoute`, so no phase change builds a new one, and repaints
`MaterialApp.themeMode` from it
([`architecture/settings.md`](../../architecture/settings.md)).

## `dart:developer`'s `log` never reaches `logcat`

```yaml
trap:
  binds:
    - mobile/lib/app_logging.dart
    - mobile/lib/main.dart
```

`log` from `dart:developer` posts to the VM service's Logging stream:
DevTools and an IDE show it, `logcat` and `flutter logs` do not, and a
release build has no service to post to, so on a phone the line is
simply gone. What reaches `logcat` is the engine's print, under the tag
`flutter`, in debug and release alike; `debugPrint` goes through it. So
the root listener `setUpAppLogging` puts on `Logger.root` writes with
`debugPrint`, and every `Logger` in the tree writes through that
listener. `main()` calls `bootstrapLogging` first after the binding,
which sets that listener up and logs one `INFO` line from
`Logger('main')` with the app's version, where a run starts when
reading `adb logcat -s flutter`. The same listener hands each record to
the log on the phone, at the level the person chose
([`architecture/log.md`](../../architecture/log.md)).

## Routing is on the phase, and on nothing else

`Command.start` settles which of the three phases the device is in, and
`CoreEvent.phaseChanged` carries a move, so a route change costs no
round trip. Each phase draws its screen; until there is a phase, the
route draws the start screen, and a phase that arrives — by the start's
answer or by an event — wins over a start that stopped.

**The listener goes on before `Command.start` is sent.** That command is
also what re-announces the status and every unacknowledged notice, and
there is no way to ask for those again but a second `Command.start`. A
start sent again after a refusal goes out under the same listener.

### Leaving the open phase pops every route pushed over it

```yaml
trap:
  binds:
    - mobile/lib/main.dart
```

The route swaps the widget `MaterialApp.home` draws, and nothing else.
Every screen, dialog and sheet the open phase pushes — the sync screen,
an editor, the account, the kit question — sits on `MaterialApp`'s one
navigator, above the home route and not under it, so the swap alone
ends none of them. The connect screen is drawn beneath them, the sync
screen goes on asking for the schedule every second, and an editor
stays open over an account that is closed.

So a `PhaseChanged` that moves the phase off `open` first pops every
route above the first, as the account screen's own sign-out does, and
only then draws the new phase. Each popped dialog answers its opener as
dismissed, and each page animates out over the new phase's screen. No
route is pushed in any other phase, and the core announces a phase only
when it moves, so no other move pops anything.

The popped routes stay mounted through their exit animation, and the
core answers every command in flight `NoAccount` at once on the
server's drop — inside that animation. A screen that closes itself
after a reply therefore checks that its own route is still the current
one, never `mounted` alone: otherwise its pop takes the connect screen
and leaves the app empty
([`architecture/auth.md`](../../architecture/auth.md#what-a-screen-must-re-check-after-every-await)).

A dialog opened after a reply has the same window, from the other
side. The kit offer runs on this route's own context, which outlives
the open phase, and its "could not be made" dialog follows a
`RecoveryKit` that the server's sign-out can be what refuses. So the
route hands the offer a check that the opening it was asked for is
still the current one, which `_followed` ends before the reply lands,
and the offer reads it before each dialog: `mounted` alone would push
that dialog over the connect screen, and a check of the phase alone
would let a late reply land in the next opening, beside that opening's
own question.

### A `MaterialApp` rebuild rebuilds the home route's page

```yaml
trap:
  binds:
    - mobile/lib/main.dart
```

`KeepcloneApp` rebuilds `MaterialApp` whenever the theme mode changes,
and `PhaseRoute` is drawn again even though nothing it holds moved:
`NavigatorState.didUpdateWidget` calls `changedExternalState` on every
route, and the route's `_forceRebuildPage` drops its cached page
(pinned Flutter, `widgets/navigator.dart` and `widgets/routes.dart`). So
`build` runs with the phase unchanged, and while a screen is pushed over
it — the theme is chosen on Settings.

Anything started from `build` therefore runs again on a redraw nobody
asked for. The kit question is started where `_phase` moves, in
`_settle`, and only on a move into open; `build` only draws. A test that
drives this redraw pumps `KeepcloneApp` and changes its `ThemeChoice`:
the shared harness pumps `MaterialApp` once and never rebuilds it.

## A start the keystore did not answer is sent again

`Command.start` reads the keyring and the device token through the
core's one secure-store port, each read bounded at five seconds by the
adapter. A phone's keystore can be slower than that after boot or under
memory pressure, and the core then refuses the start
`SecureStoreUnavailable`. That refusal is transient and a second start
is the whole cure: a refused start leaves the session closed and reads
both entries again.

So the route sends it again on its own, after a second and after three
more, while the start screen shows "Starting…" and, once a start has
failed, that the keystore is slow and it is still trying. When the third
start is refused too, the screen says so and offers Try again, which
sends one start per press — a person who has already waited should not
be pressed into another round of pauses. The old client had no bound on
the keystore at all and simply waited; the pauses give the slow phone
that wait back without holding the core's thread.

Every other refusal stops at once, with a sentence of its own and never
the thrown value (`lib/start_screen.dart` is the table):

```yaml
SecureStoreUnavailable: sent again twice, then Try again
SecureStoreRefused:     Try again — cheap, and it rarely cures it
CoreUnavailable:        no Try again. There is no core to send a start
                        to, and Command.start cannot bring one back. The
                        sentence names the cause where it has a cure
                        of its own:
  schemaAhead:          a newer version saved the notes; install it
                        again
  deviceFull:           the phone is full; free space, close keepclone
                        and open it again
  journalModeRefused:   the storage cannot keep the notes safely
  any other kind:       keepclone could not open its notes; Start over
a start over that failed: keepclone could not remove the notes; Start
                        over again
anything else:          a defect; Try again
```

A `CoreUnavailable` here is the refusal `start()` itself threw:
`BridgeCoreClient` keeps it and throws it for every command after it.
The schema versions and the core's message are in the log only; a
person cannot map a schema version to an app version.

Each refused start is logged once at `WARNING` under `PhaseRoute`: a
`CoreRefused` through its `toString`, a `Failure`'s case and the
platform's message; a `CoreUnavailable`, which has no `toString` of its
own, by its kind and message. Never a stored value. A refused start is
the start or the phase read that follows it, and nothing after: once
both have answered, an error while the route settles that phase is not
a refused start, so it is not logged, retried or told as one.

## Notes that will not open are started over, in the same process

"keepclone could not open its notes on this phone" covers a file an
earlier build or a broken disk left, a core thread that died while it
opened, and any open or migration error but the three with a cure of
their own. Each of the three has a cure that loses nothing, which
starting over would not give, so only this sentence offers Start over.

```yaml
asks first:   "Start over?" — every note on this device is removed, the
              person stays signed in, the notes that reached the server
              download again, and changes that never did are lost
              (`confirmStartOver`, over the one `confirmStep`)
what goes:    keepclone.sqlite and its -wal, -shm and -journal
what stays:   the keyring, the device token and the kept server address
              (RFC020 b, ADR-0008), the theme mode and the log's level,
              and the log on the phone, which says why the notes would
              not open
then:         the core binds the new database to the account from what
              stayed; the next start settles Enrolled and the opening
              screen downloads the notes
```

**Nothing is sent on the client that has no core.** The start over is
`CoreBindings.startOver`, a call beside the seam and not a `Command`:
there is no session to serve one. `main()` hands `KeepcloneApp` a
function that runs it and answers a new `BridgeCoreClient` started over
the same path and store (`BridgeCoreClient.startingOver`).

**The root swaps the client, and the route is keyed by it.**
`KeepcloneApp` holds the current client; a new one draws a new
`PhaseRoute` — a new listener and a first start — while the theme
choice above it stays. Restarting in the process is what works: a
refused start leaves the core's slot empty, so the next start spawns a
core over the new file, and Android may resume the same activity, so
`main()` would not run again on its own.

While it runs the screen shows "Starting…", then the opening screen. A
start over that fails says "keepclone could not remove the notes on
this phone." with the button again: each step of it is safe to repeat.
It logs one line under `PhaseRoute` either way — `INFO` once the
database was replaced, `WARNING` with the error's kind and message on a
failure — and neither names a path, an entry's value or the server's
address.

### The theme read Dart gave up on still holds the keystore

```yaml
trap:
  binds:
    - mobile/lib/main.dart
    - mobile/lib/start_screen.dart
```

`flutter_secure_storage` serves every call on one Android
`HandlerThread`, and the first call in a process loads its cipher from
the keystore — that is where a slow keystore costs. The theme read is
that first call. Its one-second timeout is Dart giving up on the future,
not the call ending: the worker is still busy with it, and the core's
first read at start queues behind it and spends its own five seconds
waiting there. That is why a slow keystore shows up as a refused start
rather than as a system-coloured first frame alone, and why the retry,
not a reordering, is the fix: with the core first, the theme read would
queue behind two core reads and paint system on every slow start, to
win the core back at most the second the theme held. A second start
lands on a worker that has drained.

The log's level is read beside the theme, with the same one-second
timeout, and queues behind it on the same worker. Once the theme read
has loaded the cipher it is a plain read, so on a slow keystore it adds
little to what the core's first read waits behind; when it is the one
that times out, the log keeps information until the next launch reads
it.
