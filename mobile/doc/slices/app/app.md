# app — the composition root, and what it routes on

```text
lib/main.dart          opens the core's packed library, reads the theme
                       mode, starts the core over the keystore and a
                       database path, and routes on the phase
lib/app_theme.dart     the app's light and dark, decided in one place
lib/app_logging.dart   the root logger's level and the one listener
                       every Logger writes through
test/                  the routing, the theme mode and the log line, over
                       the shared fake and a fake keystore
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
`runApp`, so the first frame of any phase — the probe, the welcome, the
sign-in — is already in the chosen mode; the read gives up after a
second and answers system. `KeepcloneApp` holds the `ThemeChoice`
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
listener. `main()` calls `bootstrapLogging` before anything else, which
sets that listener up and logs one `INFO` line from `Logger('main')`
with the app's version, where a run starts when reading
`adb logcat -s flutter`.

## Routing is on the phase, and on nothing else

`Command.start` settles which of the three phases the device is in, and
`CoreEvent.phaseChanged` carries a move, so a route change costs no
round trip. What each route draws is `F111` through `F116`; what is
there is a probe, and it is what proves the bridge answers.

**The listener goes on before `Command.start` is sent.** That command is
also what re-announces the status and every unacknowledged notice, and
there is no way to ask for those again but a second `Command.start`.
