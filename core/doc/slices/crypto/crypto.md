# crypto — one implementation of `aead-1`

```text
src/aead.rs           seal, seal_with_nonce, open — XChaCha20-Poly1305
src/kdf.rs            stretch_passphrase (Argon2id), hkdf_sha256,
                      derive_from_high_entropy, PassphraseCost
src/identity.rs       new_identity_key_pair, public_key_of — X25519
src/keyring.rs        Keyring, Epoch, KeyMaterial, KeyringWrap — the JSON
src/vault.rs          create, unlock, with_passphrase, without_passphrase
src/record_ids.rs     settings_id — HKDF(id_key, "settings", 16) as a UUID
src/recovery_code.rs  generate, normalize
src/encoding.rs       base64url, unpadded out, padding-indifferent in
src/random.rs         the one place bytes are drawn
vectors/*.json        what the Dart client produced; tests/ reads them
```

## The rule that makes it a slice

**It implements `doc/encryption.md` and nothing else.** No wire format —
the record and blob envelopes are another crate's — and no policy: the
Argon2id cost is read from the wrap that carries it, the crate has no
default cost, and the pin on `p` is the writer's
([`../../architecture/crypto.md`](../../architecture/crypto.md)).

## What holds it equal to the Dart client

The vectors under `vectors/` were produced by the Dart client, which is
the reference implementation until the Flutter shell is re-plumbed
(ADR-0038 r7). Every test in `tests/` reads one file and asserts the
crate reproduces it; nothing is inlined as hex. The same files are
driven through both bindings, so a change here that moves an output
fails in three places and names the primitive.

## What a change here obliges

A new primitive or a changed encoding needs a vector before it needs a
caller, and the vector comes from Dart, not from this crate: the
regeneration command and when to run it are in `doc/toolbox.md`.
