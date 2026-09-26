---
id: ADR-0019
kind: decision
title: Accounts authenticate with an API key, not email and password
area: auth
status: accepted
built: full
decided: 2026-08-02
revised: [2026-08-07, 2026-09-12]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The audit was one-sided. Email was a lookup key for login and
      nothing else — never verified, never sent to, no reset flow — and
      it was the only personal datum in the schema, which the security
      document had to list as something the server knows even with
      encryption fully on.
  - id: r2
    kind: logical
    claim: >-
      The password's entire job was to be a memorable string that could
      enrol a second device, and it cost BCrypt, a dummy-hash timing
      defence, email normalisation, a unique-index race on registration
      and two error codes.
  - id: r3
    kind: logical
    claim: >-
      The key must not become the bearer token. Per-device identity is
      load-bearing for sync — a tombstone may only be dropped once every
      device's cursor is past it — and one shared key makes devices
      indistinguishable.
  - id: r4
    kind: logical
    claim: >-
      A hosted offering does need email, billing and consent, and none of
      that belongs in a server whose defining property is that it cannot
      read anything. API keys are the correct seam for that control
      plane, not an obstacle to it.
  - id: r5
    kind: preference
    claim: >-
      The user should still have to keep exactly one thing, so account
      creation produces a recovery kit — server URL, API key, recovery
      code — shown once.
    owner: user
alternatives:
  - name: Email and password
    rejected_because: >-
      Email was never verified or sent to and was the only personal datum
      in the schema; the password bought one memorable enrolment string
      for the cost of BCrypt, a timing defence, normalisation and a
      registration race.
  - name: The API key as the bearer token on every request
    rejected_because: >-
      One shared key across devices makes them indistinguishable, so
      either tombstone collection dies or a device id goes back onto the
      wire, which the sync contract forbids.
  - name: Cascading a key revocation to the devices it enrolled
    rejected_because: >-
      Rotating a key would become a mass logout. Revoking a device is the
      primary action and is real on its own.
