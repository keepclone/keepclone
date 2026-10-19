# The shell, on Android

The Flutter app over the Rust core (ADR-0038). It is Android only: there
is no `linux/`, `web/` or `ios/` in this tree, and no plan to add one
while nothing needs it — iOS is its own task, and a desktop runner is one
`fvm flutter create --platforms=linux .` away for anybody who wants to
look at the app on a laptop, ignored rather than tracked.

An index. Each page below is the whole of its scope.

| Page | What it covers |
|---|---|
| [`architecture/android-build.md`](architecture/android-build.md) | how the app is built and run: what packs the core's `.so`, the TLS verifier's two halves, what the emulator does that looks like a bug, and what a bump of the Flutter pin re-checks |
| [`architecture/auth.md`](architecture/auth.md) | getting onto an account and staying on it: the phases and their screens, where a typed secret becomes a handle, and why every property of a secret field is pinned by hand |
| [`architecture/editor.md`](architecture/editor.md) | writing one note: why no keystroke waits for the core, what a write does to the keyboard's open composition, the view an offset is counted in, and checklist mode: a field per row, the rows the core answers, the drag |
| [`architecture/labels.md`](architecture/labels.md) | the labels screen: what it may decide and what only the core may, why every write re-reads `Labels`, and the sentence for each refusal |
| [`architecture/log.md`](architecture/log.md) | the log on this phone: the two places a record goes, the core's lines as an event, what a line may carry, the file and its caps, the level a person picks, and the share sheet the log leaves through |
| [`architecture/notes-list.md`](architecture/notes-list.md) | the notes list: how a view is opened, counted, windowed and closed, how a card's height is known before it exists, the two traps under the packing, selecting notes and what a batch of them is, the drawer's destinations, and the trash as the same view under another filter |
| [`architecture/pictures.md`](architecture/pictures.md) | a note's pictures: the picker and why a photo's shape is the decoder's answer, the collage the card and the editor share, a tile's states and its mark, why a failed load is evicted before it loads again, the presence handed across every push, and the viewer |
| [`architecture/settings.md`](architecture/settings.md) | the settings screen: the menus the shell offers and the bounds the core keeps, why the trash's seven days are no row, the theme mode the shell keeps and why it survives a sign-out, the dark theme, and the standing kit row |
| [`architecture/sync.md`](architecture/sync.md) | whether the notes are getting through: the timer over the core's schedule, what the core answers about sync and what it does not, the lifecycle mapping, the copy a horizon kept, picture uploads after the person leaves (the relay, the job, its notices), and the traps under them |
| [`slices/README.md`](slices/README.md) | how the shell is cut, and why the binding package is the core's and not this registry's |

What is *not* here, deliberately:

```yaml
the sync model, the wire, the data model:
  doc/architecture.md at the repository root — it spans both sides of
  the wire and is described once
the core itself, and the bridge:
  core/doc/architecture.md, core/doc/architecture/bindings.md
the Dart client of the same product:
  frontend/doc/architecture.md — a frozen reference, not built and not
  tested; read it for how something was solved
```

## The shape today

