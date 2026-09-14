# What draws a note's attachments

A note's pictures are a collage above its title, on the card and in the
editor alike. The bytes come from sync's blob pipeline
([`attachments.md`](attachments.md)); everything on this page is the half
a user sees.

Everything here lives under `lib/notes/presentation/attachments/`.

| Piece | What it is | Where it is tested |
|---|---|---|
| `attachment_grid_plan.dart` | which pictures pack into which rows, the box each one fills, and how tall the whole of it comes to | `attachment_grid_plan_test.dart`, `note_card_metrics_test.dart` |
| `attachment_grid_view.dart` | those boxes, drawn — and nothing measured | `attachment_grid_view_test.dart` |
| `attachment_tile.dart` | one picture, the two things a tile shows when there is no picture, and the mark while it is not on the server | `attachment_grid_view_test.dart`, `note_card_metrics_test.dart` |
| `blob_image.dart` | an `ImageProvider` over `BlobService.open`, keyed on the blob's address | `attachment_grid_view_test.dart` |
| `attachment_watch.dart` | what a drawn picture watches beside its bytes — the pending set, and arrivals — and the widget that loads again when its bytes arrive | `attachment_grid_view_test.dart` |
| `upload_badge.dart` | the "not uploaded yet" mark in a tile's corner | `attachment_grid_view_test.dart`, `attachment_viewer_test.dart`, `notes_list_screen_test.dart` |
| `attachment_viewer.dart` | the full-screen route a tile in the editor opens, and the bar that deletes one | `attachment_viewer_test.dart` |

## The collage is Keep's rule, and it is one rule for both surfaces

Observed on a real note rather than inferred.

- **At most three images to a row.** Every image in a row is drawn at one
  common height, and the row is then fitted to the width available to it.
- **Newest first.** An image joins the current row from the right, and a full
  row pushes a new row in above it. Four images added in order draw as
  `[[4], [3, 2, 1]]`.
- **Nothing is clamped and nothing is cropped.** A row is exactly what its
  aspects make it: one tall screenshot spans the width at its full height and
  makes a very tall card, and three panoramas make a hairline.

The order is the record's own order read backwards in rows of three, which is
the whole of "joining from the right":

```text
record order   1 2 3 4 5 6 7
chunked        [1 2 3] [4 5 6] [7]
each reversed  [3 2 1] [6 5 4] [7]
rows reversed  [7] [6 5 4] [3 2 1]
```

**The record's own order is never touched.** `attachmentsOf` orders by
`position` and stores it that way, because that order is the user's; a query
that sorted for the collage would rearrange somebody's photographs.

**The only difference between the two surfaces is how much they draw.** A
card takes the first two rows — six pictures — and says nothing at all about
the rest: no "+n", which is Keep's own answer. The editor draws every row, so
a note of twenty pictures is a tall header rather than a truncated one.

### The arithmetic

For a row of aspects `a_1..a_n` where `a = width / height`:

```text
available = rowWidth - gap * (n - 1)
h         = available / sum(a)
w_i       = available * a_i / sum(a)
```

`w_i / h == a_i` by construction, so the packing crops nothing. The common
height every row starts from cancels in the fit, which is why it is never
computed.

**The last tile takes what is left of the row rather than its own share.**
The shares are doubles, and a row that summed past the width it was given
overflows by a fraction of a pixel — a stripe on screen, and nothing a reader
would connect to a division.

## Why every tile is a `SizedBox`

ADR-0031 makes a card's height a declared function of its content, predicted
before the card is built and asserted against the laid-out height **exactly**;
a tolerance was considered and refused. A collage's heights come out of
doubles divided by an aspect sum, so the widget cannot be allowed to re-derive
them.

Anything that lets the framework divide the space computes its own numbers and
misses by fractions: `Expanded` and `Flexible` divide by integer flex factors,
`AspectRatio` and `FittedBox` let a tile decide its own box from a constraint,
and `GridView` and `Wrap` lay out as they build — which is the thing the notes
list does not do and cannot start doing inside a card. So `AttachmentGridPlan`
works the boxes out once and `AttachmentGridView` draws them, measuring
nothing. It is the same shape `NotePreviewPlan` and `NotePreviewView` are
([`notes-list.md`](notes-list.md)).

The rows are stacked in the order a `Column` stacks them rather than summed
and then offset by `gap * (rows - 1)`: the two group the same doubles
differently, and the prediction is asserted exactly.

## It lays out from the record, never from a byte

`width` and `height` are on the note's own attachment entry rather than inside
the blob ([ADR-0034](../../../doc/adr/0034-attachments-are-a-list-on-the-note-record.md)),
which is what lets a card reserve the space before anything is fetched. Bytes
arrive when the transfer pass gets to them — after the notes, newest note
first — or when a tile asks for one it is about to draw, and are asked for
again when the account had nothing there yet
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md)),
so on a first sync most tiles are drawing nothing yet — and each of them is
already occupying exactly the box its picture will fill, including a note
that reached this device before its picture reached the account.

