# Blind-signed entitlements: a hosted plan without a joinable account

- **Area**: auth
- **Date**: 2026-09-12
- **Occasion**: preparing `F035`, whose "quotas, rate limits and abuse
  protection" turned out to need a control plane before it could name
  where a limit comes from

## The question

`F035` bounds an account. The figure exists (`F027`), the refusal shape
follows from ADR-0028, and the rate limit turned out to be the reverse
proxy's — none of that was the hard part. The hard part was one sentence
from the maintainer: *a user registers on a control plane, picks a plan,
pays; the notes server should not know any of that. How does it learn
the quota?* And the follow-up that decided everything: *the plane can
connect the account to email and payment — can we remove that this is
possible?*

## What is there now

CD, backend slices, read off `backend/doc/slices/README.md`; a dashed
arrow is a dependency through the port named on it:

```text
 ┌────────┐ RegistrationPolicy ┌───────────────┐ AccountKeyService ┌──────┐
 │ server │- - - - - - - - - ->│ account       │- - - - - - - - - >│ auth │
 └────────┘                    │ accounts      │                   └──────┘
                               │ key_material  │      ▲        ▲
   SnapshotStorage  ┌- - - - ->│ (storage      │      ¦        ¦ AuthenticatedDevice
 ┌──────┐           ¦          │  figures)     │      ¦        ¦
 │ sync │- - - - - -┘          └───────────────┘   ┌────────────┐
 │ log  │  ◄ nothing points here      ▲            │ attachment │- - -> account
 └──────┘                             ¦            │ blobs      │
 config - - -> account, attachment, auth, server   └────────────┘

 accounts row: id, created_at, last_seq.  No limit, no plan, no person.
 control plane: does not exist. ADR-0019 r4 says billing belongs in one.
```

## Three ways a limit could reach the server

```yaml
admin_api:
  the plane creates the account and sets its limit over an authenticated
  admin surface. Simple, no runtime coupling — and the plane holds the
  account id beside the email. Rejected on that alone.
vouchers_verified_server_to_plane:
  no client crypto; the plane learns "code C redeemed at T", the server
  logs "account A at T", and one operator holding both logs joins them
  with one query. Honest about being weaker; rejected.
blind_signed_entitlements:   # chosen
  the plane signs a message it cannot read; the server verifies a
  signature the plane never saw. No value is shared between the two
  logs. RFC 9474 (RSA) has test vectors both halves can be checked
  against; Schnorr/Ed25519 blinding is insecure under concurrent
  signing and partially blind RSA is a draft.
```

The first answer given in the session was the admin API, with signing
dismissed as replay protection an idempotent PUT does not need. It was
right about signing and wrong about what mattered: the maintainer's
question was not "can the channel be trusted" but "can the join exist".

## Payment providers and recurring plans

SD, one billing cycle; solid is a message, dashed a return:

```text
provider         plane                     app                  notes server
  | invoice.paid    |                        |                         |
  |---------------->| mint code C            |                         |
  |                 |<-- GET /codes?unspent  (plane session) ----------|
  |                 |- - [C] - - - - - - - ->|                         |
  |                 |                        | nonce n; b = blind(n)   |
  |                 |<-- POST /sign {C, b} --|                         |
  |                 | C spent; s' = sign_K(plan)(b)                    |
  |                 |- - s' - - - - - - - - >|                         |
  |                 |                        | s = unblind(s')         |
  |                 |                        |-- POST /account/entitlements {key_id, n, s} -->|
  |                 |                        |<- 200 {limit_bytes, until} - - - - - - - - - -|
```

The provider (Stripe, Paddle, a store) talks only to the plane. Recurring
is the provider's subscription object: each paid invoice mints one code,
the app fetches it under a plane session, and the cycle above runs
inside the sync loop. Cancellation is "no next code"; the current token
runs to its `until`. In-app store billing fits the same shape — the
store's purchase token is presented to the plane instead of a code — but
selling the plan inside the Android app obliges Play Billing on that
platform, which is a product call left open below.

