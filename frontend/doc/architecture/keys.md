# Keys

Every record is encrypted before it leaves the device, always
([ADR-0005](../../../doc/adr/0005-end-to-end-encryption-is-always-on.md)). The
format is specified once in [`doc/encryption.md`](../../../doc/encryption.md);
what follows is only how this client is put together.

```
crypto/crypto_suite.dart   every primitive, behind one narrow interface
auth/domain/keyring.dart   the account's keys, and the recovery code
auth/domain/keyring_vault  create / unlock / rewrap
auth/domain/passphrase_service  set / change / remove, against the server
auth/domain/account_keys_service  whether the server still has the keys,
                                  and putting them back when it does not
auth/data/keyring_store    the keyring in the platform keychain
sync/domain/sync_codec     the aead-1 envelope, at the transport boundary
sync/domain/record_ids     HKDF(id_key, "settings") -> a v4-shaped id
```

`CryptoSuite` exists so `package:cryptography` is swappable in one file, and
so the tests can state the format rather than the library.

**Enrolment is where a human secret is used.** Joining an existing account
takes both halves of the recovery kit — the API key gets a token, the recovery
code opens the keyring — and creating an account generates both instead of
asking. Afterwards the keyring is read from the keychain and nothing asks
again during ordinary use.

**A passphrase goes into the recovery code's field, not a field of its own.**
`KeyringVault.unlock` tries whatever was typed against the passphrase wrap
and then the recovery wrap, so the screen never has to know which one the
account has. What it does have to get right is case: a recovery code is
normalised before derivation, a passphrase is stretched exactly as typed, so
the field asks the keyboard for no capitals and no learned words. It hides
what is typed until asked, as the passphrase screen's fields do.

**Adopting a keyless account is a create, and any failure of it is settled by
reading — with one exception.** `AuthService._adopt` generates a keyring and
`POST`s it; the server stores an account's first material once and refuses a
second one, so two devices adopting inside a round trip cannot both win. The
exception is `account_has_records`, which is a stop rather than a race: the
account's key material is gone from a server that still holds its records, so
there is nothing to re-read and nothing this device can offer. Enrolment
fails whole and the login screen says a device holding the keyring has to put
it back. Otherwise, whatever the `POST` fails with, the device re-reads what
the account holds and opens *that* rather than writing again — with the recovery code of the keyring it just
generated first, so an upload whose answer was lost lands on the keys it
uploaded, and with the secret the user typed otherwise. Material that comes
back missing means the upload never landed, and the failure the upload gave
is what the user sees, so an offline device is told it could not reach the
server rather than that the account has no keys. `_open` is the one place
that turns material plus a secret into a keyring, and the unlocking path
calls it too.

**Putting back keys the server lost is the third writer**, and the only one
that uploads material without reading any first. `AccountKeysService` asks
whether the account still has key material and, when it does not, rebuilds
the document from the keyring this device holds —
`KeyringVault.materialFor`, the recovery wrap alone — and `POST`s it to
`/account/key-material:restore`. It never passes a keyring in: it reads the
one behind the live session, which is what stops a device enrolled into a
different account from sealing this one's future under keys that open none of
its past. A `key_material_exists` back is `KeyRestoration.alreadyRestored`
rather than a failure, because the account holds keys either way.

`AuthModule` owns the service and a `ValueNotifier<bool>` beside it, the
shape `SyncModule.updateRequired` has. It asks once when a session arrives
and clears the flag after a repair, so the two surfaces that show the state —
`KeysMissingBanner` on the notes list and the offer on the account screen —
read one value and neither polls. Any failure of that check leaves the flag
down: guessing "missing" from a timeout would put a repair in front of
someone whose account is fine.

**The one other place is the passphrase screen**, which is a rewrap and never
a rotation: `PassphraseService` reads the account's key material, opens it
with the secret offered, seals the keyring that came out under the new
passphrase, and `PUT`s the result. Sealing *what the server's own material
opened to* is what makes the new wrap agree with the recovery wrap beside it,
so no wrong answer can leave an account with a wrap nobody can open; and
because the keyring on the device never changes, the upload is the only
commit there is and a failed one leaves the account untouched. The current
secret may be the passphrase or the recovery code, since both open the
keyring and the user who has forgotten the first is the one who needs this
([ADR-0020](../../../doc/adr/0020-key-management.md)).

It is built by `AuthModule` rather than `AuthService` for the same reason
`DevicesScreen` reads its client from there: this is an ordinary
authenticated call long after enrolment, so it belongs behind the client that
reports a refused token, not behind the hookless one enrolment uses.

**The keyring is a separate keychain entry from the token**, and the two clear
independently: signing out drops both, while a *revocation* drops the session
and keeps the keyring, because the unsynced notes on the device can only be
read with it.

**The codec sits at the transport boundary**, so `SyncEngine`, the services
and the UI never see ciphertext. The cost of that placement is recorded in
`doc/encryption.md`, and the quarantine is what pays it: a payload this
device cannot open is kept sealed and opened again on a later pass, so the
cursor no longer runs past records it might later read. The app still treats
"session but no keyring" as not-enrolled and sends the user to the gate — the
biometric lock is `F031`'s, and it no longer waits on this.

**Record ids are derived per call, not held.** `SettingsService` takes a
`RecordIds Function()`: it is built at startup and the keys arrive at sign-in,
so a value captured at construction would be the wrong one for the account
that eventually signs in.

## A device cannot notice its account's keys are gone

```yaml
trap:
  binds:
    - frontend/lib/auth/auth_module.dart
    - frontend/lib/auth/domain/account_keys_service.dart
```

**Nothing in ordinary operation reads `account_key_material`.** The keyring is
unwrapped once, at enrolment, and lives in the keychain from then on; the
codec seals and opens records with *that* copy. So an account whose key
material the server has lost — an operator restored a backup without the row
(`doc/security.md`) — looks entirely healthy from a device that enrolled
before the loss. Every note opens, sync pushes and pulls, and no call fails.

That is why `AuthModule` asks on purpose, once per session. **The check is the
only thing that makes the state visible**, and deleting it would look free:
no test fails, no sync error appears, nothing degrades. What comes back is the
old behaviour, in which the user meets the state only by walking into
something that makes it unrecoverable — signing out on the advice of a
passphrase screen that could not know better, or connecting a new device,
which used to adopt the account with fresh keys and split it for good.

The `account_has_records` guard on the server closes the second path and the
reworded passphrase screen closes the first. This check is what gets the user
to the *repair* before either — while the device holding the only copy of the
keys is still holding them.

If the request ever has to leave the session-start path, move it rather than
drop it: hanging it off sync recovering would also close the gap where a
device that launches offline is told nothing until the next launch.

## An Argon2 tag length is an input, not a window

```yaml
trap:
  binds:
    - frontend/lib/core/crypto/**
```

A 24-byte tag is not the first 24 bytes of the 32-byte one.
`test/core/argon2id_vector_test.dart` pins both against the C library's
vectors; keep it, because a `cryptography` upgrade that changed the output
would otherwise make every existing keyring silently unopenable.
