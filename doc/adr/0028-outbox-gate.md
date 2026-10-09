---
id: ADR-0028
kind: decision
title: The outbox is gated; a held row carries a typed reason
area: system
status: accepted
built: full
decided: 2026-08-09
revised: [2026-09-16, 2026-09-17, 2026-09-25]
rationale:
  - id: r1
    kind: logical
    claim: >-
      Three different reasons make a queued row unsafe or impossible to
      push — a permanent rejection, an inbound hold, a record a newer
      writer declared read-only here — and they are one problem: a row the
      gate must not release. One seam answers all three.
  - id: r2
    kind: logical
    claim: >-
      A reason is a fact about the row and is recorded on the row. A
      surface re-deriving it by cross-referencing the quarantine would be
      inference that holds only while exactly two things can set it.
  - id: r3
    kind: logical
    claim: >-
      Push is atomic per record rather than per row, because a batch can
      carry several rows of one record. Storing a later delta while
      refusing an earlier one would leave a sibling holding a delta whose
      dependency never arrives.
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
      A row is exported from the record's document, so the next edit of
      the same record is exported from the last row the server stored and
      carries everything a held row did. That is what makes discarding one
      safe the moment a newer row exists.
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
depends_on: [ADR-0013]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0028
binds:
  - core/crates/keepclone-sync/src/status.rs
  - core/crates/keepclone-sync/src/seal.rs
  - core/crates/keepclone-sync/src/push.rs
  - core/crates/keepclone-core/src/application/rows.rs
  - doc/architecture/sync-loop.md
detail:
  - doc/architecture/sync-loop.md
---

# ADR-0028: The outbox is gated; a held row carries a typed reason

Three different reasons can make a queued snapshot unsafe or impossible to
push, and before this decision the system had an answer to none of them:

- **A record from a newer writer.** The record's newest row declares a
  `min_write` above this build's generation
  ([ADR-0026](0026-payload-format-versioning.md)); this device may show it
  and must not re-push it.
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
rejected-permanently     (the server said never; see classification)
frozen-by-quarantine     (ADR-0024: the record is quarantined on pull;
                          not for a missing-history hold, which keeps
                          only the checkpoint off)
needs-a-newer-writer     (ADR-0026: the record's read-only rung)
```

The catch never widens beyond these. A reason is a fact about the row,
recorded on the row. **A held row freezes its record's checkpoints too**:
a checkpoint names the position its writer had pulled through, and the
server deletes the record's deltas at or below it
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)), so
a checkpoint sealed while a row of the record is held, or waits beside
it for a predecessor that has not arrived
([ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
r7), would claim to cover a row it lacks.

**An attachment is not a reason.** A note is pushed whether or not the
server has its attachments' bytes yet, which move on a loop of their own
([ADR-0014](0014-attachments-as-content-addressed-blobs.md)). Holding the
note until they were stored would turn every attachment problem into a note
that does not sync.

**2. The outbox is one table with a row status.** `queued` rows are what
U002 decided — deleted on ack, no row outlives delivery. A `held(reason)`
row is the deliberate exception: it survives precisely because it was not
delivered, and it leaves the batch. The scheduled-snapshot markers may fold
into the same table as a third status with no payload; that is an
implementation choice for the task, not part of this decision.

**3. Failures classify as permanent or temporary.** The scheduler's
classifier gains the axis it lacks. Temporary — unreachable, 5xx, a 429
rate limit — leaves rows queued for the next tick, as today. Permanent — the
4xx class that says *this content* will never be accepted — holds the
offending row instead of replaying it. A 426 is neither: it is "this
client must update" ([ADR-0029](0029-api-version-negotiation.md)) and
stops sync entirely rather than blaming a row.

**A full account is neither, and it is not a failure of a row at all.**
`account_full` ([ADR-0035](0035-an-accounts-storage-is-bounded.md)) says
something about the account: the same bytes are accepted the moment there
is room, and waiting alone never makes room. So it is one state of the
account rather than a hold on each refused row. While it stands, nothing
that adds bytes is sent. Everything that frees space still goes out — a
checkpoint whose compaction frees at least what it adds among it, so each
record with deltas waiting is folded into one checkpoint — and the user is
told the account is full and how to free space. The client
learns there is room again from the account's storage figures, not by
sending the refused writes again.

**A checkpoint refused as behind is neither permanent nor temporary.**
`pulled_through_seq_behind_checkpoint` says its writer had not pulled the
record's newest checkpoint: the device pulls, seals the record again and
pushes once more, holding nothing.

**A record refused as deleted is neither, either.** `record_deleted`
says the account deleted the record for good: the device pulls, and the
tombstone the pull brings ends the record and every row it queued. A
record that pull does not end is held as rejected for good.

**4. A rejected record does not take the batch with it.** Push becomes
**atomic per record** rather than per request: the server groups a batch by
`recordId`, and a group with any invalid snapshot in it is rejected whole
while every other group is stored. The response names the rejected groups
by `clientChangeId`, so the client holds exactly those rows and nothing
else. Request order within an accepted group is preserved, as it always
was ([ADR-0012](0012-blind-append-only-log.md)).

Per *record* and not per *row*, because a batch can carry several rows of
one record — the outbox accumulates a row per flush, so an offline stretch
leaves a chain. Storing a later delta while refusing an earlier one would
leave a sibling holding a delta whose dependency never arrives. Grouping by
record makes that unrepresentable, and it asks nothing of the server beyond
the grouping: no chain reasoning, no versions. Records are independent by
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

**5. Recovery leans on what a row is.** A row is exported from the
record's document, and the next edit is exported from the last row the
server stored, so **the next edit of the same record supersedes a held
row**, making "discard the held row" safe the moment a newer row exists. The offered actions are: retry (re-assemble and try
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
permanent rejection wedges all outgoing sync, a checkpoint lets the server
delete a row this device could not read, and ADR-0024's outbox freeze has
no mechanism. Name which of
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

- **2026-09-25** — A third refusal is neither permanent nor temporary
  (task `B116`). `record_deleted` says the account deleted the record
  for good: the device pulls, and the tombstone the pull brings ends
  the record and every row it queued, after keeping a note's owed edit
  as a note of its own
  ([ADR-0013](0013-deletion-via-tombstone-and-purge.md)). Nothing is
  held for it. A record that pull does not end — its tombstone is
  already behind this device's cursor — is held as rejected for good,
  because the server refuses the same rows for as long as the
  tombstone lives.

- **2026-09-17** — The core's gate holds for three reasons,
  `rejected-permanently`, `frozen-by-quarantine` and `needs-a-newer-writer`
  (`F101`): nothing forks at the gate, so the edge to ADR-0027 is dropped,
  and no domain holds a version. The freeze keeps a checkpoint from
  claiming to cover a held row, a full account still sends the checkpoint
  that frees room, and a checkpoint refused as behind is pulled for and
  sent again.

- **2026-09-16** — [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  removes one hold reason for notes: a stale parent has nothing to hold
  when pushes commute. Every other reason, and per-record atomicity on the
  push contract, stand.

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
