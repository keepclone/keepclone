# core — the seam in front of the Rust core

```text
lib/core/core_bindings.dart       the ONE file that names
                                  package:keepclone_core, and the
                                  generated free functions as an
                                  interface
lib/core/core_client.dart         CoreClient: a stream, a send and two
                                  synchronous questions. Sent,
                                  CoreRefused, and the three helpers
                                  every typed extension is built on
lib/core/bridge_core_client.dart  that interface over the real bridge
lib/core/core_account.dart        the typed surface, by subject:
lib/core/core_views.dart            the lifecycle, the projections, the
lib/core/core_notes.dart            list's commands, the editor session,
lib/core/core_editor.dart           the pass and the status, and the
lib/core/core_sync.dart             account's settings and this
lib/core/core_settings.dart         device's
lib/core/core_uploads.dart        the two commands a shell that carries
                                  picture uploads sends: its report and
                                  each order's answer, passed unread
lib/core/core_times.dart          every time the core answers, as a
                                  DateTime: one getter per field, the
                                  one place a unit is known
lib/core/status_presence.dart     StatusPresence: the last Status and a
                                  signal that it may have moved, the
                                  port a pushed editor and the pictures
                                  read sync's presence through
lib/core/core_secrets.dart        the only file that crosses a secret
lib/core/secure_store_adapter.dart  the keystore behind the core's one
                                  port; never throws, always times out
lib/core/core_log_lines.dart      the core's log lines, written through
                                  Logger('core') at the level it gave
test/support/                     the shared fake, the harness, the
                                  fake that holds its answers, the
                                  golden path's walks read from the
                                  core's own fixtures, and the app's
                                  colours read from its theme fixture
                                  (theme_fixture.dart), which the
                                  harness draws under
test/core/                        what this slice claims, with no core
                                  library present
tool/measure/                     the same seam against the real one:
                                  the version, a start over, and the
                                  whole slice against a running backend
```

## The fake answers the walks the core's own test replays

`core/crates/keepclone-core/fixtures/golden-path/` holds one file per
walk over an open account, in the vocabulary's own serde JSON, with
every reply and every event the core raised:

```yaml
typing:    a view opened, a note made, a title and a line typed, the
           note read back, the list windowed; the note opened again,
           its word made bold, and the marks under it asked for
sync:      another device's note brought in by a pass and drawn, and its
           later edit arriving in the open note
pictures:  another device's picture named on a card, then its bytes
           brought by a transfer pass
trash:     a note trashed, seen and opened in the trash, restored
labels:    a label created, put on a note, filtered by and renamed
checklist: a checklist with a nested row, a ticked row and the greyed
           parent above it, and the marks over its plain text
```

Two readers: `core/crates/keepclone-core/tests/golden_path.rs` drives
each step of each walk through a real `Session`, on an account of its
own, and asserts the file is what the core answers; and
`mobile/test/support/golden_path.dart` decodes every step for a widget
test. One walk per file, because a step added to a walk changes every
later step's command id, and that change stays inside the one walk.

So the fake is not a guess. A change to the vocabulary that moves a
reply fails in Rust, where somebody is looking, rather than leaving a
screen written against a fake that is quietly wrong. A walk is written
by hand, and the replay's failure, which prints what the core did
answer, is how a step is filled in.

A widget test takes a walk two ways:

- **Replayed in its order**: `FakeCoreClient.replaying(GoldenPath.read(
  'typing'))` answers each command with the next step and throws on a
  command out of that order.
- **One reply by name**: `GoldenPath.read('checklist').reply(
  'checklistNote')` is the reply of the step the file names so, for a
  screen that sends its commands in an order of its own, which a real
  screen does. `test/notes/editor/recorded_checklist_test.dart` draws the
  editor that way.

`test/core/golden_path_test.dart` decodes every step of every walk, so
a message name the decoder lacks fails the suite at once rather than
the first test that happens to read it.

**Another device's actions are not steps.** A step's `before` names an
arrangement — `anotherDeviceWritesANote`, `anotherDeviceEditsTheNote`,
`anotherDeviceAttachesAPicture` — which the Rust replay runs on a second
device of the same account before it sends the step. As a step it would
put picture bytes or the joining secret into the file, and would shift
the command ids an `Origin.local` names. The Dart reader does not read
the field.

