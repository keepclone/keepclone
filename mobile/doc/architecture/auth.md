# Getting onto an account, and staying on it

The screens between a server address and an open account, and the
account's own settings once it is open. What each of them is allowed to
decide is the short answer to most questions on this page: almost
nothing. The ladder, the write order, what a rejoin does to the
database, whether a build is too old for a server and whether a secret
opens the keyring are the core's
(`core/doc/architecture/account.md`, `application-api.md`); a screen
sends a command and draws the answer.

## The phases, and which screen draws each

```text
SC  what routes on what

  main.dart · PhaseRoute — routes on Phase, and on nothing else
        │
   ┌────┴──────────────────────────────────────────────────────────┐
 Phase_NoAccount(:cause)       Phase_Enrolled()            Phase_Open()
   │                              │                              │
 ConnectScreen                 OpeningScreen                 NotesListScreen
  cause signedOut -> the        Command.open on arrival       under SyncRunning
   sentence, above the rest
  the address                   offline still opens           │
  Test connection (AddressVerdict,                            └─ "account"
   then ServerInfo)             keystore silent -> sent          │
  too old -> a dead end           again, twice                   │
  http -> the warning + the box                                  │
  API key + secret                                               │
                                refused -> the reason,           │
                                  Try again, Sign out            │
  Connect this device (Enrol)                                    ▼
  AccountHasRecords ->                                    AccountScreen
   RestoreKeysAndEnrol                                      Devices ─▶ DevicesScreen
  Create a new account                                      Keys back (NoKeyMaterial)
   = a question, then                                       Passphrase ─▶ PassphraseScreen
     CreateAccount then Enrol
                                                            Recovery kit ─▶ the dialog
                                                            Sign out
```

`PhaseChanged` moves the route with no round trip. **Nothing in Dart
decides which phase follows which**: a successful `Enrol` does not
navigate, it simply returns, and the event the core raised is what
swaps the screen out.

## Where a typed secret becomes a handle, and where it comes back

```yaml
while the field holds it:  a Dart String in a TextEditingController.
                           Unavoidable — the platform hands text over as
                           a String
the one crossing in:       SecretCrossing.of(text), at the moment the
                           command is built and never while typing
right after:               the controller is cleared on a successful
                           command and on leaving the screen, and
                           disposed in State.dispose()
the one crossing out:      SecretCrossing.revealed, reached by
                           recovery_kit_dialog.dart alone and only while
                           the dialog is mounted
never:                     no Command, Reply, Failure, StoreEntry or
                           StoreWrite is interpolated into a Text, a
                           SnackBar, a log line or an exception message.
                           widgets/refusal_text.dart is where the words
                           live; the two Failure variants carrying a
                           message the platform wrote may show that
                           message and nothing else of themselves
```

**Dart cannot wipe a `String`.** What the kit dialog revealed is
dropped when its `State` goes, and the runtime frees it when it frees
it; nothing here can scrub the bytes, and the page says so rather than
implying the memory is cleared. What the design buys instead is reach:
one file can reveal, one widget can hold it, and it is on screen for as
long as a dialog is.

`SecretCrossing` exists as a class for a second reason. The way in
reaches a generated function in the core's library, and
`fvm flutter test` runs with none: a screen calling it directly could
not be driven by a widget test at all. Its two methods are named `of`
and `revealed` rather than after the crossings they make, so that
"exactly one file under `lib/auth/` names either crossing" stays a
grep — the same shape as the count `mobile/doc/slices/README.md`
describes for the generated package.

## Every property of a secret field is pinned by hand

```yaml
trap:
  binds:
    - mobile/lib/auth/widgets/secret_field.dart
```

Flutter's defaults are wrong for a secret, and two of them are wrong
*again* the moment the reveal toggle is used. Read in the pinned SDK,
3.41.9 (`mobile/.fvmrc`):

