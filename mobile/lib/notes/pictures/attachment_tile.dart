import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

import '../../core/core_bindings.dart';
import '../../core/core_editor.dart';
import '../../core/status_presence.dart';
import 'blob_image.dart';
import 'delivery_mark.dart';
import 'picture_arrivals.dart';
import 'picture_source.dart';

final _logger = Logger('AttachmentTile');

/// One picture of a collage, in exactly the box the plan gave it.
///
/// **The box never moves.** The picture, the placeholder standing in
/// while its bytes are elsewhere, the glyph for bytes that will never
/// draw, the glyph offering to try a failed download again and the mark
/// about the account all occupy [size], so a card is exactly as tall
/// before a byte arrives as after (ADR-0031, ADR-0034).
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
  /// tap anywhere on a card opens the note, and nothing else. Where it
  /// is set and the picture's download failed, a tap tries the picture
  /// again instead: a viewer of a grey box would show nothing.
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

  /// What a screen reader calls a tile that offers to try its picture
  /// again.
  static const retryLabel = 'Image did not download, try again';

  @override
  Widget build(BuildContext context) {
    final source = PictureSource.maybeOf(context);
    final tap = onTap;
    final presence = source?.presence;
    if (source == null || tap == null || presence == null) {
      return _Tile(
        attachment: attachment,
        size: size,
        surface: surface,
        source: source,
        onTap: tap,
      );
    }
    return _OffersRetry(
      attachment: attachment,
      size: size,
      surface: surface,
      source: source,
      presence: presence,
      onOpen: tap,
    );
  }
}

