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

**Adopting a keyless account is a create, and any failure of it is settled by
reading.** `AuthService._adopt` generates a keyring and `POST`s it; the server
stores an account's first material once and refuses a second one, so two
devices adopting inside a round trip cannot both win. Whatever the `POST`
fails with, the device re-reads what the account holds and opens *that*
rather than writing again — with the recovery code of the keyring it just
generated first, so an upload whose answer was lost lands on the keys it
uploaded, and with the secret the user typed otherwise. Material that comes
back missing means the upload never landed, and the failure the upload gave
is what the user sees, so an offline device is told it could not reach the
server rather than that the account has no keys. `_open` is the one place
that turns material plus a secret into a keyring, and the unlocking path
calls it too.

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
