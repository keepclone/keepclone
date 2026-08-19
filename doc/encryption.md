# Encryption

How keys are made, stored, used and recovered. The decisions behind this are
[ADR-0005](adr/0005-end-to-end-encryption-is-always-on.md) and
[ADR-0020](adr/0020-key-management.md); the threat model is
[`security.md`](security.md); the user-facing consequences are
[`recovery.md`](recovery.md).

> **Status: built.** Records travel as `aead-1` envelopes, key material is
> stored server-side as an opaque document, and record ids derive from the
> account's `id_key`. Sharing and rotation are designed and deliberately not
> built; each section below says which it is. This document is the
> specification the implementation follows, and it is written to be
> reproducible by a client in another language.

## The hierarchy

```
passphrase ──Argon2id──┐
                       ├──> wrapping key ──> KEYRING ──┬─> id_key      ──> record ids
recovery code ──HKDF───┘                               ├─> identity_*  ──> sharing
                                                       └─> epoch key   ──> content keys
```

Two things fall out of the shapes involved. A **recovery code is
full-entropy**, so it needs no slow KDF — the same reasoning ADR-0003 applies
to bearer tokens. A **passphrase is guessable**, so it gets Argon2id. Both
produce a wrapping key for the same keyring.

## The keyring

The only secret that matters. It never leaves a device unwrapped.

```json
{
  "v": 1,
  "id_key": "<32 bytes, base64url>",
  "identity_private_key": "<32 bytes>",
  "identity_public_key": "<32 bytes>",
  "recovery_code": "<the account's recovery code>",
  "epochs": [{ "epoch": 1, "key": "<32 bytes>" }]
}
```

- **`id_key`** is generated once and **never rotates**. Record ids derive from
  it, so rotating it would move the account's entry point.
- **`identity_*`** is an X25519 keypair for sharing. Generated now, unused
  until sharing exists, because generating it later would be a second
  migration.
- **`recovery_code`** is kept here so any unlocked device can display the
  recovery kit.
- **`epochs`** is a list so rotation stays possible without a format change.
  Nothing rotates it today; expect exactly one entry for an account's lifetime.

## What the server stores

One row, `account_key_material`, keyed by account id, reached through
`GET` and `PUT /account/key-material` — both requiring a device token. The
server **never generates, reads or validates key material** — the first client
creates it and uploads it, and the server stores an opaque JSON document:

```json
{
  "v": 1,
  "wraps": [
    {
      "method": "recovery",
      "kdf": { "alg": "hkdf-sha256" },
      "nonce": "<24 bytes>",
      "keyring": "<wrapped keyring>"
    },
    {
      "method": "passphrase",
      "kdf": { "alg": "argon2id", "salt": "<16 bytes>",
               "m": 65536, "t": 2, "p": 1 },
      "nonce": "<24 bytes>",
      "keyring": "<wrapped keyring>"
    }
  ]
}
```

The Argon2id parameters above are the settled ones: `m` is 65536 KiB, which
is 64 MiB, with `t: 2` and `p: 1`.

**`p` must stay 1**, and not as a cost decision: `package:cryptography` runs
Argon2 lanes on spawned isolates, which hangs under `flutter_test` and has no
counterpart on Flutter web. A client that writes a wrap with a higher `p`
therefore produces key material the Flutter client cannot open. Memory is the
parameter that actually resists a GPU, and 64 MiB is over three times the
OWASP minimum, so single-lane costs nothing that matters.

The `recovery` wrap always exists. The `passphrase` wrap appears only once a
user sets one, and adding it rewraps the keyring — it does not change any key
and re-encrypts no records.

The salt and the KDF parameters are stored rather than compiled in, so the
memory and iteration cost can be raised later without invalidating existing
wraps. A random salt tells the server nothing, and a joining device needs both
*before* it can derive any record id — which is why this lives in its own row
rather than in the record log.

Fetching it requires a device token, so an attacker needs a valid API key
before they can even see the wrapped blob.

A `GET` that answers `404 {"error": "no_key_material"}` is a real answer, not
a fault: the account has never had keys. The enrolling device then **adopts
the account** — it generates a keyring and uploads it, which is the same path
account creation takes. Records already in such an account carry `enc: "none"`
and stay readable, and everything written afterwards is sealed.

