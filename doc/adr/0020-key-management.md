---
id: ADR-0020
kind: decision
title: A passphrase-wrapped keyring, one recovery kit, no escrow
area: encryption
status: accepted
built: partial
built_note: sharing and key rotation are designed and deliberately not built
decided: 2026-08-02
revised: [2026-09-16, 2026-10-07]
rationale:
  - id: r1
    kind: logical
    claim: >-
      Every record gets a fresh content key wrapped in a list, so sharing
      later adds entries and re-encrypts nothing. The cost today is 32
      random bytes, one extra AEAD operation and about 80 bytes per
      record, which makes it the cheapest option-preserving decision
      available.
  - id: r2
    kind: logical
    claim: >-
      The id key never rotates, because deriving record ids from the
      encryption key would move the account's entry point when that key
      changed — the one id a fresh device can compute without asking the
      server.
  - id: r3
    kind: preference
    claim: >-
      No escrow code path exists in this repository and none will be
      added. Whoever can recover can read, and keeping it out means "the
      server cannot read your notes" needs no qualification and there is
      no escrow branch to audit.
    owner: user
  - id: r4
    kind: logical
    claim: >-
      The passphrase is optional and is not a security control. The
      wrapping defends against one attacker — someone holding a server
      dump — and against that a generated 128-bit recovery code is
      stronger than a human-chosen passphrase. What a passphrase buys is
      memorability.
  - id: r5
    kind: empirical
    claim: >-
      Argon2id's parallelism stays at 1 because the core computes the
      lanes one after another on every device, the browser's single
      worker included. More lanes then cost a device about the same
      time and make each guess cheaper for an attacker who runs them in
      parallel; and since every device opens every wrap, a cost tuned
      where lanes run in parallel would be paid in full by the slowest
      reader.
    evidence: ../../core/doc/architecture/crypto.md
alternatives:
  - name: Encrypting records directly under an account key
    rejected_because: >-
      Sharing would become a format change plus a re-upload of everything
      shared.
  - name: Key escrow, or any operator recovery path
    rejected_because: >-
      Whoever can recover can read. A hosted control plane can store its
      own wrapping beside the email and billing it already holds; keeping
      it out of here leaves no escrow branch to audit.
  - name: sodium
    rejected_because: >-
      The audited C library and the stronger primitive, but no
      maintained Rust build of it targets the browser's plain
      WebAssembly, so the browser would need a build of its own or a
      second implementation, and this record's trade is one
      implementation.
  - name: Scheduled key rotation
    rejected_because: >-
      Rotation cannot un-expose what is already stored, epochs are
      event-driven rather than scheduled, and the residual case does not
      justify a resumable job re-uploading the whole account plus its
      permanent maintenance.
  - name: A passphrase demanded at account creation
    rejected_because: >-
      It is a convenience rather than a control, and it puts a wall in
      front of the first note.
