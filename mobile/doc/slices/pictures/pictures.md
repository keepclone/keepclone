# `pictures` — a note's pictures

The collage a note's pictures make, on its card and above its title in
the editor; the tile each picture is drawn in and the mark it wears
while the account does not hold it; the full-screen viewer; and the
picker that brings a picture in, measured. `F104` put pictures in the
core end to end; this is the shell's half.
[`mobile/doc/architecture/pictures.md`](../../architecture/pictures.md)
is how it is built and what the platform does that looks like a bug.

```text
lib/notes/pictures/
  attachment_box_plan.dart   the collage's packing: Keep's row rule,
                             the box each picture fills, the height
  attachment_grid.dart       those boxes drawn, and the collage order
  attachment_tile.dart       one box: picture, placeholder or glyph,
                             the mark in its corner, and in the note
                             the retry of a failed download
  blob_image.dart            an ImageProvider keyed on the address
  picture_arrivals.dart      AttachmentsArrived, and the widget that
                             evicts and loads again on it
  picture_source.dart        what a tile reaches: the core, the
                             arrivals, the sync presence as core's
                             StatusPresence
  delivery_mark.dart         the mark and the caption, and their words
  attachment_viewer.dart     full screen: swipe, zoom, delete
  attach_pictures.dart       a pick attached one by one, and the one
                             sentence about what did not go on
  picking/                   the picker port, the device's picker,
                             and the header measurement
```

## What it owns, and what it deliberately does not

It owns **drawing a note's pictures and bringing one in**. It owns no
rule about what a note may hold: the byte cap, the pixel cap, the media
type and the address are the core's (`core/doc/architecture/
attachments.md`), arriving as `Failure.pictureTooLarge`,
`Failure.pictureTooManyPixels` and `Failure.pictureUnreadable`. Whether
a picture is drawable is `CardAttachment.isImage`, and whether the
account holds it is `CardAttachment.delivery`; nothing here derives
either. The one refusal it makes itself is the platform decoder finding
no frame, which is about the bytes on this device and not the account.

Its one join is the core's documented one: `Delivery.owed` with the
account being full reads as "waiting for space".

The collage's packing lives here and not in `list`, because the card
and the editor draw the same packing: kept in `list`, the editor's
collage would be a second copy of it or an edge from `editor` into
`list`. What is not here: *which* pictures a note has (the note's), the
card's height prediction (`list`, which adds this packing's height),
the add sheet and the attach operation (`editor`, which sends them in
its own session), the timer that runs a transfer pass (`sync`), and the
sync screen's list of notes holding a picture too large (`F135`).

## Its edges

`core`, through `mobile/lib/core/**`, which includes the port
`status_presence.dart`: the sync presence is handed in as a
`StatusPresence` by the screen that mounts `PictureSource`, never
looked up from sync's scope, which a pushed route is not under. So
nothing here reaches `sync`. `list` and `editor` reach this slice; it
reaches neither back. `shared`, through the one question the viewer
asks before a delete.
