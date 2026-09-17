---
id: ADR-0026
kind: decision
title: Payload formats are versioned; readers degrade deliberately
area: system
status: accepted
built: full
decided: 2026-08-09
revised: [2026-09-17]
rationale:
  - id: r1
    kind: logical
    claim: >-
      Devices on one account run different app versions, and in an
      offline-first system that is the steady state rather than a
      transition. "The account's format version" therefore does not
      exist; only this record's does, and every reader must expect
      payloads both older and newer than itself.
  - id: r2
    kind: logical
    claim: >-
      The unit is a payload format generation, not the app version. Most
      releases change no payload shape, so stamping the app version would
      make every release look like a break and hold records needlessly.
  - id: r3
    kind: logical
    claim: >-
      A writer can only declare backward bounds, because the future is
      unknowable at write time. Only the writer knows when a new field
      couples to known ones badly enough that a blind carry-through would
      corrupt the record, which is why the limit is a declaration on the
      record rather than a rule in the reader.
  - id: r4
    kind: logical
    claim: >-
      There is no bulk migration, ever. A record is rewritten in the
      current format when it is next edited, which dissolves the
      mid-migration failure mode entirely: no migration step to crash in,
      no partial fleet state, no account-level lock.
  - id: r5
    kind: logical
    claim: >-
      The fields live inside the ciphertext. A plaintext format marker
      would hand the server a per-record fingerprint of which app wrote
      what and when, and the server could not act on it anyway, because
      payload compatibility is a contract between clients.
alternatives:
  - name: A global lockdown when a newer record exists
    rejected_because: >-
      On platforms where the update is not yet available — store review,
      distro packaging — it bricks the app for days to protect records
      the user is not touching. The ladder gives the same guarantee per
      record.
  - name: Devices announcing their supported generation in the devices record
    rejected_because: >-
      Withdrawn before it shipped. An unnamed device is the default
      state, so on most accounts nothing would announce anything — and
      naming devices at enrolment would push a settings record at seq 1
      deterministically, turning a documented privacy residual into a
      fact readable from a cold dump.
  - name: One version number for the API and the payload format
    rejected_because: >-
      The server must enforce one of them and must not see the other.
refines: [ADR-0018]
depends_on: [ADR-0024, ADR-0016]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0026
binds:
  - frontend/lib/sync/domain/payload_format.dart
  - frontend/lib/sync/data/applied_record_formats_table.dart
  - doc/architecture/versioning.md
  - core/crates/keepclone-sync/src/header.rs
detail:
  - doc/architecture.md
  - doc/security.md
---

# ADR-0026: Payload formats are versioned; readers degrade deliberately

Devices on one account run different app versions, and in an offline-first
system that is the steady state, not a transition: there is always a device
that was asleep while the others upgraded. **"The account's format version"
therefore does not exist. Only "this record's format version" does**, and
every reader must expect payloads both older and newer than itself.

The unit of versioning is a **payload format generation**, not the app
version. Most releases change no payload shape; stamping the app version
would make every release look like a break and hold records needlessly.

## What is decided

**1. The payload declares its format and its compatibility.** In a header
sealed in front of the document's bytes, beside the record's `type`, every
row carries:

```
format:    the generation this payload was written in
min_read:  oldest generation that can safely display it
min_write: oldest generation that can safely edit and re-push it
```

with `min_read <= min_write <= format`. A writer can only declare *backward*
bounds — the future is unknowable at write time. The fields are required
from the first shipped release, starting at `format: 1`. There is no
production data yet, so there is no legacy absent-field generation to
grandfather: an envelope without them is malformed and is **held**
([ADR-0024](0024-unapplicable-records-are-quarantined.md)), never guessed
at. Fail closed.

**2. A reader resolves every record to one rung.** A client supporting
generation `M` handles a record as:

| Condition | Rung | Behaviour |
|---|---|---|
| `M >= format` | native | apply; write current format on next edit |
| `min_write <= M < format` | edit | apply; round-trip unknown fields |
| `min_read <= M < min_write` | read-only | show it; its outbox is frozen |
| `M < min_read` | hold | quarantine per ADR-0024; wait for upgrade |

The hold rung reuses ADR-0024's machinery and semantics exactly — frozen in
both directions, this device's own last state shown read-only, retried on
app upgrade. A version marker makes that hold deliberate and lets the UI
distinguish "from the future, update this device" from "corrupt, report a
bug", which are different severities.

**3. Round-tripping unknown fields is the standing rule.** A reader on the
edit rung preserves payload fields it does not understand, byte for byte,
through read → edit → write. That is what lets a mixed fleet keep editing
across additive changes without a version bump. Its limit is declared by
the writer: where a new field couples to known fields such that a blind
carry-through could corrupt the record, the writer raises `min_write` and
older readers drop to read-only. Only the writer can know this, which is
why it is a declaration on the record and not a rule in the reader.

Round-tripping protects **linear** edits only. An edit based on a version
that predates the new fields never contained them, and no amount of
carrying-through recovers that; the concurrent case is fork detection's job
([ADR-0027](0027-fork-detection-and-resolution.md)).

**4. There is no bulk migration, ever.** A new app keeps decoders for every
generation back to 1 and upcasts at read time; a record is rewritten in the
current format when it is next edited, and not before. Old formats stay
valid on the server forever. This is what dissolves the mid-migration
failure mode entirely: there is no migration step to crash in, no partial
fleet state, no account-level lock — every write is an ordinary, complete,
independently valid record. Decoders for old generations are kept as long
as retention can surface them, which per
[ADR-0016](0016-snapshot-cadence-and-retention.md) is indefinitely; that is
one more reason to prefer additive changes and bump rarely.

