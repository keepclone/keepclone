# ADR-0029: The API version rides every request; /server/info names the floor

- **Status:** Accepted, unbuilt
- **Decided:** 2026-08-09
- **Relates to:** [ADR-0018](0018-records-on-the-wire.md) (which reserved
  "a versioned wire change" without a mechanism),
  [ADR-0026](0026-payload-format-versioning.md) (the other axis)
- **Detail:** [`doc/architecture.md`](../architecture.md)

Two compatibility contracts share the word "version" and must not share a
mechanism. The **payload format** is a contract between clients, invisible
to the server, versioned inside the ciphertext
([ADR-0026](0026-payload-format-versioning.md)). The **API contract** —
endpoints, DTOs, the record row shape, cursor semantics — is between client
and server, and the server can and should enforce it. This ADR is the
second one only.

## What is decided

**1. One integer, `apiVersion`, starting at 1.** Bumped only by a breaking
change to the client–server contract. Additive changes (a new optional
field, a new endpoint) do not bump it.

**2. The client declares its version on every request**, in a
`Keepclone-Api-Version` header. The name is prefixed with the project's
own, not with `X-`: this is application-level information that will never
be standardised, so the risk worth insuring against is a future registered
header taking a generic name like `Client-Api-Version` out from under us.
A vendor prefix costs nothing and makes the collision impossible. A server
receiving a version below its floor rejects with **426 Upgrade Required**,
body in the standard error shape, naming the floor and the current
version. Enforcement is per request, from the first release: a client that
predates the header is below every floor by definition.

**3. `/server/info` reports `apiVersion` and `minApiVersion`.** The
endpoint already serves the login screen unauthenticated, which is exactly
where "this app is too old for this server" must appear — before
credentials, before sync. A device returning from a long offline period
gets the same answer from one cheap preflight instead of a mid-sync
surprise.

**4. The client treats below-floor as a stop, not a retry.** A 426 (or a
preflight below the floor) halts server operations and tells the user to
update the app. It is not a sync failure to classify
([ADR-0028](0028-outbox-gate.md)) and blames no queued row; local editing
continues, offline-first as ever, and the queue drains after the upgrade.

**5. The floor is the operator's lever.** Self-hosted deployments raise
`minApiVersion` deliberately; the default floor is 1. Raising it is how a
catastrophically broken client build is retired without touching devices.

## Cost accepted

- A header on every request, forever, and the server learns each device's
  API version — coarse information it could already infer from traffic,
  accepted.
- Two version numbers exist (API and payload format). They move
  independently and answer different questions; collapsing them was
  rejected because the server must enforce one and must not see the other.

## To change

Additive by design: new fields on `/server/info` and a new header cost
nothing to extend. Replacing the integer with negotiation (ranges, feature
flags) is a bigger contract; do not reach for it before a concrete need,
and record it here when it comes.

## Revisions

- **2026-08-12** — §4's half that belongs to the classifier exists.

  The outbox gate ([ADR-0028](0028-outbox-gate.md), task `F043`) gave the
  sync classifier its permanent-versus-temporary axis, and a 426 had to be
  placed on it to be excluded from it: it maps to an update-required
  outcome, blames no queued row, and is neither held nor retried as a
  content refusal. Everything else here — the header, the floor, the
  `/server/info` fields, the preflight and what the user is told — is still
  unbuilt and is task `F044`.