**Adoption is a create, and the server refuses a second one.** `POST` stores
an account's first key material and answers `409
{"error": "key_material_exists"}` to any later one, leaving what is stored
byte for byte as the winner wrote it; `PUT` only ever replaces, and answers
the same `404` as `GET` on an account that has none. The intent rides the
verb rather than a flag a client could forget. The guard is a conditional
statement whose affected-row count is the answer, so two adoptions arriving
together cannot both succeed — the server still never looks inside the
document.

**A device that loses that race opens what the winner stored.** Its `POST` is
refused, so it re-reads the account's material and unlocks it: first with the
recovery code of the keyring it just generated, which is what makes an upload
whose *answer* was lost harmless — if that upload did land, the material
coming back is its own — and otherwise with the secret the user typed. With
no secret it fails saying another device set the account's keys up first,
leaving no session and no stored keyring. What it never does is write again,
because overwriting the winner's material would strand every record the
winner has already sealed.

What stays unhandled is a device that cannot complete even the re-read —
offline throughout, or killed mid-upload. It loses the keyring it generated,
which costs an *empty* account: adoption only ever runs where nothing is
sealed yet, so the user starts again.

## The record envelope

```json
{
  "v": 1,
  "enc": "aead-1",
  "wrapped_keys": [
    { "scheme": "epoch", "epoch": 1,
      "nonce": "<24 bytes>", "key": "<wrapped content key>" }
  ],
  "nonce": "<24 bytes>",
  "data": "<ciphertext>"
}
```

Every record version gets a **fresh random content key**, and
`wrapped_keys` is a *list* so sharing can add one entry per recipient without
re-encrypting content. One entry today.

The **record id is bound as additional authenticated data**, so a host cannot
splice a ciphertext onto a different record. It is bound into **both** seals —
the content and every wrapped key — and the bytes bound are the record id in
UTF-8, exactly as it appears on the wire. Binding the key wrap too costs
nothing and closes the same splice at one level down. Header fields are not
bound; there is one suite, and changing it would be a versioned format change
anyway.

All binary fields are base64url without padding.

`enc: "none"` stays a legal value and an `aead-1` client still opens those
envelopes. That is not a downgrade path — nothing writes them any more — but
an account whose history predates encryption must not become unreadable the
day its device upgrades. An envelope naming any *other* suite is refused
rather than guessed at, and the record it belongs to is held for a later
pass rather than skipped or allowed to stall the sync loop
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)).

`sync_codec.dart` is the reference implementation.

## Suite `aead-1`

| Purpose | Algorithm |
|---|---|
| Content and key wrapping | XChaCha20-Poly1305 |
| Passphrase stretching | Argon2id |
| Full-entropy key derivation | HKDF-SHA256 |
| Sharing key agreement | X25519 |

One identifier names the whole combination, because a suite is what gets
migrated, not an individual algorithm.

Argon2id runs at **m=64 MiB, t=2, p=1**, which cost ~590 ms on a 2019 six-core
laptop — enough to show the pure-Dart implementation is usable, and not a
measurement on any phone. Those parameters live in the key material rather than
in the code precisely so a real device measurement can change them later
without invalidating a single existing wrap.

Why `p` is pinned to 1 is stated beside the key-material example above; it
binds every client, not just this one.

XChaCha rather than AES-GCM for a reason specific to this design: a 192-bit
nonce is safe to generate randomly, while AES-GCM's 96-bit nonce needs
per-device counter discipline. This system carries no device identifier on the
wire and several offline devices write concurrently, so there is nowhere to
keep such a counter.

## Record ids

Unchanged from [ADR-0018](adr/0018-records-on-the-wire.md) except for the key:

```
settings_record_id = uuid_v4_shape(HKDF(id_key, "settings", 16))
```

The 16 bytes are rendered as a version-4 UUID with the version and variant
bits pinned per RFC 9562 §4.4, so a derived id is indistinguishable in *form*
from the random ids around it. `record_ids.dart` is the reference
implementation; the shaping is written out there rather than delegated to a
UUID library precisely so another client can reproduce it byte for byte.

The labels and devices record ids are random per account and reached through
pointers inside the settings payload.

## Account creation

The client does all of it; the server only stores the result.

1. Generate `id_key`, the identity keypair, epoch 1, and a recovery code.
2. Wrap the keyring under the recovery code and `PUT` the key material.
3. Store the keyring in the platform keychain.

**Nothing is prompted for.** No passphrase, no gate. The recovery kit exists
from this moment and the UI carries a standing prompt to save it, with the
saved state in the settings record so one device satisfies it for all of them.

## Enrolling another device

1. `GET /server/info` — confirm the URL is a keepclone server.
2. `POST /auth/enrol` with the API key → device token.
3. `GET /account/key-material` → the wraps.
4. The user supplies the passphrase or the recovery code → unwrap the keyring.
5. Keyring and token into the keychain.
6. Derive the settings id, fetch it, follow its pointers, bootstrap.

Day to day, step 4 never happens again: the keyring is read from the keychain,
optionally behind a biometric gate. **The token and the keyring are stored
independently** — separate keychain entries, and losing one does not clear the
other: a revocation drops the session but keeps the keyring, because the
unsynced notes on the device can only be read with it.

Today the app treats a session with no keyring as *not enrolled* and sends the
user back to the gate, which is recoverable — the recovery kit re-derives
everything. The stronger "locked but still syncing" behaviour the biometric
gate wants is **not built**, but what stood in its way is: this client
decrypts at the transport boundary, so a device that skipped what it could not
read advanced its cursor permanently past records it could have read once
unlocked.

Undecryptable snapshots are now **quarantined**
([ADR-0024](adr/0024-unapplicable-records-are-quarantined.md)): the envelope
is kept exactly as it arrived, the record is frozen in both directions
meanwhile — so a push cannot overwrite content this device could not read —
and every flush tries to open what is held again, which is what makes a
keyring arriving repair the account with nothing to press. The quarantine
keeps the whole chain of a frozen record's versions, and it never stores or
logs anything out of a payload: what it can say is the record, the `seq`, the
kind, the failing app version, and a constant naming the failure.

## The recovery kit

One artifact, shown as one thing: **server URL, API key, recovery code**.

It cannot be reproduced verbatim later, because the client discards the API
key after enrolment. Displaying the kit again therefore mints a *fresh* API
key and pairs it with the recovery code from the keyring — so any unlocked
device can produce a working kit at any time.

The API key and the recovery code are unrelated by construction and must stay
that way: **an API key is transmitted to the server at every enrolment and can
therefore never be encryption key material.**

Whether the kit has been saved is an *answer*, not a fact — nothing can verify
that anything was written down. It lives in the settings record, so answering
on one device stops the prompt on all of them, and it only ever goes from
false to true: an older snapshot arriving must not reopen a question the user
already answered.

## Rotation

| Event | Cost |
|---|---|
| Set or change a passphrase | Rewrap the keyring. One small write. |
| Lose a device | Revoke its token. No key changes. |
| Leak an API key | Revoke it. No key changes. |
| Key material genuinely exposed | Not addressed. |

The last row is the honest one. Rotation cannot un-expose what is already
stored — anyone holding the old keys and a copy of the ciphertext keeps those
notes permanently. The format keeps epochs so rotation stays possible, and
[ADR-0020](adr/0020-key-management.md) records why re-encrypting the account is
not built.

## Sharing

Designed, not built. Two things in the format above exist for it: the identity
keypair, and `wrapped_keys` being a list.

Sharing a note adds a wrap of its content key under the recipient's public
key. No content is re-encrypted, and the sharing unit is the **note** — Keep
shares per note, and this design has no aggregate above one.

With no email there is no directory, so sharing is **invite-based**: a blob
carrying a public key, handed over out of band. That is also the only design
that resists a hostile server substituting a recipient key, which every
directory-based scheme is exposed to. Nothing about a recipient is stored
server-side.

## What this does not defend against

- **A hostile host serving modified client code** to a browser. Fatal, and no
  key hierarchy fixes it.
- **Withholding, rollback or reordering** by the server. Unsolved; signing the
  sequence is the known direction.
- **An attacker with a running, unlocked device.** See the on-device section
  of [`security.md`](security.md).
- **Traffic analysis.** Sizes and timing remain visible.
