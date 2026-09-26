# Settings, the theme mode, and the standing kit row

The settings screen draws what the account and this device let a person
change. Two of its values are the account's and live in the core; one is
this device's and is the only state the shell keeps. The slice page is
[`slices/settings/settings.md`](../slices/settings/settings.md).

```yaml
the screen, top to bottom:
  Save your recovery kit:  only while settings.account.recoveryKitSaved
                           is false; a tap mints and shows the kit
  Display options:
    Theme:                 System default / Light / Dark — this device's,
                           kept by the shell
  Notes:
    Trash window:          7, 14 or 30 days — Settings.account
                           .trashWindowDays, SetTrashWindowDays,
                           TrashDueUnder
    Version snapshots:     2, 5, 10 or 30 seconds — Settings.account
                           .snapshotCadenceSeconds,
                           SetSnapshotCadenceSeconds
```

Keep heads its own settings the same way — a section per subject, the
theme under Display options. The drawer's Settings tile pushes the
screen from the composition root through the list's `onSettings`,
under the same pause as the account.

## The menus are the shell's, the bounds are the core's

The three windows and four cadences are a menu, not a rule: the core
takes any window from 1 to 365 days and any cadence from a second to an
hour, and answers `OutOfRange { value, least, most }` for anything else
(`core/doc/architecture/application-api.md`). The screen says that
refusal in words with both bounds — "2 seconds is not a setting this
account takes: it takes 5 seconds to 3600 seconds." — and clamps
nothing. After every write, refused or not, `Settings` is read again,
so what the rows show is always the core's answer.

## The trash window asks the core before every write

```yaml
trap:
  binds:
    - mobile/lib/settings/settings_screen.dart
```

A new window is written only after `TrashDueUnder(days)` has answered
for it. A count above zero asks "Shorten the trash window?" first and
Cancel writes nothing; zero writes at once. **No Dart code compares two
windows**, not even to skip the question when a window grows: the core
counts nothing for a window at least as long as the one in force, so
the answer already carries the direction, and a comparison here would
be a second copy of that rule. Choosing the window already in force is
the core's to ignore, which it does.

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
```

`lib/app_theme.dart` is the one place the app's light and dark are
decided, both from the amber seed. The dark ground is the seed's own
dark (`surface #17130B`), which the old client shipped; Keep's neutral
`#202124` was the alternative, rejected from a rendering because the
Default and Chalk notes melt into it. The note colours' own darks are
`lib/notes/colour/note_palette.dart`'s and do not change with the
ground.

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

The ground and the hairlines are named constants: `AppTheme.darkGround`
and `AppTheme.darkHairline`, laid over the seed's dark scheme as
`surface` and `outlineVariant`, and `AppTheme.lightHairline`, laid over
the light one as `outlineVariant`. Each equals what the seed derives,
and changing one is one line; a different light line also moves the
markup toolbar's group divider, which reads `outlineVariant` too.

## The kit row stands until the core says saved

The one-shot offer (`offer_recovery_kit.dart`) asks once per process;
the row is the standing way back to the kit, for a person who dismissed
the dialog or answered `Not now`. The row is first on the screen while
`recoveryKitSaved` is false and has **no dismissal of its own**: it
goes when the core answers saved, which the kit dialog's own save
records, and the screen reads `Settings` again when the dialog closes.

Opening the screen mints nothing: `RecoveryKit` makes a fresh API key on
the server, so only a tap on the row sends it. The tap runs `auth`'s
`showRecoveryKit` — the same path the account screen's kit row takes —
handed in by the composition root as `onRecoveryKit`, so `settings`
reaches no slice but `core`.
