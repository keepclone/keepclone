import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'attachment_grid_plan.dart';
import 'blob_image.dart';

/// One picture of a collage, in exactly the box the plan gave it.
///
/// **The box never moves.** The picture, the placeholder that stands in
/// while the bytes are on their way and the glyph that says they are gone
/// all occupy the same [AttachmentTilePlan.size], so a card is exactly as
/// tall before a byte arrives as after and the list's prediction never hears
/// about a download
/// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
///
/// **It fetches only what is about to be drawn**, which is what the
/// placeholder exists for: a device holds every note's list of pictures and
/// only some of the bytes
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
class AttachmentTile extends StatelessWidget {
  const AttachmentTile({
    super.key,
    required this.plan,
    required this.image,
    this.onTap,
  });

  final AttachmentTilePlan plan;

  /// Where this tile's bytes come from.
  ///
  /// Handed in rather than built here, so the tile stays a drawing of a box
  /// and a test can put a picture, a wait or a failure in it without a
  /// session behind it.
  final ImageProvider<Object> image;

  /// Opens the viewer on this picture, or null where nothing does.
  ///
  /// Null on a card: `F050` took the controls off a card and a tap anywhere
  /// on one opens the note.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final size = plan.size;
    final tap = onTap;
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Semantics(
        image: true,
        button: tap != null,
        // A picture that opens a screen is a control however it is drawn,
        // and a control with no name reads out as "button"
        // (`test/notes/button_names_test.dart`).
        label: tap == null ? 'Image' : 'Open image',
        child: _Tappable(
          onTap: tap,
          child: Image(
            image: image,
            width: size.width,
            height: size.height,
            // The box is the plan's and the picture fills it. Cover rather
            // than fill so that a record whose declared dimensions disagree
            // with its own bytes crops instead of distorting -- which only a
            // buggy client can produce
            // (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
            fit: BoxFit.cover,
            // No fade and no animation: a picture that arrived at a size of
            // its own would make a warm card and a cold card two different
            // heights.
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
                frame == null ? _Placeholder(size: size) : child,
            errorBuilder: (context, error, stackTrace) {
              reportIfTheServerIsWrong(error);
              return blobCanStillArrive(error)
                  ? _Placeholder(size: size)
                  : _Missing(size: size);
            },
          ),
        ),
      ),
    );
  }
}

/// A tap target only where there is something to tap, so a card's collage
/// stays as inert as the rest of the card.
class _Tappable extends StatelessWidget {
  const _Tappable({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return child;
    return GestureDetector(
      onTap: onTap,
      // Every pixel of the box answers, including the ones a picture that
      // has not arrived is not painting.
      behavior: HitTestBehavior.opaque,
      child: child,
    );
  }
}

/// The flat fill a tile shows while its bytes are somewhere else.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.size});

  final Size size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.fromSize(
      size: size,
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
    );
  }
}

/// What a tile shows for a blob the account does not hold and never deleted.
///
/// A glyph rather than a gap or a sentence: the note still names the
/// picture, so drawing nothing would read as a note that never had one, and
/// an error message inside a 40-pixel tile is unreadable anyway.
class _Missing extends StatelessWidget {
  const _Missing({required this.size});

  final Size size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox.fromSize(
      size: size,
      child: ColoredBox(
        color: theme.colorScheme.surfaceContainerHighest,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            // Never larger than the tile it is inside: a row of panoramas is
            // a few pixels tall, and a glyph at its own size would paint
            // over the pictures beside it.
            size: math.min(_glyph, math.min(size.width, size.height) / 2),
            color: theme.colorScheme.onSurfaceVariant,
            semanticLabel: 'This image is no longer on the account',
          ),
        ),
      ),
    );
  }
}

/// The broken glyph at its full size, which is what a tile with room draws.
const _glyph = 24.0;
