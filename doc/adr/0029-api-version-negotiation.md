---
id: ADR-0029
kind: decision
title: The API version rides every request; /server/info names the floor
area: system
status: accepted
built: full
decided: 2026-08-09
rationale:
  - id: r1
    kind: logical
    claim: >-
      Two compatibility contracts share the word "version" and must not
      share a mechanism. The payload format is between clients and
      invisible to the server; the API contract is between client and
      server, and the server can and should enforce it.
  - id: r2
    kind: logical
    claim: >-
      The header carries the project's own prefix rather than `X-`,
      because this is application-level information that will never be
      standardised. The risk worth insuring against is a future
      registered header taking a generic name out from under us.
  - id: r3
    kind: logical
    claim: >-
      Below the floor is a stop, not a sync failure to classify. It
      blames no queued row, local editing continues offline-first as
      ever, and the queue drains after the upgrade.
  - id: r4
    kind: logical
    claim: >-
      The floor is the operator's lever, which is how a catastrophically
      broken client build is retired without touching devices.
alternatives:
  - name: One version number for the API and the payload format
    rejected_because: >-
      The server must enforce one of them and must not see the other.
      They move independently and answer different questions.
  - name: A generic header name such as Client-Api-Version
    rejected_because: >-
      A future registered header could take it out from under us; a
      vendor prefix costs nothing and makes the collision impossible.
  - name: Negotiation with ranges or feature flags
    rejected_because: >-
      A bigger contract than an integer, with no concrete need for it
      yet. Record it here when one arrives.
refines: [ADR-0026]
depends_on: [ADR-0018]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0029
binds:
  - core/crates/keepclone-sync/src/wire.rs
  - core/crates/keepclone-core/src/api.rs
  - backend/src/main/kotlin/com/keepclone/backend/server/**
  - backend/src/main/kotlin/com/keepclone/backend/config/**
  - doc/architecture/versioning.md
detail:
  - doc/architecture.md
---

# ADR-0029: The API version rides every request; /server/info names the floor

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

## Relations

Depends on [ADR-0018](0018-records-on-the-wire.md), which reserved "a
versioned wire change" without naming a mechanism; this is that mechanism
for the client–server half of it.

It refines [ADR-0026](0026-payload-format-versioning.md) by naming the other
axis. The two share the word "version" and are read together or not at all
— which is the point of keeping their mechanisms apart.

## Revisions

- **2026-08-12** — §4's half that belongs to the classifier exists.

  The outbox gate ([ADR-0028](0028-outbox-gate.md), task `F043`) gave the
  sync classifier its permanent-versus-temporary axis, and a 426 had to be
  placed on it to be excluded from it: it maps to an update-required
  outcome, blames no queued row, and is neither held nor retried as a
  content refusal. Everything else here — the header, the floor, the
  `/server/info` fields, the preflight and what the user is told — is still
  unbuilt and is task `F044`.

- **2026-08-12** — Built, and three things this ADR left open were settled by
  building them (`F044`).

  **Two paths are exempt from enforcement.** `/server/info` by design, since
  §3 makes it the endpoint that carries the explanation and enforcing the
  floor there would lock out the client that needs to read it. And
  `/actuator/health`, which this ADR did not consider: a liveness probe is
  the operator's, not a client's, and failing an orchestrator's healthcheck
  over a *client* contract would take a correctly-running server out of
  rotation. Everything else is enforced, before authentication — a client
  too old to be served is told that rather than handed a 401 for a token the
  server was never going to honour.

  **The floor is `keepclone.server.api.min-version`.** Default 1, beside the
  registration property, and the one thing an operator touches to retire a
  build. A header that is not an integer reads as absent, and means the same
  thing.

  **The halt is sync's loop, not every call.** §4 says "halts server
  operations", which was read as: a 426 stops the periodic flush and keeps
  it stopped until the next activation — one refusal per launch rather than
  one every five seconds — while user-initiated calls on other screens still
  go out and surface their own message. The alternative, an app-wide gate at
  the `ApiClient` boundary mirroring the refused-token hook, was rejected as
  machinery for calls that already have a screen showing the error. A
  standing banner in the notes list is what tells the user; below the floor
  the login screen renders the explanation in place of the enrolment form,
  naming both numbers, since a self-hosted user is often also the operator.

  **A server that names neither number is read as speaking version 1**,
  which is what such a server does. Requiring the fields would have made an
  older server fail to parse and so read as "that is not a keepclone
  server" — the one failure `/server/info` exists to prevent.