**5. One number, project-wide.** The generation is a single integer for the
whole payload contract, documented in `doc/architecture.md`'s wire section,
bumped only by a change that breaks decoding. Per-kind decode logic keys on
it; there are no per-kind version spaces to reconcile. The domain owns its
decoders and upcasters, registered through the routing seam
([ADR-0023](0023-records-route-to-their-domain.md)); the generic ladder
comparison lives once, in sync.

**6. ~~Devices warn each other before the wall.~~** *Withdrawn 2026-08-12,
before it shipped; see Revisions.* Each device was to write its supported
generation into its own entry of the devices record it already syncs, so
siblings could surface "another device writes generation N; update this one"
before the first hold was hit. **The hold is the warning instead**: it names
the record, reports `newer-payload-generation` rather than a decode failure,
and carries a remedy the user can act on.

**7. The server sees none of it.** The fields live inside the ciphertext. A
plaintext format marker would hand the server a per-record fingerprint of
which app wrote what and when. The server also could not act on it: payload
compatibility is a contract between clients. The client–server contract is
versioned separately ([ADR-0029](0029-api-version-negotiation.md)).

## Escalation, not lockdown

A global "a newer record exists, update or read-only" lockdown was
considered and rejected as the default: on platforms where the update is
not yet available (store review, distro packaging), it bricks the app for
days to protect records the user is not touching. The ladder gives the same
data-safety guarantee per record. Severity stays a per-kind, domain-owned
property ([ADR-0024](0024-unapplicable-records-are-quarantined.md) §6): a
held note is a marker on one note; a held settings record is systemic and
escalates to an app-level banner.

## Cost accepted

- **Dormant machinery.** Until generation 2 exists, the ladder never fires.
  The alternative — retrofitting the envelope after data exists — is the
  expensive direction, which is why the fields ship in the first release.
- **Preserved-but-invisible data needs honest UX.** "This note has data
  from a newer app version; it is preserved and needs an update to be
  shown" is new interface work, folded into the sync-status surface (F001)
  and said per record by the screen behind it (F046).
- **Every generation bump is forever.** Decoders accumulate and are never
  deleted, because history retention keeps every generation reachable.

## To change

The fields are additive inside an encrypted payload; adding more envelope
metadata later is an ordinary generation bump. Removing the ladder would
mean either freezing the payload format permanently or accepting silent
misreads across versions — name what replaces it first.

## Relations

Depends on [ADR-0024](0024-unapplicable-records-are-quarantined.md) for the
hold §2's bottom rung reuses whole, and on
[ADR-0016](0016-snapshot-cadence-and-retention.md) because retained history
keeps old formats arriving forever — which is why §4's decoders are never
deleted.

## Revisions

- **2026-09-17** — The rungs live in the header the core seals in front of
  every row's document bytes, `{type, format, min_read, min_write}`, inside
  the padding (`F101`); generation 1 stands. A row whose `min_read` is above
  the reader's generation, or whose `type` it does not know, is held, and a
  record whose newest row's `min_write` is above it is held
  `needs-a-newer-writer`.

- **2026-08-13** — The sentence §2's cost section owes is on screen (task
  `F046`).

  "This note has data from a newer app version; it is preserved and needs
  an update to be shown" is rendered per record, verbatim, for a version
  held with `newer-payload-generation` — beside the distinct sentence a
  record on the read-only rung gets, which names updating the app as the
  remedy for *editing* it rather than for seeing it. The client-wide form
  stays the API-floor banner's ([ADR-0029](0029-api-version-negotiation.md));
  this is the per-record form the cost section asked for, and it is the
  screen that names the record rather than the account.

- **2026-08-12** — The read-only rung's outbox freeze has a name of its
  own.

  §2's table says a record on the read-only rung has its outbox frozen, and
  that was built as an unnamed filter beside the other two. The outbox gate
  ([ADR-0028](0028-outbox-gate.md), task `F043`) records a typed reason on
  every withheld row, so this one is now `needs-a-newer-writer` — its own
  reason rather than another cause of the inbound freeze (then one reason,
  since split into `frozen-by-quarantine` and `frozen-by-owning-domain`),
  because nothing inbound is held here and the release is an app upgrade
  rather than a hold clearing. Nothing about the ladder changes; what
  changes is that a surface can now tell "update this device to edit it"
  from "a version of this is waiting".

- **2026-08-12** — §6's warning channel is withdrawn. It was built with the
  rest of this decision and removed before shipping, because the premise it
  rested on is false.

  A device's entry in the devices record exists only once that device has
  been **named**, and nothing names one: not enrolment, not first launch.
  An unnamed device is therefore the default state, not an edge case, so on
  most accounts no device would announce anything and the warning would
  never fire.

  Making it fire means naming the device at enrolment, and that costs more
  than the warning is worth. Naming marks the devices record dirty, which
  mints its id, which marks the **settings** record dirty in the same
  transaction. Every account would then push settings at `seq` 1 or 2,
  deterministically — turning [`doc/security.md`](../security.md)'s
  settings-identification residual, today reachable only by observing which
  record every client fetches first, into a fact readable from a cold
  database dump, retroactively, across every account at once. That trades a
  documented privacy property of the whole design for advance notice of
  something §2's hold already reports.

  Keeping the field only for accounts that do name devices was rejected as
  well: a warning that fires depending on whether the user happened to
  rename something is worse than none, and it would leave a wire field and
  a schema column whose governing decision had been removed.

  Nothing else in this ADR depends on §6. §1–§5 and §7 are unchanged, and
  the ladder keeps every guarantee it had. What is lost is only that the
  notice arrives *at* the first held record rather than before it — which
  is the sync-status surface's to present (`F001`).
