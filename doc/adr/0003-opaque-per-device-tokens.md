---
id: ADR-0003
kind: decision
title: Auth is opaque per-device tokens, not JWT
area: auth
status: accepted
built: full
decided: 2026-07-30
revised: [2026-08-12, 2026-09-26]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The product requirement is "never sign in again", which a
      never-expiring token expresses honestly and a JWT only reaches by
      adding a refresh flow. Revocation becomes deleting a row instead of
      a blocklist that gives back the statelessness JWT was chosen for.
  - id: r2
    kind: empirical
    claim: >-
      The whole cost is one indexed lookup per request, which is nothing
      at this scale, and the model is Immich's — a shipped self-hosted
      product with the same requirement.
  - id: r3
    kind: logical
    claim: >-
      Hashing is SHA-256 rather than BCrypt because the input is
      full-entropy random output. A slow KDF would tax every request
      without making a 2^256 search meaningfully harder.
  - id: r4
    kind: preference
    claim: >-
      No second identity-provider container. "docker compose up, open the
      app, register" is the self-hosting experience worth protecting, and
      OIDC can be added later behind the same filter.
    owner: user
  - id: r5
    kind: preference
    claim: >-
      The inactivity threshold is 90 days. A quarter is long enough that
      no ordinary absence signs a real device out, and short enough that
      an abandoned device cannot hold an account's deletions open
      indefinitely.
    owner: user
alternatives:
  - name: JWT with a refresh flow
    rejected_because: >-
      It reaches "never sign in again" only by adding refresh, and
      revocation then needs a blocklist that gives back the statelessness
      JWT was chosen for.
  - name: A second identity-provider container
    rejected_because: >-
      It costs the self-hosting experience for an option that can be
      added later behind the same security filter.
  - name: BCrypt for the token hash
    rejected_because: >-
      The input is full-entropy random, so a slow KDF taxes every request
      without making the search space smaller.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0003
