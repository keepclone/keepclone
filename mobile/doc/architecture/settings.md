# Settings, the theme mode, and the standing kit row

The settings screen draws what the account and this device let a person
change. One of its values is the account's and lives in the core; one is
this device's and, with the log's level ([`log.md`](log.md)), is the
only state the shell keeps. The slice page is
[`slices/settings/settings.md`](../slices/settings/settings.md).

```yaml
the screen, top to bottom:
  Save your recovery kit:  only while settings.account.recoveryKitSaved
                           is false; a tap mints and shows the kit
  Display options:
    Theme:                 System default / Light / Dark — this device's,
                           kept by the shell
  Notes:
    Version snapshots:     2, 5, 10 or 30 seconds — Settings.account
                           .snapshotCadenceSeconds,
                           SetSnapshotCadenceSeconds
  Help:
    App log:               opens the log on this phone (log.md), through
                           the onAppLog callback the composition root
                           hands in
```

Keep heads its own settings the same way — a section per subject, the
theme under Display options. The drawer's Settings tile pushes the
screen from the composition root through the list's `onSettings`,
under the same pause as the account. Help is last and holds the log,
which a person opens to report a problem; Keep's own help is a drawer
entry, "Help & feedback", but this app has no help pages to put there.

**How long the trash keeps a note is no row.** It is Keep's seven days,
the same on every device, and Keep offers no such setting either
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md)).
The trash banner and the trash confirmations state the days `TrashWindow`
answers (`notes-list.md`, `editor.md`).

## The menus are the shell's, the bounds are the core's

The four cadences are a menu, not a rule: the core takes any cadence
from a second to an hour, and answers `OutOfRange { value, least, most }`
for anything else (`core/doc/architecture/application-api.md`). The
screen says that refusal in words with both bounds — "2 seconds is not a
setting this account takes: it takes 5 seconds to 3600 seconds." — and
clamps nothing. After every write, refused or not, `Settings` is read
again, so what the rows show is always the core's answer.

## The theme mode is the shell's, and it survives a sign-out

The mode is bound to no account and says nothing about anybody's notes,
which is the one kind of state a shell may keep. The mode is not in the
core for a reason that is the core's own: `Settings` answers only while
the account is open, and a sign-out drops every table it lives in,
while Keep keeps the theme across a sign-out and paints it on the
sign-in screen.

The mode lives in the keystore the core's `SecureStore` port already
uses (`lib/core/secure_store_adapter.dart`), which costs no second
library.
A plain file or `shared_preferences` would have done as well and bought
nothing.

### The mode's name is one the core never names

```yaml
trap:
  binds:
    - mobile/lib/settings/theme_mode_store.dart
```

`ThemeModeStore` keeps the mode under `shell.theme_mode`. A sign-out
removes exactly the entries the core names — `keyring` and
`device_token` (`core/crates/keepclone-core/src/ports.rs`) — so any
other name outlives it. A name the core also used would be wiped with
the account, and the sign-in screen would paint the phone's mode.
`test/theme_mode_test.dart` signs out over one shared fake keystore and
checks the connect screen is still dark.

The store logs nothing it reads: a `StoreEntry` prints its value.

### It is read before `runApp`, and a read never fails

```yaml
trap:
  binds:
    - mobile/lib/main.dart
    - mobile/lib/settings/theme_choice.dart
```

The keystore is asynchronous, so a mode loaded after the first frame
paints that frame in the phone's mode and then flips. `main()` awaits
`ThemeChoice.read` beside `getApplicationSupportDirectory` instead, and
the first frame — the start screen, the welcome, the sign-in — is
already in the chosen mode. The read has its own one-second timeout, not
the adapter's five, because the whole launch waits on it; a failure, a
timeout, nothing stored or a value this build does not know all answer
system. The second is Dart's give-up, not the call's end: the plugin's
one worker is still serving the read, and the core's start queues
behind it ([`slices/app/app.md`](../slices/app/app.md#the-theme-read-dart-gave-up-on-still-holds-the-keystore)).

**The Android launch window is not the first frame.** It is drawn
before Flutter starts and follows the phone's own mode, so a dark
choice on a light phone shows a light launch window, then a dark first
frame. Setting the night mode natively (API 31's
`setApplicationNightMode`) would close that gap; it is not done here.

### The root follows the screen's own write

`KeepcloneApp` holds the `ThemeChoice` — a `ValueNotifier<ThemeMode>` —
**above** `PhaseRoute`, so no phase change builds a new one, and
rebuilds `MaterialApp.themeMode` from it. The settings screen is its one
writer: `choose` sets the value, which repaints at once, and then keeps
it. The core never holds the mode, so there is no event to wait for.

A write the keystore refuses still repaints this process and says "Your
theme could not be kept on this device." — the person asked to see it,
and it is the next launch that loses it.

## An uncoloured note disappears into a dark ground

```yaml
trap:
  binds:
    - mobile/lib/app_theme.dart
    - mobile/lib/notes/list/widgets/note_card.dart
    - core/crates/keepclone-core/src/colour.rs
```

The app's light and dark are fixed values in the core
(`core/crates/keepclone-core/src/colour.rs`, read through `theme()`), the
amber scheme written out role for role; `lib/app_theme.dart` builds the
two `ThemeData` from them. The dark ground is the amber scheme's own
dark (`surface #17130B`), which the old client shipped; Keep's neutral
`#202124` was the alternative, rejected from a rendering because the
Default and Chalk notes melt into it. The note colours' own darks are
Keep's table, beside it in the core, and do not change with the ground.

An uncoloured note's card is `surfaceContainerLow`, one tonal step
above `surface`, which is too small a step to see in dark. `NoteCard`
outlines a note with no fill of its own in `outlineVariant`, one pixel,
**in both brightnesses**: no card in the list has a shadow, so the line
is what sets it off, as Keep's Default note is. A coloured note is not
outlined and is flat too, set off by its fill; a selected one wears the
selection's border instead of the hairline. The one card with a shadow
is the copy in the hand during a drag in the manual order
(`notes-list.md`). The stroke is inside the card's shape and elevation
is paint, so neither changes a height the packing predicted.

The ground and the hairlines are the core's dark `surface` and the two
schemes' `outline_variant`, each the amber scheme's own value with the
reason for it written beside it in `colour.rs`. Changing one is one line
there and the theme fixture (`fixtures/theme.json`) with it; a
different light line also moves the markup toolbar's group divider,
which reads `outlineVariant` too.

## The kit row stands until the core says saved

The offer (`offer_recovery_kit.dart`) asks once per opening of the
account; the row is the standing way back to the kit in between, for a
person who dismissed the question or answered `Not now`. The row is
first on the screen while `recoveryKitSaved` is false and has **no
dismissal of its own**: it goes when the core answers saved, which the
kit dialog's own save records, and the screen reads `Settings` again
when the dialog closes.

Opening the screen mints nothing: `RecoveryKit` makes a fresh API key on
the server, so only a tap on the row sends it. The tap runs `auth`'s
`showRecoveryKit` — the same path the account screen's kit row takes —
handed in by the composition root as `onRecoveryKit`, so `settings`
reaches no slice but `core`.
