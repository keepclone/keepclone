# ADR-0023: A pulled record routes to the domain that owns its kind

- **Status:** Accepted, unbuilt
- **Decided:** 2026-08-05
- **Refines:** [ADR-0018](0018-records-on-the-wire.md),
  [ADR-0022](0022-features-are-modules.md)
- **Detail:** [`frontend/doc/architecture.md`](../../frontend/doc/architecture.md)

A record arriving from the server is handed to the feature that owns its
kind, and that feature decides how to apply it. The sync layer knows how to
get bytes off the wire, which `RecordKind` a payload declares, and which
handler is registered for that kind. It knows nothing else about any domain.

## What is wrong today

`SyncRepository` imports `LabelRepository`, `SettingsRepository` and
`DeviceNameRepository`, switches on the kind, and carries `_applyNote`,
`_applyLabels`, `_applySettings` and `_applyDevices` itself. A kind added
later adds a case, an import and a private method to a class in `sync/`.

That is [ADR-0022](0022-features-are-modules.md)'s arrow backwards. A module
is supposed to build its own parts and publish what others may use; here the
sync layer reaches into three modules and performs their work.

The clearest symptom is `_applySettings`. It knows that a settings record
naming a *different* labels record id means the local label set has to be
republished — a rule recorded in [ADR-0018](0018-records-on-the-wire.md)'s
2026-08-01 revision, and a real one: without it, whichever device lost the
settings race strands every label it created under an id nobody reads. But
nothing about that rule is settings-shaped. It is the labels domain's
recovery from a divergence, written into settings' apply path, inside the
sync layer, because that is where the switch happens to be.

## What routing obliges

- **Each feature registers a handler for its kind.** The handler takes the
  decoded payload and the record id, and applies it however that domain
  applies things.
- **The handler owns id adoption.** A device that meets the labels record
  before the settings record pointing at it adopts the id it saw, so it does
  not mint a second one. That check moves to the domain with the rest.
- **Cross-domain reactions become domain-to-domain.** The labels/settings
  divergence above is resolved by the labels domain observing the pointer it
  cares about, rather than by settings pushing labels around. Which side
  observes which is the labels domain's call; what this decision settles is
  that it is no longer sync's.
- **`RecordKind` stays in `sync/`.** It is the wire's own vocabulary — the
  payload declares it, both ends read it — so it is shared and not a leak.
  It is also the only domain-shaped word the sync layer keeps.

## The settings pointers stay

Removing them was considered and rejected. The proposal was to give every
record its id inside its own payload — minted on first push, read on apply —
which would delete the pointer map and with it the last reason for the sync
layer to consult settings at all.

It cannot pay for itself, because **prioritised bootstrap depends on the
pointers**. A fresh device derives the settings record id, fetches it, and
follows the pointers to the label set and the device names
([ADR-0018](0018-records-on-the-wire.md)). Without them those records are
reachable only by scanning the log, so first render on a new device waits on
the whole account rather than on two round trips.

What does change is what the pointers are understood to be *for*. They are
the enrolment entry point, not a routing table. Routing is by kind, from
inside the payload. Naming that boundary is most of what the removal was
after, and it costs nothing.

## Why this is not only tidiness

[ADR-0024](0024-unapplicable-records-are-quarantined.md) needs it. Whether a
failed apply is repairable, how badly it degrades the product, and what the
screen should say are answers only the owning feature has: a frozen devices
record may block enrolling a new device, while a frozen label set only makes
chips stale. A sync layer that performs every apply has nowhere to put that
question, and would have to hold a table of per-kind severities that belongs
to the features.

## Cost accepted

- **A registry is indirection.** "What happens when a labels record arrives"
  becomes a lookup rather than a `switch` a reader can see the whole of. One
  registry in one place is the mitigation; more than one would not be.
- **Exhaustiveness stops being a compile error.** Dart checks that a `switch`
  over `RecordKind` covers every case; a map does not. A kind with no
  registered handler becomes a startup bug instead. Assert at composition
  time that every `RecordKind` has a handler, so it fails on launch rather
  than on the first record of that kind years later.
- **Each feature now owns some wire-shaped code.** That is the trade: the
  knowledge sits with the domain that has it, and the domain pays for
  holding it.

## To change

Cheap and client-only. Nothing about the wire, the schema or the cursor
depends on where the apply lives; collapsing the registry back into a
`switch` is a mechanical edit.

## Revisions

- **2026-08-10** — Half of "what is wrong today" is gone. A note record now
  applies through `NoteRepository.applyRemote`, so every kind reaches its
  own domain's repository and the sync layer no longer writes note rows
  itself. What this decision still asks for is unbuilt: the dispatch is
  a `switch` in `SyncRepository` rather than a registry, id adoption for
  the labels and devices records happens on the way past it, and the
  labels/settings divergence rule is still in `_applySettings`. Status
  stays *unbuilt* for that reason — the routing exists, the inversion
  does not.