refines: [ADR-0005, ADR-0018]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0020
binds:
  - core/crates/keepclone-crypto/**
  - core/crates/keepclone-core/src/account/keys.rs
  - core/crates/keepclone-core/src/enrolment.rs
  - doc/encryption.md
  - doc/recovery.md
detail:
  - doc/encryption.md
  - doc/recovery.md
---

# ADR-0020: A passphrase-wrapped keyring, one recovery kit, no escrow

Three levels, each answering a different question:

```
passphrase --Argon2id(salt, params)--> unlock key      [device only, never stored]
                                          wraps
                                            v
  KEYRING  { id_key, identity_keypair, epochs[{n, key}] }
                                            |
                    id_key    ---> HKDF ---> record ids
                    epoch key --wraps------> per-record content key
                    identity_keypair -------> sharing, when it exists
```

## Per-record content keys, wrapped in a list

Every record gets a fresh random content key. The envelope carries a **list**
of wrappings of that key, with exactly one entry today.

Sharing later adds entries — one per recipient public key — and **no content
is re-encrypted**. Encrypting records directly under an account key would make
sharing a format change plus a re-upload of everything shared. The cost today
is 32 random bytes, one extra AEAD operation and about 80 bytes per record,
which makes this the cheapest option-preserving decision available.

Sharing needs asymmetric keys, because a recipient is offline and their secret
is not ours to hold. Hence the X25519 identity keypair, generated at account
creation even though nothing uses it yet: generating it later is a second
migration.

There is a pleasing consequence of having no email
([ADR-0019](0019-api-keys-not-passwords.md)). With no directory to look
recipients up in, sharing must be **invite-based** — a blob containing a public
key, handed over out of band. That is also the only design that resists a
hostile server substituting a recipient key, which every directory-based design
is inherently exposed to. Designed here, built later.

## The id key never rotates

`HKDF(master_key, "settings")` as originally specified couples **record
identity to the encryption key**: rotate the key and the account's entry point
moves — the one id a fresh device can compute without asking the server.

So the keyring carries a dedicated `id_key`, generated once and never rotated.
ADR-0018's derivation is unchanged and `RecordIds` keeps its exact shape; only
its input changes, from the named placeholder to the account's `id_key`.

## Rotation: what we build, and what we do not

- **Passphrase change** — rewrap the keyring. One small write. Built.
- **Losing a device** — revoke its token; revoke or rotate an API key. Cheap,
  and it is the answer to almost every real incident. Built.
- **Key material genuinely exposed** — not built, deliberately.

The honest part: rotation cannot un-expose what is already stored. Anyone
holding the old keys and a copy of the ciphertext keeps those notes forever.
Rotation only protects future writes.

The envelope names an epoch and the keyring holds a list of them, so rotation
remains possible without a format change. But **no rotation is implemented**,
because epochs are event-driven rather than scheduled — nobody rotates on a
timer, so a typical account has exactly one epoch for its whole life — and the
scenarios that would need one mostly resolve to revoking a device or a key. The
residual is a host that captured old key material but not the passphrase, which
does not justify a resumable background job re-uploading the whole account,
plus its permanent maintenance.

If it is ever built, note the trap: it must re-wrap **every retained version**,
not just current state, or history stays readable under the exposed key. And
re-writing records under fresh ids buys nothing over re-wrapping — the attacker
already has the plaintext — while breaking version-history continuity
([ADR-0016](0016-snapshot-cadence-and-retention.md)).

## Recovery: two paths, and never escrow

1. **Another enrolled device** rewraps the keyring — under a new passphrase,
   or under none. This covers the overwhelmingly common real case and needs no
   stored secret.
2. **The recovery code** carried in the kit
   ([ADR-0019](0019-api-keys-not-passwords.md)). It is the *only* wrapping on
   an account with no passphrase, and a second one alongside the
   passphrase-derived key once a user sets one.

**No escrow code path exists in this repo, and none will be added.** Whoever
can recover can read. If a hosted offering wants recovery, its control plane
stores its own wrapping of the keyring under its own key — the same place
email, billing and quota live. Keeping it out of here means "the server cannot
read your notes" needs no qualification for this software, and there is no
escrow branch to audit.

## The passphrase is optional, and is not a security control

No passphrase is chosen at account creation. The client generates the keyring
and a recovery code, wraps the keyring under that code, and prompts for
nothing — so the first run is still "open the app and write a note".

This costs less than it appears to, because the wrapping defends against
exactly one attacker: someone holding a server dump. Against that, a generated
128-bit recovery code is *stronger* than a human-chosen passphrase. What a
passphrase actually buys is memorability — enrolling another device, or
reconstructing access from memory alone — which is a convenience, not a
control, and therefore not something to force up front.

A user may set one later. That is a **rewrap of the keyring, not a rotation**:
the keys do not change, nothing is re-encrypted, and it is one small write.

The state worth surfacing is not "this account has no passphrase" but **"no
recovery kit has been saved"** — a data-loss risk rather than an exposure one,
and the UI should say which it is. It belongs in the settings record so that
saving the kit on one device stops the prompt on all of them.

The kit cannot be reproduced verbatim later, because the client discards the
API key after enrolment ([ADR-0019](0019-api-keys-not-passwords.md)).
Displaying it again therefore mints a **fresh** key through the same
authenticated endpoint that adds a device, and pairs it with the recovery code,
which lives inside the keyring so any unlocked device can show it.

## Unlocking is an enrolment-time step

Unwrap the keyring once, at enrolment, then keep it in the platform keychain
beside the device token ([ADR-0008](0008-auth-token-in-secure-storage.md)),
optionally behind a biometric gate. Day to day the app never asks for a
passphrase — only to enrol a device or to change it.

The device token and the keyring are locked **independently**, which is what
lets a locked app go on syncing: it pulls ciphertext and stores it, and cannot
render until unlocked. Storing them together would make a locked app a
signed-out one — background sync behind a biometric gate would stop being
expressible at all.

Honest caveat: on Linux desktop this is libsecret, and on web there is no
secure storage at all — a non-extractable WebCrypto key in IndexedDB is the
ceiling. [`doc/security.md`](../security.md) already calls a hostile host
serving modified web client fatal; web is best-effort by construction and says
so rather than implying parity.

## Key material lives in its own table

`account_key_material` is one-to-one with the account, keyed by `account_id`.
The argument is access pattern, not normalisation: `Account` carries `lastSeq`,
which `SnapshotsRepository.nextSeq` reads and writes under an advisory lock on
**every push**, and Hibernate loads eager columns — so a wrapped keyring on
that row would ride along on the hottest write path in the system. A separate
entity keeps the hot row narrow, and gives exactly one auditable place that
reads key material, with no way for it to reach an account DTO by accident.

It holds the KDF salt and parameters in the clear, which is necessary and
harmless: a joining device needs them *before* it can derive any record id, and
a random salt tells the server nothing. Storing the parameters rather than
compiling them in is what allows them to be raised later without invalidating
existing wrappings.

## Suite

One versioned suite identifier in `enc`, naming the whole combination —
Argon2id, XChaCha20-Poly1305, X25519 — because a suite is what gets migrated,
not an individual algorithm.

XChaCha rather than AES-GCM for a reason peculiar to this design: a 192-bit
nonce is safe to generate randomly, while AES-GCM's 96-bit nonce needs
per-device counter discipline. This system deliberately carries **no device
identifier on the wire**, and several offline devices write concurrently, so
there is nowhere to keep such a counter. XChaCha removes the problem rather
than managing it.

The **record id is bound as AAD**, so a hostile host cannot splice a ciphertext
onto a different record. Cheap now, painful to retrofit. It does not address
withholding or rollback, which remain unsolved.

## Library

The primitives are implemented once, in Rust, in
`core/crates/keepclone-crypto` over the RustCrypto crates, and every shell
calls that one implementation
([ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md)).

The alternative, `sodium`, wraps the audited C library and is the stronger
primitive. Compiling C is no cost of its own here: the core already compiles
SQLite's C for every target. The browser is what rules it out. The core runs
there as plain WebAssembly (`wasm32-unknown-unknown`); the maintained Rust
build of libsodium, `libsodium-sys-stable`, reaches WebAssembly only through
WASI, and `sodiumoxide` is unmaintained. Sodium would mean a libsodium build
of our own for the browser or a second implementation in it, and one
implementation is the point. What RustCrypto costs in return is the audit:
its ChaCha20-Poly1305 was reviewed by NCC Group in 2020, and its Argon2 has
no audit and is held to the C library's vector below instead. libsodium's
Argon2 fixes `p` at 1, so the pin below also keeps every wrap one it could
open.

**The parameters are stored in the key material rather than compiled in.**
The settled cost is `m=64 MiB, t=2, p=1`, and no phone measured it. A low-end
Android may be a few times slower than a laptop, which stays affordable
because this design makes the passphrase an enrolment-time secret rather than
a daily one. A measurement on a device can raise or lower the setting later
without invalidating a single existing wrap. Memory is what resists a GPU, and
64 MiB is over three times the OWASP minimum.

**Parallelism stays at 1, and this is the trap worth remembering.** Argon2
splits its memory into `p` lanes that can run on separate threads. The core
computes them one after another on every device: the `argon2` crate's
`parallel` feature is off, and the browser's unlock runs in one Web Worker
with no threads to give it. Lanes in sequence cost a device about what one
lane costs — about 95 ms at both `p=1` and `p=4`, over repeated release runs
of the core on a laptop — so more lanes buy the device nothing. An attacker with
parallel hardware runs the lanes side by side and holds the 64 MiB for a
fraction of the time per guess, and memory held over time is what an attack
pays for, so more lanes make each guess cheaper for them. Turning threads on
in one shell does not escape this: every device opens every wrap, so a cost
chosen where lanes run in parallel is one the slowest reader pays alone, at
about `p` times the time. A reader opens whatever `p` a wrap names; keeping
it at 1 is the writer's job.

**The implementation is pinned** against the Argon2 C library's own vector
at the settled cost (`core/crates/keepclone-crypto/tests/argon2id.rs`). That
test fails loudly if an upgrade ever changes the output, which would
otherwise silently make every existing keyring unopenable.

## Revisions

- **2026-10-07** — r5 gives the reason `p` stays 1 in the core (`D032`).
  It rested the pin on `package:cryptography`, which ran lanes on isolates
  that hung under `flutter_test` and did not exist on web. No app runs
  that library, and the core opens a wrap of any `p`. The pin keeps a
  reason of its own: lanes run one after another on every device, so more
  of them cost the device the same and make an attacker's guess cheaper.
  The pure-Dart timings went with the library. What the old trap taught
  holds past Argon2: a benchmark that does not run the way the product
  runs can measure a different code path.

  Sodium stays rejected for a reason of its own too. It was rejected as
  little used in Dart and as a native build against pinned toolchains;
  no Dart code encrypts now, and the core compiles C for every target
  already. What rules it out is that no maintained Rust build of
  libsodium targets the browser's plain WebAssembly, so it would cost
  the one implementation this record chose.

- **2026-09-16** — [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md) moves the
  implementation to Rust: the same primitives, still one implementation,
  which is the trade made here against sodium, now kept in a language both
  shells consume. r5's no-isolate finding stops bearing on the unlock,
  which runs in a Web Worker in the browser; `p=1` stays because nothing
  needs the lanes.

- **2026-09-15** — The web caveat above is a decision now rather than a
  caveat: [ADR-0037](0037-web-is-a-supported-target.md) makes web a
  supported target on exactly those terms, and settles the unlock there on
  the main thread, chunked, on the strength of r5's no-isolate finding.

- **2026-08-03** — Reworded the independent-locking paragraph to state what
  the separation makes possible rather than what the client does today. The
  decision is unchanged; the client currently sends a keyring-less session
  back to the gate, which is tracked on the roadmap, not here
  ([`doc/encryption.md`](../encryption.md) has the reason).

- **2026-08-03** — "Optionally behind a biometric gate" turns out to name
  two different things, and
  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) makes the
  difference load-bearing.

  In the **weak** form the app reads the keyring from the keychain as it does
  today and puts a lock screen in front of the notes. In the **strong** form
  the keychain entry itself requires biometrics, so the key cannot be
  obtained without the user at all.

  Both leave a locked app pulling, because storing ciphertext needs no key.
  They differ on pushing, which must seal: only the weak form allows an
  unattended push, so choosing the strong form forecloses scheduled
  background delivery for good. Neither is chosen here — the biometric lock
  is unbuilt — but the pair has to be decided together rather than
  discovered later.

  Nothing about the wrapping, the recovery kit or the escrow position
  changes. This records what "optionally" was hiding.

- **2026-08-13** — "Passphrase change — Built" was true of the mechanism and
  not of the product. `KeyringVault` could rewrap and `PUT
  /account/key-material` accepted the result, but no screen called either, so
  an account kept the wrap it was born with. `F002` built the screen and the
  row is now true as written; the decision itself never changed.

  What the screen had to settle, and this ADR did not: the field that asks
  for the current secret takes **the passphrase or the recovery code**. Both
  open the keyring, and recovery path 1 above — an enrolled device rewrapping
  with no stored secret — would otherwise be unreachable for the one user who
  needs it, the one who has forgotten the passphrase they are trying to
  replace.

- **2026-08-19** — Adoption of a keyless account is now a **create the server
  refuses twice**, which this record left as a race it named and accepted.
  `POST /account/key-material` stores an account's first key material and
  answers `409 key_material_exists` to any later one; `PUT` stops creating and
  answers `404 no_key_material` when there is none, so a rewrap can never
  become an adoption. The intent rides the verb rather than a flag a client
  could forget, and the check is an affected-row count rather than a read, so
  two devices adopting at the same moment resolve to one winner without the
  server ever looking inside the document.

  The client settles it by re-reading rather than by guessing. A refused
  upload — and equally an upload answered ambiguously, which is the same
  branch — fetches what the account now holds and opens it, trying the
  recovery code of the keyring it just generated before the secret the user
  typed. That second case is the older loss this closes: a device whose
  response was dropped used to discard the keyring it had uploaded, taking
  with it the only copy of the recovery code for material the server already
  held.

  **`apiVersion` stayed 1**, against
  [ADR-0029](0029-api-version-negotiation.md) §1, which calls
  `PUT`-no-longer-creating a breaking change. The maintainer's call: v1 has
  not shipped, no client is deployed and there is no production data, so
  there is no build the bump would protect. Recorded here rather than
  re-argued in code.

  What is still accepted: a device that cannot complete even the re-read —
  offline throughout, or killed mid-upload — loses the keyring it generated.
  That costs an *empty* account, because adoption only ever runs where nothing
  is sealed yet. Nothing about the wrapping, the recovery kit or the escrow
  position changes.

- **2026-08-20** — An account whose key material the server has lost is now
  **repairable**, and adoption of it is refused. This record described
  recovery as "another enrolled device rewraps the keyring" and "the recovery
  code"; both assume the server still holds a document to rewrap or unwrap.
  It holds none when an operator restores a backup without
  `account_key_material`, and until now nothing could put one back — the
  device holding the keyring had no path that wrote material it had not first
  read.

  There is one now, and it needs no secret from the user: the recovery code
  lives inside the keyring, so an unlocked device rebuilds the whole document
  by wrapping the keyring it holds under that code again. **The account comes
  back with the recovery wrap alone**, since a passphrase wrap is sealed
  under something only the user knows; the UI says so before the repair runs.

  **Adoption is refused once an account has written** — `POST
  /account/key-material` answers `409 account_has_records` — because fresh
  keys there open none of what is already stored, and the 2026-08-19 create
  semantics make that first adoption permanent. The server decides it from
  `accounts.last_seq`, a counter on the account's own row, so ADR-0001 holds:
  no record is read, counted or parsed. Every legitimate adoption happens on
  an untouched log, an account being unable to push before it has keys, so
  the rule costs nothing a real client does.

  **The repair therefore needs a route of its own**, `POST
  /account/key-material:restore`, create-only and without that guard. The two
  calls are otherwise identical on the wire — both fill an empty slot on an
  account with records — and only the client knows whether it holds the
  account's keyring or one it invented, which the server cannot check without
  reading a record. So the claim rides the route, as intent already rides the
  verb here, rather than a flag a client could forget to set. `apiVersion`
  stayed 1 on the same reasoning as the entry above: adding a route breaks no
  client, and none is deployed.

  What is still true: no escrow, no operator recovery, and an account with no
  surviving enrolled device is unrecoverable. This makes a *server's* loss
  survivable, not a user's.