**A pass's events come after its reply.** A pass is answered `accepted`
at once and runs on, so its step splits its events as the binding sends
them: `events`, what the command raised, before the reply, and
`eventsAfterReply`, what the pass's calls raised up to its
`passFinished`, after it. The replaying fake keeps that order, raising
the second list on a turn of the event loop after the reply, so a screen
test replaying `sync` or `pictures` sees the order the app sees.

Two things a walk deliberately does not carry. **No secret**: a
`SecretString` is an opaque handle a shell can only make by calling into
the core library, and `fvm flutter test` runs without one — so enrolment
is not in a walk and the Rust preamble does it instead. **No encoded
bytes**: `F099` carries the same files across `postMessage`, where a
`Vec<u8>` is a number array at four times the size. A test in
`golden_path.rs` holds each of the two for every walk.

A value the core mints is written `$name` and is a hole: the Rust replay
binds it to whatever the real core answered and substitutes it into
every later command, and the fake uses the name itself, since on that
side nothing but consistency matters. A hole spelled twice is one value:
a checklist's context row and its line's unchecked row share theirs.

## The shared fake refuses a read of a note no session holds

```yaml
trap:
  binds:
    - mobile/test/support/fake_core_client.dart
```

The core refuses `Command::Note` with `NoteNotOpen` unless a session
holds the note (`application/editor.rs` `read_note`). So does
`FakeCoreClient`, before it asks the test's answer. A session is held
from an `OpenNote` answered `Done`, or from a `CreateNote` answered with
the new note's id, since the core holds a session over the note it
makes (`account/notes.rs` `create_note`). It is held until a
`CloseNote` of that note, however the close was answered, or any
`Start`. A test that reads a note it neither opened nor made gets the
refusal, whatever its own answer says.

Why the rule lives in the shared fake and not in each test's answer: a
fake that answers any read passes an editor that reads after its close.
On the device that editor keeps every empty new note, and "Empty note
discarded" never shows. A rule each fake opts into is forgotten by the
next fake. A replayed walk is not checked, since its answers are the
core's own.

## The shared fake fails a reply the way the bridge does

`BridgeCoreClient.send` never throws. A core that has stopped fails
the reply with `CoreUnavailable`, and that is the only failure besides
the typed extensions' `CoreRefused` and `CoreAnsweredOtherwise`. So a
test's answer that throws fails the reply and `send` returns, and a
test that stands for a stopped core throws `CoreUnavailable(stopped)`,
never a `StateError`. A screen that sends without awaiting then meets
the failure as unhandled, as it would on the device. The one throw out
of `FakeCoreClient.send` is a replayed walk's order check, because that
is the test failing, not the core.

## A tap in an editor field locks it under a fake that answers `Done`

```yaml
trap:
  binds:
    - mobile/test/support/fake_core_client.dart
    - mobile/lib/core/core_editor.dart
    - mobile/lib/notes/editor/open_note_editor.dart
```

`FakeCoreClient.plainly`, and any test answer that falls back on
`Reply.done()`, answers `Done` to every command it does not name. A tap
in the title or the body moves the caret, and the editor sends an
`Edit` for it, then a `HoldCaret`, and a `ResolveCaret` when it
reconciles. `core_editor.dart` takes `Done` to any of the three as
`CoreAnsweredOtherwise`, a shell and core out of step. On the `Edit`
or the `ResolveCaret` the editor locks, as on any trouble (`editor.md`,
"The second cause is trouble"): every control greys and the screen
says the app could not reach its core. On the `HoldCaret` it only logs,
since a hold carries nothing written. A test that only reads the
screen passes; the first one that taps a field sees a locked editor.

Answer the three as the core does. `Edit` answers `Edited`, with the
note's `canUndo` and `canRedo`. `HoldCaret` answers `CaretHeld` with a
new token, which replaces the one before it, since the core keeps one
held caret per open note. `ResolveCaret` answers `CaretAt` with the
held position for the newest token, and `NoSuchAnchor` for an older
one (`editor.md`, "The anchor has to exist before the news arrives").

