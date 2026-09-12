---
id: ADR-0004
kind: decision
title: Registration is open
area: auth
status: accepted
built: full
decided: 2026-07-30
revised: [2026-09-12]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The deployment target is a private network — a LAN or WireGuard —
      where reachability is the real gate. Anyone who can reach the API
      is already inside the perimeter that matters.
  - id: r2
    kind: preference
    claim: >-
      Admin-provisioning adds an operational step to a single-user
      install for security the network perimeter already provides.
    owner: user
alternatives:
  - name: Admin-provisioned accounts
    rejected_because: >-
      It adds an operational step to a single-user install for security
      the network perimeter already provides.
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0004
binds:
  - backend/src/main/kotlin/com/keepclone/backend/account/**
  - backend/src/main/kotlin/com/keepclone/backend/server/**
---

# ADR-0004: Registration is open

Anyone who can reach the API can create an account.

## Why

The deployment target is a private network (LAN or WireGuard), where
reachability is the real gate. Admin-provisioning adds an operational step
to a single-user install for security the network perimeter already
provides.

## To change

Required before any public deployment — and since 2026-09-12 the change
has a name: `entitlement` mode, below. Noted in
[`backend/README.md`](../../backend/README.md).

## Revisions

- **2026-08-02** — "Required before any public deployment" is now a
  configuration switch rather than a note someone has to remember.
  `account.registration.open` (default true) decides whether an unauthenticated caller
  may create an account and mint its first API key, and an unauthenticated
  `GET /server/info` advertises it so the client knows whether to offer
  "generate a key" ([ADR-0019](0019-api-keys-not-passwords.md)). The reasoning
  above is unchanged: on a private network, reachability is the gate.

- **2026-09-12** — The switch becomes a mode, because a client can only
  show the right flow if it can tell the deployments apart.
  `keepclone.account.registration.mode` is `open` (this record), `closed`
  (the 2026-08-02 switch, for an operator who hands out keys) or
  `entitlement`, in which `POST /accounts` carries a blind-signed
  entitlement and the account and its first storage limit are one
  transaction ([ADR-0036](0036-a-hosted-plan-is-a-blind-signed-entitlement.md)).
  `GET /server/info` names the mode beside the boolean it already
  publishes. The reasoning above is unchanged: on a private network,
  reachability is the gate, and `open` stays the default. What changes is
  the "To change" line — a public deployment no longer closes registration
  and provisions by hand, which would let whoever hands out the key know
  who asked; it runs in `entitlement` mode, where nobody does.
