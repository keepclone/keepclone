# ADR-0001: The server never reads note content

- **Status:** Accepted
- **Decided:** 2026-07-30
- **Detail:** [`doc/architecture.md`](../architecture.md)

The backend stores, orders, and distributes opaque blobs. There is no
server-side materialized copy of a note, no server-side merge, no
server-side search.

## Why

It is what keeps end-to-end encryption addable later as a client-only
change ([ADR-0005](0005-opt-in-end-to-end-encryption.md)). The moment any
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
