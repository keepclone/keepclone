# settings — two kinds of preference, kept apart on purpose

```text
data/settings_repository.dart   the account's settings row
data/device_preferences.dart    what this installation prefers
domain/                         SettingsService, and the record handler
presentation/                   the settings screen
```

## The line that runs through it

**The account's settings sync; the device's do not.** The theme mode and the
trash banner's dismissal describe this installation — a phone can be dark
while a desktop is light, as Keep has it, and a banner dismissed here has
not been read anywhere else — so they live in a key-value row and never
reach the wire.

That is also why `DevicePreferences` is not reached through
`SettingsService`: **every write through the service marks the settings
record dirty**, and a device preference must not
([`settings-and-bootstrap.md`](../../architecture/settings-and-bootstrap.md)).
The two stores are deliberately not one.

## Why the module is built first

`app.dart` constructs this module before the other three, because they read
the account's pointers through it
([ADR-0022](../../../../doc/adr/0022-features-are-modules.md)): the
retention window the trash renders, the view the list opens in, whether a
recovery kit has been made.

## Applying a record is a merge

A settings record arriving from another device is folded into the row rather
than written over it — the fields the other device did not set stay as they
are. That is stated in
[`settings-and-bootstrap.md`](../../architecture/settings-and-bootstrap.md)
and it is the one place in the client where applying a record is not an
overwrite.

## What a change here obliges

**A new account-level setting is a wire change.** It goes in the settings
record's payload, which means a payload-format decision
([ADR-0026](../../../../doc/adr/0026-payload-format-versioning.md)) and a
reader that tolerates a field it has never seen.

**A new device preference is not**, and must not be added to the settings
record just because it is convenient — it would sync a value that describes
one screen.