```text
lib/main.dart                  the composition root
  ├─ bootstrapLogging(…)        logcat and the log on the phone
  ├─ loadCoreLibrary('libkeepclone_flutter.so')
  ├─ ThemeChoice.read(…)        the theme mode, before the first frame,
  │  and the log's level beside it
  ├─ ChannelPictureUploads()    the platform's half of picture uploads,
  │  and the no-backup directory it names for their file copies
  ├─ BridgeCoreClient.starting(bindings:, databasePath:, mover:, store:)
  ├─ forwardCoreLines(…)        the core's lines into the log
  ├─ PictureUploads(core:, platform:, …)   one relay per client
  └─ KeepcloneApp → PhaseRoute → a screen per phase; each move into
     open tells the relay, which sends the core its report
lib/app_logging.dart           the one root listener: logcat and the
                               log on the phone, each at its level
lib/start_screen.dart          before there is a phase: the start
                               running, or why it stopped
lib/app_theme.dart             the app's light and dark, built from the
                               core's colours

lib/core/                      the seam, and the only way to the core
  core_bindings.dart           the ONE file naming package:keepclone_core
  core_client.dart             the interface: a stream out, a send in
  bridge_core_client.dart      it, over the generated functions
  core_account.dart  core_views.dart  core_notes.dart
  core_editor.dart   core_sync.dart   core_settings.dart
  core_uploads.dart                                the typed extensions
  core_secrets.dart            the two named secret crossings
  secure_store_adapter.dart    the keystore behind the core's one port
  core_log_lines.dart          the core's log lines, written through
                               Logger('core')

lib/auth/                      enrolment, opening, and the account's own
                               screens; the one place a secret crosses

lib/notes/editor/              the note editor: one text field, or one
                               per checklist row, over the core's
                               session, and the mapping under it

lib/notes/list/                the notes list: the view's lifecycle, the
                               masonry over it, the screen that holds
                               both, and the trash over the same view

lib/notes/pictures/            a note's pictures: the picker, the
                               collage the card and the editor share,
                               the tile and its mark, the viewer

lib/notes/labels/              the labels screen: the account's labels,
                               each write through the core

lib/settings/                  the settings screen, the theme mode the
                               shell keeps, and the standing kit row

lib/log/                       the log on this phone: the file, the
                               level a person picks, the screen, and
                               the share sheet

lib/sync/                      sync while the account is open: the timer
                               over the core's schedule, the lifecycle
                               feed, the indicator and its screen, the
                               banners, and the copy review; and, for
                               the whole process, the relay that carries
                               picture uploads to the platform's job

test/support/                  the shared fake of that seam, the widget
                               harness over it, the fake that holds its
                               answers, and the golden path read from
                               the core's own fixture
tool/measure/                  the same seam against the real library and
                               a running backend; not collected by
                               `fvm flutter test`

packages/keepclone_core/       the generated Dart half of the binding
android/app/src/main/jniLibs/  what `cargo ndk` writes; build output
android/…/MainActivity.kt      loads the library, then hands the TLS
                               verifier a JNI context; registers the
                               app's three channels, the sensitive copy
                               (SensitiveClipboard.kt), the log's
                               share sheet (LogShare.kt) and the
                               picture uploads (PictureUploadChannel.kt)
android/…/PictureUploads.kt    the process's queue of upload orders and
                               their answers, in memory; starts the job
  PictureUploadJob.kt          Android 14+: the user-initiated data
                               transfer job that sends after the person
                               leaves the app
  PictureUploadService.kt      below 14: the same as a data-sync
                               foreground service
  PictureUploadSender.kt       one PUT, by the platform's HTTP stack;
                               no redirect, no retry
  PictureUploadNotification.kt the running notice and the failure notice
android/…/res/xml/network_security_config.xml
                               what the platform's stack trusts, for the
                               job alone: the user store, and plain http
```

How a picture's upload goes, and when the job starts and ends, is
[`architecture/sync.md`](architecture/sync.md)'s "Picture uploads
after the person leaves".

## How the shell reaches the core

**One seam, four members.** `CoreClient` is a `Stream<CoreEvent>`, a
`Sent send(Command)` and two synchronous questions, what a return on a
line removes and what a title insert writes
(`doc/architecture/editor.md`), and nothing else; everything typed —
`openView`, `edit`, `syncPass`, `enrol` — is a hand-written extension
over that interface, grouped by subject. A fake implements four
members and gets the whole typed surface for free,
which is why five screen units can be written against it without five
fakes that disagree.

```text
SD  one command, and what comes back before it

 screen            ║ BridgeCoreClient      ║ actor thread (the Session)
 ──────────────────╫───────────────────────╫──────────────────────────
  core.edit(…) ────╫─▶ send(Command)       ║
                   ║   mints command_id ───╫─▶ dispatch(id, command)
                   ║                       ║    Session::dispatch
   events ◀────────╫── StreamSink ◀────────╫─── every CoreEvent, in order
   Future<Reply> ◀─╫───────────────────────╫─── the Reply, after them
```

The id is readable before the reply lands, which is the point: the core
puts a command's events on the stream **before** it answers, and an
event carries `Origin.local(commandId:)` so a screen tells its own echo
from another device's landing without counting what it has in flight.

