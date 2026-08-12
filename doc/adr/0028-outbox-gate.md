# ADR-0028: The outbox is gated; a held row carries a typed reason

- **Status:** Accepted, unbuilt
- **Decided:** 2026-08-09
- **Refines:** [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md)
  (what best-effort delivery does with a row it must not deliver), and the
  outbox settled in task U002
- **Mirrors:** [ADR-0024](0024-unapplicable-records-are-quarantined.md),
  outward
- **Depends on:** [ADR-0027](0027-fork-detection-and-resolution.md)
- **Detail:** [`doc/architecture.md`](../architecture.md)

Three different reasons can make a queued snapshot unsafe or impossible to
push, and before this decision the system had an answer to none of them:

- **A fork.** The row is based on a version that is no longer the record's
  head ([ADR-0027](0027-fork-detection-and-resolution.md)); pushing it
  blind-overwrites content this device saw arrive.
- **A permanent rejection.** The server will never accept the row — the
  size cap gave push its first permanent 400, and any future assembly bug
  lands in the same place. The whole queue goes in one request and the
  request is atomic, so today one such row replays the identical batch
  forever, wedging every other record's delivery, while the scheduler's
  classifier reports it as a generic defect on every tick.
- **An inbound hold.** [ADR-0024](0024-unapplicable-records-are-quarantined.md)
  §2 requires that a record held on the pull side must not have queued
  rows pushed — the snapshot provably excludes content this device could
  not read — but named no mechanism.

These are one problem: a row the gate must not release. One seam answers
all three.

## What is decided

**1. Every push passes one gate.** Before a row is sent, the gate either
releases it or sets it aside with a typed reason:

```
conflict               (ADR-0027: parent is not the record's head)
rejected-permanently   (the server said never; see classification)
frozen-by-inbound-hold (ADR-0024: the record is quarantined on pull)
```

The catch never widens beyond these. A reason is a fact about the row,
recorded on the row.

**2. The outbox is one table with a row status.** `queued` rows are what
U002 decided — deleted on ack, no row outlives delivery. A `held(reason)`
row is the deliberate exception: it survives precisely because it was not
delivered, and it leaves the batch. The scheduled-snapshot markers may fold
into the same table as a third status with no payload; that is an
implementation choice for the task, not part of this decision.

**3. Failures classify as permanent or temporary.** The scheduler's
classifier gains the axis it lacks. Temporary — unreachable, 5xx, 429,
quota — leaves rows queued for the next tick, as today. Permanent — the
4xx class that says *this content* will never be accepted — holds the
offending row instead of replaying it. A 426 is neither: it is "this
client must update" ([ADR-0029](0029-api-version-negotiation.md)) and
stops sync entirely rather than blaming a row.

**4. A rejected record does not take the batch with it.** Push becomes
**atomic per record** rather than per request: the server groups a batch by
`recordId`, and a group with any invalid snapshot in it is rejected whole
while every other group is stored. The response names the rejected groups
by `clientChangeId`, so the client holds exactly those rows and nothing
else. Request order within an accepted group is preserved, as it always
was ([ADR-0012](0012-blind-append-only-log.md)).

Per *record* and not per *snapshot*, because a batch can carry several
versions of one record — the outbox accumulates a row per flush, so an
offline stretch leaves a chain. Storing v3 while refusing v2 would leave a
sibling pulling v3 with a `parentChangeId` naming a version that does not
exist, which [ADR-0027](0027-fork-detection-and-resolution.md) would read
as a fork anomaly. Grouping by record makes that unrepresentable, and it
asks nothing of the server beyond the grouping: no chain reasoning, no
parents, no versions. Records are independent by
[ADR-0024](0024-unapplicable-records-are-quarantined.md) §3 — nothing in
apply reads across them — so a mixed outcome is exactly what an ordinary
cursor scan already delivers.

Echo suppression is unaffected: the stored groups still occupy one
contiguous range allocated under the account lock, so `firstSeq ==
cursor + 1` still proves the range is the client's own.

**Rejected: refuse the whole request and name the offending rows.** It was
the smaller change — the offending entry is in fact already identified
today, since bean validation's field path is `snapshots[3].contentJson`
and the error body carries it — and one extra round trip would recover the
rest. It was dropped because containment would then depend on the client
implementing the hold correctly. Per-record atomicity makes the blast
radius a property of the server: a record the server cannot store harms
only itself, whatever the client does with the answer. In a system
designed for a fleet of mixed client versions, that is the difference
worth paying for.

The cost is paid in two places. Validation moves out of `@Valid` at the
binding edge and into the service, losing some declarative clarity, since
the point of bean validation is to refuse before the method runs. And the
response is a **200 with a `rejected` list** rather than a 400, because
part of the request succeeded; 207 was considered and left alone as
WebDAV-flavoured for a plain JSON API.

**5. Recovery leans on what snapshots already are.** A snapshot is
assembled from the domain tables, so **the next edit of the same record
supersedes a held row**, making "discard the held row" safe the moment a
newer row exists. The offered actions are: retry (re-assemble and try
again), discard when superseded, and report — with sanitized detail per
[ADR-0024](0024-unapplicable-records-are-quarantined.md) §9: record id,
kind, reason, error type, never the payload.

**6. Severity is the domain's, loudness is the shell's** — the outward
mirror of ADR-0024 §6. A held note points at the note; a held settings row
is systemic and escalates. The kind is on the row; the domain declares
what its hold means.

**7. Depth is observable.** Held rows and their reasons are visible state,
surfaced by the sync-status UI (F001). A gate nobody can see is a silent
drop with extra steps. The resume path isolates rows for the same reason:
one bad scheduled marker must not abort the loop that recovers the rest.

## Cost accepted

- **A held row is an undelivered edit**, and the UI must say so rather than
  look synced — the same honesty ADR-0024 pays on the inbound side.
- **Push is no longer all-or-nothing**, so "the push succeeded" stops being
  a single fact. The client must delete only the rows the response
  acknowledged, and the docs must say per-record rather than per-request.
- **Snapshot validation leaves the binding edge** and becomes service code
  the tests have to cover directly.
- The outbox schema grows a status; every reader must ask for `queued`
  rather than all rows.

## To change

The gate itself is client-only. The push contract is not: decision 4
changes it from per-request to per-record atomicity, recorded in
[ADR-0012](0012-blind-append-only-log.md), and reverting that would strand
clients that expect a partial answer. Removing the gate reverts to: one
permanent rejection wedges all outgoing sync, forked pushes silently
overwrite, and ADR-0024's outbox freeze has no mechanism. Name which of
those is being accepted back before touching it.

## Revisions

- **2026-08-12** — The third reason has a mechanism now; this decision is
  what will move it.

  [ADR-0024](0024-unapplicable-records-are-quarantined.md) is built (task
  `B003`), so "named no mechanism" above is history: a record with a
  quarantined version has its queued rows withheld by
  `SyncEngine._frozenRecords`, beside the fork check and in the same inline
  place. Two of this decision's three reasons therefore exist as filters
  rather than as reasons — nothing records *why* a row stayed, and nothing
  can say "your edit is waiting". That is still this decision's to build;
  what it no longer has to design is the freeze itself.
