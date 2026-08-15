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
learned the expensive way ([`things-that-bit-us.md`](things-that-bit-us.md)
has the detail):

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
  ([`things-that-bit-us.md`](things-that-bit-us.md)).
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

`tool/golden_path_check.py` drives the real app on a connected
device or emulator via `adb`, walking the golden path in the order a new
user meets it: enrol on a real server, create a note, edit it, format it,
label it, restart the app, delete it to the trash, and sync each of those.
It asserts twice over — once against what the screens publish, and once
against the on-device SQLite file, which is where the heading node, the
`note_labels` row, the `trashed_at` stamp and the draining outbox are. It
needs a running backend, because enrolment is against a real server, and it
is run by hand rather than as part of `fvm flutter test`.

Two things it had to work around are worth knowing before changing it.
**Icon-only buttons publish no accessible name**: Flutter maps an
`IconButton`'s tooltip to Android's `setTooltipText`, which
`uiautomator dump` does not record, so pin, formatting, more and account
come out of the tree anonymous and are found by their place in a bar
instead. And **the editor's bottom bar sits behind the soft keyboard rather
than above it**, while the dump still reports it at its unshifted position —
so the check puts the keyboard away before reaching for that bar, exactly as
a user has to.

`test/integration/live_backend_sync_test.dart` runs the real sync stack
against a real backend (`cd ../backend && docker compose up -d`), driving
two simulated devices through push and cross-device pull. It's the only
test that catches the client and server disagreeing about the wire format,
since everything else stubs the network out. It skips itself when no
backend is reachable.