A refusal is `Reply.refused(failure:)`, and the typed extensions turn it
into a thrown `CoreRefused` carrying the generated `Failure` — so a
happy path is one line and a screen that cares switches inside a
`catch`. `CoreUnavailable` is a different thing and means the actor is
not there; the answer to it is another `start()`.

`Phase.noAccount` — with the cause the connect screen reads — and
`Phase.enrolled` draw their screens
(`architecture/auth.md`) and `Phase.open` draws the notes list
(`architecture/notes-list.md`) with sync running over the whole of it
(`architecture/sync.md`); a card and the editor draw the note's pictures
(`architecture/pictures.md`). The screens the list's drawer names arrive
a unit at a time; what is not built answers a tap by saying so, and a
screen written before its feature is one the next task deletes.

Before there is a phase the route draws the start screen: the core
starting, and a start that stopped, in a sentence per refusal. A start
the keystore did not answer is sent again on its own
(`slices/app/app.md`).

## A scroll view can end under the navigation bar

```yaml
trap:
  binds:
    - mobile/lib/**/*_screen.dart
```

Since Android 15 the app is drawn edge to edge: the status bar and the
navigation bar lie over the app's own pixels, and Flutter hands their
strips to the page as `MediaQuery` padding. A `Scaffold` with an
`AppBar` takes the top strip for the bar and passes the bottom one and
the sides on to its `body`. What the body does with them depends on the
widget, and most do nothing:

```yaml
ListView, padding left null:  pads its scroll direction (its end clears
                              the bottom bar) and hands the side strips
                              to its children; a ListTile honours them, a
                              Padding, a Column or a button does not
ListView, padding given:      ignores it, and passes all of it on: its
                              end lies under the bottom bar, and only a
                              child that honours the side strips (a
                              ListTile) clears a side bar
SingleChildScrollView,
CustomScrollView:             never pad by it
SafeArea:                     pads by it, and tells its children it is
                              used, so a ListTile adds nothing again
```

So a page that scrolls ends with its last line or button under the
navigation bar, and sideways a stretched button or heading runs under a
side bar. Nothing fails in a test that does not set the padding: a hit
test lands on a button under the bar as well as beside it, because the
bar is not in the widget tree.

What to write: the page's whole `body:` in a `SafeArea` — every arm,
so the loading line and the failed read are inside it too. Content then
stops at the edge of the bar. A page meant to scroll under the bar, as
Keep's notes list does, cannot take one: it pads its scroll view's end
by `MediaQuery.paddingOf(context)` and removes that padding for its
children (`MediaQuery.removePadding`), or a `ListTile` adds the side
strip a second time. A test holds either by setting
`tester.view.padding` and checking where the last line is drawn.

## A centred column moves everything in it when it changes height

```yaml
trap:
  binds:
    - mobile/lib/start_screen.dart
    - mobile/lib/auth/opening_screen.dart
```

A `Center` puts a column's middle at the screen's middle. When the
column grows by `d`, its top moves up by `d/2`, and so does every line
in it. The screens a launch passes before the notes change height
while a person is looking at them: the line that the keystore is slow
appears under "Starting…" or "Opening your account…", a stop's sentence
and its buttons replace them, and Try again brings the first line back.
Centred, each of those moves the spinner, the words and the buttons.
Any alignment other than the top moves the top edge the same way, and
reserving room for the next state does not help, because the sentences
differ in length.

So the start screen and the opening screen hang their column from the
top, in the connect screen's shape: `SafeArea > SingleChildScrollView
(padding 24) > Align(topCenter) > ConstrainedBox(420)`. A line's place
then depends only on what is above it. The first line — the spinner,
"Opening your account…" or a stop's sentence — is always at the top,
and a slow line or a button is added below it without moving anything
above. The connect screen hangs from the top for the keyboard's sake
(`architecture/auth.md`, "A centred column moves every control when the
keyboard opens"); the reason here is the same move, caused by content.

One move is left: on the opening screen, a failed sign-out replaces the
refusal with "Signing out did not finish. Try again." and keeps both
buttons, which move by the difference in the sentence's height. It
comes after a question was answered and a wait, and the control that
can land under a tap meant for Try again is Sign out, which asks first.

`test/phase_route_test.dart` and `test/auth/opening_screen_test.dart`
hold it on a phone-sized view, comparing where each line is drawn
before and after the screen changes.
