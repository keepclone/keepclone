---
id: ADR-0028
kind: decision
title: The outbox is gated; a held row carries a typed reason
area: system
status: accepted
built: full
decided: 2026-08-09
rationale:
  - id: r1
    kind: logical
    claim: >-
      Three different reasons make a queued snapshot unsafe or impossible
      to push — a fork, a permanent rejection, an inbound hold — and they
      are one problem: a row the gate must not release. One seam answers
      all three.
  - id: r2
    kind: logical
    claim: >-
      A reason is a fact about the row and is recorded on the row. A
      surface re-deriving it by cross-referencing the quarantine would be
      inference that holds only while exactly two things can set it.
  - id: r3
    kind: logical
    claim: >-
      Push is atomic per record rather than per snapshot, because a batch
      can carry several versions of one record. Storing v3 while refusing
      v2 would leave a sibling pulling a parent that does not exist,
      which the fork rule would read as an anomaly.
  - id: r4
    kind: logical
    claim: >-
      Containment must be a property of the server, not of the client
      implementing the hold correctly. In a system designed for a fleet
      of mixed client versions, that is the difference worth paying a
      less declarative validation path for.
  - id: r5
    kind: logical
    claim: >-
      A snapshot is assembled from the domain tables, so the next edit of
      the same record supersedes a held row. That is what makes
      discarding one safe the moment a newer row exists.
alternatives:
  - name: Refusing the whole push request and naming the offending rows
    rejected_because: >-
      The smaller change, and containment would then depend on the client
      implementing the hold correctly. Per-record atomicity makes a
      record the server cannot store harm only itself, whatever the
      client does with the answer.
  - name: One shared reason for both inbound holds
    rejected_because: >-
      One of them is not a fault at all. Under a shared word, a version
      arriving beneath an open editor turned the app bar amber and listed
      the note among things needing attention — a fault reported about a
      user who is typing.
  - name: A 207 Multi-Status response
    rejected_because: >-
      WebDAV-flavoured for a plain JSON API. A 200 with a `rejected` list
      says the same thing, and part of the request did succeed.
refines: [ADR-0021, ADR-0024, ADR-0012]
depends_on: [ADR-0027]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0028
binds:
  - frontend/lib/sync/domain/outbox_hold.dart
  - frontend/lib/sync/domain/sync_engine.dart
  - frontend/lib/sync/domain/sync_failure.dart
  - frontend/doc/architecture/outbox-gate.md
detail:
  - doc/architecture.md
---

