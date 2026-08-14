# ADR-0008: The auth token lives in the platform keychain

- **Status:** Accepted, built
- **Decided:** 2026-07-31

The bearer token goes in `flutter_secure_storage`, not the plaintext
`key_value` table.

## Why

A credential deserves the keychain. The device id in `key_value`
identifies but does not authorize, so it can stay in plain SQLite.

## Revisions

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
