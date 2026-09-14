import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'attachment_grid_plan.dart';
import 'attachment_watch.dart';
import 'blob_image.dart';
import 'upload_badge.dart';

/// One picture of a collage, in exactly the box the plan gave it.
///
/// **The box never moves.** The picture, the placeholder that stands in
/// while the bytes are on their way, the glyph that says they cannot be drawn
/// and the mark that says they are not on the server yet all occupy the same
/// [AttachmentTilePlan.size], so a card is exactly as tall before a byte
/// arrives as after and the list's prediction never hears about a download
/// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`).
///
/// **It draws before the bytes are here**, which is what the placeholder
/// exists for: a device holds every note's list of pictures before it holds
/// their bytes -- on a first sync, while the transfer pass works through
/// them, and on the web, which fetches only what a tile asks for
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §8).
class AttachmentTile extends StatelessWidget {
  const AttachmentTile({
    super.key,
    required this.plan,
    required this.image,
    this.watch,
    this.onTap,
  });

  final AttachmentTilePlan plan;

  /// Where this tile's bytes come from.
  ///
  /// Handed in rather than built here, so the tile stays a drawing of a box
  /// and a test can put a picture, a wait or a failure in it without a
  /// session behind it.
  final ImageProvider<Object> image;

  /// What this tile watches about its blob: the mark while it is not on the
  /// server, and a fresh load when its bytes arrive. Null draws neither.
  final AttachmentWatch? watch;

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
          child: Stack(
            children: [
              RedrawnOnArrival(
                ciphertextHash: plan.attachment.ciphertextHash,
                image: image,
                arrivals: watch?.arrivals,
                builder: (context) => _Picture(image: image, size: size),
              ),
              if (watch case final watch? when _holdsABadge(size))
                Positioned(
                  right: UploadBadge.inset,
                  bottom: UploadBadge.inset,
                  child: UploadBadge(
                    ciphertextHash: plan.attachment.ciphertextHash,
                    pendingUploads: watch.pendingUploads,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static bool _holdsABadge(Size size) =>
      math.min(size.width, size.height) >= UploadBadge.smallestTile;
}

/// The picture itself, or what stands in for it, filling the box.
class _Picture extends StatelessWidget {
  const _Picture({required this.image, required this.size});

  final ImageProvider<Object> image;
  final Size size;

  @override
  Widget build(BuildContext context) {
    return Image(
      image: image,
      width: size.width,
      height: size.height,
      // The box is the plan's and the picture fills it. Cover rather than
      // fill so that a record whose declared dimensions disagree with its own
      // bytes crops instead of distorting -- which only a buggy client can
      // produce (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
      fit: BoxFit.cover,
      // No fade and no animation: a picture that arrived at a size of its own
      // would make a warm card and a cold card two different heights.
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
          frame == null ? _Placeholder(size: size) : child,
      errorBuilder: (context, error, stackTrace) {
        reportIfTheServerIsWrong(error);
        return blobCanStillArrive(error)
            ? _Placeholder(size: size)
            : _Missing(size: size);
      },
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

/// What a tile shows for bytes that arrived and can never be drawn: they are
/// not the bytes the address names, or not a blob this build reads.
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
            semanticLabel: 'This image cannot be displayed',
          ),
        ),
      ),
    );
  }
}

/// The broken glyph at its full size, which is what a tile with room draws.
const _glyph = 24.0;