| property | Flutter's default | citation | why it is pinned |
|---|---|---|---|
| `obscureText` | `false` | `material/text_field.dart:275` | the field starts obscured |
| `enableSuggestions` | `true` | `text_field.dart:279` | a suggestion strip built out of a passphrase |
| `autocorrect` | nullable, inferred | `text_field.dart:276`, `widgets/editable_text.dart:920`, `_inferAutocorrect` at `:2193-2196`, documented `:1061-1064` — *"False on iOS if autofillHints contains password-related hints, otherwise true"* | **on Android it stays `true` whatever the hints**, so it is set `false` by hand |
| `enableIMEPersonalizedLearning` | `true` | `text_field.dart:324`; `services/text_input.dart:670-675` — *"Whether to enable that the IME update personalized data such as typing history and user dictionary data. This flag only affects Android"* | a typed passphrase entering the keyboard's user dictionary, where every other app is offered it |
| `smartDashesType` / `smartQuotesType` | derived **at construction** from `obscureText` — disabled while obscured | `editable_text.dart:921-924` | **the reveal toggle re-enables them.** A recovery code's hint is `XXXX-XXXX-…`, and smart dashes over a typed `--` is a silently wrong secret. Both are pinned `disabled` |
| `autofillHints` | `const <String>[]` | `text_field.dart:314`; empty is `AutofillConfiguration.disabled` (`editable_text.dart:5165-5169`, `:3936`) | left empty on purpose: a password-manager hint would offer to keep the account's passphrase outside the app |
| `textCapitalization` | `none` | `services/text_input.dart:528` | stated anyway — an all-caps keyboard turns a passphrase into one that opens nothing |
| `maxLines` | `1`, asserted for an obscured field | `editable_text.dart:934` | a recovery code is one line |

One more fact that belongs to the reader rather than to the code: an
obscured, writable field's selection toolbar offers `selectAll` and
`paste` only — no copy, no cut (`editable_text.dart:940-947`,
`:2643-2645`). **Revealing the field gives it a copy action**, and that
copy goes through `Clipboard.setData`, unmarked (next section).

## Flutter's clipboard cannot mark a copy sensitive

```yaml
trap:
  binds:
    - mobile/lib/auth/recovery_kit_dialog.dart
    - mobile/lib/auth/sensitive_clipboard.dart
```

`Clipboard.setData` sends the text and nothing else
(`services/clipboard.dart` in the pinned SDK), and the engine's Android
side builds a plain `ClipData` from it. So a copy made through it is in
Android 13+'s copy preview, in SwiftKey's paste suggestions, and in
every clipboard history on the device.

