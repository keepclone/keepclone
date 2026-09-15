---
id: ADR-0008
kind: decision
title: The auth token lives in the platform keychain
area: client
status: accepted
built: full
decided: 2026-07-31
rationale:
  - id: r1
    kind: logical
    claim: >-
      A credential deserves the keychain. The device id in `key_value`
      identifies but does not authorize, so it can stay in plain SQLite.
  - id: r2
    kind: logical
    claim: >-
      The token and the keyring are locked independently, which is what
      lets a device whose keyring is behind a gate go on receiving:
      storing ciphertext needs no key, and only sending has to seal.
alternatives:
  - name: The plaintext key_value table
    rejected_because: >-
      It is where the device id lives, which identifies without
      authorizing. A bearer token is a credential and belongs in the
      platform keychain.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0008
binds:
  - frontend/lib/auth/data/session_store.dart
  - frontend/lib/auth/data/keyring_store.dart
  - frontend/doc/architecture/keys.md
---

# ADR-0008: The auth token lives in the platform keychain

The bearer token goes in `flutter_secure_storage`, not the plaintext
`key_value` table.

## Why

A credential deserves the keychain. The device id in `key_value`
identifies but does not authorize, so it can stay in plain SQLite.

## Revisions

- **2026-09-15** — On the web there is no keychain: the token and the
  keyring sit in origin storage under a WebCrypto key.
  [ADR-0037](0037-web-is-a-supported-target.md) accepts that as the
  ceiling and says what it costs.

- **2026-08-02** — The unwrapped keyring joins the token here
  ([ADR-0020](0020-key-management.md)), which is what makes the passphrase an
  enrolment-time secret rather than a daily one. The two are locked
  **independently**, so a device whose keyring is behind a biometric gate can
  go on syncing, storing ciphertext it cannot yet render — the separation is
  what keeps that possible.

  The API key is deliberately *not* stored at all
  ([ADR-0019](0019-api-keys-not-passwords.md)). It is exchanged for a token at
  enrolment and discarded, so a stolen unlocked device yields one revocable
  token rather than the account credential.

- **2026-08-03** — "Can go on syncing" is true of *pulling* and not of
  pushing, and the distinction matters now that
  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) has settled
  the delivery model. Receiving needs no key: a device stores ciphertext it
  cannot read. Sending must seal, so it needs the keyring.

  The independent locking above therefore buys a device that keeps
  *receiving* behind a biometric gate. A device that keeps *sending* would
  need the keyring readable with no user present — which it is today, but
  which the strong, platform-enforced form of that gate would end. ADR-0021
  carries the trade.
