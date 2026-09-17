# test-support — the harness every widget test is written with

```text
support/test_harness.dart   testWithHarness: builds the tree, owns teardown
support/test_services.dart  the real services, over an in-memory database
support/test_auth.dart      a signed-in session, and a keyring to match
support/test_keys.dart      fixed keys, so a sealed payload is reproducible
flutter_test_config.dart    a 30-second timeout, so a deadlock fails
```

## Why it is a slice with no `may_depend_on`

It sits entirely in a test root, and the dependency rule governs the
source roots (`doc/architecture/slices/schema.yml`). This slice's whole job
is to build other slices' real objects — services over an in-memory
database, a session, a keyring — and recording each of those as a published
port would turn the registry into a list of fixtures.

It is registered all the same, because ownership has no exemptions: every
tracked file under the test root, `frontend/test`, belongs to exactly one
slice.

## What a change here obliges

**Widget tests here are sociable**, on purpose: `testWithHarness` builds the
real services against `AppDatabase(NativeDatabase.memory())`, so a test
exercises the slice rather than a mock of it
([`testing.md`](../../architecture/testing.md)). The ordering inside the
harness is load-bearing and the comments there say why — read them before
changing it.

**Never await a drift stream in a widget test.** `watchX().first` deadlocks
against the fake clock, and `tester.runAsync` does not help. That is what
the 30-second timeout in `flutter_test_config.dart` turns from a ten-minute
hang into a named failure.

**That config reaches every file under `frontend/test`,** not only the
widget tests, because the binding it initialises installs an
`HttpOverrides` answering 400 to everything
([`testing.md`](../../architecture/testing.md#the-bindings-httpoverrides-reaches-every-file-in-the-suite)).
A check that has to reach a real server therefore cannot live under
`frontend/test`; it needs a test root of its own, and a config placed at
`frontend/`'s root would be found from both trees and undo that.
