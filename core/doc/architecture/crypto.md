# The crypto crate

`keepclone-crypto` is `aead-1` — XChaCha20-Poly1305, Argon2id, HKDF-SHA256,
X25519 — with the keyring those primitives protect and the record ids
derived from it. [`doc/encryption.md`](../../../doc/encryption.md) is the
specification; the Dart client is the reference implementation until the
Flutter shell is re-plumbed (ADR-0038 r7), and the vectors under
`crates/keepclone-crypto/vectors/` are how the two are held equal.

RustCrypto throughout: `chacha20poly1305`, `argon2`, `hkdf` + `sha2`,
`x25519-dalek`; `zeroize` on every key. One implementation of each
primitive, on both targets — no `js-sys` or WebCrypto shim on wasm for
any of them — which is the trade ADR-0020 refused sodium for.

## The surface mirrors the Dart suite

```yaml
kdf:         stretch_passphrase(passphrase, salt, cost) -> KeyBytes
             derive_from_high_entropy(secret, info)     -> KeyBytes
             hkdf_sha256(ikm, salt, info, length)       -> Vec<u8>
aead:        seal(key, plaintext, aad)                  -> Sealed
             seal_with_nonce(key, nonce, plaintext, aad) -> Sealed
             open(key, sealed, aad)                     -> Vec<u8>
identity:    new_identity_key_pair(), public_key_of(private)
vault:       create, material_for, unlock(material, secret),
             with_passphrase(material, keyring, passphrase, cost),
             without_passphrase
record_ids:  settings_id(id_key) -> String
```

Function for function the Dart `CryptoSuite`, so a vector maps one to one
and the facade needs no adapter. Rejected: exposing only the facade's
`unlock` and testing primitives through it — a failing vector would then
not say which primitive moved.

## What the vectors forced on the API

- **`seal_with_nonce` beside `seal`.** Dart draws its nonce inside `seal`
  and the vector records it; comparing ciphertext byte for byte needs a
  seal that takes the nonce. Named so the danger reads at the call site.
  `seal` is what production code uses.
- **HKDF returns a `Result`.** The `hkdf` crate's `expand` fails past 255
  blocks, and the workspace denies `unwrap`, so `derive_from_high_entropy`
  and `settings_id` are `Result<_, KdfFailure>` although a 32- or 16-byte
  output cannot fail. Type honesty over ergonomics; the facade flattens it.
- **`with_passphrase` takes the cost.** Dart's hard-codes the settled one;
  here parameters are never compiled in, so the caller passes it. There is
  no `SETTLED_COST` constant in the crate — whoever wires the passphrase
  screen chooses it there.
- **Decoding is padding-indifferent.** Dart decodes through
  `base64Url.normalize`, so a padded field opens on Dart; the Rust engine
  accepts both and encodes without padding, as the wire does.
- **A `DecryptionFailure` says nothing.** On the unlock path the answer is
  always "wrong secret", and telling a bad key from a corrupt blob helps
  only an attacker.

## The vectors, and where they come from

Six JSON files, binary fields base64url without padding as the wire has
them, produced once by `frontend/test/core/crypto_vectors_test.dart` from
the Dart crypto's public surface — no file under `frontend/lib` changed
to write them.

| File | Dart source | Covers |
|---|---|---|
| `argon2id.json` | `Aead1CryptoSuite.stretchPassphrase` | one entry at the settled cost m=65536 t=2 p=1 (it equals the C library's own vector); several at a cheap cost m=1024 t=1 p=1 |
| `hkdf_sha256.json` | `hkdfSha256`, `deriveFromHighEntropy` | the RFC 5869 cases, plus secret/info pairs |
| `xchacha20poly1305.json` | `seal` / `open` | key, the nonce Dart drew, plaintext, aad, `open_aad`, `opens`, ciphertext with the tag appended; empty aad and empty plaintext among them; one entry sealed under one record id and opened under another, which must fail |
| `x25519.json` | `newIdentityKeyPair` | private → public. No shared-secret vector: the Dart client performs no agreement |
| `keyring_wrap.json` | `KeyringVault.create`, `withPassphrase`, `unlock` | a keyring, its recovery code — and the code as a person types it, lower case, `O` for zero, `l` for one, spaces — a passphrase, and the `KeyMaterial` with both wraps, one at the settled cost and one at the cheap cost |
| `record_ids.json` | `RecordIds` | id_key → settings record id |

The Dart test has two modes over one set of inputs. Without
`CRYPTO_VECTORS_WRITE` it **reads** the committed files, recomputes every
deterministic output and opens every sealed one, so a
`package:cryptography` upgrade that moved anything fails the client's own
suite. With it, it **writes** them.

**A rewrite is never a no-op diff.** Every input is a constant in the
test, but a nonce, a salt and a keypair are drawn by Dart on each write.
Regenerate only when the Dart reference changes, and say so in the log
of the task that did it; the command is in `doc/toolbox.md`.

Three consumers read the same files: `cargo test` (a test module per
file, the settled-cost Argon2 entry in a test of its own so a failure
names it and the suite stays under four seconds), the Dart package's
test through the Flutter binding, and `worker.js` through the wasm
binding in a browser. The record and blob envelopes have no vector here:
they are wire formats, and this directory is written by the Dart suite.

`blob_envelope.rs` is the second of those two, beside `record_envelope`
because `doc/encryption.md` specifies them together: a fresh content key
per attachment, wrapped under the keyring's active epoch, at fixed
offsets with no padding, and the address is sha256 over the whole byte
string. Its proof is a deterministic vector inside the crate's own
tests — each field at its offset and the address pinned — rather than a
round trip, which passes for any two functions that agree with each
other, including a pair that agrees on the wrong offsets. What the
framing is for, and everything above it, is
[`attachments.md`](attachments.md#the-framing).

## The cost is read from the wrap; the pin on `p` is the writer's

```yaml
trap:
  binds:
    - core/crates/keepclone-crypto/src/kdf.rs
    - core/crates/keepclone-crypto/src/vault.rs
```

`doc/encryption.md` pins `p` to 1, and not as a cost decision:
`package:cryptography` runs Argon2 lanes on spawned isolates, which hangs
under `flutter_test` and has no counterpart on Flutter web, so a wrap
with a higher `p` is one the Dart client cannot open. RustCrypto's
`argon2` has no such limit, and it would be easy to let a Rust writer
draw a "better" cost. Do not: the Dart client is still a reader of every
wrap, and the parameters live in the key material precisely so a
measured device can change them later without invalidating one existing
wrap. This crate reads `m`, `t` and `p` from the wrap it is handed,
refuses nothing about `p`, and carries no default cost; the one place a
cost is chosen is the caller that writes a wrap.
