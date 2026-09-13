# The outbox gate

One seam between the pull and the push decides whether a queued row may
leave. The rows it reads are [`outbox.md`](outbox.md); the pass that runs it
is [`sync-engine.md`](sync-engine.md).

**Pull before push is not enough on its own**, which is why the push path
gates its own rows
([ADR-0027](../../../doc/adr/0027-fork-detection-and-resolution.md)). A queued
row is a payload frozen at flush time; a pull landing afterwards updates the
domain tables and leaves that row exactly as it was. So every row records
`parentChangeId` — the change id of the version its edit started from,
mirrored into the payload for siblings — and every applied or acked version
updates `record_heads`. A row whose parent is neither one of this device's
own queued change ids nor the record's head is a fork, and
`RecordGateway.resolveFork` hands it to the domain that owns its kind.

**Resolution is per record, and that is the part worth reading twice.** An
offline stretch leaves a *chain* of rows for one note, each following the
one before it, so only the chain's first row is a fork by the rule above —
and pushing the rest would put the local branch on the account's note
regardless. The gate therefore holds the whole branch together and hands the
domain its newest payload. For notes that payload becomes a conflict copy: a
new record, a root, carrying `forkedFrom` and a `copy_cause` of
`edited_in_two_places`, queued in the branch's place. The merged kinds
re-assemble instead — their apply already merged the account's entries in, so
a fresh payload *is* the resolution — and settings pushes as it stands.

**The domain prepares that payload before the transaction, and the
transaction resolves what it prepared.** `RecordGateway.prepareFork` is asked
first, outside the transaction that resolves the branch and drops its rows;
a note seals there the pictures its copy keeps beside the note, up to 10 MiB
each, which that transaction must not wait for. Every other kind hands the
payload back unchanged
([`attachments.md`](attachments.md#a-copy-gets-pictures-of-its-own)).

**The copy keeps the title the user wrote.** It used to be rewritten to
`Conflicted copy: …`, which was the only marking there was; the marking is a
field on the record now, so the app never edits words the user typed and the
rejoin case can say what it actually is — `deleted_elsewhere`, where the
record the edit came from is purged and nothing conflicts with the copy at
all. What the two notes look like from there, and the three ways out, are
[`conflict-review.md`](conflict-review.md).

**One notice covers every copy this device makes without asking.**
`NoteService.copyNotices` carries a `NoteCopyNotice`: which cause — a note
edited in two places, or notes restored after the account deleted them while
this device was signed out — and the copies it produced. The notes list shows
it as a `SnackBar`, offering "Review" only when there is a single copy to
review, and it counts rather than repeating itself, because a rejoining
device settles every note it owes in one pass.

**Every one of those checks is the same seam now**: `SyncEngine._gate`, run
between the pull and the push, which reads the whole outbox and answers per
record with one of six reasons or with nothing
([ADR-0028](../../../doc/adr/0028-outbox-gate.md)) —

- `frozen-by-quarantine`, from the quarantine ledger: the record has a
  version this device could not read. A queued snapshot was assembled from
  domain tables that provably exclude it, so pushing it overwrites content
  this device knows about
  ([ADR-0024](../../../doc/adr/0024-unapplicable-records-are-quarantined.md)
  §2).
- `frozen-by-owning-domain`, from the domain that owns the kind
  (`RecordGateway.isFrozen` → `RecordHandler.isFrozen`, a virtual
  defaulting to false): it is holding a version it read perfectly well.
  Today that is a note whose editor had an unassembled edit when a version
  arrived, until that hold is released
  ([ADR-0030](../../../doc/adr/0030-versions-arriving-under-a-live-editor.md)).
- `needs-a-newer-writer`, from `applied_record_formats`: the record's newest
  version asked for a writer this build is not
  ([ADR-0026](../../../doc/adr/0026-payload-format-versioning.md)).
- `conflict`, which has **two sources and one meaning**. This device's own
  comparison, from the fork rule above; and the server's, when a push named
  the version it was superseding and another writer had moved the record
  since — `record_version_moved` on the wire
  ([`wire-contract.md`](../../../doc/architecture/wire-contract.md)).
  The second is the first arriving from the other direction — the gate read
  the head, and the push after it is a second round trip — so it is the same
  hold and the same resolution, not a sixth reason. Written down *before*
  the domain is asked to resolve it, so a resolution that fails leaves a row
  saying why it stayed rather than one that looks queued and is silently
  re-examined every five seconds.
- `rejected-permanently`, from the server: the rows a push's `rejected` list
  named, or — from a server that refuses the whole request rather than
  answering per record — the batch that provoked it. Every server reason but
  `record_version_moved` lands here; that one names where the record is
  rather than anything about the bytes, and the next pass clears it.
- `blobs-not-yet-stored`, from the pending-upload set: the record names a
  blob this device has sealed and the server has not confirmed, so a sibling
  receiving it could not fetch what it points at
  ([ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md)).
  Which hashes a record names is asked of the domain that owns it
  (`RecordGateway.blobsIn` → `RecordHandler.blobsIn`, a virtual defaulting
  to the empty set), never read off the payload here — the note's field is
  not something sync understands generically
  ([ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)).
  **Last in the precedence**, after the fork check, because every reason
  above it is something this device cannot resolve on its own and this one
  resolves itself: the blob delivery runs between the pull and the push, so
  an online pass uploads the bytes and releases the row in the same flush.
  A record that is both forked and waiting on bytes reports the fork.

All but one are recomputed on every pass, so nothing has to remember that a
hold cleared. `rejected-permanently` is the exception, and its two ways out
are the supersede rule (a newer version of the record is delivered, which
makes the held row redundant, since a snapshot is the whole record) and
`SyncModule.retryHeldRecord`, which drops the record's held rows and marks
it dirty so the next flush assembles it again from the domain tables.
`SyncModule.heldOutboxDepth` and `heldOutboxRows` are the read paths the
sync status is built on ([`sync-status.md`](sync-status.md)); like the
quarantine's, the detail type has no field that could carry a payload.

**The first two freeze the record the same way and are not the same fact**,
which is why one word became two. The gate asks the quarantine first and
the domain only if it has not answered, so a record that is both broken and
open in an editor records the quarantine — the remedy outranks the
reassurance.

**Two of the six are not faults**, and both are filtered out of everything
the shell derives ([`sync-status.md`](sync-status.md)), leaving their rows
where they belong — inside the pending count, as edits that are waiting.
`frozen-by-owning-domain` is the user typing, and `blobs-not-yet-stored` is
the user attaching a photograph; neither is anything gone wrong, and a
surface that coloured for them would turn both into error states. The
editor's own strip is the one place either is worded, because it is the one
surface that reads the whole of `held`.

**The pending set is read once per pass, and its emptiness is
load-bearing.** With no upload outstanding, no queued payload is decoded at
all — `_gate` asks `BlobStore.pendingUploads` before it asks anything about
a record. A note payload is capped at a megabyte and the gate runs on every
five-second tick, so a version that decoded first and compared afterwards
would pass every test and cost a phone its battery. For the same reason the
read is total: a queued row whose payload cannot be decoded names no blobs
and goes to the server, rather than stopping the flush for every record that
is fine.

**The domain hold stays where it is.** The table
(`notes/data/held_note_versions_table.dart`), the write
(`NoteService.holdIfEditing`) and the release (`NoteService.endSession`)
are the notes slice's; sync stores none of it and asks a yes/no question
through [ADR-0023](../../../doc/adr/0023-records-route-to-their-domain.md)'s
routing seam, at gate time rather than by subscription, because the gate is
about to send bytes and needs an answer true at that instant.