## The interface has four members, and everything typed is an extension

`CoreClient` is a `Stream<CoreEvent>`, a `Sent send(Command)`, an
`int removedByReturn(String line)` and a `TitleInsertion
titleInsertion(int titleLength, String text)`. A screen unit writes a
fake by implementing four members, not seventy, and the typed surface
it calls — `openView`, `edit`, `enrol` — is an extension over the
interface, written once here. So a fake cannot drift from the bridge:
there is nothing on the bridge side to drift from.

**The last two members answer at once, and are not commands.** They
are the core's two synchronous calls
(`core/doc/architecture/bindings.md`, "A call is synchronous only
because it is pure"): what a return on a line removes, and what a title
insert writes, each of which the editor draws before the frame
(`mobile/doc/architecture/editor.md`). Neither is ordered with `send`
and no gate holds them. `BridgeCoreClient` asks the library whether or
not the core started. Where the library throws it logs, and answers 0
for a return and the insert as asked, uncut, for a title: a throw there
would stop the editor before it sent the keystroke. The shared fake
knows no marker, no title limit and no fold: it answers what the test
wrote into `returnRemoves` and `titleInsertions`, 0 for any other line
and any other insert as asked.

**The app's colours are not on the client.** `CoreBindings.theme()`
answers them from the library, pure, with no started core, and `main`
reads it once beside the theme mode, before `runApp`, to build the two
`ThemeData` (`lib/app_theme.dart`). A widget test draws under the same
colours from `fixtures/theme.json`, which the core's own test holds
equal to `theme()`, as the walks are held to the session.

**Starting over is not a member, and not a command.** It runs where no
session exists — after a start that could not open the notes — so there
is nothing to `send` it to and no client for it to be a member of. It
is `CoreBindings.startOver`, beside `start`, and
`BridgeCoreClient.startingOver` runs it and then answers a client
started as `BridgeCoreClient.starting` starts one, over the same path
and store; a refused removal is thrown and nothing is started. The
`app` slice holds the client and swaps it (`../app/app.md`).

**`Sent` answers the command id before the reply.** The core puts a
command's events on the stream and answers afterwards, so a screen that
waited for the reply to learn its id would already have missed its own
echo. `Origin.local(commandId:)` is how a screen tells its keystroke's
echo from another device's edit.

**A refusal is a throw, from the extensions only.** `send` answers the
whole `Reply` for a caller that wants to match on it; the typed methods
answer the value and throw `CoreRefused` carrying the `Failure`. A screen
that branches on one refusal writes a `switch` inside the `catch`, which
is what an enrolment ladder needs and nothing else does.

## Every feature slice reaches the core through here

That is the rule this slice exists to carry, and `cairn arch check`
enforces the half it can see: a feature slice's `may_depend_on` names
`core` and the port it goes through. The other half is a gate line
(`doc/toolbox.md`), because a foreign `package:` prefix resolves to
nothing in this registry — `mobile/packages/keepclone_core/lib` belongs
to the core's registry, not this one:

```sh
grep -rn "^import 'package:keepclone_core" mobile/lib | wc -l   # 1
grep -rln "revealSecret\|secretFromText" mobile/lib | wc -l     # 1
```

The first is `core_bindings.dart` and the second `core_secrets.dart`.
**The generated value classes are reached everywhere** — they are the
interface's vocabulary, and a rule that kept them in one slice would
force a second set of models with a converter between them, which is the
mapping layer a typed bridge exists to remove.

## The core answers times in three units, and one file reads them

```yaml
trap:
  binds:
    - mobile/lib/core/core_times.dart
    - mobile/lib/shared/relative_time.dart
    - mobile/lib/notes/editor/widgets/editor_bottom_bar.dart
    - mobile/lib/sync/sync_words.dart
    - mobile/lib/sync/sync_clock.dart
    - mobile/lib/sync/sync_screen.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
    - mobile/lib/auth/devices_screen.dart
```

```yaml
Unix millis:       Status.lastSyncedAt, Status.lastSuccessfulSyncAt,
                   Status.lastStallAt, and Schedule's nextPassAt,
                   nextTransferAt, nextStatusChangeAt, nextTrashDueAt,
                   lastTriedAt
Unix seconds:      Note.updatedAt, Note.trashedAt
the server's text: Device.createdAt, Device.lastSeenAt,
                   ApiKey.createdAt, ApiKey.lastUsedAt — the core
                   parses none of them
```

All twelve are `int` or `String` on the generated value, and nothing in
the type says which unit. A note's stamp read the way the sync words
read theirs is a note "Edited 20,000 days ago", and only a test of that
one screen would catch it.

So **no screen turns a core field into a time**. `core_times.dart`
holds one extension per value and one getter per field, named after it
with `At` turned into `Time` — `lastSyncedTime`, `nextPassTime`,
`updatedTime`, `lastSeenTime` — each answering a `DateTime?`. A
`DateTime` carries no unit, so the mistake cannot be made above this
file. A getter on the generated value is not a second model: the
screens still read `Status`, `Note` and `Device` themselves.

A server stamp that does not parse answers null, and the devices screen
then shows the text as it came. A presence check — `lastSyncedAt ==
null`, `trashedAt != null` — stays on the raw field: it asks whether
there is one, not when.

The getters do not all answer the same zone: a millis or seconds
reading answers a local `DateTime`, and a parsed `…Z` stamp a UTC one,
so the words that say a calendar day (`relativeTimeOrDate`, in
`lib/shared/relative_time.dart`) take the local day themselves;
otherwise a stamp near midnight is said on the day before or after.

## A secret is a handle, and there is one way back

`SecretString` lives outside what the generator scans, so it crosses as
an opaque handle: a Dart object with no fields and nothing to print.
`freezed` prints every field of a variant it generates, and what it
prints for a secret-bearing one is that handle. `core_secrets.dart` holds
the two named crossings — `secretOf` in, `plaintextOf` out — and the
claim is pinned twice: `test/core/core_secrets_test.dart` for what this
shell renders, and `packages/keepclone_core/test/secrets_test.dart`
against the real library for what the generated value renders.

`plaintextOf` has two callers, each at the one call that needs the
plaintext. `lib/auth/secret_crossing.dart` shows the recovery kit and
the API key. `lib/sync/picture_uploads.dart` reveals a picture upload's
`Authorization` value at the call that hands the order to the platform's
job, which keeps it in memory for that request and writes it nowhere
(RFC029 c, ADR-0008). Both take the function injected, so
`fvm flutter test` runs them without the library.

## The store's own values are plain Strings, and they print

```yaml
trap:
  binds:
    - mobile/lib/core/secure_store_adapter.dart
    - mobile/lib/core/bridge_core_client.dart
```

**That claim is about `Command` and `Reply` and reaches no further.**
The `SecureStore` port carries its entries as `String`, because the core
hands the keyring across as a document only it reads — so `StoreEntry`
and `StoreWrite` are freezed classes holding the plaintext, and
`StoreEntry.value(value: keyring).toString()` prints the document that
opens every note. The handle that makes a secret unprintable is nowhere
near this path.

So **nothing logs, prints or `toString()`s a `StoreEntry`, a
`StoreWrite` or the value passed to `ShellSecureStore.write`** — not in
a debug branch, not in an error message. `SecureStoreAdapter` already
observes the other half of this: a failure it reports carries a
`PlatformException`'s `code` and never its `message`, because the
message can quote the call's own arguments.

## The store adapter answers; it never throws and never hangs

The core calls out through `SecureStore` in the middle of a command, and
the bridge has no timeout and no cancellation on a call into Dart. A
platform channel that stopped answering would leave the core's thread
waiting for ever, mid-enrolment — so every call is raced against a
timeout and every failure is answered as a value. A throw would reach
Rust as a panic instead (`core/doc/architecture/bindings.md`).

It parses nothing it holds: the keyring is a document only the core
reads, the token a string only the core sends, and the kept server
address one only the core binds a database to.

## Why `test/support/` is owned here and not by `app`

It holds the shared fake, the harness over it and the fake that holds
its answers until a test lets them through, which are about this seam
and nothing else. `mobile/CLAUDE.md` says a fake goes in the file
that uses it; this is the one exception, because five screen units share
this seam and a fake copied five times is five fakes that disagree.