Android has a mark for this: the boolean extra
`android.content.extra.IS_SENSITIVE` on the clip's `ClipDescription`
(`ClipDescription.EXTRA_IS_SENSITIVE`, API 33; the key is written out
so it can be set on every version, as Android's guidance asks).
`copySensitive` in `sensitive_clipboard.dart` sets it, over the app's
own method channel to `SensitiveClipboard.kt`, which `MainActivity.kt`
registers. The clip's label is a fixed word, and nothing on either
side logs the text or puts it in an error.

Every copy the kit dialog makes goes through it:

| copy | how it is routed |
|---|---|
| `Copy and close` | `_saveIt` calls `copySensitive` |
| the selection toolbar's Copy | `contextMenuBuilder` rebuilds Flutter's own items and swaps the Copy item's action; every other item stays as Flutter builds it |
| a keyboard's copy shortcut | an `Actions` above the `SelectableText` overrides `CopySelectionTextIntent`, which `EditableText` registers as overridable |

A copy Android refuses closes the dialog and records the kit saved all
the same, and logs the error's type alone. There is no fallback to
`Clipboard.setData`: it would land the kit unmarked, unseen.

What the mark does, and what it does not:

- Android 13 and later hide a marked clip in the system's copy preview.
- A keyboard or clipboard history hides or skips it only if that app
  reads the mark. Whether SwiftKey and Samsung's clipboard do is known
  only from a handset, and that check has not been run yet.
- It does not stop a paste, in this app or any other.
- It cannot take back a plain copy a history kept earlier.
- The clipboard is not cleared after a delay: that would not remove an
  entry a history already kept.

The kit has a copy button all the same: the selection toolbar reaches
the clipboard too, so removing the button would buy a step rather than
a property, and mistyping a 24-character recovery code is a real
failure mode.

## Flutter's "next" on a secret field lands on its own eye

```yaml
trap:
  binds:
    - mobile/lib/auth/widgets/secret_field.dart
```

`TextInputAction.next` with no `onEditingComplete` calls
`focusNode.nextFocus()` (`widgets/editable_text.dart:3784-3785`), which
walks reading order. The next focusable thing after a secret field is
its own reveal toggle, an `IconButton` in the suffix: the eye takes the
focus and the keyboard closes. A test that checks only the keyboard
action passes; one that checks which field has the focus does not.

So `SecretField` takes the field Enter moves to by name (`nextField`)
and requests its focus in `onEditingComplete`. A field with a
`nextField` asks the keyboard for "next" and calls no `onSubmitted`;
one without asks for "done", closes the keyboard and submits. Taking
the eye out of traversal would also work, and would leave a hardware
keyboard's Tab no way to reach it.

## An http:// address joins only once the person ticks the box

An `https://` address joins with nothing in the way. An address the
core reads as `http://`, whatever its host, puts three things at the
top of the join form, under "Connected …" and above the API key
(ADR-0044):

```yaml
the warning, always shown: >-
  This address is not encrypted. Someone on the network could use what
  this device sends to delete every note on every device, for good.
the (i) after it:  "About unencrypted addresses", its tooltip and the
                   name a screen reader reads
the box:           I understand someone on the network could delete all
                   my notes, for good.
```

Both halves ADR-0044 asks for are in the words that are always shown:
the link is not encrypted, and the loss is of every note, for good.
The box names that loss; "I accept the risk" could be ticked without
reading. The (i) opens a scrollable dialog, one paragraph per point in
ADR-0044's order: what a listener reads (the API key at a join, the
sign-in token at every sync), what they can do with it, that they
cannot read a note unless they guess a weak passphrase, when `http://`
is still reasonable, and how to get `https://` at home. It drops the
focus before it opens, for the reason in "A dialog gives the focus back
to the field that had it" below.

**Every control that sends a credential waits for the box**: Connect
this device, Create a new account instead, Join the account just
created, and the keys-back repair. Each passes the box's state to the
core as `plainHttpConfirmed`, read before its first await, and `false`
whenever no box is shown. The core refuses a credential to an address
that is not `https://` without it (`Failure.plainHttpNotConfirmed`), so
the disabled controls are what the person sees and the core's refusal
is what holds. Enter in the recovery field still sends: with the
keyboard up the box can be out of sight, and the refusal's sentence
says what to do ("To connect over http://, tick the box above first.").

**The tick lives in the screen's `State` and nowhere else.** An edit of
the address unticks it, so a yes given for one address never carries
over to another; nothing is written to the keystore or to settings.

