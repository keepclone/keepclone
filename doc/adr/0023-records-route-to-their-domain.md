---
id: ADR-0023
kind: decision
title: Features reach the wire through one record gateway
area: system
status: accepted
built: full
decided: 2026-08-05
revised: [2026-08-10, 2026-09-16, 2026-10-09]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      `SyncRepository` imported four feature repositories and carried
      `_applyLabels`, `_applySettings` and `_applyDevices`;
      `SnapshotQueue` read five feature tables to build payloads; and
      `sync/domain/labels_snapshot.dart` imported
      `notes/domain/label_entry.dart`. That is the module arrow backwards
      in both directions.
  - id: r2
    kind: logical
    claim: >-
      Outbound is a trigger, not a payload. Handing the payload in at the
      call site would serialise the whole label set on every rename and
      leave the dirty row with nothing to recover from.
  - id: r3
    kind: logical
    claim: >-
      One binding per kind, because applying a record is one transaction
      and two owners would mean two writes to coordinate.
  - id: r4
    kind: logical
    claim: >-
      A freeze applies to one record in both directions, so one owner for
      both is the only coherent answer; splitting them would have meant
      two registries with the same keys.
  - id: r5
    kind: logical
    claim: >-
      Per-kind properties belong on the handler rather than on
      `RecordKind`: the enum is the wire's own vocabulary and its values
      are serialised, while what a domain wants before the shell renders
      is that domain's property. The handler is the same chokepoint one
      step later, in the layer that has the answer.
  - id: r6
    kind: logical
    claim: >-
      In the core, how a record is treated differs only by its class —
      a note, or a singleton account record — and that is engine
      policy, so the engine answers it once, on RecordType. What a
      record contains is the document crate's, and sync reads it only
      through that crate's functions; with no domain module beside
      sync, a handler would have nothing to hold.
alternatives:
  - name: A switch on the kind inside the sync layer
    rejected_because: >-
      It is what existed: the sync layer importing four feature
      repositories, and every new kind adding a branch nobody owns.
  - name: Two registries, one per direction
    rejected_because: >-
      The same keys twice, for a freeze that applies to one record in
      both directions.
  - name: Hanging the per-kind attributes off RecordKind
    rejected_because: >-
      The enum is the wire's vocabulary and its values are serialised;
      the handler is the same chokepoint one step later and in the right
      layer.
refines: [ADR-0016, ADR-0018, ADR-0038]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0023
binds:
  - core/crates/keepclone-sync/src/apply.rs
  - core/crates/keepclone-sync/src/header.rs
  - core/crates/keepclone-sync/src/records.rs
  - core/doc/architecture/sync.md
detail:
  - core/doc/architecture/sync.md
---

# ADR-0023: Features reach the wire through one record gateway

`RecordGateway` sits between every feature and the sync machinery. Each
feature registers one `RecordHandler` for the kind it owns. That handler is
the only class in the feature that knows a record exists, and the gateway is
the only thing from `sync/` the feature holds.

The sync layer knows how to get bytes on and off the wire, which
`RecordKind` a payload declares, and which handler is registered for it. It
knows nothing else about any domain.

## What is wrong today

`SyncRepository` imports four feature repositories, switches on the kind and
carries `_applyLabels`, `_applySettings` and `_applyDevices`.
Outbound is worse: `SnapshotQueue` reads five feature tables to build
payloads, and `sync/domain/labels_snapshot.dart` imports
`notes/domain/label_entry.dart`. A repository holds `SettingsRepository`
only to learn a record id — three call sites in `lib/`, all of them
addressing, none of them domain logic.

That is [ADR-0022](0022-features-are-modules.md)'s arrow backwards in both
directions.

## What it obliges

- **One handler per kind, owned by its feature.** It converts between the
  domain's payload type and JSON, resolves the record's address, and says
  whether the record keeps history. Registering a kind twice is an error at
  registration, not a silent overwrite.
- **A domain's payload type lives in that domain.** `sync/` holds the
  envelope — id, kind, opaque payload — and nothing inside it.
- **Outbound is a trigger, not a payload.** A service calls `markDirty()`
  inside the transaction that wrote the change; the record is assembled
  later, when the edits stop, and again at the next launch if this process
  never got that far ([ADR-0016](0016-snapshot-cadence-and-retention.md)).
  Handing the payload in at the call site would serialise the whole label
  set on every rename and leave the dirty row with nothing to recover from.
