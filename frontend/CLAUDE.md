---
applyTo: "frontend/**"
---

# Flutter client rules

**This tree is a frozen historic reference for the transition: not
built, not tested, removed when the maintainer chooses.** The client is
`mobile/`, over the Rust core in `core/`. Read this tree for how
something was solved; do not edit it, run its toolchain or import from
it. Nothing outside it builds, tests, binds or reads it, and the rules
below describe it as it stands, not how to work here.

Applies to everything under `frontend/`. General rules for the whole repo are
in the root `CLAUDE.md`; settled cross-cutting decisions are in `doc/adr/`
at the repo root, and the sync model — which spans both sides of the wire —
is described once in `doc/architecture.md` there. This file covers Dart and
Flutter specifics only.

See `doc/architecture.md` for how this client is actually built and why.

Flutter pinned with fvm, `drift` over SQLite for local storage, `flutter_bloc`
cubits wired with `provider`, `appflowy_editor` for the note body, `freezed`
and `json_serializable` for models.

## Commands

This project pins Flutter with [fvm](https://fvm.app/), so every command
goes through it:

```bash
cd frontend                          # only the frontend uses fvm!

fvm flutter pub get
fvm flutter analyze                  # static analysis; keep it at zero issues
fvm flutter test                     # unit + widget tests
fvm dart run build_runner build
fvm dart format .
```

`fvm flutter analyze` must be clean before you consider a change done. Run
`build_runner` after touching anything annotated `@freezed` or
`@JsonSerializable`, and after changing a drift table.

Explain the benefit of any new `pub.dev` dependency before adding it, and add
it with `fvm flutter pub add <name>` (`dev:<name>` for a dev dependency)
rather than hand-editing `pubspec.yaml`.

Lints come from `package:flutter_lints` through `analysis_options.yaml`,
which also turns on `unawaited_futures` and excludes `lib/_gen/**`. When a
rule is wrong for this project, change that file rather than scattering
`// ignore:` at the call sites.

## Project structure

* **Feature-first, flat**, mirroring the backend's package-by-feature
  layout: `notes/`, `auth/`, `sync/`, each with `data/ domain/
  presentation/` inside. Shared plumbing is in `core/`; `database/` holds
  `AppDatabase` and the migrations. See `doc/architecture/layers.md`.
* **A table definition belongs to its feature**, not to a schema folder --
  `notes/data/notes_table.dart`, not `database/tables/`. `AppDatabase` is a
  composition root and may import all of them.
* `lib/main.dart` is the entry point; `lib/app.dart` is the composition root.
* **Generated files always land in `lib/_gen`**, mirroring the source tree.
  `@freezed` classes need the `abstract` (or `sealed`) modifier — a recent
  requirement of the package, and the error it produces does not say so.

## Dart and Flutter style

Follow [Effective Dart](https://dart.dev/effective-dart). Naming, function
size, immutability and error handling are in the root `CLAUDE.md`. What is
worth restating here, because it is what gets missed:

* **Composition over inheritance**, for widgets and for logic alike.
* **Small private `Widget` classes, not private methods returning a
  `Widget`.** A helper method rebuilds with its parent; a class can be
  `const` and can stop the rebuild there.
* **`const` constructors wherever they are possible**, in `build()` above all.
* **Lazy builders for anything that can grow** — `ListView.builder`,
  `SliverList`, never a mapped list of children.
* **No expensive work in `build()`.** `compute()` moves a genuinely costly
  computation off the UI isolate.
* **Soundly null-safe.** Avoid `!` unless the value cannot be null.
* **Exhaustive `switch` expressions and pattern matching** where they shorten
  the code, and records where a whole class would be ceremony.
* **No trailing comments.**

## State management and wiring

* **Cubits, not blocs** (`flutter_bloc`). Nothing here has an event stream
  worth modelling, so a cubit with named methods is the smaller thing that
  fits.
* **`provider` for injection**, obtained with `context.read<...>()`. Cubits
  and repositories are always reached that way. Below the widget tree it is
  plain constructor injection, so classes stay testable.
* **A slice's wiring lives in its module file** — `core/module.dart`,
  `auth/auth_module.dart`, `notes/notes_module.dart`, `settings/`, `sync/` —
  not in `Provider`s scattered through screens.
* **`ValueNotifier` with `ValueListenableBuilder` for a genuinely local
  single value.** Do not stand up a cubit to hold one bool.
* Presentation carries no business logic and no storage; see the root rules.

## Routing

This app has **no router**, deliberately. Its screens are reached with plain
`Navigator` pushes from the list and the editor, and the sign-in gate is a
`ValueListenableBuilder` on `AuthService.session` in `app.dart`, not a
redirect.

**If** a router becomes warranted — deep links, web URLs, restoring state
into a nested route — use `go_router` with typed routes via
`go_router_builder`, and move the auth gate into its `redirect`, so an
unauthorized user lands on the login screen and returns to where they were
headed afterwards. A further screen on its own is not that reason; the screen
count has grown a long way past the point this note was first written and
`Navigator` has not yet cost anything.

## Serialization

* `json_serializable` with `fieldRename: FieldRename.snake`. The wire format
  is snake_case on both sides — the backend does the same globally through
  Jackson's naming strategy — and the two must not drift.
* Models are `freezed` classes; do not hand-write `copyWith` or equality.

## Logging

**Never use `print`.** This project depends on `logging`, not `logger`; see
`lib/core/logging/app_logger.dart` for how it is set up, and prefer a named
`Logger` per class over top-level calls.

## Testing

General testing rules (Arrange-Act-Assert, fakes over mocks, naming) are in
the root `CLAUDE.md`. Dart specifics:

* **Assertions:** use `package:checks` (`check(x).equals(y)`), not the
  default matchers. Note `deepEquals` for collections — `equals` on a Map or
  List compares identity and will pass or fail for the wrong reason.
* **Unit tests:** `package:test`. **Widget tests:** `package:flutter_test`.
* **Databases:** `AppDatabase(NativeDatabase.memory())` per test, closed in
  `tearDown`.
* **Widget tests** are written with `testWithHarness` in
  `test/support/test_harness.dart`, which builds the harness and owns the
  teardown; read the comments there before changing it, as the ordering is
  load-bearing.
* **In a widget test, never await a drift stream** (`watchX().first`
  deadlocks against the fake clock, and `tester.runAsync` does not help).
  Pump and assert through the tree, or await a future read; a stream's own
  contract belongs in a VM test. See `doc/architecture/testing.md`.
* **Fakes go in the test file** that uses them, as small classes
  implementing the real interface. No `mockito`/`mocktail`.
* **Network:** inject an `http.Client` and use `package:http/testing.dart`'s
  `MockClient`. Never let a unit test reach the network.
* **Cross-boundary tests** never go under `test/`: `fvm flutter test`
  collects `test/` and only `test/`, so a check that needs a running stack
  belongs in a test root of its own, run when somebody asks for it and
  never because a container happened to be up. It fails rather than skips
  when the stack it needs is missing or older than the branch. Such a check
  deliberately does *not* use
  `package:integration_test`, which is for device-driven UI runs and would
  force the whole suite to need a device — and for the same reason the
  directory must never be called `integration_test/`, which flutter reads
  as exactly that. `tool/golden_path_check.py` covers the on-device path
  instead.
* **`tool/golden_path_check.py` drives the whole golden path on a device**
  through `adb` — enrol on a real server, create, edit, format, label,
  delete to the trash, sync — and checks each step twice over: once against
  what the screen publishes, and once against the on-device SQLite file. It
  needs a connected device or emulator *and* a running backend
  (`cd .. && docker compose up -d`), so it is not part of
  `fvm flutter test` and is run by hand.
* **A change to the local schema or to the golden path updates that check in
  the same pass.** It is the one thing here that no test covers — nothing
  fails when it goes stale, so it goes stale silently, which is exactly what
  happened the last time: it went on querying three tables and a column that
  no longer existed while four documents went on citing it as the on-device
  check.
  Its assertions name the columns they read, so a renamed column is a
  one-line fix at the time and an archaeology exercise later.

## Theming

`lib/core/theme/app_theme.dart` is where colors are decided, and the only
place they are.

* **Material 3, seeded.** `ColorScheme.fromSeed` derives both brightnesses
  from one seed color; `MaterialApp` gets `theme` and `darkTheme`, and
  `themeMode` follows the device preference the settings screen writes.
* **Take colors from the scheme** (`Theme.of(context).colorScheme`) and text
  styles from `Theme.of(context).textTheme`. A hardcoded `Color` in a widget
  is a bug in one brightness or the other.
* **Colors that carry meaning rather than style go in the `StatusColors`
  `ThemeExtension`**, not into the scheme. The seed *is* amber, so a warning
  taken from the scheme would read as decoration — the reasoning is written
  out in `app_theme.dart` and is worth reading before adding a token.
* **Style components through `ThemeData`** (`appBarTheme`, `cardTheme`, ...)
  rather than widget by widget, and state-dependent values through
  `WidgetStateProperty.resolveWith`.

## Layout

* **Responsive by construction:** this client ships to Android, web and Linux
  desktop from one tree, so make size decisions with `LayoutBuilder` or
  `MediaQuery` rather than assuming a phone.
* **Overflow-safe by default:** `Expanded` or `Flexible` inside a `Row` or
  `Column` — not both in the same one — `Wrap` where children should move to
  the next line, and a `.builder` constructor for any list that can grow.

## Accessibility

* Text contrast of at least 4.5:1, and 3:1 for large text, in both
  brightnesses.
* The UI has to stay usable when the system font scale is raised; test it
  rather than assuming.
* **A control whose meaning is its icon needs a name, not just a tooltip.**
  `semanticLabel:` on the `Icon`, beside the tooltip and never instead of
  it. A tooltip does not reach the accessibility tree, and the annotation
  that looks right puts the name on the wrong node — `cairn context` on any
  `presentation/` file has both, and
  `test/notes/button_names_test.dart` is what fails.