The struck padlock (`Icons.no_encryption_outlined`) is in the scheme's
`error` colour. The scheme has no warning role, and its `tertiary`, a
fixed value the core holds (the amber scheme's, `colour.rs`), is a
green that reads as safe.

The field's hint is `https://notes.example.com`: an `http://` example
would be the one address that always asks.

### Where the verdict comes from, and when it is asked

**The verdict is the core's `Command.addressVerdict`**
(`core_account.dart`'s `addressVerdict`), and nothing in Dart reads a
scheme or a host. The rule that a credential needs a confirmation over
`http://` is the same on every platform, so it is the core's (P001,
ADR-0044 r3); a second reading in Dart could disagree with the one that
refuses. The widget tests' `FakeCoreClient` answers it by the scheme
alone, and completes any text with no `://` in it; the core's table
test owns the rule.

**It is asked once, by Test connection, before `ServerInfo`.** Empty or
unusable text gets "Enter your server's address, such as
notes.example.com." and no `ServerInfo`. The address field is disabled
from the first question on, and an edit takes the join form away, the
box with it, so no answer can arrive for text the field no longer
holds. Asking on every keystroke would be one command per key, an
answer that can be stale, and the Test connection button moving down
while a finger is on its way to it. The cost is that the warning shows
only once the server has answered; with no answer, nothing can be
joined anyway.

### A name typed with no scheme is completed, and shown before it is asked

**The core completes a bare name to `https://`**, such as
`notes.example.com` or `nas.lan:8080`, and its answer carries the
completed address (ADR-0044: `https://` is the default, `http://` a
choice the person makes). Test connection writes it into the field
before it sends `ServerInfo`, in the same tap, and sends `ServerInfo`
with it. Every join reads the field, so every later command goes to
the address on screen. Nothing that carries a credential goes before
the person has seen it: the join controls come only after the server
answered. The field is written through its controller, which calls no
`onChanged`, so the test in flight is not taken for an edit.

**When the completed address cannot be reached**, the sentence is the
`Offline` one with "If your server uses http://, put http:// in place
of https://." after it. The stack as it comes is plain `http://`, and
an `https://` handshake against it fails as `Offline`. The field keeps
the `https://` text, so the edit is one word. The app does not try
`http://` itself and offers no button that does: the person types it,
and the edit unticks the box and brings the warning as for any
`http://` address. Any other refusal means something answered over
`https://`, so it gets no suggestion. A server whose `https://`
certificate the phone does not trust fails as `Offline` too, and is
shown the same sentence; it is conditional for that reason.

## A centred column moves every control when the keyboard opens

```yaml
trap:
  binds:
    - mobile/lib/auth/connect_screen.dart
```

The keyboard shrinks the `Scaffold`'s body, and a `Center` around the
scroll view re-centres the whole column in what is left: every control
moves up at once — 372 px on the emulator — under a finger that is
already on its way. The join form appearing under `Test connection`
moves it the same way. On the connect screen that puts `Create a new
account instead` where the recovery field had just been drawn, so a tap
meant for the field makes an account.

So the column hangs from the top: `SafeArea > SingleChildScrollView >
Align(topCenter) > ConstrainedBox(420)`. The scroll offset stays where
it was when the viewport shrinks, so a control above the keyboard keeps
its place and one below it is covered, not moved. `SafeArea` because
the heading starts at the top and would otherwise sit under the status
bar. The start and opening screens take the same shape for the same
move caused by what they say (`mobile/doc/architecture.md`, "A centred
column moves everything in it when it changes height").

One move is left, and it is Flutter's own: a focused field the keyboard
would cover is scrolled just into view. That moves the form only for
the field the finger has just tapped, never under the next tap.

Sideways at the largest font that holds for the buttons and not for
the fields. Gboard docked sideways leaves about 150 dp above it, and the
reveal scrolls the focused field's caret line just clear of it, so
the focused field ends up at the top of what is left. The buttons of
the join form are below both fields and never come up into a field's
place. The recovery field does: with the API key field at the top and
the keyboard closed, a tap on the recovery field lifts it, eye and all,
into the place the API key field was drawn as the keyboard opens. A
second tap meant for the API key lands on the recovery field or its
eye, which only focuses or reveals it and sends nothing; that move is
accepted. What must not move is a control that acts — a button that
sends, saves or creates — and none does:
`largest_font_sideways_test.dart` holds it for each field, from the
top, from the end and with the API key at the top, with the keyboard
already up and opening.

## An `AlertDialog` that does not scroll cuts its words at a large font

```yaml
trap:
  binds:
    - mobile/lib/auth/recovery_kit_dialog.dart
    - mobile/lib/auth/offer_recovery_kit.dart
    - mobile/lib/auth/devices_screen.dart
```

Without `scrollable: true`, `AlertDialog` lays out title, content and
buttons in a `Column` and gives the content a `Flexible` slot
(`material/dialog.dart`, in the pinned SDK). A `Column` there
overflows: the recovery kit by 221 to 333 logical pixels on a phone
held sideways at font scale 2.0, with the kit itself, the one thing the
dialog is for, out of reach. A `Text` there is clipped with no error at
all, so a test that only looks for an overflow passes on a cut
sentence.

Sideways the keyboard makes it worse. Flutter sets
`IME_FLAG_NO_FULLSCREEN` (Android's `TextInputPlugin.java`), so the
full-screen landscape editor a native field gets never appears, and a
dialog with a field has to fit beside a docked keyboard: the dialog
sits inside the view insets plus 24 dp above and below.

So every dialog of this slice is `scrollable: true`, as `confirmStep`
is: the title and the words scroll, and the buttons stay fixed below,
which is the shape of Android's own dialogs. The kit keeps its place
under the words; a drag that starts on the kit scrolls the dialog, and
does not select.

The rename dialog is the exception: its buttons scroll with its field.
Sideways at the largest font, Gboard leaves the dialog about 100 dp,
and fixed buttons left the title and the field about 30 dp, less than
the field's one line, so the field could not be seen. With everything
in one scroll, the reveal brings the field into view as the keyboard
opens, and Save is one scroll away, or the keyboard's own action.

## A field's label is one line; the rest goes in the helper

```yaml
trap:
  binds:
    - mobile/lib/auth/widgets/secret_field.dart
    - mobile/lib/auth/connect_screen.dart
    - mobile/lib/auth/passphrase_screen.dart
```

`InputDecorator` draws `labelText` as one line cut with an ellipsis,
and reserves one line's height for it when it floats
(`material/input_decorator.dart`). A label that wrapped would overlap
the field, so no setting makes a long label whole. At font scale 2.0
the field is too narrow for much more than two words, upright and
sideways alike: the column is capped at 420 dp, and upright the phone
is narrower than that.

So a label names the field in a few words and anything longer goes in
the helper: "Recovery code", with "Your passphrase works here too" in
its helper; "Current passphrase"; "Repeat passphrase". The helper wraps only because `SecretField` sets
`helperMaxLines`; left null, Flutter cuts a helper to one line as well.
Hints are examples (`kc_…`, `XXXX-…`) and stay one line: a cut example
still shows its shape, and Flutter keeps a field as tall as its hint,
so a hint that wrapped would make the field taller for good.

## Making an account asks first

`Create a new account instead` opens one question — a new, empty
account on this server, joined by this device; an account cannot be
removed from the app; to sync the notes you have, cancel and enter the
account's API key — and only `Create account` sends `CreateAccount`.
Cancel, the barrier and back answer no, send nothing and keep every
field, and the keyboard stays shut. A yes runs the ladder:
`CreateAccount`, then `Enrol` with the key it minted; the refusal
table below has what each refusal shows.

The question is `confirmStep` in `lib/shared/confirm_step.dart`, the
one yes-or-no dialog of the app, which the account, opening, devices
and passphrase screens ask with too. A
flag set before the dialog is built makes a second tap in the same
frame ask nothing, for the reason `_leaving` exists below: the barrier
is a frame late, and two yeses would be two accounts.

## A dialog gives the focus back to the field that had it

```yaml
trap:
  binds:
    - mobile/lib/auth/connect_screen.dart
    - mobile/lib/auth/passphrase_screen.dart
```

A tap on a button takes no focus, so the field being typed in still
has it when a question opens. When the question's route pops, the
screen's route restores the focus it remembered: the field is focused
again and the keyboard rises over the form, covering the control that
was just tapped. Android's own dialogs leave the keyboard as it was.

So the screen drops the focus before it asks:
`FocusManager.instance.primaryFocus?.unfocus()` before "Create a new
account?", before the `http://` warning's explanation and before
"Remove the passphrase?". Unfocusing the field
itself clears the memory of its enclosing scope, the route's
(`widgets/focus_manager.dart:927-940`, `unfocus` with the default
`UnfocusDisposition.scope`), so the pop has nothing to give back.
`FocusScope.of(context).unfocus()` unfocuses the route's scope instead:
it clears the scope above the route and leaves the field in the
route's memory.

It is done at each call site, not in `confirmStep`: the notes screens
ask through the same function, and there going back to the field being
typed in is right.

## What each refusal shows

Being offline is an expected state and is never drawn as an error.

```yaml
ServerInfo unreachable:   the sentence, the form as it was, no dialog
Enrol / CreateAccount:    the same sentence; nothing was written and
                          nothing was sent, so every field is kept —
                          the secret field included
Open:                     succeeds offline. A bootstrap outcome other
                          than Completed is not a failure: the account
                          is open, the phase moves, and what the first
                          pass did is F115's to show
the account screen:       an inline line and a Try again, never a red
                          error
Sign out:                 succeeds offline. The core removes the
                          entries and empties the tables; revoking the
                          token at the server is best-effort (F105), and
                          the dialog says so
```

The permanent ones:

| what happened | what the core answers | what is shown |
|---|---|---|
| wrong passphrase or recovery code | `WrongSecret`, and nothing more on purpose | one sentence, the fields kept, **no attempt counter** — the core counts nothing, so neither does the shell |
| nothing typed where the account has keys | `SecretRequired` | which two secrets work, in the field's own sentence |
| the keystore refuses mid-enrol | `SecureStoreRefused{message}` / `SecureStoreUnavailable{message}` | the platform's message, and: nothing was written. The phase has not moved, so `Connect this device` can simply be pressed again |
| the build is below the server's floor | `ServerDescription.tooOld` (verdict **and** both numbers), `Failure.upgradeRequired` from a command | the form is replaced by a dead end naming both versions and offering no retry. **No Dart compares the numbers** |
| `Enrol` refuses after `CreateAccount` succeeded | whatever `Enrol` answers | **not** "nothing was changed": the account is on the server. The screen says so, keeps the key it was handed — a handle, never rendered — and offers `Join the account just created`, which sends `Enrol` alone. `Create a new account instead` goes away until the join lands, so a second tap cannot leave a second empty account |
| the core is not there at all | nothing: the typed call throws `CoreUnavailable` rather than refusing | one fixed sentence, and the row works again. Every handler catches `Object`, not only `CoreRefused` — a row left busy for ever is the worse failure, and the thrown value is never rendered |
| the keystore does not answer `Open` | `SecureStoreUnavailable{message}` | "Opening your account…" and the start screen's line, "The phone's keystore is slow to answer. Still trying…", while the screen sends `Open` again on its own, after 1 s and after 3 s, the start route's pauses. Only a third refusal shows the row below. A refused open leaves the core holding the database, so the next open can simply land |
| `Open` fails part-way | whatever it answers | the reason, `Try again`, `Sign out`, which asks the account screen's question first: every note on this device is removed, and changes not on the server yet are lost. It always asks, since the core answers no read while the account is not open. The screen never claims the account is open. A refused open changed nothing in the core, so `Try again` sends one `Open` and `Sign out` goes through. Where the open found the keyring or the token missing, the core moves the phase and the route leaves this screen by itself |
| the server signed this device out | `Failure.signedOut`, or a pass ending there; the phase then carries `cause: NoAccountCause.signedOut` | the core moves the phase and announces it, and the route changes by itself to the connect screen. The screen says "This device was signed out. Its notes are still here — join the same account again to sync them." above its standing copy, after a restart too, until the person joins the account again. Keep says only "You've been signed out"; the rest is what the person needs next. Revoked, idle for 90 days and an unknown token are one cause, because the server answers all three with one bodiless 401. A sign-out asked for here, or a device that never joined, carries no cause and is told nothing |
| revoking a device already gone | `NoSuchDevice` | "That device was already removed." and the list reloads |
| revoking this device from the list | `ThisDeviceCannotBeRevoked` | never sent: the current device's tile offers `Sign out`, which goes back to the account screen |
| the account will take no more devices | `Failure.accountFull` | the sentence, on enrol and on a new key |

## One pop, ever

```yaml
trap:
  binds:
    - mobile/lib/auth/recovery_kit_dialog.dart
    - mobile/lib/auth/account_screen.dart
    - mobile/lib/auth/opening_screen.dart
```

A dialog that pops from inside an asynchronous handler can pop twice,
and the second pop takes the screen underneath with it. Both of this
dialog's actions write before they leave — the clipboard, then
`MarkRecoveryKitSaved` — and a second tap, or an Android back gesture,
lands squarely inside that round trip: the buttons are still enabled
because no frame has been drawn since the first tap.

So the state carries `_leaving`, set before the first `await`, checked
at the top of the handler, and disabling both actions as it goes. The
flag is the part that matters: disabling alone is a frame late.

Both sign-outs, the account screen's and the opening screen's, take
the same shape: a `_busy` flag set before the question is built. The
navigator
drops a second pointer in the frame it pushes the question, but a
second press from TalkBack in that frame gets through and would stack
a second question. The opening screen's `Try again` checks the same
flag, so a TalkBack press on it in that frame sends no `Open` while the
question is up.

## What a screen must re-check after every `await`

Two things change under an `await` here: the widget can be gone, and
the **phase** can have moved — the core raises `PhaseChanged` before
the reply that caused it lands. So every `State` in this slice re-reads
`mounted` after the await and before it writes a controller, calls
`setState` or navigates, and a `Navigator` or `ScaffoldMessenger` it
will need afterwards is captured before the await rather than read out
of a `BuildContext` that may no longer be in the tree.

**Before a pop, `mounted` is not enough.** A route popped from outside —
by back, or by the phase leaving `open`, which pops every route over it
(`mobile/doc/slices/app/app.md`) — stays mounted through its exit
animation, and a pop from it then takes the screen beneath: once the
phase has moved, that is the connect screen, and the app is left empty.
So a screen that leaves after a reply takes its `ModalRoute` before the
await and pops only while that route is still current, as the recovery
kit's Saved and the passphrase change do, and as the editor and the
copy review do in their own slices.

**The same holds before a dialog or a sheet.** One opened from a popped
route lands on top of the navigator, over whatever is beneath: the
connect screen, after the phase moved. So the kit shown from the
account screen or settings (`show_recovery_kit.dart`), and the kit for
a new device, are shown only while the route that asked is current;
the editor's more sheet, its trash question and the label sheet hold
to the same check.

## Where the recovery kit is shown, and where it is not

`Command.recoveryKit` mints an API key and answers it beside this
device's recovery code and the server's address — the kit as one thing,
which is what a person has to keep (`doc/recovery.md`). It is a
`Phase.open` command, so the kit cannot be shown by the connect screen
or while the account is merely enrolled: the account screen's kit row
is where it is reached, and the row reads "Not saved yet" while
`settings.account.recoveryKitSaved` is false.

The settings screen carries the same kit as a standing row while it is
unsaved (`architecture/settings.md`). Both rows take one path,
`show_recovery_kit.dart`: mint, say a refusal on the nearest messenger,
show the dialog, and let the caller read `Settings` again once it is
closed.

The account's opening offers the kit as well, once per opening, from
`offer_recovery_kit.dart`. Because the command mints, that offer asks
first and sends nothing until the person says yes;
`mobile/doc/architecture/notes-list.md` carries the reasoning, since the
open phase is what hosts it.

`MarkRecoveryKitSaved` is sent for `I have saved this` and for
`Copy and close`, and for nothing else — dismissing the dialog says
nothing, because nothing here can know the kit reached a safe place.

**Showing the kit mints a key**, because the server keeps a hash and
cannot show an older one again (`ApiKey`). The reminder the account
screen opens says so in a line of its own — a fresh key was made, and
the earlier ones go on working until they are revoked under Devices —
so a growing list is explained where it is caused. The devices
screen's own dialog does not repeat it: there the minting is the thing
the person asked for.

A crossing that will not open a handle leaves the kit unopenable, and
the dialog says that and offers `Close` rather than sitting for ever on
"Opening the kit…" behind a barrier that cannot be dismissed. Nothing
of the error is shown.
