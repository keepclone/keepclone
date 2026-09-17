---
id: ADR-0035
kind: decision
title: An account's storage is bounded per deployment, and the ceiling never refuses a way out
area: system
status: accepted
built: full
decided: 2026-09-12
revised: [2026-09-17]
rationale:
  - id: r1
    kind: logical
    claim: >-
      The figure a ceiling is enforced against already exists and is
      blind: the sum of `content_bytes` and `size_bytes`, two columns each
      storing slice keeps beside what it describes. Refusing against it
      reads nothing the server did not already hold.
  - id: r2
    kind: logical
    claim: >-
      A full account does not free itself by waiting. It frees when the
      user frees it, and the calls that do that — purging records and
      snapshots, deleting blobs — add no bytes. Refusing any of them
      would turn the ceiling into a trap with no exit; so would refusing
      the key material an account cannot open without.
  - id: r3
    kind: logical
    claim: >-
      A push is atomic per record and names what it refused, so the
      ceiling refuses a record's group inside `rejected` and stores every
      group that fits. Refusing the request would store nothing when
      part of it had room. An upload is one PUT and has only a status to
      answer with.
  - id: r4
    kind: logical
    claim: >-
      A replayed push stores nothing new, so its bytes are already in the
      figure. Counting them again would refuse the pusher's own replay
      after a lost ack, and the client would hold rows that are stored.
  - id: r5
    kind: preference
    claim: >-
      The default is unlimited. A self-hosted box inside a private network
      is bounded by its own disk, and a request-rate bound belongs to the
      reverse proxy every public deployment already needs, not to this
      application.
    owner: user
alternatives:
  - name: Refusing the whole push with 507 once the batch would not fit
    rejected_because: >-
      It contradicts ADR-0028 §4 — a rejected record must not take the
      batch with it — and stores nothing when part of the batch had room.
  - name: Answering 413 for a full account
    rejected_because: >-
      The client already reads 413 as "this content will never be
      accepted" and holds the row permanently. A full account is not
      about the content; a fresh code keeps the two apart.
  - name: An in-process rate limiter
    rejected_because: >-
      A publicly reachable deployment already needs a TLS-terminating
      proxy in front, which bounds request rate in a line of its own
      configuration. A second limiter in the application is a second
      place to be wrong, and single-instance and in-memory besides.
  - name: Metering traffic per period
    rejected_because: >-
      Bytes served per month is a counter the server does not keep and a
      question a control plane would ask, not a refusal this server can
      make.
depends_on: [ADR-0001, ADR-0028]
refines: [ADR-0016]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0035
binds:
  - backend/src/main/kotlin/com/keepclone/backend/account/**
  - backend/src/main/kotlin/com/keepclone/backend/sync/**
  - backend/src/main/kotlin/com/keepclone/backend/attachment/**
  - backend/doc/architecture/api.md
detail:
  - backend/doc/architecture/api.md
---

# ADR-0035: An account's storage is bounded per deployment, and the ceiling never refuses a way out

An account holds at most a number of bytes — snapshots and attachment
blobs together, the figure `GET /account/storage` answers as `total_bytes`
— and a write that would carry it past that number is refused. The number
comes from the deployment, and from the account where something has set
one; by default there is none.

## What is decided

**1. The limit is two facts on the account row.** `storage_limit_bytes`
and `storage_limit_until`, both nullable. An account with neither, or one
whose `until` has passed, is bounded by the deployment's
`keepclone.account.storage.default-bytes`; that property absent means
unlimited, which is the default and the self-hosted answer. Nothing in this
record says how the two fields get set — that is
[ADR-0036](0036-a-hosted-plan-is-a-blind-signed-entitlement.md)'s question,
and an operator may also write them by hand.

**2. The check runs where the write is, against the blind figure.** On
push it runs under the account's advisory lock beside the version check,
so two pushes racing each other cannot both find room. It counts the
group's bytes minus any snapshot whose `client_change_id` is already
stored (r4). On upload it runs after the body has been read and before
the row is written, and a blob the account already holds is not counted —
a replayed upload adds nothing. Both sums are over `content_bytes` and
`size_bytes`; no statement names `content_json` or `bytes`
([ADR-0001](0001-server-never-reads-note-content.md)).

**3. Push refuses per record, upload per request.**

```text
POST /sync/push          200, the group named in `rejected` with reason
                         account_full and field null; every group that
                         fits is stored (ADR-0028 §4)
PUT  /attachment/blobs/… 507 {"error": "account_full"}
GET  /account/storage    gains limit_bytes and limit_until, both absent
                         when the account is unbounded
```

`account_full` is a new code rather than a reuse of `content_too_large` or
`blob_too_large` because it says something about the account and nothing
about the content: the same bytes are accepted the moment space is freed.
What the client does with it is [ADR-0028](0028-outbox-gate.md) §3's
answer: a full account is a state of the account, not a failure of a row.

**4. Four calls are never refused by the ceiling.** `records:purge`,
`snapshots:purge` and deleting a blob, because they are how an account
gets back under; and `PUT /account/key-material`, because an account
without its keyring is not an account and 16 KiB is not a quota (r2). A
ceiling that could refuse any of these would have no exit.

**A checkpoint push is a way out too, when it frees what it adds.** Its
compaction deletes the record's deltas behind it
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)), so
a full account stores a checkpoint whose record holds no more bytes after
the push than before, and charges one that grows it only for the growth.

**5. The request rate is the proxy's.** `backend/README.md` already
requires a TLS-terminating reverse proxy for anything publicly reachable;
its `limit_req` equivalent is where a per-IP and per-token rate bound
lives, and the README shows one. The 429 it answers with is already
classified by the client as *temporary* — pause, resume, blame no row —
and this record changes nothing there.

## Why the default is unlimited

The deployment target is a private network where the operator and the
user are the same person, and their disk is the ceiling
([ADR-0004](0004-registration-is-open.md) makes the same argument for
registration). A bound that a self-hoster had to raise on day one would be
a bound nobody set on purpose. A hosted deployment sets the default to
zero and lets entitlements raise it per account.

## Relations

It depends on [ADR-0001](0001-server-never-reads-note-content.md), whose
counting boundary is what makes the figure enforceable without a read,
and on [ADR-0028](0028-outbox-gate.md), whose per-record push is the
shape the refusal takes. It refines
[ADR-0016](0016-snapshot-cadence-and-retention.md), which built the figure
and said enforcement was not there yet — this is the enforcement. The
attachment half of the figure is
[ADR-0014](0014-attachments-as-content-addressed-blobs.md)'s, whose
explicit deletion is how an account at its ceiling gets room back.

Built by `F035`, and the delete §4 names by `F084`. `StorageCeiling` in
`account/` is the check, and `backend/doc/architecture/api.md` describes both
refusals, the calls that never ask, and the fields `GET /account/storage`
gained.

## Revisions

- **2026-09-17** — A checkpoint whose compaction frees at least what it
  adds is stored on a full account (`F101`), because refusing it would
  leave the account unable to shrink its own history.
