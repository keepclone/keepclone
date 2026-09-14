# notes — the app, as a user would name it

The largest slice, and the only one with a real domain: notes and their
documents, labels, the editor, the list, the search and the trash.

```text
data/                  six repositories and the seven tables they own, plus
                       the device's camera and gallery behind a port
domain/                NoteService, LabelService, two record handlers, and
                       what a picked picture has to be to go on a note
presentation/conflict_review/  the two sides of a copy, and the three
                       ways out of it
presentation/labels/   the label screen and the inline picker
presentation/note_editor/   the editor screen, its bottom bar and markup row
presentation/notes_list/    the list, its masonry, its cards and the drawer
presentation/attachments/   the collage a note's pictures draw as, on a card
                       and in the editor, and the viewer a tile opens
presentation/preview/  what a card draws for a note's text, and how tall
                       it comes to
presentation/search/   the search field over the list
presentation/trash/    the trash screen and its window banner
```

## Two domains, one record

A note and its document are separate locally — the note is the row, the
document is the AppFlowy body
([`editor.md`](../../architecture/editor.md)) — and they travel as one
record ([ADR-0011](../../../../doc/adr/0011-one-snapshot-per-note.md)). So
`NoteService` covers both: no caller wants one without the other, and there
is nothing for a second service to own.

`LabelService` holds `NoteService`, once and one way. Purging a label strips
its id from every note carrying it, which is a note write, so it calls
`NoteService.touch` inside the transaction the purge opens — and the note
domain decides what a touched note owes the account. Open-coding that in the
labels domain meant re-deciding it, and getting it wrong: `note_labels` has
no foreign key, so a row can name a note that no longer exists.

## What a note holds

A note owns its text, its labels and the blobs it points at. The last of
those is a list of references on the record
([ADR-0034](../../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md))
over a `note_attachments` relation locally. `NoteService.attach` puts a
reference on a note and `detach` takes one off; the bytes belong to sync's
blob pipeline ([`attachments.md`](../../architecture/attachments.md)).

**Taking a picture off deletes it, and which blobs go is this slice's
decision.** An attachment belongs to one note
([ADR-0014](../../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)
§4-§5), so the entry `detach` drops is the last one naming its blob. The same
holds for keep mine dropping a picture only the original had, and for a note
leaving the device. Each queues the blob's delete in the transaction that
drops the entry (`NoteService._deleteDropped`, through
`BlobStore.queueDelete`), and sync's record flush then removes the bytes and
tells the account
([`attachments.md`](../../architecture/attachments.md#deleting-is-an-act)).
Applying a version from the account deletes nothing.

**Where a picture comes in is this slice's too.** The camera and the gallery
sit behind `NoteImageSource`, with `image_picker` named in one adapter and
nowhere else, and `AttachableImage` is what judges a picked picture — size,
type, dimensions — before a byte is sealed
([`attachments.md`](../../architecture/attachments.md), "Where the bytes
come in"). Sync asks this slice which
addresses a note names — before uploading one, before signing out, and before
freeing a confirmed blob, through `NoteRecordHandler.addressesNamedAmong` —
and which hashes a queued note names, before the launch drops a pending blob,
through `NoteRecordHandler.blobsIn`; it never reads the field itself.
**Named means a note row, trashed notes included, or a held version**
(`NoteService.namedAmong`): a held version is what the note becomes once its
editor closes, so a picture only it names is uploaded, downloaded and kept.
The delete rule does not hear held versions — applying one deletes nothing —
and reads `NoteRepository.namedAmong` instead. Every address a note names,
most recently updated note first, is `NoteRecordHandler.addressesNamed`, which
is the order a device keeping every attachment downloads them in.

**A photograph is content.** `holdsContent` asks for a title, body text *or*
an attachment, which is what keeps a note whose only content is a picture
from being discarded when the editor that created it closes.

**This slice draws them too.** A note's pictures are a collage above its
title, on the card and in the editor alike
([`attachment-grid.md`](../../architecture/attachment-grid.md)). It lays out
from the dimensions on the record and never from a byte, which is what keeps a
card measurable before it is built; `BlobImage` is the one place a screen here
calls `BlobService.open`, and a tile in the editor opens a viewer whose bar
calls `detach` and nothing else, after asking "Delete this image?". The bytes
stay sync's throughout; which of them go is decided here.

## Where its rules live

The list computes its own layout
([ADR-0031](../../../../doc/adr/0031-the-notes-list-computes-its-own-layout.md),
[`notes-list.md`](../../architecture/notes-list.md)), labels are entities
compared through `LabelIndex`
([`labels.md`](../../architecture/labels.md)), order is a rank string
([ADR-0015](../../../../doc/adr/0015-ordering-via-rank-strings.md)), and
trashing is a state with a retention window rather than a delete
([`trash.md`](../../architecture/trash.md)), and a copy nobody asked for
carries a cause on the record from which its marking is derived
([`conflict-review.md`](../../architecture/conflict-review.md)).

## What a change here obliges

**A change and the promise to sync it commit together**
([ADR-0016](../../../../doc/adr/0016-snapshot-cadence-and-retention.md)).
That is why exactly one kind of class opens transactions here — the service
— and the same kind says a record is owed. A repository that writes without
its service is an edit that silently never syncs.

**The golden-path check drives this slice end to end** on a device, and it
is the one check nothing fails when it goes stale.
