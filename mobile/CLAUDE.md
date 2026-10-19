---
applyTo: "mobile/**"
---

# Flutter shell rules

Applies to everything under `mobile/`. General rules for the whole repo
are in the root `CLAUDE.md`; settled cross-cutting decisions are in
`doc/adr/` at the repo root, and the sync model — which spans both sides
of the wire — is described once in `doc/architecture.md` there. This file
covers Dart and Flutter specifics only.

See `doc/architecture.md` beside this file for how the app is built and
run, and `doc/slices/README.md` for how it is cut.

**This tree is Android only.** There is no `linux/`, `web/` or `ios/`,
and none is added "while we are here": a desktop runner is one
`fvm flutter create --platforms=linux .` away and is ignored rather than
tracked, and iOS comes with the task that owns it.

**`frontend/` is a frozen reference: not built, not tested.** It is a
Dart client of the same product, kept to be read for how something was
solved; do not edit it, run its toolchain or import from it.

## Commands

Flutter is pinned with [fvm](https://fvm.app/) through `.fvmrc`, so every
command goes through it and starts from this directory:

```bash
cd mobile

fvm flutter pub get
fvm flutter analyze                  # static analysis; keep it at zero
fvm flutter test                     # unit + widget tests; no core library
fvm flutter test tool/measure        # the real core, on the host, by path
fvm dart format .
```

`fvm flutter analyze` must be clean before you consider a change done.

The core's library is **not** built by Gradle. `cargo ndk` writes it into
`android/app/src/main/jniLibs/` and Gradle only packs what is there, so a
Rust change that has not been through that line is simply not in the APK —
`doc/toolbox.md` at the repository root has the row, and
`doc/architecture/android-build.md` beside this file has the reasoning.

Explain the benefit of any new `pub.dev` dependency before adding it, and
add it with `fvm flutter pub add <name>` (`dev:<name>` for a dev
dependency) rather than hand-editing `pubspec.yaml`.

Lints come from `package:flutter_lints` through `analysis_options.yaml`,
which also turns on `unawaited_futures`. When a rule is wrong for this
project, change that file rather than scattering `// ignore:` at the call
sites.

## Project structure

* **Feature-first, flat**, mirroring the backend's package-by-feature
  layout: `notes/`, `auth/`, `sync/`, each with `data/ domain/
  presentation/` inside, and shared plumbing in `core/`. Nothing but the
  entry point exists yet; a directory arrives with the feature that needs
  it.
* `lib/main.dart` is the entry point and, for now, the composition root.
* **`packages/keepclone_core/` is not this tree's code.** It is the
  generated Dart half of `core/bindings/flutter/src/api.rs` and belongs
  to the core's slice registry; it lives here because `fvm` runs only
  where the Flutter pin is. Regenerating it is the core's business
  (`doc/toolbox.md`), and nothing here edits it by hand.
* **The core is reached through `lib/core/` and nowhere else**, and
  `lib/core/core_bindings.dart` is the one file that names
  `package:keepclone_core`. The generated value classes are re-exported
  from there and reached everywhere — they are the seam's vocabulary,
  and a second set of models with a converter between them is the layer
  a typed bridge exists to remove. `doc/slices/core/core.md` is the
  page, and `doc/toolbox.md` the gate line.

## Dart and Flutter style

Follow [Effective Dart](https://dart.dev/effective-dart). Naming,
function size, immutability and error handling are in the root
`CLAUDE.md`. What is worth restating here, because it is what gets
missed:

* **Composition over inheritance**, for widgets and for logic alike.
* **Small private `Widget` classes, not private methods returning a
  `Widget`.** A helper method rebuilds with its parent; a class can be
  `const` and can stop the rebuild there.
* **`const` constructors wherever they are possible**, in `build()` above
  all.
* **Lazy builders for anything that can grow** — `ListView.builder`,
  `SliverList`, never a mapped list of children.
* **No expensive work in `build()`.** Work that belongs to the core goes
  over the bridge, which is asynchronous on the Dart side by
  construction.
* **Soundly null-safe.** Avoid `!` unless the value cannot be null.
* **Exhaustive `switch` expressions and pattern matching** where they
  shorten the code, and records where a whole class would be ceremony.
* **No trailing comments.**

## State management and wiring

* **Cubits, not blocs** (`flutter_bloc`), when state management arrives.
  Nothing here has an event stream worth modelling, so a cubit with named
  methods is the smaller thing that fits.
* **`provider` for injection**, obtained with `context.read<...>()`.
  Below the widget tree it is plain constructor injection, so classes
  stay testable.
* **A slice's wiring lives in its module file**, not in `Provider`s
  scattered through screens.
* **`ValueNotifier` with `ValueListenableBuilder` for a genuinely local
  single value.** Do not stand up a cubit to hold one bool.
* Presentation carries no business logic and no storage; see the root
  rules.

## Routing

This app has **no router**, deliberately, as the client it replaces has
none: screens are reached with plain `Navigator` pushes. **If** one
becomes warranted — deep links, restoring state into a nested route —
`go_router` with typed routes via `go_router_builder` is the choice, and
the auth gate moves into its `redirect`. A further screen on its own is
not that reason.

## Logging

**Never use `print`.** Use `package:logging` with a named `Logger` per
class — a private top-level `final _logger = Logger('BlobImage')` in the
file that logs, named after the class, or after the function where
there is no class.

`lib/app_logging.dart` holds the one `Logger.root.onRecord` listener,
set up first in `main()` by `bootstrapLogging`. It writes each record
to two places. One is `debugPrint`, which on Android lands in `logcat`
under the tag `flutter`, in debug and release alike: every level in
debug, `INFO` and above in release. The other is the log on the phone,
a file the person reads and shares from Settings → App log, at the
level they chose (`doc/architecture/log.md`).
`dart:developer`'s `log` never reaches `logcat` — it is DevTools only —
so it is not a way to log here. The core logs through no crate: it
raises its lines as `CoreEvent.logged`, which `lib/core/` writes
through `Logger('core')`, so they reach both places.
`MainActivity.kt` logs under the tag `keepclone`.

**A person may send the log to anyone**, so no log line carries note
text, a title, a checklist item, a label or device name, the server's
address, key material, a recovery phrase or a device token: plaintext
does not leave the device through a log either. Log a case, a count or
a status code. A logged error is written through its `toString`, so an
exception that holds a command, a reply or a failure names their cases
and none of their payload (`CoreAnsweredOtherwise`, `CoreRefused`);
never log a `Reply`, a `Failure` or a `Note` whole, whose generated
`toString` prints every field.

## Testing

General testing rules (Arrange-Act-Assert, fakes over mocks, naming) are
in the root `CLAUDE.md`. Dart specifics:

* **Assertions:** use `package:checks` (`check(x).equals(y)`), not the
  default matchers. Note `deepEquals` for collections — `equals` on a Map
  or List compares identity and will pass or fail for the wrong reason.
* **Unit and widget tests:** `package:flutter_test`.
* **`fvm flutter test` must pass with no core library present.** It is
  what a fresh checkout runs, and it runs before anything has been
  cross-built. Inject what the core would answer; never open the native
  library from `test/`.
* **`tool/measure/` is the root that does need the library.** It opens
  the host build by path and fails, not skips, when it is not there.
  `fvm flutter test` does not collect it, which is the whole reason it is
  not under `test/`.
* **Fakes go in the test file** that uses them, as small classes
  implementing the real interface. No `mockito`/`mocktail`. **The one
  exception is the core's seam, in `test/support/`**:
  `fake_core_client.dart`, the harness beside it, and
  `withholding_core.dart`, which holds that fake's answers to the
  commands a test picks until the test lets them through. Every screen
  is written against one seam, and a fake of it copied per unit is
  several fakes that disagree about what the core does, or about when
  it answers.
* **Network:** nothing in this tree opens a socket. The core does, with
  its own TLS (ADR-0042); a Dart-side HTTP client is not how this app
  reaches a server.

## Theming

Material 3, with both brightnesses' colours fixed in the core and read
from its `theme()` before the first frame; `lib/app_theme.dart` builds
the `ThemeData` from them, role for role, and derives none. What a
note's colour paints is the core's answer too, painted by
`lib/notes/colour/note_palette.dart`; no file here parses a hex or holds
a colour rule (P001, ADR-0033).
`themeMode` follows the choice the settings screen stores for this
device — system, light or dark — read before the first frame
(`doc/architecture/settings.md`). **Take colours from the scheme**
(`Theme.of(context).colorScheme`) and text styles from
`Theme.of(context).textTheme`: a hardcoded `Color` in a widget is a bug
in one brightness or the other.

## Layout

* **Responsive by construction**, even on one platform: a phone in
  landscape, a tablet and a folded screen are all this target. Make size
  decisions with `LayoutBuilder` or `MediaQuery`.
* **Overflow-safe by default:** `Expanded` or `Flexible` inside a `Row`
  or `Column` — not both in the same one — `Wrap` where children should
  move to the next line, and a `.builder` constructor for any list that
  can grow.

## Accessibility

* Text contrast of at least 4.5:1, and 3:1 for large text, in both
  brightnesses.
* The UI has to stay usable when the system font scale is raised; test it
  rather than assuming.
* **A control whose meaning is its icon needs a name, not just a
  tooltip.** `semanticLabel:` on the `Icon`, beside the tooltip and never
  instead of it — a tooltip does not reach the accessibility tree.
