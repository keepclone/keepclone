---
id: ADR-0001
kind: decision
title: The server never reads note content
area: system
status: accepted
built: full
decided: 2026-07-30
rationale:
  - id: r1
    kind: logical
    claim: >-
      It is what keeps end-to-end encryption a client-only concern. The
      moment any server feature depends on plaintext that door closes,
      and it closes quietly, which is why it was shut at the start.
  - id: r2
    kind: logical
    claim: >-
      Convergence does not need it. The single source of truth is the
      totally-ordered log, and clients applying the same log in the same
      order agree without the server understanding anything.
  - id: r3
    kind: preference
    claim: >-
      Reopening this is trivial technically and expensive strategically:
      it forecloses the hosted, untrusted-server deployment the product
      scope keeps open. That is the maintainer's call, not an engineering
      one.
    owner: user
alternatives:
  - name: A server that can read note content
    rejected_because: >-
      Server-side search, merge and rendered views all need plaintext,
      and the first feature that depends on it ends end-to-end encryption
      as a client-only concern. Every device holds a full replica, so
      search is client-side anyway.
# Reverse edges are derived, never written:
#   bin/cairn adr graph ADR-0001
binds:
  - backend/src/main/kotlin/com/keepclone/backend/**
  - doc/architecture/wire-contract.md
  - doc/security.md
detail:
  - doc/architecture.md
---

# ADR-0001: The server never reads note content

The backend stores, orders, and distributes opaque blobs. There is no
server-side materialized copy of a note, no server-side merge, no
server-side search.

## Why

It is what keeps end-to-end encryption a client-only concern
([ADR-0005](0005-end-to-end-encryption-is-always-on.md)). The moment any
server feature depends on plaintext, that door closes — and it closes
quietly, which is why it was shut deliberately at the start.

Convergence does not need it: the single source of truth is the
totally-ordered log ([ADR-0012](0012-blind-append-only-log.md)), and
clients applying the same log in the same order agree without the server
understanding anything.

## Cost accepted

No server-side search (every device holds a full replica, so search is
client-side anyway), no server-rendered views, and less at-a-glance
debuggability.

## To change

Trivial technically, expensive strategically — it forecloses the
hosted/untrusted-server option in [`doc/prototype.md`](../prototype.md).

## Revisions

- **2026-08-01** — Strengthened rather than changed. The log now carries no
  device id, no client timestamps, and no change-type discriminator, so the
  metadata the server holds shrank to note identity and approximate size.
  See [ADR-0012](0012-blind-append-only-log.md).
