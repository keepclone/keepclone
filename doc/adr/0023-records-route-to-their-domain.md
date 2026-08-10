# ADR-0023: Features reach the wire through one record gateway

- **Status:** Accepted, unbuilt
- **Decided:** 2026-08-05; widened to both directions 2026-08-10
- **Refines:** [ADR-0016](0016-snapshot-cadence-and-retention.md),
  [ADR-0018](0018-records-on-the-wire.md),
  [ADR-0022](0022-features-are-modules.md)
- **Detail:** [`frontend/doc/architecture.md`](../../frontend/doc/architecture.md)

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
  than on the developer's next run. A record whose kind has no handler at
  all is not a wiring bug — it is a record from a newer build, which
  [ADR-0024](0024-unapplicable-records-are-quarantined.md) holds.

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
