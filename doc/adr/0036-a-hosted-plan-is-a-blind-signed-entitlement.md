---
id: ADR-0036
kind: decision
title: A hosted plan reaches the server as a blind-signed entitlement, so the control plane never learns an account
area: auth
status: accepted
built: none
decided: 2026-09-12
rationale:
  - id: r1
    kind: preference
    claim: >-
      The control plane holds email and payment, and it must never be able
      to join either to an account id. A provisioning API in which the
      plane names the account it is paying for was rejected for exactly
      that: the join would be one row on the plane.
    owner: user
  - id: r2
    kind: logical
    claim: >-
      A blind signature is the construction for "pay with an identity,
      redeem without one": the plane signs a message it cannot read, and
      the server verifies a signature the plane never saw. Neither side
      holds a key that joins the two.
  - id: r3
    kind: empirical
    claim: >-
      RSA blind signatures are standardised with test vectors (RFC 9474);
      Schnorr and Ed25519 blinding are insecure under concurrent signing
      without constructions nothing ships, and partially blind RSA is a
      draft. The boring one is the one both halves can be checked against.
    evidence: ../design-notes/2026-09-12-blind-signed-entitlements.md
  - id: r4
    kind: logical
    claim: >-
      The plane cannot write an expiry into a message it cannot read, so
      the signing key carries the plan and its duration, and the server
      sets `until = max(until, now) + duration` at redemption. A purchase
      late in a month loses nothing.
  - id: r5
    kind: logical
    claim: >-
      An entitlement is a fact about the account. Any enrolled device
      redeems it once, every other reads it from `GET /account/storage`,
      and a device carries it only between unblinding and the ack.
      Redemption is idempotent by nonce so a lost ack is retried, not lost.
  - id: r6
    kind: logical
    claim: >-
      What creates an account differs between deployments — nothing, an
      operator, or an entitlement — and a client can only show the right
      flow if it can tell them apart. So it is a mode `/server/info`
      names, not a boolean.
  - id: r7
    kind: preference
    claim: >-
      The plane session lives in an encrypted record on the account, so
      every device can renew and "the device that held the session is
      gone" is not a case. The plane scopes that session to listing codes
      and signing one.
    owner: user
alternatives:
  - name: An admin API the plane provisions accounts and limits through
    rejected_because: >-
      The plane would hold the account id beside the email: the linkage
      this record exists to prevent, as one row.
  - name: Vouchers the server verifies with a call to the plane
    rejected_because: >-
      The plane learns "code C redeemed at T" and the server logs
      "account A at T"; for one operator holding both logs the join is
      one query.
  - name: Operator-provisioned keys on a hosted box
    rejected_because: >-
      Whoever hands out the key knows who asked for it. It is the admin
      API done by hand.
  - name: Blind Schnorr or Ed25519 signatures
    rejected_because: >-
      Insecure under concurrent signing (the ROS attack) without
      constructions no library ships.
  - name: Partially blind RSA with the expiry as public metadata
    rejected_because: >-
      A draft with no implementation on either side; the executor would
      be implementing a specification that can still change.
  - name: One signing key per plan per calendar month
    rejected_because: >-
      A key to publish and configure every month, and a token bought on
      the 28th worth three days unless the plane sells next month's.
  - name: A plane session per device
    rejected_because: >-
      A device without a session cannot tell whether another device holds
      one, so it either nags everywhere or says nothing; a lost phone
      silently ends renewal.
