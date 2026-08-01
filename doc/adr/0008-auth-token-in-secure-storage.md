# ADR-0008: The auth token lives in the platform keychain

- **Status:** Accepted
- **Decided:** 2026-07-31

The bearer token goes in `flutter_secure_storage`, not the plaintext
`key_value` table.

## Why

A credential deserves the keychain. The device id in `key_value`
identifies but does not authorize, so it can stay in plain SQLite.
