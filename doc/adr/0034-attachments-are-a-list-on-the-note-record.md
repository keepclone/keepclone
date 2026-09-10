---
id: ADR-0034
kind: decision
title: A note's attachments are a list on its record, not nodes in its document
area: system
status: accepted
built: none
decided: 2026-09-10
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
      Orphan collection asks "which hashes does this note reference" of
      every note in the account. Against a field that is one read; against
      a document it is a tree walk per note, on the device, every sweep.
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
      and a document walk per note in every orphan sweep.
  - name: A separate attachments record, keyed to the note
    rejected_because: >-
      ADR-0011 has one snapshot per note precisely so that two halves
      cannot arrive out of order. A second record would reintroduce the
      split it removed, for content that is small and changes with the
      note.
refines: [ADR-0011, ADR-0014]
# Reverse edges are derived, never written:
#   cairn adr graph ADR-0034
binds:
  - frontend/lib/notes/domain/**
  - frontend/lib/notes/presentation/note_editor/**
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
      "width": 3024, "height": 4032 }
  ]
}
```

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

[ADR-0031](0031-the-notes-list-computes-its-own-layout.md) makes a card's
height a declared function of its content, predicted before the card is
built, and its test asserts the prediction matches the laid-out height
*exactly* — a tolerance there was considered and refused. A device lays out
the grid before fetching any blob bytes, because fetching them lazily is
the point. Dimensions inside the blob would be unreachable until after the
download that laziness exists to avoid, and the list would have nothing to
reserve space with.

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

**Orphan collection reads this field on every note.** ADR-0014 leaves the
client to identify which blobs nothing references, which means enumerating
the reference set across the whole account. As a field that is one read per
note. Inside the document it is a tree walk per note, every sweep, on a
phone. The collection design ADR-0014 now carries assumes the cheap form.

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
[ADR-0014](0014-attachments-as-content-addressed-blobs.md), whose
collection design rests on this field being cheap to read.

Nothing here is built. The field lands with `F070`, and whether an older
reader seeing it needs a payload format generation under
[ADR-0026](0026-payload-format-versioning.md) is that task's to settle: a
reader that ignores the field loses only the images, but one that
round-trips a note would drop attachments a newer device attached.