depends_on: [ADR-0001, ADR-0019, ADR-0035]
refines: [ADR-0004]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0036
binds:
  - backend/src/main/kotlin/com/keepclone/backend/account/**
  - backend/src/main/kotlin/com/keepclone/backend/server/**
  - frontend/lib/auth/**
  - doc/security.md
detail:
  - doc/design-notes/2026-09-12-blind-signed-entitlements.md
---

# ADR-0036: A hosted plan reaches the server as a blind-signed entitlement, so the control plane never learns an account

A hosted offering has a control plane — registration, one plan, payment —
that is closed source and holds personal data. This server holds none, and
this record keeps it that way: the plane never sees an account id, and the
server never sees a person. What crosses between them is a signature over
a random number, and nothing else.

## The flow

```text
provider         plane                     app                  notes server
  | invoice.paid    |                        |                         |
  |---------------->| mint code C for the    |                         |
  |                 | subscription           |                         |
  |                 |<-- GET /codes?unspent  (plane session) ----------|
  |                 |- - [C] - - - - - - - ->|                         |
  |                 |                        | nonce n, persisted;     |
  |                 |                        | b = blind(n)            |
  |                 |<-- POST /sign {C, b} --|                         |
  |                 | C spent; s' = sign_K(plan)(b)                    |
  |                 |- - s' - - - - - - - - >|                         |
  |                 |                        | s = unblind(s'); wait a |
  |                 |                        | random while            |
  |                 |                        |-- POST /account/entitlements {key_id, n, s} -->|
  |                 |                        |   verify; refuse a seen n; limit = plan bytes; |
  |                 |                        |   until = max(until, now) + duration           |
  |                 |                        |<- 200 {limit_bytes, until} - - - - - - - - - -|
  |                 |                        | forget n and s          |
```

The signature scheme is RFC 9474, `RSABSSA-SHA384-PSS-Deterministic`,
over a 32-byte nonce the client draws. The JDK verifies PSS natively; the
client blinds and unblinds with modular arithmetic over the key's modulus.

## What is decided

**1. One signing key per plan, and the key names the plan.** The server
is configured with the plane's public keys, each as `{key_id, plan_bytes,
duration, public_key}` under `keepclone.entitlement.issuers`. A key
rotates with an overlap; a self-hosted box configures none, and then
entitlements are not offered and the redemption endpoint says so.

**2. Redemption is a fact about the account, and it is idempotent.**
`POST /account/entitlements {key_id, nonce, signature}` under a device
token. The server verifies the signature under the named key, refuses a
nonce it has seen under that key unless the same account is replaying it,
and writes `storage_limit_bytes = plan_bytes` and
`storage_limit_until = max(until, now) + duration` on the account row
([ADR-0035](0035-an-accounts-storage-is-bounded.md) §1). The spent set is
its own table, keyed by key id and a hash of the nonce, owned by an
`entitlement/` slice that reaches `account/` through one port and is
reached by nothing but `config/` ([ADR-0025](0025-backend-slices-own-their-tables.md)).

```text
400  entitlement_invalid        the signature does not verify
400  entitlement_key_unknown    no configured key has that id
409  entitlement_spent          another account redeemed this nonce
404  entitlements_not_offered   no key is configured on this server
```

**3. Registration is a mode, advertised.**
`keepclone.account.registration.mode` is `open`, `closed` or
`entitlement`; `GET /server/info` gains `registration` naming it, and
keeps `registration_open`, true only for `open`, so the API floor does
not move ([ADR-0029](0029-api-version-negotiation.md)). In `entitlement`
mode `POST /accounts` carries the same three fields as redemption, and the
account and its first limit are one transaction through the same
verifier. The deployment's `storage.default-bytes` stays a separate knob:
it is what an account falls to when `until` passes, and a closed,
operator-provisioned, unbounded box is a legitimate configuration.

**4. The plane session travels as an encrypted record.** The user signs
in to the plane once, from the app; the session token is stored as a
settings-class record under the account key, the way device names are,
so every device can list codes, blind, sign and redeem inside its sync
loop. The first to sign a code spends it on the plane, atomically; the
rest find nothing to do. Manual entry of a code stays as the fallback for
a session that is gone. The plane scopes that session to list-and-sign:
it must not reach payment or email.

**5. What each party holds.**

```yaml
provider: card, email, the subscription           # its business anyway
plane:    email, subscription, codes and whether spent, the blinded
          messages it signed, IP and time of each signing call
server:   account_id, nonce, signature, key id, until
app:      plane session + device token, on the user's own device
```

The plane's log and the server's log share no value. What they share is
**time and IP**: a signing call and a redemption seconds apart from the
same address are correlatable by one operator holding both logs. The
client widens that with a random delay, and log retention is the real
lever; [`doc/security.md`](../security.md) states it rather than
pretending it is solved. A refund cannot revoke a redeemed token, because
nothing links it to the buyer; the plane refunds unspent codes only.

## What the plane must do, and nothing more

Sell one code per paid period; sign exactly one blinded message per code,
marking the code spent in the same transaction; publish its public keys
with their plan and duration; scope the session it hands the app. It must
never be asked to sign anything it can read, and it must never be told an
account id. The contract is written down in
[`backend/doc/architecture/api.md`](../../backend/doc/architecture/api.md)
once built, because the plane is closed source and has to be written
against this side.

## Relations

It depends on [ADR-0019](0019-api-keys-not-passwords.md), whose r4 put
email, billing and consent in a control plane and called API keys the
seam for it — this record narrows the seam: the plane is a signer, not a
provisioner. It depends on
[ADR-0035](0035-an-accounts-storage-is-bounded.md) for the limit it sets
and on [ADR-0001](0001-server-never-reads-note-content.md) for the
posture it protects. It refines
[ADR-0004](0004-registration-is-open.md), whose "closing is required
before a public deployment" becomes "entitlement mode is": the reasoning
there — reachability is the gate on a private network — is untouched, and
its "To change" line now has a third mode to name.

Built by `F081` on this side and `F082` on the client. Until then
`built: none`, and a hosted deployment is what
[`doc/prototype.md`](../prototype.md) says it is: not planned.
