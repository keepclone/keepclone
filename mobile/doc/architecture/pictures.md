# A note's pictures

The collage on a card and above the editor's title, the tile and its
mark, the viewer, and the picker that brings a picture in. The core
holds the pictures end to end — sealed, stored, transferred, freed
(`core/doc/architecture/attachments.md`); this page is the shell's
half. Everything named here is under `lib/notes/pictures/`
([`slices/pictures`](../slices/pictures/pictures.md)).

```text
CD  the slice, and who draws it

 pictures ─────────────────────────────── core (lib/core/**)
   picking/  PicturePicker (port) ─┐
             DevicePicturePicker ──┴─ image_picker, a bounded copy
             measurePicture           the header, no frame
   attachPictures(...)                the loop, and the one sentence
   AttachmentBoxPlan                  the packing, card and editor
   BlobImage                          ImageProvider<String>, key = hash
   PictureArrivals                    AttachmentsArrived{hashes}
   PictureSource                      core, arrivals, StatusPresence
   PictureMarkBuilder, DeliveryBadge, DeliveryCaption
   AttachmentGrid, AttachmentTile, AttachmentViewer
       │ StatusPresence (core's port, which SyncPresence implements)
       ▲                          ▲
     editor                      list
  the collage above the title,   a tile in each box the
  the add sheet's two rows,      card reserved, and the
  AttachPicture, RemoveAttachment  PictureSource over them
```

## Bringing a picture in

The add sheet's *Take photo* and *Add image* ask the `PicturePicker`
port; `DevicePicturePicker` is the only implementation and the only
file naming `image_picker`. Android's Photo Picker hands a picture over
without a storage permission and the camera is the camera app's own
intent, so **no `<uses-permission>` is declared** — declaring the camera
permission is what turns that intent into a runtime dialog.

Each picture is **measured before the core is asked**: the header, read
through `ui.ImageDescriptor.encoded`, decoding no frame. The bytes go
over with their `width`, `height` and the picker's declared `mime` as
plain data in `Operation.attachPicture`, and the core enforces both caps
from those numbers and sniffs the type itself. No callback crosses the
bridge. A picture the decoder cannot read is refused here, before any
command: *"That picture is in a format this app cannot show."*

A pick of several is attached **one by one, each in its own `try`**, and
answered with one sentence (`attach_pictures.dart`): the reason is named
only when every refusal was the same one — "too large to attach" for
either cap, "in a format this app cannot show" for the decoder or the
core reading no picture — and otherwise *"n pictures could not be
attached."* One refusal never costs the others. A picture the note no
longer takes — trashed, gone or closed while the pick was out — is the
attach's one expected throw, `NoteTakesNoPictures`: not counted, not
said and not logged, because the sentence that ended the note is the
one to keep.

