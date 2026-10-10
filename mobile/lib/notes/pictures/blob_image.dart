import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:logging/logging.dart';

import '../../core/core_bindings.dart';
import '../../core/core_client.dart';
import '../../core/core_editor.dart';

final _logger = Logger('BlobImage');

/// A picture's bytes as an [ImageProvider], addressed by its hash.
///
/// **Keyed on the hash alone, deliberately.** That is what makes
/// Flutter's own [ImageCache] keep one decode per picture, and a tile's
/// `ResizeImage` over it one per picture and box width. It is safe
/// because the address is a hash over bytes sealed under a per-blob
/// random key, so two equal addresses are the same sealed blob
/// (ADR-0014).
///
/// **There is no cache of this slice's own.** The image cache dedups by
/// key, and the bytes underneath are the core's.
///
/// Asking for the bytes also puts the address on what the next transfer
/// pass fetches; a failed load stays failed in the image cache until
/// the key is evicted, which is `picture_arrivals.dart`'s to do.
class BlobImage extends ImageProvider<String> {
  const BlobImage(this.hash, {required this.core});

  /// The picture's address: what is fetched, and the cache key.
  final String hash;

  final CoreClient core;

  @override
  Future<String> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<String>(hash);

  @override
  ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _decoded(key, decode),
        scale: 1,
        debugLabel: 'BlobImage($key)',
      );

  /// Every failure reaches the tile as it is: which of them may still
  /// arrive and which never will is [drawsBroken]'s, not this one's.
  Future<ui.Codec> _decoded(String key, ImageDecoderCallback decode) async {
    final bytes = await core.attachmentBytes(key);
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  /// Two providers for one picture are one provider, so a rebuild does
  /// not resolve the stream again.
  @override
  bool operator ==(Object other) => other is BlobImage && other.hash == hash;

  @override
  int get hashCode => hash.hashCode;

  @override
  String toString() => 'BlobImage($hash)';
}

/// Whether [error] draws the broken glyph rather than the flat
/// placeholder. Both fill exactly the box the picture would have.
///
/// ```yaml
/// placeholder:  [in flight, BlobNotYetStored, BlobDeleted,
///                PictureUnreadable, offline, and every other failure]
/// broken glyph: [BlobAddressMismatch]
/// ```
///
/// `BlobNotYetStored` is on the hopeful side because a note reaches the
/// account before its bytes, and the arrival event makes the tile ask
/// again. `BlobDeleted` draws no tile at all (ADR-0014, "What a device
/// draws"): the core leaves the picture out of the card and the note
/// once it knows, and the placeholder only covers the moment between
/// this answer and the list that no longer names it. The glyph is for
/// bytes handed back that are not the ones the note named — a server or
/// a build being wrong, which no waiting changes.
bool drawsBroken(Object error) => switch (error) {
  CoreRefused(failure: Failure_BlobAddressMismatch()) => true,
  _ => false,
};

/// Says loudly what [drawsBroken] draws: a picture that will never be
/// shown here. Called where it is drawn, so once per picture on screen
/// rather than once per load nobody watches.
///
/// The two addresses are spelled here because a refusal's own text
/// names its case alone; an address is a hash of ciphertext, which a
/// shared log may carry.
void reportBroken(Object error) {
  if (error case CoreRefused(
    failure: Failure_BlobAddressMismatch(:final expected, :final actual),
  )) {
    _logger.severe('the bytes asked for at $expected hash to $actual');
  }
}