refines: [ADR-0003, ADR-0004]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0019
binds:
  - backend/src/main/kotlin/com/keepclone/backend/auth/**
  - core/crates/keepclone-core/src/enrolment.rs
  - backend/doc/architecture/authentication.md
derives_from: [ADR-0001]
detail:
  - backend/doc/architecture.md
---

# ADR-0019: Accounts authenticate with an API key, not email and password

An account has no email and no password. It has one or more **API keys**: 256
random bits, stored as a SHA-256 hash. A key is an *enrolment* credential —
it is exchanged for a per-device token and then discarded by the client.

## Why the password had to go

The audit is one-sided. Email was a lookup key for login and nothing else:
never verified, never sent to, no reset flow. It was also the only personal
datum in the schema, which [`doc/security.md`](../security.md) had to list as
something the server knows even with encryption fully enabled.

The password's entire job was to be a memorable string that could enrol a
second device. For that it cost BCrypt, a dummy-hash timing defence, email
normalisation, a unique-index race on registration, and two error codes.

A hosted offering does need email, billing and consent — but none of that
belongs in a server whose defining property is that it cannot read anything
([ADR-0001](0001-server-never-reads-note-content.md)). It belongs in a control
plane that provisions accounts and hands out keys. API keys are the correct
seam for that future, not an obstacle to it.

## The key enrols; the token authenticates

Enrolment takes `{apiKey, deviceId}` and returns a device token. Everything
downstream of that is untouched.

**The key must not become the bearer token on every request.** Per-device
identity is load-bearing for sync, not just for auth: sync keeps a cursor per
device, and a tombstone may only be dropped once every one of them is past it
([ADR-0003](0003-opaque-per-device-tokens.md),
[ADR-0013](0013-deletion-via-tombstone-and-purge.md)). One shared key across
devices makes devices indistinguishable, so either tombstone collection dies
or a device id goes back onto the wire — which the sync contract forbids.

The key and the token are the same kind of object and get the same handling:
full-entropy random, hashed with SHA-256 for lookup, never stored in the
clear. A slow KDF buys nothing against a 2^256 search, which is the same
reasoning ADR-0003 already applied to tokens — and it means the timing-parity
machinery a guessable secret required is simply gone.

**The client discards the key after enrolment.** Only the device token is
persisted ([ADR-0008](0008-auth-token-in-secure-storage.md)). A key kept on
the device would mean a stolen unlocked phone yields the account credential
rather than one revocable token.

## Registration is flag-gated

`account.registration.open` (default true) decides whether an unauthenticated caller
may create an account and mint its first key. An unauthenticated
`GET /server/info` advertises it, which the client needs anyway to confirm a
URL points at a keepclone server before the user pastes a key.

This turns [ADR-0004](0004-registration-is-open.md)'s "must be disabled before
any public deployment" from a note in a README into a configuration switch.
Its reasoning is unchanged — on a private network, reachability is the gate.

## Keys and devices are separate lists

`account_keys` is one-to-many from the start: one row in practice today, and
no migration later for the enrolment flows worth wanting (a signed-in desktop
minting a short-lived key and showing a QR code for a phone to scan). Each
device row records the key that enrolled it, so "what did this key let in" is
answerable — but revoking a key **does not** cascade to those devices, or
rotating a key would become a mass logout.

Revoking a device is the primary action and it is real: deleting the row
invalidates the token immediately. It is also a garbage-collection lever, since
dropping the row releases that device's tombstone pin.

**Device names are not stored on the server.** They live in a `devices`
record, encrypted and synced like everything else
([ADR-0018](0018-records-on-the-wire.md)), so the server keeps only what auth
and collection need. A human-readable name is real personal data — "work
laptop" names an employer — and encrypting it costs nothing here because the
record mechanism already exists. The device list is a join: the server supplies
identity, last-seen and which row is current; the record supplies names.

## Two secrets, one artifact

Transport now has a secret (the API key) and content has one (the passphrase,
[ADR-0020](0020-key-management.md)). They are unrelated by construction and
must stay that way — **an API key is transmitted to the server at every
enrolment and can therefore never be encryption key material.**

The user should still have to keep one thing, so account creation produces a
**recovery kit**: server URL, API key, recovery code, as a single artifact
shown once. That is what answers "my only device was signed out": the kit
restores both halves.

## Cost accepted

- No account recovery through email, because there is no email. The kit is
  the recovery path.
- A key is pasted rather than typed, so it lands in clipboards and shell
  history in a way a password does not. Keys carry a `kc_` prefix so secret
  scanners can catch them, and they are revocable.
- An operator running a shared server cannot tell accounts apart by name. For
  a handful of accounts the id is enough; a free-text operator label can be
  added if that stops being true.

## Revisions

- **2026-08-07** — The credential rows moved, the reasoning did not. `Device`
  and `AccountKey` now live in one `auth/` package with `OpaqueSecrets`, which
  is where "keys and tokens are one kind of object" finally has a structural
  home; the routes that manage them are `/auth/keys` and `/auth/devices`. The
  pull cursor left the device row for sync's own table
  ([ADR-0025](0025-backend-slices-own-their-tables.md)) — what makes tombstone
  collection possible is per-device *identity*, which is unchanged, not the
  column's address.

- **2026-09-12** — r4's control plane is narrowed from a provisioner to a
  signer. This record said a hosted offering's email, billing and consent
  belong in a control plane that "provisions accounts and hands out keys".
  A plane that provisions holds the account id beside the email, and
  [ADR-0036](0036-a-hosted-plan-is-a-blind-signed-entitlement.md) decides
  that join must not exist: the plane signs blinded entitlements the
  client redeems, and never sees an account. API keys stay the seam for
  enrolment exactly as argued here; what the plane hands out is a purchase
  code, not a key.
