---
id: ADR-0034
kind: decision
title: A note's attachments are a list on its record, not nodes in its document
area: system
status: accepted
built: full
decided: 2026-09-10
revised: [2026-09-16]
rationale:
  - id: r1
    kind: empirical
    claim: >-
      Keep draws a note's attachments as a grid above the title and never
      interleaves them with body text. Inline nodes would make this app
      more expressive than the one it is measured against, which is a
      difference to justify rather than to acquire by accident.
    evidence: ../design-notes/2026-09-10-attachments-as-blobs.md
  - id: r2
    kind: logical
    claim: >-
      A field beside `document` leaves AppFlowy's model alone. No custom
      node builder, and `holdsContent` and the derived card preview go on
      meaning what they mean.
  - id: r3
    kind: logical
    claim: >-
      Deleting a note deletes the blobs it names, copying one seals them
      again, and a device keeping every attachment walks every note's
      list. Against a field each is one read; against a document it is a
      tree walk per note, on the device.
  - id: r4
    kind: logical
    claim: >-
      A note whose only content is an attachment is a note the user
      wrote. Content therefore stops meaning "title or body text" the day
      this field exists, wherever that question is asked.
  - id: r5
    kind: logical
    claim: >-
      A card's height is a declared function of its content
      (ADR-0031), and a device lays out the grid before fetching any blob
      bytes. Dimensions therefore have to be readable without the blob,
      which is what puts them on the note rather than inside it.
alternatives:
  - name: Inline AppFlowy image nodes, positioned in the text flow
    rejected_because: >-
      It buys placement Keep does not offer, and costs a custom node
      builder, a second meaning for `holdsContent` and the card preview,
      and a document walk per note wherever a note's attachments are
      listed.
  - name: A separate attachments record, keyed to the note
    rejected_because: >-
      ADR-0011 has one snapshot per note precisely so that two halves
      cannot arrive out of order. A second record would reintroduce the
      split it removed, for content that is small and changes with the
      note.