**Reading the true size off the decoded image would be wrong twice**: it
arrives after the download, which a first sync makes minutes away, and it
would make the card's height depend on a byte. The record's dimensions are
what lays out; the decoded image only fills the box it was given, with
`BoxFit.cover` so that a record whose dimensions disagree with its own bytes
crops rather than distorts.

## The states of a tile

| State | What it draws |
|---|---|
| the bytes are here, or arrive | the picture, filling the box |
| not fetched yet, in flight, or nobody is signed in | a flat placeholder, in the same box |
| `BlobNotYetStored`: the account holds nothing there yet | the same placeholder, and the picture once a transfer pass fetches it |
| `DecryptionFailure`: no key here opens it, an epoch this keyring does not hold yet included | the same placeholder |
| `BlobDeleted`, until the list leaves it out | the same placeholder |
| `BlobAddressMismatch`, `BlobEnvelopeException` | a broken glyph, in the same box |
| the account has said it is deleted | no tile: the collage is packed without it |

**`BlobNotYetStored` is on the hopeful side** because a note goes out before
its bytes: the device that attached the picture uploads it on a pass of its
own, and the address is asked for again until it arrives
([`attachments.md`](attachments.md#fetching-one-back)). **`DecryptionFailure`
is there too** because a keyring arriving later opens bytes this device
already holds, and the account is entitled to them; it is not downloaded
again, since bytes that hash are kept whether or not they open.
`BlobAddressMismatch` is on the other side because the server handed back
bytes that are not the ones the note named; it is logged severe where it is
drawn, since it is a server or a build being wrong rather than an account
missing something. Bytes that are not a
blob this build reads are the same. The glyph is labelled "This image cannot
be displayed", and says nothing about where the picture went.

The box is the same in every row of that table but the last, which is the
property the whole page rests on: **a card is exactly as tall before the bytes
arrive as after**, and the list's prediction never hears about a download.

**A deleted picture is left out, never measured and then hidden.** Once
`BlobService.open` is told `blob_deleted`, the answer is remembered and the
notes read models drop the entry and emit again
([`attachments.md`](attachments.md#a-drawn-attachment-list-is-not-the-notes-list)),
so the plan is packed from the shorter list and the prediction stays exact —
the card is simply a different card now. That is the one way a card grows
shorter without an edit arriving: on a device that never had the picture's
bytes and asks for them after another device deleted it
([ADR-0014](../../../doc/adr/0014-attachments-as-content-addressed-blobs.md),
"What a device draws"). **No glyph and no "removed" mark** stands in: it would
tell the user about something they did not do here, and the edit that removed
the picture is on its way. A device that already holds the bytes draws the
picture until that edit arrives.

### A failed image load is never retried, not even by a new widget

```yaml
trap:
  binds:
    - frontend/lib/notes/presentation/attachments/**
```

Flutter's `ImageCache` listens to a load for its first frame and has no
error listener, so a load that fails stays in its pending map for as long as
the process runs. `putIfAbsent` checks that map first: a rebuild, a remount
after scrolling away, and another screen resolving the same key are all
handed the same failed stream, and nothing ever calls `BlobService.open`
again. Re-announcing the arrival and rebuilding redraws the grey box.

**So a tile that hears its bytes arrived evicts the key before it loads
again** (`RedrawnOnArrival`, in `attachment_watch.dart`), and keys the
`Image` afresh so its state resolves the provider instead of keeping the
stream it has. `BlobStore.arrivals` is what it listens to; the transfer pass
is what announces
([`attachments.md`](attachments.md#fetching-one-back)). The box does not
move, so the card's prediction is still exact before and after, which
`note_card_metrics_test.dart` asserts.

## The mark while a picture is not on the server

On the device that attached a picture, its tile wears a small cloud with an
arrow on a dark translucent circle in the bottom-right corner, **for as long
as the server has not confirmed the bytes, and nothing once it has** — on the
card, in the editor's grid and in the viewer, where the page's own corner is
the tile's. An upload goes in one piece, so there is no progress to show.

**A full account changes what the cloud says, not how it looks**: its name
becomes "Not uploaded yet, waiting for space". The account's state is the
sync icon's to say loudly, and a grid of pictures all turning red would shout
what one icon already says. **A picture the server refused as too large wears
a red "!" instead**, in the same corner and at the same size, named "Too
large to upload" — in the theme's error colours, because it is an error
before it is an overlay ([`attachments.md`](attachments.md#a-full-account-and-a-picture-too-large)).
Too large wins over a full account: a picture refused whatever the account
holds is not waiting for space. `UploadStateBuilder` derives the one state
from the three values a tile watches, nesting their builders rather than
merging them in `build`, where a new merged listenable per frame would start
each value's query over.

**The viewer says in words what the mark says in a glyph**, in a caption at
the foot of the page that leaves the corner to the mark: "Waiting for space
on your account." while full, and "Too large for this server. Delete it from
the note." for a refused picture, whose remedy is the viewer's own Delete. A
picture merely on its way says nothing more than its mark.

**It is an overlay and never a size.** It sits in a `Stack` inside the box the
plan gave the tile, and a tile whose shorter side is under 32 pixels wears
none, since a row of panoramas is a few pixels tall and the mark would cover
the picture it describes. Its colours are not the theme's: it stands on a
photograph, whatever the brightness.

It reads `SyncModule.pendingUploads`, `tooLargeUploads` and `accountFull`,
the first two values that follow the `blobs` rows **only while something
listens**: every tile reads one
query's answer, and the query ends with the last tile that drew it. A drift
stream kept for the module's lifetime would outlive the pump every widget
test's teardown fires the stream's cleanup timer with, and closing the
database waits for that timer. The mark carries its accessible name as a
node of its own, so a tile that opens the viewer keeps "Open image" as its
name.

An entry that is not a picture is drawn in the collage **not at all**. What a
card says instead is one round play icon at the head of its label strip — one
icon whatever the count, answering no tap, and the strip is drawn for the icon
alone on a note carrying no labels. What playing one looks like is `F073`.

## One decode, keyed on the address

`BlobImage` is an `ImageProvider<String>` whose key is the blob's ciphertext
hash, so Flutter's own `ImageCache` dedups the decoded frame across the card,
the editor and the viewer.

**Keying on the hash alone is safe.** An address is SHA-256 over bytes sealed
under a per-blob random content key, so two accounts sharing an address means
they hold byte-identical sealed blobs — the same blob.

**There is no cache of this feature's own.** The image cache already dedups by
key across every screen, and the bytes underneath are the blob store's, which
keeps every picture a note names and lets go only of what none does.

**The pipeline is read where it is used and never captured.** `BlobService`
belongs to one session and is rebuilt when that changes, so a provider holding
one would go on asking the previous account's keys for bytes and draw
placeholders that never resolve. Every caller hands `BlobImage` a closure over
`SyncModule`, and the service is asked at the moment the load runs.

## What a tap does, on each surface

**On a card, nothing.** `F050` took the controls off a card: a tap anywhere on
one opens the note, and a tile that opened a viewer instead would be a second
destination on a surface that has one. The play icon answers no tap either.

**In the editor, a tile opens the viewer** — full screen, swipeable across the
note's pictures in the order the collage drew them, with a bar that deletes
the one on screen. No zoom, no share, no save.

A picture that opens a screen is a control however it is drawn, so a tappable
tile publishes `Semantics(button: true, label: 'Open image')` and
`button_names_test.dart` walks the viewer like every other screen.

**Deleting asks first**: "Delete this image?", with Cancel and Delete, and no
undo afterwards — what Keep asks, and for the reason Keep asks it, since the
blob goes on this device and on the account
([`attachments.md`](attachments.md#deleting-is-an-act)). Dismissing the
dialog is Cancel. The picture the question is about is the one on screen when
the bar was tapped. Once confirmed, the viewer calls `NoteService.detach` and
nothing else; the shorter list arrives back through the editor's attachment
watch, which is what empties the grid underneath and closes the viewer when
the last picture goes. **A note that refuses edits offers no deletion** — the
trash, and a record the account cannot take.

## How the list gets the pictures to a card

`NoteListItem` carries them, beside the preview: a card draws them, and its
height has to be knowable before it is built, so a stream per card is not an
option.

The list query joins `note_attachments` alongside the label join, which means
the two **cross-product** — three labels and four pictures are twelve rows for
one note. `_groupRows` collapses both: labels into a set, attachments into a
map keyed by `position`, which is unique per note. Without that a note would
draw each of its pictures once per label.

The editor's own `watchNote` is deliberately **not** given the join, for the
reason it has no document join either: a watch that re-runs per keystroke for
a column it never reads. It gets `NoteService.watchAttachments` instead.

## The collage is not in the document

AppFlowy is untouched by all of this: no custom node builder and no change to
`noteBlockComponentBuilders`. ADR-0034 keeps attachments out of the document
and puts the grid above the title, which is where Keep renders it — inline
placement would be a product claim rather than a neutral choice, and it is
also what leaves `holdsContent` and `NotePreview` meaning what they mean.

## The trash draws none of this

`TrashedNoteCard` is a fixed 220-pixel tile with its own preview bounds, not
the masonry ([`trash.md`](trash.md)). A collage in it is a redesign of that
tile rather than a reuse of this work; having the trash reuse the ordinary
card would carry it for free.
