# The crypto crate

`keepclone-crypto` is `aead-1` — XChaCha20-Poly1305, Argon2id, HKDF-SHA256,
X25519 — with the keyring those primitives protect and the record ids
derived from it. [`doc/encryption.md`](../../../doc/encryption.md) is the
specification, and the vectors under `crates/keepclone-crypto/vectors/`
are the reference: produced by a second implementation of it, committed,
and what every test and both bindings are held to.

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
them, produced once by the Dart client's crypto test from that client's
public surface, and committed. Nothing regenerates them: they are the
reference, and a new vector comes from an independent computation
([the crate's page](../slices/crypto/crypto.md) says how).

| File | Dart source | Covers |
|---|---|---|
| `argon2id.json` | `Aead1CryptoSuite.stretchPassphrase` | one entry at the settled cost m=65536 t=2 p=1 (it equals the C library's own vector); several at a cheap cost m=1024 t=1 p=1 |
| `hkdf_sha256.json` | `hkdfSha256`, `deriveFromHighEntropy` | the RFC 5869 cases, plus secret/info pairs |
| `xchacha20poly1305.json` | `seal` / `open` | key, the nonce Dart drew, plaintext, aad, `open_aad`, `opens`, ciphertext with the tag appended; empty aad and empty plaintext among them; one entry sealed under one record id and opened under another, which must fail |
| `x25519.json` | `newIdentityKeyPair` | private → public. No shared-secret vector: the Dart client performs no agreement |
| `keyring_wrap.json` | `KeyringVault.create`, `withPassphrase`, `unlock` | a keyring, its recovery code — and the code as a person types it, lower case, `O` for zero, `l` for one, spaces — a passphrase, and the `KeyMaterial` with both wraps, one at the settled cost and one at the cheap cost |
| `record_ids.json` | `RecordIds` | id_key → settings record id |

**A rewrite would never be a no-op diff.** Every input is a constant,
but a nonce, a salt and a keypair were drawn on the write, so any second
write changes every sealed entry — which is one more reason the committed
files are left as they are.

Three consumers read the same files: `cargo test` (a test module per
file, the settled-cost Argon2 entry in a test of its own so a failure
names it and the suite stays under four seconds), the Dart package's
test through the Flutter binding, and `worker.js` through the wasm
binding in a browser. The record and blob envelopes have no vector here:
they are wire formats, and this directory holds only what the second
implementation computed.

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
    - core/crates/keepclone-core/src/account/keys.rs
```

`doc/encryption.md` keeps `p` at 1, for the reason ADR-0020's r5 gives.
This crate depends on `argon2` with its default features, and
`parallel`, which runs lanes on threads through `rayon`, is not among
them: every device computes the lanes one after another, the browser's
single worker included. More lanes then cost a device about what one
costs, and make each guess cheaper for an attacker who runs them side by
side. It would be easy to turn `parallel` on in one shell and let that
writer draw a "better" cost. Do not: every device opens every wrap, so a
cost tuned where lanes run in parallel is one the slowest reader pays
alone, at about `p` times the time. The parameters live in the key
material so a measured device can change them later without
invalidating one existing wrap. This crate reads `m`, `t` and `p` from
the wrap it is handed, refuses nothing about `p`, and carries no default
cost; the one place a cost is chosen is the caller that writes a wrap.
