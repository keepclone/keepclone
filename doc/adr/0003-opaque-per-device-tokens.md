# ADR-0003: Auth is opaque per-device tokens, not JWT

- **Status:** Accepted
- **Decided:** 2026-07-30 (revised 2026-08-01)
- **Detail:** [`backend/doc/architecture.md`](../../backend/doc/architecture.md)

Login issues 256 random bits; the server stores their SHA-256 on the device
row. No expiry, no refresh flow. The client keeps the token in the OS
keychain.

## Why

The product requirement is "never sign in again", which a never-expiring
token expresses honestly and a JWT only reaches by adding a refresh flow.
Revocation becomes real (delete the row) instead of requiring a blocklist
that gives back the statelessness JWT was chosen for. This is Immich's
model. Cost is one indexed lookup per request, which is nothing at this
scale.

Hashing is SHA-256, not BCrypt, because the input is full-entropy random
output — a slow KDF would tax every request without making a 2^256 search
meaningfully harder. Passwords, which *are* guessable, use BCrypt.

## Also decided

No second identity-provider container. "docker compose up, open the app,
register" is the self-hosting experience worth protecting. OIDC can be added
later behind the same filter, as an option.

## Revisions

- **2026-08-01** — The device row gained two responsibilities beyond auth.
  It carries each device's last pulled sequence, which is what lets the
  server drop tombstones once every device has seen them
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)), and a device
  inactive beyond a threshold is signed out so it cannot pin those
  tombstones forever. Signing out is therefore no longer purely a security
  action — it is load-bearing for garbage collection, and the client must
  handle being logged out by re-authenticating and bootstrapping fresh.
  This is the one place device identity legitimately survives; the change
  log itself no longer records it ([ADR-0012](0012-blind-append-only-log.md)).