/// The box and everything in it: the picture or what stands in for it,
/// the retry glyph where [retry] says so, and the mark in its corner.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.attachment,
    required this.size,
    required this.surface,
    required this.source,
    required this.onTap,
    this.retry = false,
    this.attempt = 0,
    this.onSettled,
  });

  final CardAttachment attachment;
  final Size size;
  final Color? surface;
  final PictureSource? source;
  final VoidCallback? onTap;

  /// Whether the picture's download failed and a tap tries it again.
  final bool retry;

  /// Which load of the picture this is: a new one is a new key, so the
  /// image resolves afresh.
  final int attempt;

  /// [_Loaded.onSettled].
  final VoidCallback? onSettled;

  @override
  Widget build(BuildContext context) {
    final source = this.source;
    final tap = onTap;
    return SizedBox.fromSize(
      size: size,
      child: Semantics(
        image: true,
        button: tap != null,
        label: switch ((retry, tap)) {
          (true, _) => AttachmentTile.retryLabel,
          (false, null) => 'Image',
          (false, _) => 'Open image',
        },
        child: _Tappable(
          onTap: tap,
          child: Stack(
            children: [
              if (source == null)
                _Placeholder(size: size, surface: surface)
              else
                _Loaded(
                  key: ValueKey(attempt),
                  hash: attachment.hash,
                  source: source,
                  size: size,
                  surface: surface,
                  onSettled: onSettled,
                ),
              if (retry)
                Positioned.fill(
                  child: _RetryGlyph(size: size, surface: surface),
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

/// The provider a tile of [size] draws [hash] through: one decode per
/// picture and box width ([decodedWidthOf]).
ImageProvider<Object> _imageOf(
  BuildContext context,
  String hash,
  PictureSource source,
  Size size,
) => ResizeImage.resizeIfNeeded(
  decodedWidthOf(size, MediaQuery.devicePixelRatioOf(context)),
  null,
  BlobImage(hash, core: source.core),
);

/// A tile in the note itself, which offers to try its picture again once
/// its download failed (ADR-0032's 2026-10-06 revision).
///
/// **Failed is the status's word, not this tile's.** The core names the
/// pictures whose download stalled (`Status.stalledPictures`), and the
/// sync screen says the same failure in words; a tile reading its own
/// load's refusal could disagree with it. A plain box — an ordinary
/// short wait — wears nothing.
///
/// **A tap tries now, ahead of the others**: `TryPictureAgain` ends this
/// picture's wait, and the tile loads again, which asks the account at
/// once. While that load is out the tile is the plain box, so the tap
/// is seen; it settles on the picture, or on the glyph again if the try
/// failed too. A try the core refused leaves the glyph, and is logged.
///
/// Only where the tile has a tap of its own — the editor's — and a sync
/// presence to read: a card's collage stays inert.
class _OffersRetry extends StatefulWidget {
  const _OffersRetry({
    required this.attachment,
    required this.size,
    required this.surface,
    required this.source,
    required this.presence,
    required this.onOpen,
  });

  final CardAttachment attachment;
  final Size size;
  final Color? surface;
  final PictureSource source;
  final StatusPresence presence;

  /// What a tap does while there is nothing to retry: open the viewer.
  final VoidCallback onOpen;

  @override
  State<_OffersRetry> createState() => _OffersRetryState();
}

class _OffersRetryState extends State<_OffersRetry> {
  /// [_Tile.attempt].
  var _attempt = 0;

  /// From the tap until the load it started has answered.
  var _trying = false;

  /// The attempt whose answer ends [_trying]; null before the tap's load
  /// has started, so the failed load still on screen ends nothing.
  int? _awaiting;

  String get _hash => widget.attachment.hash;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.presence,
    builder: (context, _) {
      final stalled =
          widget.presence.status?.stalledPictures.contains(_hash) ?? false;
      final retry = stalled && !_trying;
      return _Tile(
        attachment: widget.attachment,
        size: widget.size,
        surface: widget.surface,
        source: widget.source,
        onTap: retry ? () => unawaited(_tryAgain()) : widget.onOpen,
        retry: retry,
        attempt: _attempt,
        onSettled: _awaiting == _attempt ? _settled : null,
      );
    },
  );

  Future<void> _tryAgain() async {
    final image = _imageOf(context, _hash, widget.source, widget.size);
    setState(() => _trying = true);
    try {
      await widget.source.core.tryPictureAgain(_hash);
    } on Object catch (error) {
      _logger.warning('trying a picture again was refused: $error');
      if (mounted) setState(() => _trying = false);
      return;
    }
    await image.evict();
    if (!mounted) return;
    setState(() => _awaiting = ++_attempt);
  }

  void _settled() {
    if (!mounted || _awaiting == null) return;
    setState(() {
      _trying = false;
      _awaiting = null;
    });
  }
}

/// The picture, loaded through [BlobImage] and redrawn on arrival.
class _Loaded extends StatelessWidget {
  const _Loaded({
    required this.hash,
    required this.source,
    required this.size,
    required this.surface,
    required this.onSettled,
    super.key,
  });

  final String hash;
  final PictureSource source;
  final Size size;
  final Color? surface;

  /// Told, after the frame, once the load has answered — a frame or an
  /// error — or null where nobody is waiting on it.
  final VoidCallback? onSettled;

  @override
  Widget build(BuildContext context) {
    final image = _imageOf(context, hash, source, size);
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
        frameBuilder: (context, child, frame, _) {
          if (frame == null) return _Placeholder(size: size, surface: surface);
          _answered();
          return child;
        },
        errorBuilder: (context, error, _) {
          _answered();
          reportBroken(error);
          return drawsBroken(error)
              ? _Broken(size: size, surface: surface)
              : _Placeholder(size: size, surface: surface);
        },
      ),
    );
  }

  /// After the frame: a builder runs inside a build, where the state
  /// waiting on the answer cannot be set.
  void _answered() {
    final settled = onSettled;
    if (settled == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => settled());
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

/// The glyph a tile in the note wears over its box once its picture's
/// download failed: tap to try again, as Keep's tile offers. Centred and
/// coloured as [_Broken]'s, for the same contrast reasons, and drawn
/// over the box rather than as one, so the box underneath stays the
/// load's. No label of its own: the tile is the button, and names it.
class _RetryGlyph extends StatelessWidget {
  const _RetryGlyph({required this.size, required this.surface});

  final Size size;

  /// [AttachmentTile.surface].
  final Color? surface;

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Center(
      child: Icon(
        Icons.refresh,
        // Never larger than the tile, as the broken glyph.
        size: math.min(_Broken._glyph, math.min(size.width, size.height) / 2),
        color: surface == null ? colours.onSurfaceVariant : colours.onSurface,
      ),
    );
  }
}
