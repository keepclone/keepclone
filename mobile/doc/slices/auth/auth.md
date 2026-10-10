# `auth` — getting onto an account, and staying on it

The screens between a server address and an open account, and the
account's own settings once it is open.
[`mobile/doc/architecture/auth.md`](../../architecture/auth.md) is how
they are built, where a typed secret becomes a handle, and what each
refusal shows.

```text
lib/auth/
  connect_screen.dart        Phase.noAccount: the address, the key and
                             the secret, and the two ways on; for an
                             http:// address the warning, its (i) and
                             the box every credential waits for
  opening_screen.dart        Phase.enrolled: opens by itself, again
                             after a silent keystore, and the two ways
                             out of a failure
  account_screen.dart        the account: devices, passphrase, the kit,
                             the keys-back repair, signing out
  passphrase_screen.dart     set, change and remove
  devices_screen.dart        the devices on the account and the keys
                             that add more
  recovery_kit_dialog.dart   the one widget that reveals a secret
  offer_recovery_kit.dart    the question when the account opens: asked
                             first, minted only on yes
  show_recovery_kit.dart     the kit asked for: minted, then shown; the
                             account's row and settings' row both
  secret_crossing.dart       the only file here naming either crossing
  sensitive_clipboard.dart   the copy Android marks sensitive, over the
                             app's own channel to MainActivity
  widgets/                   the secret field, the refusal sentences,
                             the button that spins, and the sign-out
                             question both ways out ask; the one
                             yes-or-no question every step asks with,
                             and the panel for a read that failed, are
                             `shared`'s
```

## What it owns, and what it deliberately does not

It owns **what each screen offers and what each refusal says**. It owns
no rule: which phase follows which, what the enrolment ladder does in
what order, what a rejoin does to the database, whether a build is too
old for a server, and whether a secret opens the keyring are all the
core's (`core/doc/architecture/account.md`). A screen sends a command
and draws the answer. How the core reads a typed address, and so
whether the connect screen shows its `http://` warning, is the core's
too (`Command.addressVerdict`, ADR-0044).

## Its edges

`core`, through `mobile/lib/core/**`, and `shared`, through the one
question every account step asks, the panel for a read that failed,
the signed-out sentence and the time words.

The devices screen says its times with `shared`'s
`relativeTimeOrDate`. Under a week those are `relativeTime`'s words,
the ones "Last synced …" uses ("Last seen 3 days ago"); from a week on
they are a date ("Created Sep 12"), which no other screen says yet. The
core hands the server's stamps over as text, and `core`'s
`core_times.dart` parses them; text that does not parse is shown as it
came.

Nothing here names
`package:keepclone_core`, opens a socket, holds a key, or reads the
keystore: the core's `SecureStore` port does that, filled once in
`main()`.