# ADR-0028: The outbox is gated; a held row carries a typed reason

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
conflict                 (ADR-0027: parent is not the record's head)
rejected-permanently     (the server said never; see classification)
frozen-by-quarantine     (ADR-0024: the record is quarantined on pull)
frozen-by-owning-domain  (ADR-0030: its domain is holding a version)
needs-a-newer-writer     (ADR-0026: the record's read-only rung)
blobs-not-yet-stored     (ADR-0014: an attachment the server has not got)
```

The catch never widens beyond these. A reason is a fact about the row,
recorded on the row. The fourth was added when the ladder was built and the
fifth when the surface was; see the 2026-08-12 and 2026-08-13 revisions
below for why each is its own reason rather than another cause of an
existing one, and the 2026-09-10 and 2026-09-11 revisions for the sixth.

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

## Relations

Refines [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md) by
saying what best-effort delivery does with a row it must not deliver, and
the outbox task U002 settled by giving its rows a status and a reason.

It refines [ADR-0024](0024-unapplicable-records-are-quarantined.md) as that
decision's outward mirror — the same freeze read from the sending side —
and [ADR-0012](0012-blind-append-only-log.md), whose push contract decision
4 changes from per-request to per-record atomicity.

## Revisions

- **2026-09-11** — The sixth reason is built (task `F078`), with the
  `attachments` field it was waiting on. The gate reads the pending-upload
  set once per pass and asks the record's own domain which hashes its
  queued payload names, through a `RecordHandler.blobsIn` hook that
  defaults to none — so a kind with nothing to say answers without knowing
  the question was about attachments
  ([ADR-0023](0023-records-route-to-their-domain.md)).

  **It is last in the precedence**, after the fork check. Every reason
  above it is something this device cannot resolve on its own; this one
  resolves itself on the next flush that finishes the upload. A record
  that is both forked and waiting on bytes reports the fork, because that
  is the one somebody has to act on.

  **It is filtered out of what the shell reports**, beside
  `frozen-by-owning-domain` and for the same reason: nothing has gone
  wrong. The row stays inside the pending count, so the edit still reads
  as undelivered.

- **2026-09-10** — The catch has a sixth reason, for attachments (task
  `D011`). **It is not built yet.** `F069` built the pipeline underneath
  it — sealing an attachment, keeping it, delivering it — while the hold is
  a fact about a note *referencing* a hash, and no note can name one until
  the note record carries an `attachments` field
  ([ADR-0034](0034-attachments-are-a-list-on-the-note-record.md)). The gate
  asks the domain that owns the record rather than reading a note's field
  itself ([ADR-0023](0023-records-route-to-their-domain.md)), so the hold
  lands with that field and not before it.

  **`blobs-not-yet-stored`.** A note naming a blob the server has not got
  is a note no sibling can render, and
  [ADR-0014](0014-attachments-as-content-addressed-blobs.md) addresses a
  blob by content hash rather than by anything a fetch could resolve
  another way. So the row waits for its bytes.

  It is its own reason rather than a cause of an existing one for the
  argument decision 1 already makes: the reason is a fact about the row,
  and the two surfaces that read it want different words. It is not a
  conflict, nothing is quarantined, no domain is holding a version, and no
  writer is too old — it is the one hold that resolves without anyone
  deciding anything, as soon as an upload finishes.

  The alternatives were to push the note anyway and let siblings show a
  broken image until the uploading device returns, or to upload
  synchronously before the edit commits — which would make attaching
  something you cannot do offline, against
  [ADR-0021](0021-foreground-sync-and-best-effort-delivery.md).

  **Decision 3's classification is untouched here.** Its temporary list
  names "quota", which is right for a rate limit and wrong for an account
  that is full — that one does not free itself by waiting. Correcting it
  belongs with the task that owns the behaviour (`F077`), not with this
  one.

- **2026-08-13** — The third reason was two facts under one word, and the
  catch has a fifth (task `F046`).

  `frozen-by-inbound-hold` splits into **`frozen-by-quarantine`** and
  **`frozen-by-owning-domain`**. `SyncEngine._holdFor` already tested the
  two conditions separately and collapsed the answers, so the row was
  missing a fact decision 1 says a row must record — and every surface
  downstream would have had to re-derive it by cross-referencing the
  quarantine, which is inference that holds only while exactly two things
  can set the reason.

  This is the same argument the 2026-08-12 revision below used for the
  fourth. The release rules are opposite: a repair or a key arriving there,
  the user closing the note they are typing in here. And **one of them is
  not a fault at all.** Everything else the gate withholds a row for is
  something gone wrong; a domain holding a version it could read perfectly
  well ([ADR-0030](0030-versions-arriving-under-a-live-editor.md)) is the
  user typing. That distinction is not cosmetic — under one word, a version
  arriving beneath an open editor turned the app bar amber and would have
  put the note on a screen of things needing attention. With the reason
  recorded, that row is `waiting`: the edit is outstanding, and time alone
  clears it.

  The freeze itself is unchanged and stays common to both, which is what
  [ADR-0024](0024-unapplicable-records-are-quarantined.md)'s 2026-08-12
  revision decided. Only the recorded reason splits — and the gate asks the
  quarantine first, so a record that is both broken and open in an editor
  reads as broken. The remedy outranks the reassurance.

  Nothing about decision 5 changes. Its "discard when superseded" is the
  engine's, not a button: the gate lets a newer row past a permanently
  rejected one and delivery drops the rows it supersedes, so the retry —
  which drops every held row for a record and re-assembles it from the
  domain tables — is the safe superset a surface offers.

- **2026-08-12** — Built (task `F043`), and the catch has a fourth reason.

  The gate is `SyncEngine._gate`, run between the pull and the push. It
  reads the whole outbox — held rows included — and answers **per record**,
  because a snapshot is the whole record and releasing part of a branch
  would push the local branch anyway. Three of the reasons are *recomputed*
  on every pass from the facts that cause them, so a quarantine that
  cleared or an app that was upgraded releases its rows without anything
  having to remember them. `rejected-permanently` is the one that is not:
  no fact this device can observe changes the server's answer, so it stays
  until a newer version supersedes the row or a retry re-assembles the
  record from the domain tables.

  **The fourth reason is `needs-a-newer-writer`**, and it is the ladder's
  read-only rung ([ADR-0026](0026-payload-format-versioning.md)): the
  record's newest version declared a `minWrite` above what this build's
  decoders support, so this device may show the record and not write one.
  That freeze existed before this gate did — the rung was built by task
  `F042` — and it needed a name here because every withheld row now carries
  one. Folding it into the inbound freeze — then one reason, since split
  into `frozen-by-quarantine` and `frozen-by-owning-domain` — was rejected:
  nothing inbound is held (the record applied fine), and the release rules
  are opposite — an app upgrade clears this one, where a hold clearing
  clears that one. The distinction is the same one
  [ADR-0024](0024-unapplicable-records-are-quarantined.md)'s revision
  wanted on the inbound side: "update this device" reads differently from
  "report a bug".

  Two things decision 3 left open turned out to have one answer. What a
  failure *is* — permanent, temporary, unreachable, update-required — is
  now `classifySyncFailure` in the sync domain, because the engine asks it
  to decide whether to hold rows and the scheduler asks it to decide what
  to report; two classifiers would have drifted, and the drift would be an
  outbox replaying a batch the user was told was refused.

  And a **permanent refusal that names no row holds the batch that
  provoked it**. Decision 4 makes a server answer per record, so this is
  what is left for one that does not — an older deployment answering 400.
  Holding the batch is the containment the client can still provide, and
  it costs nothing that is not recoverable: the content is in the domain
  tables, so the next edit of each record supersedes its held row.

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