- **The service declares both halves at once**, through one binding: how a
  record is applied, and how its payload is assembled. One binding per kind,
  because applying a record is one transaction
  ([ADR-0024](0024-unapplicable-records-are-quarantined.md)) and two owners
  would mean two writes to coordinate.
- **Addressing is the handler's.** A note's record id is its own id; the
  label set and device names are found through the settings pointers. No
  service names a record id, and no repository imports another feature to
  learn one.
- **Cross-domain reactions go through the gateway.** A settings record
  naming a different labels record id reports the move; the gateway tells
  the handler that owns that address; that handler decides what it means.
  For labels it means republishing the local set
  ([ADR-0018](0018-records-on-the-wire.md)); devices gets the same recovery,
  which it lacks today.
- **`RecordKind` stays in `sync/`, and stays an enum.** It is the wire's own
  vocabulary — the payload declares it, both ends read it — so it is shared
  and not a leak. A closed set is also what lets composition assert
  **two** things a compiler used to give free on the `switch`: every kind
  has a handler, and every handler has a binding. A handler registered but
  never bound would otherwise fail at the first record of its kind rather
  than on the developer's next run. A record from a newer build, naming a
  kind this one has never heard of, is not a wiring bug and is held by
  [ADR-0024](0024-unapplicable-records-are-quarantined.md) — at
  `RecordKind.fromWire`, before the registry is ever consulted, because a
  closed set is exactly what cannot represent it. What reaching the registry
  with no handler *does* mean, therefore, is a gateway assembled by hand,
  and that stays loud.

## The settings pointers stay

Removing them was considered and rejected. Giving every record its id inside
its own payload would delete the pointer map, but **prioritised bootstrap
depends on it**: a fresh device derives the settings record id, fetches it,
and follows the pointers to the label set and the device names
([ADR-0018](0018-records-on-the-wire.md)). Without them those records are
reachable only by scanning the log.

What changes is what they are understood to be *for*. They are the enrolment
entry point, not a routing table, and only handlers read them. Routing is by
kind, from inside the payload.

## Why both directions, not only intake

Three later decisions hang per-kind behaviour off this handler that is not
apply: `resolveFork` ([ADR-0027](0027-fork-detection-and-resolution.md)),
the supported payload generations
([ADR-0026](0026-payload-format-versioning.md)), and the severity of a held
row ([ADR-0028](0028-outbox-gate.md)). A freeze under
[ADR-0024](0024-unapplicable-records-are-quarantined.md) applies to one
record in both directions, so one owner for both is the only coherent
answer. Splitting them would have meant two registries with the same keys.

## Cost accepted

- **A registry is indirection.** "What happens when a labels record arrives"
  becomes a lookup rather than a `switch` a reader can see the whole of. One
  registry in one place is the mitigation; more than one would not be.
- **Each feature owns some wire-shaped code.** That is the trade: the
  knowledge sits with the domain that has it, and the domain pays for
  holding it.
- **Two hops where there was one.** A service triggers, the gateway calls
  back for the payload. The alternative loses ADR-0016's coalescing.

## To change

Cheap and client-only. Nothing about the wire, the schema or the cursor
depends on where the apply or the assembly lives; collapsing the registry
back into two switches is a mechanical edit.

## Revisions

