import 'package:flutter/material.dart';

import 'attachment_watch.dart';

/// Where a picture's bytes are, as far as the device that attached it can
/// tell.
enum UploadState {
  /// On the server, or never this device's to send.
  delivered,

  /// Not on the server yet, and going up on a later transfer pass.
  pending,

  /// Not on the server yet, and nothing goes up until the account has room.
  waitingForSpace,

  /// Refused as past the server's per-blob limit, and not sent again on its
  /// own.
  tooLarge,
}

/// What [ciphertextHash]'s upload is, from what [watch] holds now.
///
/// Too large wins over a full account: a picture the server refuses whatever
/// the account holds is not waiting for space.
UploadState uploadStateOf(String ciphertextHash, AttachmentWatch watch) {
  if (!watch.pendingUploads.value.contains(ciphertextHash)) {
    return UploadState.delivered;
  }
  if (watch.tooLarge.value.contains(ciphertextHash)) {
    return UploadState.tooLarge;
  }
  return watch.accountFull.value
      ? UploadState.waitingForSpace
      : UploadState.pending;
}

/// Builds [builder] with [ciphertextHash]'s [UploadState], again each time
/// anything [watch] holds changes.
///
/// Three builders nested rather than one over a merged listenable: a merge
/// made in `build` is a new listenable every frame, and re-listening to a
/// value that follows a query starts the query over each time.
class UploadStateBuilder extends StatelessWidget {
  const UploadStateBuilder({
    super.key,
    required this.ciphertextHash,
    required this.watch,
    required this.builder,
  });

  final String ciphertextHash;
  final AttachmentWatch watch;
  final Widget Function(BuildContext context, UploadState state) builder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Set<String>>(
      valueListenable: watch.pendingUploads,
      builder: (context, _, _) => ValueListenableBuilder<Set<String>>(
        valueListenable: watch.tooLarge,
        builder: (context, _, _) => ValueListenableBuilder<bool>(
          valueListenable: watch.accountFull,
          builder: (context, _, _) =>
              builder(context, uploadStateOf(ciphertextHash, watch)),
        ),
      ),
    );
  }
}

/// The mark a picture wears on the device that attached it, while its bytes
/// are not on the server: a small cloud with an arrow on a dark translucent
/// circle while they are on their way, and a red "!" once the server has
/// refused them as too large.
///
/// **Only where the bytes are, and nothing else.** An upload goes in one
/// piece, so there is no progress to show, and once the server confirms the
/// picture the mark is gone. A full account changes what the cloud *says*
/// -- that it is waiting for space -- and not how it looks: the account's
/// state is on the sync icon, and a grid of pictures all turning red would
/// shout what one icon already says.
///
/// **The cloud's colours are not the theme's.** It sits on a photograph
/// rather than on a surface of the app, so what it has to stand out against
/// is whatever the picture holds in either brightness; the viewer's own
/// black ground is the same argument. The "!" is the theme's error colour,
/// because it is an error before it is an overlay.
///
/// It is an overlay and never a size: whoever places it keeps the picture's
/// box as it was.
class UploadBadge extends StatelessWidget {
  const UploadBadge({
    super.key,
    required this.ciphertextHash,
    required this.watch,
  });

  /// The smallest shorter side a tile may have and still wear the mark: a
  /// row of panoramas is a few pixels tall, and a badge there would cover
  /// the picture it describes.
  static const double smallestTile = 32;

  /// How far the mark sits in from the corner it is placed in.
  static const double inset = 4;

  static const double _diameter = 24;
  static const double _glyph = 16;

  final String ciphertextHash;
  final AttachmentWatch watch;

  @override
  Widget build(BuildContext context) {
    return UploadStateBuilder(
      ciphertextHash: ciphertextHash,
      watch: watch,
      builder: (context, state) => switch (state) {
        UploadState.delivered => const SizedBox.shrink(),
        UploadState.pending => const _OnItsWay(label: 'Not uploaded yet'),
        UploadState.waitingForSpace => const _OnItsWay(
          label: 'Not uploaded yet, waiting for space',
        ),
        UploadState.tooLarge => const _TooLarge(),
      },
    );
  }
}

class _OnItsWay extends StatelessWidget {
  const _OnItsWay({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: const ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black54,
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(
            dimension: UploadBadge._diameter,
            child: Icon(
              Icons.cloud_upload_outlined,
              size: UploadBadge._glyph,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _TooLarge extends StatelessWidget {
  const _TooLarge();

  @override
  Widget build(BuildContext context) {
    final colours = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: 'Too large to upload',
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colours.error,
            shape: BoxShape.circle,
          ),
          child: SizedBox.square(
            dimension: UploadBadge._diameter,
            child: Icon(
              Icons.priority_high,
              size: UploadBadge._glyph,
              color: colours.onError,
            ),
          ),
        ),
      ),
    );
  }
}