refines: [ADR-0014]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0034
binds:
  - frontend/lib/notes/domain/**
  - frontend/lib/notes/presentation/note_editor/**
  - core/crates/keepclone-core/src/image.rs
  - core/crates/keepclone-core/src/account/attachments.rs
  - core/doc/architecture/attachments.md
  - doc/architecture/records.md
---

# ADR-0034: A note's attachments are a list on its record, not nodes in its document

A note names the blobs it holds in a list on its own record, beside `title`
and `document`. **This is the payload's plaintext**, sealed whole under the
record envelope of [`doc/encryption.md`](../encryption.md) before it goes
anywhere:

```json
{
  "title": "...",
  "document": { "...": "AppFlowy Document.toJson()" },
  "attachments": [
    { "hash": "<ciphertext hash>", "mime": "image/jpeg",
      "width": 3024, "height": 4032 },
    { "hash": "<ciphertext hash>", "mime": "audio/mp4" }
  ]
}
```

**The dimensions are the image case, not every entry's.** They exist so the
list can reserve a card's space before fetching a byte (r5), which is a
question only about something drawn to a size: an `image/*` entry carries
both or the record is refused, and an entry of another kind is well-formed
without them. That is what lets a later kind — a voice memo — land without a
generation bump, and under
[ADR-0026](0026-payload-format-versioning.md) a bump is forever.

**A malformed entry is refused, not skipped.** An entry with no hash, an
address that is not 64 lowercase hex, no `mime`, or an image missing either
dimension holds the whole record under
[ADR-0024](0024-unapplicable-records-are-quarantined.md). Dropping the
entry instead would make it a reference that vanished: the next edit written
from this device would take the picture off the note for every device,
without anybody having removed it. A held record is reversible; a picture
gone from a note is not visibly so.

The blobs themselves are stored and addressed by
[ADR-0014](0014-attachments-as-content-addressed-blobs.md). This record
answers the other half: where the *note* points at one.

## None of this is on the wire

What crosses it is the envelope — `{"v", "enc", "wrapped_keys", "nonce",
"data"}` — with the whole payload above sealed inside `data`. `mime`,
`width` and `height` are as private as `title` is, and the server learns a
byte count and nothing else ([ADR-0001](0001-server-never-reads-note-content.md),
[ADR-0005](0005-end-to-end-encryption-is-always-on.md)).

They are authenticated as well as hidden: the record id is bound as
additional authenticated data, so a host can neither read the dimensions
nor change them. The blob's content hash is not what protects this field —
the note's own seal is, exactly as it is for every other field on the
record.

## Why the metadata is not inside the blob

Hashing the dimensions into the blob, so that one address covered
everything, is the tidier shape and it was rejected on a concrete cost.

[ADR-0031](0031-a-card-from-the-core-a-layout-per-shell.md) makes a card's
height a declared function of its content, predicted before the card is
built, and its test asserts the prediction matches the laid-out height
*exactly* — a tolerance there was considered and refused. A device lays out
the grid before the bytes are there — on a sibling that has a note and not
yet its pictures, on a first sync, and on the web, which fetches on demand.
Dimensions inside the blob would be unreachable until the download, and the
list would have nothing to reserve space with.

What that costs is a single source of truth: the note could disagree with
the blob. Only a buggy client can cause that — the host cannot, per the
section above — and the first download is where the true dimensions arrive
and the disagreement ends.

## Why not inside the document

The obvious alternative is an AppFlowy node in the text flow, which is what
a rich-text editor is for. Three things argue against it, and the third is
the one that would be expensive to undo.

**Keep does not do it.** Attachments are a grid above the title, and they
stay there whatever the body says. Building placement Keep does not offer
is not neutral: it is a product claim, and this app is measured against
Keep's behaviour.

**AppFlowy stays as it is.** An inline node needs a builder, a
serialisation, and a decision about what happens when the surrounding block
is split or merged. A field needs none of that.
[ADR-0006](0006-appflowy-editor-stays.md) keeps the editor because
replacing it is expensive; the corollary is not to grow custom node types
without cause.

**The client reads this field on every note.** Deleting a note deletes the
blobs it names, a copy seals them again, and a device keeping every
attachment of the account walks every note's list
([ADR-0014](0014-attachments-as-content-addressed-blobs.md)). As a field
that is one read per note. Inside the document it is a tree walk per note,
on a phone.

## Why not its own record

[ADR-0011](0011-one-snapshot-per-note.md) put the note and its document in
one payload so that two halves could not arrive out of order or fork
independently. Attachments are small, they change when the note changes,
and splitting them out would reintroduce exactly that.

## What this changes about "empty"

A note holds content today if it has a title or text in its body. A
photograph is content, so a note carrying one attachment and nothing else
is not empty — it is announced to the account, and closing the editor that
created it does not discard it.

That sentence is the whole of the consequence, and it reaches further than
it looks: the rule is asked wherever a new note is discarded, wherever a
card decides what to draw, and wherever a preview is derived.

## Relations

It refines [ADR-0011](0011-one-snapshot-per-note.md), whose one-payload
decision is the reason a separate attachments record was rejected, and
[ADR-0014](0014-attachments-as-content-addressed-blobs.md), whose deletion,
copying and full copy all read this field on every note.

The field and its refusals are built (`F078`). A note's pictures are a
collage above its title on the card and in the editor, laid out from the
dimensions on the record and never from a byte
([`frontend/doc/architecture/attachment-grid.md`](../../frontend/doc/architecture/attachment-grid.md)),
and a picture reaches a note from the editor's add sheet.

**It grew inside payload generation 1, and nothing was bumped.** The
question this record left open — whether an older reader seeing the field
needs a generation under
[ADR-0026](0026-payload-format-versioning.md) — is answered on the ground
`rank` took: nothing had shipped, so there is no absent-field generation to
grandfather and a payload without `attachments` is an ordinary note with
none rather than an older one
([`doc/architecture/records.md`](../architecture/records.md)).

The worry that argued the other way — that a reader which round-trips a
note would drop attachments a newer device attached — was written before
the round-trip rule was built, and it does not hold: ADR-0026 §3 makes an
editing reader preserve the top-level fields it does not know, through
`RecordHandler.payloadFields` and `RecordGateway.unknownFieldsIn`, so the
field would survive read-edit-write even against production data.

## Revisions

- **2026-09-16** — The edge to [ADR-0011](0011-one-snapshot-per-note.md) is dropped with that
  record's supersession by
  [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md); the
  one-payload reason a separate attachments record was rejected holds
  there as it did here, and ADR-0040 carries the edge to this record.

- **2026-09-16** — [ADR-0040](0040-notes-sync-as-encrypted-deltas-and-checkpoints.md)
  keeps the field's place and changes its type: the list becomes an
  add-wins set in the document's metadata, still outside the text and
  still not on the wire in the clear.