- **2026-10-09** — The core has one engine over two classes of record,
  and no gateway. This replaces the 2026-09-16 entry below, which said
  the seam — one handler per domain, in both directions, behind one
  gateway — is unchanged in the Rust core (`RFC002`, `T115`).

  `keepclone-sync` is the only code that reads records off the wire,
  and the domains are not modules beside it: they are views of the
  document crate (`Settings`, `Labels`, `Devices`, the note). What sync
  has to know per record is how it treats the record's class: a note,
  many per account, or a singleton account record. Whether an absence
  is a delete, whether a record it cannot import forks or rebuilds,
  whether it cuts or compacts to the horizon, whether it names
  pictures — that is engine policy, so it is answered in the engine,
  once, as methods on `RecordType`, each with its reason. What a note
  contains — its attachments, its trash stamp, its rank, the marks a
  copy carries — is answered and written by functions of the document
  crate. So the core has no gateway and no per-domain handler, and its
  type dispatch is not called one.

  The design this record rejected is still rejected. Its "switch on
  the kind inside the sync layer" was the sync layer knowing every
  feature's model; sync names none. Outside `header.rs` it names no
  kind as a string, compares no record's type with a named kind, and
  reads or writes no note register or attachment, and a grep over the
  crate's source says so (`doc/toolbox.md`), because `cairn arch
  check` reads manifests and not `.rs` files. r5 put per-kind
  properties on the handler because that was the layer with the
  answer. In the core the answer is the engine's own, so the layer
  with it is sync, and `RecordType` is where it sits.

  Where another record speaks of this record's gateway, handler,
  registry or routing seam — ADR-0016's `RecordGateway.markDirty` and
  the assembler it installs, ADR-0018's gateway and `RecordHandler`
  in its revisions, ADR-0024 §6, ADR-0026 §5, ADR-0027 §3, ADR-0030's
  routing seam, ADR-0033's gateway carrying a colour twice,
  ADR-0034's `RecordGateway.unknownFieldsIn`, and the `sync: gateway`
  line of ADR-0038's diagram — in the core it means this dispatch:
  `RecordType`'s methods and the type-to-document mapping in
  `records.rs`. A third class of record, sharing between accounts for
  one, reopens the question; a trait the classes implement is the
  shape to weigh then.

- **2026-09-16** — [ADR-0022](0022-features-are-modules.md) is superseded by
  [ADR-0038](0038-one-rust-core-and-a-shell-per-platform.md), and the edge
  moves there: the module a record handler belongs to is a domain module
  of the Rust core in that record, and the seam this record decides — one
  handler per domain, in both directions, behind one gateway — is
  unchanged by where the module lives.

- **2026-08-10** — Half of "what is wrong today" was gone, and the decision
  widened past the half that was left.

  A note record now applies through `NoteRepository.applyRemote` (`T004`),
  so every kind reaches its own domain. What remained was the dispatch, the
  imports that feed it, and the whole outgoing direction — which this
  decision originally said nothing about, being written for a *pulled*
  record.

  It now covers both, because the outbound side turned out to be the same
  problem with a worse symptom: the queue reads feature tables directly,
  where intake at least calls a repository. Two registries keyed on the same
  kind, one per direction, was the alternative and it convinced nobody.

  The republish rule moves with it. A settings record naming a different
  labels record id still republishes the local label set — the device that
  lost the settings race must not strand its labels under an id nobody reads
  — but the owner is now the labels handler, reached through the gateway,
  rather than the labels domain observing a settings pointer. The rule and
  its reason are unchanged; only its owner is.

- **2026-08-11** — The handler answers one more question, and it is not the
  gateway's.

  Each handler now declares a `RecordFetch`: whether its record is the
  account's entry point, is named by the entry point, or is reached by the
  ordinary cursor scan. Abstract, with no default, so a domain joining
  record-based sync is asked rather than defaulted
  ([ADR-0018](0018-records-on-the-wire.md)).

  This is the second per-kind property to land on the handler rather than on
  `RecordKind`, and for the same reason as the first: the enum is the wire's
  own vocabulary and its values are serialised, while whether a domain's
  state is wanted before the shell renders is a property of that domain.
  Putting it on the enum was proposed — it is the chokepoint a new kind
  cannot pass — and rejected because the handler is that same chokepoint one
  step later, and in the layer that has the answer.

  **The gateway does not gain a startup concern.** It answers "which
  addresses are fetched at this point", which is the address lookup it
  already had, and knows nothing about the order or about an app being
  ready. The sequence that uses it sits above sync, where it can be read in
  one file.

- **2026-08-11** — Noticing that an address moved is the gateway's, not the
  entry point's.

  "Cross-domain reactions go through the gateway" was half true in the code:
  the *routing* went through it, but the **detection** sat in the settings
  handler, which compared its two pointers either side of an apply and named
  `RecordKind.labels` and `RecordKind.devices` to report them. One feature
  knowing two others by name, and stale the day a third pointer appears.

  Detection moves in. `receive` snapshots the addresses before an apply and
  compares after — but only when the record being applied is the account
  entry point, which is *by definition* the record the other addresses live
  inside ([ADR-0018](0018-records-on-the-wire.md)). Every other kind skips it
  on one comparison. No handler names another's kind, and a domain added
  later gets the recovery by answering the two members every handler already
  answers.

  `RecordGateway.addressMoved` stops being public with it, and
  `SettingsRecordHandler` stops holding `SettingsService` — it had it for
  that comparison and nothing else.

  This is the second use of `RecordFetch.accountEntryPoint`, and it is the
  same fact rather than an overload: the value already means "the record
  every other address is inside". A record kind that carried addresses
  without being the entry point would be a new decision, and composition
  already asserts there is exactly one.
