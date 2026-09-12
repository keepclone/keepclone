# The record gateway

One crossing per feature slice, in both directions. The kinds themselves are
the wire's vocabulary
([`doc/architecture/records.md`](../../../doc/architecture/records.md)).

**Content leaves the device sealed, inside an envelope**
(`{"v":1,"enc":"aead-1",…}`, see `SyncCodec`), and the record id is bound
into the seal — which is why `encode` and `decode` take one
([ADR-0005](../../../doc/adr/0005-end-to-end-encryption-is-always-on.md); the
keys themselves are [`keys.md`](keys.md)). Having the envelope from the start
is why turning encryption on stayed a client-only change. A payload the
codec cannot open crosses the boundary as `UnreadableContent` rather than
being dropped: dropping stalls nothing, but the cursor moves past it either
way, so it was lost for good
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)).
`SyncTransport.reopen` is the other half of that — the retry hands an
envelope the quarantine kept back to the transport, because opening one is
the transport's job and this device may have acquired the key since.

**Every record crosses through one gateway, in both directions**
([ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)).
`sync/domain/record_gateway.dart` holds the registry; each feature registers
one `RecordHandler` for the kind it owns, and that handler is the only class
in the feature that knows a record exists. A record lands through the same
service the UI writes through, so adding a field to a note is one file's work
rather than two that do not import each other.

![The record gateway: one feature slice, one crossing](record-gateway.svg)

Four slices exist — notes, labels, settings, devices — and each is this
picture with its own names.

**Outbound.** A service writes through its repository and calls
`markDirty()` in the same transaction. That writes a dirty row — record id
and kind, no content — and nothing else; nothing is on the wire yet. When
the edits stop, or at the next launch for a row the last process left
behind, the gateway asks the handler for the record; the handler asks the
service for the payload it bound, turns it into JSON, and the result becomes
an outbox row. Assembling then rather than at `markDirty` is what coalesces
a burst of edits into one record
([ADR-0016](../../../doc/adr/0016-snapshot-cadence-and-retention.md)).

**Inbound.** `SyncEngine` hands a pulled record to the gateway, which reads
the kind out of the payload and looks up the handler registered for it. The
handler turns JSON into the domain's own payload type and calls the apply
the service bound, which writes through its repository. The whole apply is
one transaction, so a record either lands or does not — including the two
reactions a handler may have to its own addressing, which are the only places
applying a record queues one.

**Reading and writing fail differently, and that line is drawn in the
handler.** `RecordHandler.readPayload` wraps `jsonToPayload`, so a payload
whose shape this build cannot parse raises `UnreadableRecord` and its record
is held; whatever the bound *apply* raises propagates and aborts the flush,
because a device that cannot write is broken rather than poisoned
([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md) §5).
A kind that arrives naming a record type this build does not know is held by
`RecordKind.fromWire`; a *known* kind with no handler stays a `StateError`,
because `requireComposed` refuses that arrangement at startup and it can only
mean the gateway was assembled by hand.

**Addressing is the handler's, and it is why the coupling went.** A note's
record id is its own id. The label set, the device names and the settings
record are found through the account's pointers, which stay where they were
(prioritised bootstrap is built on them) but are now read only by handlers.
No service and no repository names a record id, and `LabelService` and
`DeviceNameService` no longer hold `SettingsService` to learn one.

**Three things follow from a record arriving, and all three live in a
handler.** A labels or devices record whose id this device does not know yet
is *adopted* as the account's pointer, or the device would mint a second id
for a set that already has one. A settings record naming a *different*
pointer moves it, and the gateway — which compares the addresses either side
of that apply — tells the handler that owns the one that changed; labels and
devices both republish, because both merge by union and everything this
device wrote is still under the id it lost
([ADR-0018](../../../doc/adr/0018-records-on-the-wire.md)). The republish fires
once per divergence — after it the ids agree — and not at all for a snapshot
naming no pointer, because the apply keeps this device's own in that case and
so nothing moved.

**Composition is asserted at startup, not discovered at the first record.**
A registry loses two things the `switch` it replaced gave free, so `app.dart`
checks both once the modules are built: every `RecordKind` has a handler, and
every handler has a binding. Registering one kind twice is an error at
registration rather than a silent overwrite. The module holds the closure
that undoes its binding and calls it in `dispose` — after the service layer
landed, no service in this app has a lifetime of its own.

`RecordKind` stays an enum in `sync/`: it is the wire's own vocabulary, the
payload declares it and both ends read it, and a closed set is what makes the
startup assert possible at all. What a kind *implies* is not on the enum —
`keepsOnlyNewestVersion` sits on the handler, because a note's history is a
feature notes have and a label set's is not.

**Deleting a record is the same split.** Purging is a sync capability;
*which* records have outlived their usefulness is a domain rule, and only
notes have one. It has two halves. The first is the trash window, which
`NoteService` owns and which it *reads* rather than holds: it takes a
`Duration Function()` that `NotesModule` wires to `SettingsService`, so a
window changed here or on another device takes effect at the next purge with
nothing to rebuild. The second is a user who is finished with a note, which
does not wait for the window at all
([ADR-0013](../../../doc/adr/0013-deletion-via-tombstone-and-purge.md), and
[`trash.md`](trash.md)). Both reach sync as record ids and it
cannot tell them apart, which is the point. Sync
asks the gateway what every domain has finished with, purges each server-side
and then forgets it locally. Forgetting is a **broadcast**: a tombstone
carries no payload and therefore no kind, so every handler is asked and only
the owner has rows under that id. Sync drops its own rows for the record —
the outbox row above all, since one outliving the note it describes would
push it straight back — in the same transaction.

**Collecting an orphaned attachment is the same split again**, and it is why
the gateway has two more fan-outs. Which blob addresses the account still
references is a domain question — only notes name any, and there it is a
query over their own relation — so `referencedBlobs()` asks every handler and
unions the answers, and `anyDomainHoldsAVersion()` asks whether any of them
is sitting on a version it pulled and could not apply. Both default to
"nothing" and "no" on `RecordHandler`, the way `blobsIn` does, so a kind with
nothing to say answers without knowing the question was about attachments.

The union and the disjunction are the shapes the two answers have to take: a
blob is referenced if *anything* references it, so a domain left out of the
first answer is a domain whose attachments get collected; and one domain
holding a version is enough to make the reference set incomplete, so one yes
is the whole answer. The sweep that reads them is
[`attachments.md`](attachments.md); sync never learns what made a hash
referenced.