binds:
  - backend/src/main/kotlin/com/keepclone/backend/auth/**
  - core/crates/keepclone-core/src/enrolment.rs
  - backend/doc/architecture/authentication.md
detail:
  - backend/doc/architecture.md
---

# ADR-0003: Auth is opaque per-device tokens, not JWT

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
meaningfully harder.

## Also decided

No second identity-provider container. "docker compose up, open the app,
register" is the self-hosting experience worth protecting. OIDC can be added
later behind the same filter, as an option.

**The inactivity threshold is 90 days**
(`keepclone.auth.device.inactive-after`). It is written down here because it
is not only an auth value: a tombstone is pinned until every device has
pulled past it, so this number is the ceiling on how long a deleted note's
tombstone survives ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)).
Shorter would collect sooner but sign out the tablet someone uses twice a
year; longer would let one abandoned device hold an account's deletions open
indefinitely. A quarter is long enough that no ordinary absence — a holiday,
an idle season — logs a real device out, and short enough that storage does
not grow without bound because a device was replaced and never said so.
Being signed out is a recoverable state by design: the device
re-authenticates and bootstraps fresh.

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

- **2026-08-02** — The credential that issues a token changed; the token model
  did not. Login by email and password became **enrolment with an API key**
  ([ADR-0019](0019-api-keys-not-passwords.md)), which is a one-for-one
  substitution: the key is exchanged for a per-device token and everything
  downstream — the device row, `lastPulledSeq`, revocation, garbage collection
  — is untouched. Letting the key authenticate every request instead was
  rejected precisely because it would collapse the device identity this
  revision established.

  The key and the token are now the same kind of object, hashed the same way
  for the same reason, so the timing-parity defence a guessable secret needed
  is gone. Revoking a device also became a user-facing action rather than a
  DBA one, which makes the tombstone-collection lever above something a person
  can actually pull.

- **2026-08-07** — The pull cursor left the device row. It was sync's state
  stored in auth's table, so it is now `sync_device_cursors`, keyed on the
  device row id ([ADR-0025](0025-backend-slices-own-their-tables.md)). The
  2026-08-01 revision above still holds in substance: per-device identity is
  what makes tombstone collection possible, and signing an inactive device out
  is still the lever that stops one pinning tombstones forever — sync notices
  the device is gone on its next pass and drops the cursor with it.

  Two smaller shifts came with it. `last_seen_at` is now written when a
  request authenticates rather than when it syncs, so liveness means "this
  device called the server" instead of "this device pulled". And the
  inactivity sign-out is scheduled by `auth/` rather than run inline before
  collection, so the two are no longer ordered — a sign-out the collection
  pass missed costs one more pass and nothing else.

- **2026-08-09** — "bootstrapping fresh", promised by the 2026-08-01 revision
  above, got a mechanism. A device rejoining an account it was signed out of
  **forgets its pull position and re-reads the log from the start**. The
  reason is the cursor's absence, not the token's: while the device was gone
  the server dropped its cursor, so collection stopped waiting for it and may
  already have taken tombstones it never pulled
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)) — leaving it holding
  deleted notes that no later pull would ever mention. Re-reading is
  idempotent, so it costs one full pull and no correctness.

  Enrolment is the only place this is observable. A restart restores a
  session without enrolling, so the local database being bound to the account
  now being enrolled into *is* the signal; nothing new has to be remembered
  across the sign-out.

  **One exception, and it is temporary.** A device that still owes the
  account work keeps its position. Re-reading rewrites the tables a queued
  snapshot was assembled from, which would leave the device showing its last
  pushed version while the account holds the newer one it is about to push —
  the divergence [ADR-0027](0027-fork-detection-and-resolution.md) closes,
  arriving from the inbound side rather than through a fork. Staying behind
  on deletions is the lesser harm of the two. Task `F012` reconciles that
  case properly — filtering the undelivered edits against a fresh pull and
  offering to re-create the ones whose notes are gone, as
  [ADR-0013](0013-deletion-via-tombstone-and-purge.md) requires — and lifts
  the exception when it lands.

- **2026-08-12** — The exception above is gone (task `F012`). **Every device
  rejoining its account re-reads the log**, whether or not it owes the
  account work.

  What made it safe is that the re-read stopped rewriting anything. A version
  at or below the record's head is one this device has already applied — it
  is where the local tables came from — so re-applying it says nothing new
  and only overwrites the undelivered edit living in those tables. The
  re-read now leaves those alone, and with them the tombstone of a record
  this device still owes work for: applying that would drop the outbox row
  along with the record, destroying the edit before anything could keep it.
  Both are handed to the pass that runs between the pull and the push, where
  [ADR-0013](0013-deletion-via-tombstone-and-purge.md)'s filtering happens.

  Nothing the sign-out made the re-read necessary for is skipped by that:
  everything written while the device was gone is above its head by
  definition, tombstones included.

  Two smaller consequences. Enrolment now leaves a durable mark rather than
  making a decision, because the pass may be finished by a later flush than
  the one that started it — and while the mark stands the pull starts from
  the beginning each time, since a re-read resumed halfway would let the pass
  call every record it had not reached deleted. And a rejoining device pushes
  nothing until one of those reads reaches the end, which is the same
  reasoning one step further: an edit released on a partial reading could
  resurrect a note the device cannot yet see is gone.

- **2026-09-26** — **The mark is per note, and the re-read resumes.** The
  rejoin marks every note the account had, in the transaction that puts
  the position back to zero, and each page of the re-read clears the mark
  of every record it names in the transaction that applies the page and
  saves the position. The reason the 2026-08-12 entry gives for starting
  over — a read resumed halfway would call what it had not reached
  deleted — does not arise: what a read has not reached is still marked,
  whether it stopped after one page or was never cut off, and the verdict
  is reached only on a read that drained, over the marks still standing.
  So a resumed read is as whole as an unbroken one, and starting over
  would buy nothing and cost liveness: an account too large to read in
  one sitting over a poor connection would never finish, and nothing the
  device owes would be pushed meanwhile. What stands of the 2026-08-12
  entry is that every rejoining device re-reads the log, that the mark
  is durable and outlives a flush and a restart, that the verdict waits
  for a read that reached the end, and that nothing is pushed while any
  note carries it
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md);
  `core/doc/architecture/sync.md`, "A rejoin finds a purge by absence").
