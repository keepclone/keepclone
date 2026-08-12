# ADR-0026: Payload formats are versioned; readers degrade deliberately

- **Status:** Accepted, built (client)
- **Decided:** 2026-08-09
- **Refines:** [ADR-0018](0018-records-on-the-wire.md)
- **Depends on:** [ADR-0024](0024-unapplicable-records-are-quarantined.md)
  (the hold), [ADR-0016](0016-snapshot-cadence-and-retention.md) (retained
  history keeps old formats arriving forever)
- **Detail:** [`doc/architecture.md`](../architecture.md),
  [`doc/security.md`](../security.md)

Devices on one account run different app versions, and in an offline-first
system that is the steady state, not a transition: there is always a device
that was asleep while the others upgraded. **"The account's format version"
therefore does not exist. Only "this record's format version" does**, and
every reader must expect payloads both older and newer than itself.

The unit of versioning is a **payload format generation**, not the app
version. Most releases change no payload shape; stamping the app version
would make every release look like a break and hold records needlessly.

## What is decided

**1. The envelope declares its format and its compatibility.** Beside
`kind`, inside the encrypted payload, every record carries:

```
format:   the generation this payload was written in
minRead:  oldest generation that can safely display it
minWrite: oldest generation that can safely edit and re-push it
```

with `minRead <= minWrite <= format`. A writer can only declare *backward*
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
| `minWrite <= M < format` | edit | apply; round-trip unknown fields |
| `minRead <= M < minWrite` | read-only | show it; its outbox is frozen |
| `M < minRead` | hold | quarantine per ADR-0024; wait for upgrade |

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
carry-through could corrupt the record, the writer raises `minWrite` and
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

**6. Devices warn each other before the wall.** Each device writes its
supported generation into its own entry of the devices record it already
syncs. Siblings surface "another device writes generation N; update this
one" before the first hold is hit. Best-effort by construction: an old
writer re-assembling the devices record drops fields it does not know until
it upgrades — acceptable for a warning channel, and the reason this is not
an enforcement mechanism.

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
  shown" is new interface work, folded into the sync-status surface (F001).
- **Every generation bump is forever.** Decoders accumulate and are never
  deleted, because history retention keeps every generation reachable.

## To change

The fields are additive inside an encrypted payload; adding more envelope
metadata later is an ordinary generation bump. Removing the ladder would
mean either freezing the payload format permanently or accepting silent
misreads across versions — name what replaces it first.

## Revisions

None yet.