**A pick holds the editor's way out until it has answered in full**,
and a bar under the app bar shows while it does: `image_picker`'s
resize after the system picker closes can take seconds, and back
pressed then, or between two attaches, waits for every picture to go
on before the route pops. The sentence about what did not go on is
said through the messenger taken before the pick, so it lands on
whatever screen is up by then. The editor's page says why
([Back waits for the pick the person made](editor.md#back-waits-for-the-pick-the-person-made)).

An attach is no undo step: the core writes it outside undo, because
until the picture is uploaded its bytes are the only copy and an undo
would leave them named by no note (ADR-0014 §5, the core's
`document.md`). The editor's Undo takes back the typing around it and
leaves the picture; a wrong one goes from the viewer's Delete.

**A refusal that wrote nothing is answered, not reconciled.**
`OpenNoteEditor.attachPicture` hands the three picture refusals back to
the caller; a reconcile on them would be a round trip that changes
nothing and can rewrite a field. The session's own refusals —
`noteNotOpen`, `viewOutOfDate` — reconcile as they do everywhere.

### A photo's shape is the decoder's answer, not its header's

```yaml
trap:
  binds:
    - mobile/lib/notes/pictures/picking/device_picture_picker.dart
    - mobile/lib/notes/pictures/picking/measure_picture.dart
```

A phone stores most photos as the sensor saw them, on their side, with
an EXIF tag saying which way to turn them. **The picker does not turn
them**: asking `image_picker` for a bounded copy
(`maxWidth`/`maxHeight: 2560`, `imageQuality: 88`) re-encodes the
pixels as they were stored and copies the tag across
(`ImageResizer` in `image_picker_android`). What makes the measurement
true is that `ui.ImageDescriptor` applies the tag before it answers, as
Flutter does when it draws the picture: a JPEG stored six wide and two
tall under a quarter-turn tag measures two by six
(`measure_picture_test.dart` pins it).

So the width and height the core records are the picture as seen, on
every device that draws it. Measured any other way — reading the size
off the JPEG header, or dropping the descriptor for a parser of this
shell's own — an upright photo would be recorded transposed. That is not
a crash: the record carries the wrong shape, and every device lays the
note out wrong.

The bound does two other things. The re-encode turns a gallery HEIC —
which the core deliberately does not sniff — into a JPEG it does, and it
keeps a phone camera's photo under the core's byte cap, which is why
both cap refusals are proven by widget test rather than on a device: the
picker cannot produce them.

## The collage

`AttachmentBoxPlan` is the one packing, and it lays out **from the
record, never from a byte**: `CardAttachment.width`/`height` are the
only inputs, so a box is exactly the picture it will hold before the
bytes are here (ADR-0034). Keep's rule: at most three to a row, newest
first, nothing cropped. The card has room for two rows
(`NoteCardGeometry.attachmentGridRows`): it packs the newest six
pictures it can draw by the same rule, so only its top row can be
short, and only under six pictures; past six both rows are full, the
oldest pictures are left out and nothing says so. The editor draws
every row, so past six its top differs from the card's: seven draw
`[[7], [6, 5, 4], [3, 2, 1]]` in the editor and `[[7, 6, 5],
[4, 3, 2]]` on the card. Both draw the collage edge to edge
above the title — the card flush with its top and sides, clipped by
its rounded corners — and the text keeps its margin below: 16 dp in
the editor, the card's 12 dp padding on a card. The viewer swipes in
the editor's order (`picturesInCollageOrder`), read back from the plan
rather than packed a second way.

## A tile, and what it shows

Every tile is a `SizedBox` at the plan's size; what is inside never
moves it, so **a card is exactly as tall before a picture's bytes arrive
as after** and `NoteCardMetrics` never hears about a download.

| What the load answers | What the tile draws |
|---|---|
| the bytes | the picture, `BoxFit.cover` |
| nothing yet, in flight | a flat box on the note's rung (below) — never a spinner |
| `blobNotYetStored`, `pictureUnreadable`, offline, anything else | the same box |
| `blobDeleted` | the same box, logged nothing; the core drops the picture from the list |
| `blobAddressMismatch` | `Icons.broken_image_outlined`, "This image cannot be displayed", logged severe |
| the box, in the note, while `Status.stalledPictures` names the picture | the box with `Icons.refresh` over it; the tile is a button, "Image did not download, try again", and a tap tries the picture again |

**A picture whose download failed can be tried again from its tile**
(`ADR-0032`'s 2026-10-06 revision; Keep's tile offers the same). Failed
is the status's word: the core names the pictures whose download
stalled, the sync screen says the failure in words, and a tile reading
its own load's refusal could disagree with both, so it reads the
presence (`PictureSource.presence`) and nothing of its load. Only the
note's own tiles — the editor's, the ones with a tap — wear the glyph;
a card's collage stays inert, and a plain box, an ordinary short wait,
wears nothing. On such a tile a tap sends `TryPictureAgain`, which ends
that picture's wait in the core, then evicts the image and keys it
afresh, so the load asks the account at once, ahead of the schedule's
own retries; the plain box stands while that load is out, and the tile
settles on the picture, or on the glyph again when the try failed too.
A try the core refuses leaves the glyph and is logged. The glyph is
drawn as the broken one is, `onSurface` on a coloured note and
`onSurfaceVariant` on Default. An upload has no such glyph: "Not
uploaded yet" stays, and *Sync now* is its retry.

**A picture the server does not hold is a plain box that opens the
viewer** (RFC008). The server answering "not stored" is no stall, so
the tile wears no glyph, and a tap opens the viewer as on any picture;
the viewer draws its dark page and offers Delete, which takes the
picture off the note. That is the way out the sync screen's card names
for a picture whose device is gone (sync.md, "A picture not on this
device yet says why, and where it is"). The tile says nothing itself:
the same answer comes for a picture still on its way. And the tile
asks again when the note opens, though an earlier load failed (the
trap below), so a picture stored since is drawn before Delete can be
reached.

**A tile that is not a picture yet wears the note's rung.** On a
coloured note the box is the note's control fill, as the core hands it,
the one step ADR-0033 leaves over a coloured note, and the broken glyph
is `onSurface`, the pair the core's contrast test holds at 4.5:1 for
every swatch in both brightnesses (`onSurfaceVariant` there falls to
about 3.4:1, Fog in dark). On Default the box is the scheme's
`surfaceContainerHighest` and the glyph `onSurfaceVariant`. A grey
box on a coloured note would be a hole cut out of the colour; Keep
draws a loading tile in a shade of the note instead. A tile stands on
the note directly, so it stacks no third surface, and in the editor it
is a control: a tap opens the viewer.

The tile is **handed** that surface (`AttachmentTile.surface`, through
the editor's `NoteCollage` and `AttachmentGrid`, and the card's
`ReservedAttachmentBoxes`), null for Default: this slice may not reach
`colour/`, and the editor and the card already resolve the note's
fill. The surface is paint and never a term in the box.

**A picture the account deleted is not drawn at all** (ADR-0014, "What
a device draws"). On a device holding no bytes for it, the core leaves
it out of `Card.attachments` and the editor's `Note.attachments` once it
knows, and the card and the note move with a `ViewChanged` and a
`NoteChanged` — so the collage is packed from the shorter list and the
card's predicted height stays exact. The viewer steps to the picture in
its place only when the one gone was on screen; one gone from before it
leaves the picture on screen where it is ([The viewer](#the-viewer)).
The shell draws what it is handed; a `blobDeleted` load is
only the moment before the list drops the picture, and draws the box.
A device that holds the bytes draws the picture until the edit that
removed it arrives.

A tile with no `PictureSource` above it — a card pumped on its own —
draws the box and nothing else. On a card a tile answers no tap: a tap
anywhere on a card opens the note. In the editor a tile opens the
viewer, on a trashed note too, or tries its picture again while the
download failed (above); the trash's "cannot be edited" answers every
other tap there.

`BlobImage` is an `ImageProvider<String>` keyed on the hash, so Flutter's
`ImageCache` keeps one decode per picture and surface, and there is no
cache of this slice's own. **A tile decodes at the width of its box**
(`ResizeImage` over `BlobImage`, `decodedWidthOf`), never at the
picture's: a bounded copy is up to 2560 pixels across, about 26 MB
decoded, and a list of picture notes at full size would outgrow the
cache and decode again on every scroll. The cost is a decode per
surface — the card, the editor and the viewer, which alone draws the
picture whole, each hold their own. Asking for the bytes also puts the
address on what the next transfer pass fetches.

### A failed image load stays in the cache for the life of the process

```yaml
trap:
  binds:
    - mobile/lib/notes/pictures/blob_image.dart
    - mobile/lib/notes/pictures/picture_arrivals.dart
    - mobile/lib/notes/pictures/attachment_viewer.dart
```

Flutter's `ImageCache` listens to a load for its first frame and has no
error listener, so a load that failed — `blobNotYetStored`, on a device
that has the note before the picture — stays in its pending map as long
as the process runs. `putIfAbsent` checks that map first: a rebuild, a
remount after scrolling away and another screen resolving the same key
are all handed the same failed stream, and the core is never asked
again.

So a tile that hears its bytes arrived **evicts the key before it loads
again** (`RedrawnOnArrival`), and keys the `Image` afresh so its state
resolves the provider instead of keeping the stream it has. What it
hears is the core's `AttachmentsArrived { hashes }`, one per step of a
transfer pass that downloaded something and one per tile's own download
that landed its bytes (`PictureArrivals`) — so a picture tried again in
the editor turns the card behind it too, whose own load failed. A tile
whose hash is not named does nothing, and neither does one whose load
is already done in the cache: the picture is on screen, and loading it
again would only show the box for a moment. The box does not move.

A tile's `ResizeImage` happens to evict its own key when a load fails,
as `NetworkImage` does; `BlobImage` does not, and the viewer draws it
with no size. The eviction is kept for both rather than trusted to the
wrapper, and the viewer's test is the one that fails without it.

## The mark

On the device that attached a picture, a tile wears a mark in its
bottom-right corner while the account does not hold the bytes — on the
card, in the editor, and in the viewer's corner. The state is the core's
`CardAttachment.delivery`; the words are this shell's, the ones
`frontend/` shipped:

| Delivery | Tile | Viewer caption |
|---|---|---|
| `delivered` | nothing | nothing |
| `owed` | a cloud on a `black54` circle, "Not uploaded yet" | nothing; the mark goes a moment later |
| `owed`, account full | the same cloud, "Not uploaded yet, waiting for space" | "Waiting for space on your account." |
| `tooLarge` (wins over full) | a red "!", "Too large to upload" | "Too large for this server. Delete it from the note." |

"Waiting for space" is `Delivery.owed` joined with the handed presence's
`Status.accountState == full` — the core puts no fourth variant on the
wire and documents the join as the shell's, and `markOf` is the one
place it is made. **A refusal as too large is permanent**: there is no
retry anywhere, and the person deletes or replaces the picture, which
the caption says. The mark is 24 dp with a 16 dp glyph, 4 dp in from the
corner, and not drawn on a tile whose shorter side is under 32 dp.

**The mark moves with the card and the note, never with the arrival
event.** An upload or a 413 lands no bytes on this device; it changes a
picture's delivery, which reaches a card as `ViewChanged` (the window is
read again) and an open editor as `NoteChanged { Remote }`. In the
editor that is the reconcile as `B070` left it: it waits for every sent
operation to be answered, drops a read the typing overtook, and draws
the note — writing no field, because neither text nor caret moved — so
the mark goes in the first gap between keystrokes, with the keyboard's
composing word untouched. An upload answered 410 moves the card to
`delivered` and reports the open note changed, so an open editor loses
the mark with it.

### A pushed route is not under `SyncRunning`

```yaml
trap:
  binds:
    - mobile/lib/notes/pictures/picture_source.dart
    - mobile/lib/notes/pictures/delivery_mark.dart
    - mobile/lib/notes/editor/note_editor_screen.dart
    - mobile/lib/notes/editor/note_pictures.dart
```

`SyncRunning` sits inside `MaterialApp.home` (`main.dart`), so it is an
ancestor of the list and of nothing the list pushes: a route is a
sibling in the navigator's overlay. `SyncPresenceScope.maybeOf` answers
null in the editor and in the viewer, and a picture waiting for space
there would read as merely owed — with no test failing unless one
pushes the route the way the app does.

So the presence is **handed across every push**, as `SyncStatusAction`
hands `SyncScreen` its own: the list mounts `PictureSource` with the
presence it finds, passes it to the `NoteEditorScreen` it pushes (from
the notes and from the trash alike), and the editor mounts
`PictureSource` again over the viewer it pushes. A null presence — no
account open, as in most widget tests — reads as an account with room.
What crosses is typed as `core`'s `StatusPresence`
(`lib/core/status_presence.dart`), the `Status` and a signal that it
may have moved, which `SyncPresence` implements: the editor and the pictures
read the one object without reaching the `sync` slice.

## The viewer

Full screen on black, a `PageView` over the note's pictures in collage
order at the tapped index, an `InteractiveViewer` per page: pinch
zooms, a drag pans only once zoomed in, and the pager holds still while
a page is zoomed so the drag is the picture's. The app bar's Delete asks
*"Delete this image?"*, says *"This cannot be undone."*, and offers
Cancel and Delete — dismissing is Cancel — and sends `RemoveAttachment`
through the editor's session. The delete is final, as in Keep: the core
queues the picture's bytes for deletion with it and writes the removal
as no undo step (ADR-0014 §5, the core's `document.md`), so the
editor's Undo never brings the picture back. The shell holds no undo
of its own for it; the buttons follow the core's reply. A note that
takes no edits offers no Delete.
The route is rebuilt from the open editor, so the picture deleted goes
from the viewer and from the grid under it together, a mark that moved
moves here too, and the viewer closes itself when the note has nothing
left to look at. No share, no save.

**The viewer follows the picture on screen, not its position.** The
list can change under it with nobody here touching it: another device
adds a picture, which the collage puts first, or deletes one, which the
core leaves out once it learns of it. On every rebuild the viewer looks
for the hash that was on screen in the new list and, when its index
moved, jumps the pager there without an animation and without a
sentence; the count in the app bar is what changes. A zoomed picture
stays zoomed. Only when the picture on screen went itself does the one
now at its index show, or the last one when it was last, unzoomed. A
jump ends a swipe in progress, so the pager jumps only when the index
changed.

### A `PageView` matches its pages by index, not by key

```yaml
trap:
  binds:
    - mobile/lib/notes/pictures/attachment_viewer.dart
```

Each page is keyed by its picture's hash, and that alone does not keep
a page's state when its picture moves. Without a
`findChildIndexCallback` the sliver under `PageView.builder` matches
the old children to the new ones by index: a picture that moved gets a
new `_Page`, and its `TransformationController` — the zoom — is lost,
while the viewer's own `_zoomed` still holds the pager still for it. The
picture shows unzoomed and the pager never turns again. So the viewer
hands the pager a `findChildIndexCallback` that finds a key's hash in
the current list.

The pager also reports the viewer's own `jumpToPage` through
`onPageChanged`. Treated as a turn, it would clear `_zoomed` for a
picture that is still zoomed, and a drag would turn the page away from
it. A report of the page the viewer already shows is not a turn.
