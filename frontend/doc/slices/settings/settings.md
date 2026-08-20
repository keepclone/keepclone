# settings — two kinds of preference, kept apart on purpose

```text
data/settings_repository.dart   the account's settings row
data/device_preferences.dart    the key-value rows, and nothing else
domain/                         SettingsService, DevicePreferencesService,
                                and the record handler
presentation/                   the settings screen
```

## The line that runs through it

**The account's settings sync; the device's do not.** The theme mode, the
trash banner's dismissal and how the notes list is arranged describe this
installation — a phone can be dark while a desktop is light, as Keep has it;
a banner dismissed here has not been read anywhere else; and which way one
screen sorts is not a fact about the account's notes — so they live in
key-value rows and never reach the wire.

That is also why a device preference is not reached through
`SettingsService`: **every write through the service marks the settings
record dirty**, and a device preference must not
([`settings-and-bootstrap.md`](../../architecture/settings-and-bootstrap.md)).
The two stores are deliberately not one.

**The door is a second service, never a method on that one.**
`DevicePreferencesService` in `domain/` publishes every device preference —
the theme, the banner, the list's view controls — over the rows
`data/device_preferences.dart` holds, and it takes no `RecordGateway`, so
there is nothing in it that could come to push a record. That split is what
ended the notes slice's import of this slice's `data/`
([`../README.md`](../README.md)); nothing outside this slice reaches the row
store now.

**What a key means lives in the service, not in the store.** The rows are
strings: `value`, `valuesOf`, `watchValue`, `setValue` and no vocabulary at
all. Which key holds what, what its absence means, and what an unrecognised
value degrades to are stated once above them, so a preference has one
reading rather than one per caller.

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
