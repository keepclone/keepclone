# `settings` — what a person may change, and the one thing the shell keeps

The settings screen, the theme mode behind its first row, and the
standing nudge to save the recovery kit.
[`mobile/doc/architecture/settings.md`](../../architecture/settings.md)
is how they are built and why the theme is the shell's.

```text
lib/settings/
  settings_screen.dart       the kit row while unsaved, Display options
                             (Theme), Notes (Version snapshots), Help
                             (App log); every account value the core's
  theme_mode_store.dart      the mode in the keystore, under a name the
                             core never names; a read never fails
  theme_choice.dart          the notifier the app root paints from, and
                             its one write
  widgets/choice_sheet.dart  the bottom sheet all three rows pick from
```

## What it owns, and what it deliberately does not

It owns **the menus and the words**: which four cadences are offered,
and the sentence for each refusal. It owns no rule. Whether a value is
allowed is the core's `OutOfRange`; whether the kit is saved is
`settings.account.recoveryKitSaved`. How long the trash keeps a note is
no setting at all (ADR-0013), so it has no row here.

It owns **one piece of state outside the core**: this device's theme
mode. It is bound to no account and says nothing about anybody's notes,
which is the only kind of state a shell may keep; everything bound to
the account stays in the core.

It reaches `core` and nothing else. The kit row's tap is `auth`'s path
(`lib/auth/show_recovery_kit.dart`), handed in as a callback by the
composition root, which already reaches `auth`; a `settings → auth`
edge for one row would be the cost of the screen pushing itself. The
App log row's tap is `log`'s screen
([`slices/log/log.md`](../log/log.md)), handed in the same way.