```yaml
what_each_party_holds:
  provider: card, email, subscription
  plane:    email, subscription, codes and whether spent, the blinded
            messages, IP and time of each signing call
  server:   account_id, nonce, signature, key id, until
  app:      plane session + device token
residual:   IP and time of "sign" beside IP and time of "redeem". A
            random delay on the client widens it; log retention is the
            lever. Stated, not solved.
refunds:    a redeemed token cannot be revoked — nothing links it to a
            buyer. Refund unspent codes only.
```

## The forks, and how each fell

**Expiry.** The plane cannot write a date into a message it cannot read.
Duration from redemption, with one key per plan naming that duration and
`until = max(until, now) + duration`, was chosen over one key per plan
per calendar month (a key to publish monthly, and a late purchase worth
days) and over partially blind RSA with the expiry as metadata (a draft).

**Registration on a hosted box.** The first proposal was "keep it open
with a zero default", argued partly from an architecture cost — a token
on `POST /accounts` reorders the client's enrolment flow — and that
crossing was named. The maintainer's counter was better: what creates an
account is a *mode* — `open`, `closed`, `entitlement` — that
`/server/info` advertises and the client branches on, and only the
configured route is live. The default limit stays a separate knob, since
a closed, provisioned, unbounded box is a real configuration.

**Delivery with several devices.** "What if the user stops using the
device with the plane session?" The entitlement is on the account, so
the current period is never at risk; the question is who renews. A
session per device leaves the app unable to tell whether *another*
device holds one. Syncing the plane session as an encrypted record — the
mechanism device names already use — makes every device the fetcher, the
plane's atomic spend settles the race, and redemption is idempotent by
nonce. Chosen, with manual code entry kept as the fallback.

**Where the server half lives.** A new `entitlement/` slice owning the
spent table, the key set and the verify, reaching `account/` through one
port and reached by nothing but `config/`; the ceiling itself stays in
`account/`, which already declares the two figure ports. Putting it
inside `account/` would have given one slice three unrelated jobs.

Two smaller calls taken by default: the plane's public keys are static
configuration on the server, rotation being an ops step with an overlap;
and `/server/info` says whether entitlements are offered so a self-hosted
client never shows a plan screen.

## What F035 itself settled on the way

```yaml
rate_limit:     the reverse proxy's, documented in backend/README.md
push_refusal:   per record in `rejected`, reason account_full, 200
upload_refusal: 507 account_full
never_refused:  purges, blob collection, key material
replay:         a stored client_change_id is never counted again
default:        unlimited; a hosted box sets 0 and lets entitlements raise it
```

## Outcome

```yaml
decisions:
  - an account's storage is bounded per deployment and per account, and
    the ceiling never refuses purge, collect or key material — ADR-0035
  - a hosted plan reaches the server as a blind-signed entitlement, so the
    control plane never learns an account id — ADR-0036
  - registration is a mode the server advertises: open, closed, entitlement
  - the plane session syncs as an encrypted record; every device renews
  - the request rate is the reverse proxy's, not the application's

adr_revisions:
  - ADR-0004 — a third registration mode; "closing is required before a
    public deployment" becomes "entitlement mode is"
  - ADR-0019 — r4's control plane is a signer, not a provisioner
  - ADR-0028 §3's "quota" under temporary is still F077's to correct

tasks:
  - F035  the server ceiling, re-scoped; moved to v2 before F077, which
          now depends on it — a full account has to exist to be answered
  - F081  redeem a blind-signed entitlement; the entitlement slice, the
          registration mode, the key config, the plane contract     v5
  - F082  connect the app to the plane and renew from any device    v5

still_open:
  - in-app store billing, and the Play Billing obligation selling inside
    the Android app would trigger. Product call; F082's to raise
  - refunds after redemption cannot be honoured by revocation; the plane's
    policy, stated on the server side as a fact
  - what happens to an account expired for months. No account deletion
    exists on this side; a retention policy needs one
  - key rotation cadence, and whether a key-set URL replaces static
    configuration once the plane exists. F081's
  - the client's PSS encoder: hand-rolled against the RFC 9474 vectors or
    pointycastle. F082's, with the dependency's cost argued there
  - the security document's "what the server knows" gains one integer and
    a timing residual; written when F081 builds it, not before
```
