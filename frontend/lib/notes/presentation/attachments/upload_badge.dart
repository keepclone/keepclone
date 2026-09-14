import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The mark a picture wears on the device that attached it, while its bytes
/// are not on the server yet: a small cloud with an arrow, on a dark
/// translucent circle.
///
/// **Only "not on the server yet", and nothing else.** An upload goes in one
/// piece, so there is no progress to show, and once the server confirms the
/// picture the mark is gone. The corner is the one later marks share -- an
/// account that is full, a picture too large for it.
///
/// **Its colours are not the theme's.** It sits on a photograph rather than
/// on a surface of the app, so what it has to stand out against is whatever
/// the picture holds in either brightness; the viewer's own black ground is
/// the same argument.
///
/// It is an overlay and never a size: whoever places it keeps the picture's
/// box as it was.
class UploadBadge extends StatelessWidget {
  const UploadBadge({
    super.key,
    required this.ciphertextHash,
    required this.pendingUploads,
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
  final ValueListenable<Set<String>> pendingUploads;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Set<String>>(
      valueListenable: pendingUploads,
      builder: (context, pending, _) => pending.contains(ciphertextHash)
          ? const _Mark()
          : const SizedBox.shrink(),
    );
  }
}

class _Mark extends StatelessWidget {
  const _Mark();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: 'Not uploaded yet',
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
