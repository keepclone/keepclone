# auth — who this device is signed in as, and what it can unlock

```text
data/         the session store, the keyring store, the api client, the
              device-name rows, and this account's local data
domain/       AuthService, KeyringVault, PassphraseService,
              DeviceNameService, and the devices record handler
presentation/ login, passphrase, account screen, recovery-kit banner
```

## The two things it owns that nothing else may

**The session**, which is a token that does not expire, kept in secure
storage ([ADR-0008](../../../../doc/adr/0008-auth-token-in-secure-storage.md)).
`AuthService.session` is the `ValueListenable` the gate in `app.dart`
watches, and the single choke point that reacts to a refused token: one
place signs out, so a 401 during a sync cannot half-sign-out the app.

**The keyring**, unwrapped by the passphrase and held for the session
(`frontend/doc/architecture/keys.md`,
[ADR-0020](../../../../doc/adr/0020-key-management.md)). Sync takes it to
seal and open payloads; nothing else does.

`AuthService` predates the service layer and is not one of the four services
that own a transaction boundary: it owns the session and the keyring rather
than a table.

## Why it speaks sync's vocabulary

A device's name travels as a record like everything else
([ADR-0023](../../../../doc/adr/0023-records-route-to-their-domain.md)), so
this slice has a `RecordHandler` of its own — the one class here that knows
what a record is — and `DeviceNameService` declares how one is applied and
assembled by binding both onto it in one call.

## What a change here obliges

**A key derivation is a wire decision.** What wraps what is
`doc/encryption.md`, and how an account survives a lost device is
`doc/recovery.md`; changing a derivation without changing both is how a
recovery kit stops opening the account it was printed for.

**The passphrase is used in one place**, and the argon2 vector test is what
proves the parameters did not move.
