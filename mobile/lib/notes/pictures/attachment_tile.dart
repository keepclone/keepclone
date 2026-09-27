import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/core_bindings.dart';
import 'blob_image.dart';
import 'delivery_mark.dart';
import 'picture_arrivals.dart';
import 'picture_source.dart';

/// One picture of a collage, in exactly the box the plan gave it.
///
/// **The box never moves.** The picture, the placeholder standing in
/// while its bytes are elsewhere, the glyph for bytes that will never
/// draw and the mark about the account all occupy [size], so a card is
/// exactly as tall before a byte arrives as after (ADR-0031, ADR-0034).
///
/// Without a [PictureSource] above it, it draws the placeholder and
/// nothing else.
class AttachmentTile extends StatelessWidget {
  const AttachmentTile({
    required this.attachment,
    required this.size,
    this.onTap,
    this.surface,
    super.key,
  });

  final CardAttachment attachment;
  final Size size;

  /// Opens the viewer on this picture, or null where nothing does: a
  /// tap anywhere on a card opens the note, and nothing else.
  final VoidCallback? onTap;

  /// What the tile wears while it is not a picture — waiting for its
  /// bytes, or broken — on a coloured note: the note's control surface.
  /// Null on Default, where it is the scheme's `surfaceContainerHighest`.
  ///
  /// **Handed in, never worked out here.** A coloured note has room for
  /// one rung over it (ADR-0033), and a tile that is not a picture yet
  /// stands on it, as Keep draws a loading tile in a shade of the note;
  /// a grey box would be a hole cut out of the colour. Whoever draws the
  /// note knows its colour and its rung, and this slice reads neither.
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final source = PictureSource.maybeOf(context);
    final tap = onTap;
    return SizedBox.fromSize(
      size: size,
      child: Semantics(
        image: true,
        button: tap != null,
        label: tap == null ? 'Image' : 'Open image',
        child: _Tappable(
          onTap: tap,
          child: Stack(
            children: [
              if (source == null)
                _Placeholder(size: size, surface: surface)
              else
                _Loaded(
                  hash: attachment.hash,
                  source: source,
                  size: size,
                  surface: surface,
                ),
              if (source != null && _holdsABadge)
                Positioned(
                  right: DeliveryBadge.inset,
                  bottom: DeliveryBadge.inset,
                  child: DeliveryBadge(delivery: attachment.delivery),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _holdsABadge =>
      math.min(size.width, size.height) >= DeliveryBadge.smallestTile;
}

/// The picture, loaded through [BlobImage] and redrawn on arrival.
class _Loaded extends StatelessWidget {
  const _Loaded({
    required this.hash,
    required this.source,
    required this.size,
    required this.surface,
  });

  final String hash;
  final PictureSource source;
  final Size size;
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final image = ResizeImage.resizeIfNeeded(
      decodedWidthOf(size, MediaQuery.devicePixelRatioOf(context)),
      null,
      BlobImage(hash, core: source.core),
    );
    return RedrawnOnArrival(
      hash: hash,
      image: image,
      arrivals: source.arrivals,
      builder: (context) => Image(
        image: image,
        width: size.width,
        height: size.height,
        // Cover rather than fill: a record whose dimensions disagree with
        // its own bytes crops instead of distorting.
        fit: BoxFit.cover,
        // No fade: the placeholder until the first frame, then the frame.
        frameBuilder: (context, child, frame, _) =>
            frame == null ? _Placeholder(size: size, surface: surface) : child,
        errorBuilder: (context, error, _) {
          reportBroken(error);
          return drawsBroken(error)
              ? _Broken(size: size, surface: surface)
              : _Placeholder(size: size, surface: surface);
        },
      ),
    );
  }
}

/// How many pixels across a tile decodes its picture at: the box it
/// fills on this screen, and never the picture's own width.
///
/// **A bound, because a list is many pictures.** A bounded copy is up to
/// 2560 pixels across, about 26 MB once decoded, and a list of picture
/// notes decoded at full size outgrows Flutter's image cache and
/// decodes again on every scroll. The height follows the picture's own
/// aspect. The cost is a decode per surface: the card, the editor and
/// the viewer (which draws the picture whole) each hold their own.
int decodedWidthOf(Size box, double devicePixelRatio) =>
    math.max(1, (box.width * devicePixelRatio).ceil());

/// A tap target only where there is something to tap, so a card's
/// collage stays as inert as the rest of the card.
class _Tappable extends StatelessWidget {
  const _Tappable({required this.onTap, required this.child});

  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tap = onTap;
    if (tap == null) return child;
    return GestureDetector(
      onTap: tap,
      // Every pixel of the box answers, including the ones a picture
      // that has not arrived is not painting.
      behavior: HitTestBehavior.opaque,
      child: child,
    );
  }
}

/// The flat fill a tile shows while its bytes are somewhere else.
/// **Never a spinner**: most waits are no wait at all, and an animation
/// that never ends is a flash on screen and a test that never settles.
class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.size, required this.surface});

  final Size size;

  /// [AttachmentTile.surface].
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    return SizedBox.fromSize(
      size: size,
      child: ColoredBox(
        color: surface ?? Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
    );
  }
}

/// Bytes that will never draw because they are not the bytes the address
/// names. A glyph rather than a gap, because the note still names the
/// picture and something is wrong that the person did not do. A picture
/// the account deleted draws no glyph: the core leaves it out of the
/// list (ADR-0014, "What a device draws").
///
/// On a coloured note the glyph is `onSurface`: over the note's control
/// surface that is the pair the palette's contrast test holds at 4.5:1
/// for every swatch, where `onSurfaceVariant` falls to about 3.4:1 on
/// Fog in dark. On Default it is the scheme's own pair.
class _Broken extends StatelessWidget {
  const _Broken({required this.size, required this.surface});

  static const _glyph = 24.0;

  final Size size;

  /// [AttachmentTile.surface].
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    final surface = this.surface;
    return SizedBox.fromSize(
      size: size,
      child: ColoredBox(
        color: surface ?? colours.surfaceContainerHighest,
        child: Center(
          // A node of its own, as the mark is: merged into the tile's,
          // the reason would be read as part of the tile's name.
          child: Semantics(
            container: true,
            child: Icon(
              Icons.broken_image_outlined,
              // Never larger than the tile: a row of panoramas is a few
              // pixels tall.
              size: math.min(_glyph, math.min(size.width, size.height) / 2),
              color: surface == null
                  ? colours.onSurfaceVariant
                  : colours.onSurface,
              semanticLabel: 'This image cannot be displayed',
            ),
          ),
        ),
      ),
    );
  }
}
