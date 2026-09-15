import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:meta/meta.dart' show visibleForTesting;

import '../../sync/domain/blob_service.dart';

/// Why a picture the user chose is not going onto the note.
///
/// Two, because there are two answers a person can act on: pick something
/// smaller, or pick something else. Everything finer — which magic bytes
/// these were, how far over the cap they are — belongs in a log, not in a
/// sentence on a screen.
enum ImageRefusal {
  /// Larger than the account will store, and refused before it is sealed.
  tooLarge,

  /// Not a picture this client can put on screen: a type it has no decoder
  /// for, or bytes that do not decode at all.
  cannotBeDrawn,
}

/// A picture the user chose that this client will not attach.
///
/// Thrown where the bytes are described, which is before anything is sealed,
/// written or referenced — so a refusal costs the note nothing at all.
class ImageRefused implements Exception {
  const ImageRefused(this.reason);

  final ImageRefusal reason;

  @override
  String toString() => 'ImageRefused: ${reason.name}';
}

/// A picture that has been looked at and may be attached: its bytes, what
/// they are, and how big the picture is.
///
/// **The dimensions are the reason this exists.** A note's attachment entry
/// carries the width and height of every `image/` it names, because the list
/// reserves a card's space from them before a single blob byte is fetched
/// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`,
/// `doc/adr/0034-attachments-are-a-list-on-the-note-record.md`) — so a
/// picture whose size cannot be read is one the app cannot lay out, and it is
/// refused here rather than producing a record a sibling device would have to
/// reject.
///
/// Made by [from] only: an [AttachableImage] is a claim that the three
/// questions have been asked and answered, and a constructor anyone could
/// call would let a picture skip them.
class AttachableImage {
  const AttachableImage._({
    required this.bytes,
    required this.mime,
    required this.width,
    required this.height,
  });

  /// The plaintext a blob is sealed from. Exactly what the device handed
  /// over: nothing here re-encodes a picture.
  final Uint8List bytes;

  /// What the bytes are, sniffed from the bytes themselves.
  final String mime;

  /// The picture's own pixel width, as its header declares it.
  final int width;

  /// The picture's own pixel height.
  final int height;

  /// Describes [bytes], or refuses them.
  ///
  /// **The order is the design.** Size first, so forty megabytes are never
  /// handed to a decoder; then the type, sniffed from the leading bytes
  /// rather than believed from whatever the device called the file, because
  /// the answer travels on the record and a sibling device reads it; then the
  /// dimensions, which are what ADR-0034 requires and which double as proof
  /// that the bytes decode at all.
  ///
  /// The cap is [BlobService.maxPlaintextBytes] and is read here rather than
  /// copied: a second number would be the one that went stale.
  ///
  /// Throws [ImageRefused], and nothing else.
  static Future<AttachableImage> from(Uint8List bytes) async {
    if (bytes.length > BlobService.maxPlaintextBytes) {
      throw const ImageRefused(ImageRefusal.tooLarge);
    }
    final mime = _sniff(bytes);
    if (mime == null) throw const ImageRefused(ImageRefusal.cannotBeDrawn);
    final size = await _measure(bytes);
    return AttachableImage._(
      bytes: bytes,
      mime: mime,
      width: size.width,
      height: size.height,
    );
  }

  /// The picture's size, however this engine can be asked for it.
  ///
  /// The header read is the cheap answer and the one to prefer. Where the
  /// engine has no header reader it says so by throwing [UnsupportedError]
  /// out of the descriptor, and the picture is decoded instead — which is
  /// what asking rather than testing a platform flag buys: an engine that
  /// grows the reader is answered by the cheap path the day it does.
  static Future<({int width, int height})> _measure(Uint8List bytes) async {
    try {
      return await _measureFromHeader(bytes);
    } on UnsupportedError {
      return measureByDecoding(bytes);
    }
  }

  /// The picture's size, taken off its first decoded frame.
  ///
  /// What a browser ends up measuring with, because `ImageDescriptor` has no
  /// width and no height there at all
  /// (`frontend/doc/architecture/attachments.md`). Decoding a frame is what
  /// the header read exists to avoid, so this is the fallback and never the
  /// first thing tried.
  ///
  /// A width or height of zero is refused for the reason a failure is, the
  /// same as in [_measureFromHeader]: either way there is no picture to lay
  /// out, and the two branches owe the class's doc one contract.
  ///
  /// Public only because a browser-less test would otherwise never reach the
  /// half of this file the browser runs.
  ///
  /// Throws [ImageRefused], and nothing else.
  @visibleForTesting
  static Future<({int width, int height})> measureByDecoding(
    Uint8List bytes,
  ) async {
    final size = await _decodedSize(bytes);
    if (size.width <= 0 || size.height <= 0) {
      throw const ImageRefused(ImageRefusal.cannotBeDrawn);
    }
    return size;
  }

  /// One frame's size, and the codec let go of however that ends.
  ///
  /// The codec is created by the first call and disposed in the `finally`,
  /// because the call that fails is usually the second one: reading the
  /// header succeeds and decoding the pixels does not, which would otherwise
  /// leave a codec behind on every picture this client refuses.
  static Future<({int width, int height})> _decodedSize(Uint8List bytes) async {
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final size = (width: frame.image.width, height: frame.image.height);
      frame.image.dispose();
      return size;
    } on Object {
      throw const ImageRefused(ImageRefusal.cannotBeDrawn);
    } finally {
      codec?.dispose();
    }
  }

  /// The picture's size, read from its header without decoding a frame.
  ///
  /// `ImageDescriptor` is the engine's own reader, which is the point: what
  /// it can measure is exactly what `BlobImage` will later be able to draw,
  /// so nothing is admitted here that the grid cannot render. It runs
  /// headless, so this is answerable in a test as well as on a device.
  ///
  /// A width or height of zero is refused with the same reason a failure is:
  /// either way there is no picture to lay out.
  ///
  /// **[UnsupportedError] is let through rather than turned into a refusal**,
  /// from either call: it is the engine saying it has no header reader, which
  /// is a fact about the engine and not about the picture, and [_measure] is
  /// what listens for it.
  static Future<({int width, int height})> _measureFromHeader(
    Uint8List bytes,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final ui.ImageDescriptor descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } on UnsupportedError {
      buffer.dispose();
      rethrow;
    } on Object {
      buffer.dispose();
      throw const ImageRefused(ImageRefusal.cannotBeDrawn);
    }
    try {
      if (descriptor.width <= 0 || descriptor.height <= 0) {
        throw const ImageRefused(ImageRefusal.cannotBeDrawn);
      }
      return (width: descriptor.width, height: descriptor.height);
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  /// The media type of [bytes], or null for something this client cannot
  /// draw.
  ///
  /// The five the engine decodes. A HEIC or an AVIF falls through to null on
  /// purpose: Android hands one over as readily as a JPEG and Flutter cannot
  /// draw either, so admitting one would put a reference on the record that
  /// every device shows as a broken tile.
  static String? _sniff(Uint8List bytes) {
    if (_leadsWith(bytes, _png)) return 'image/png';
    if (_leadsWith(bytes, _jpeg)) return 'image/jpeg';
    if (_leadsWith(bytes, _gif87) || _leadsWith(bytes, _gif89)) {
      return 'image/gif';
    }
    if (_isWebP(bytes)) return 'image/webp';
    if (_leadsWith(bytes, _bmp)) return 'image/bmp';
    return null;
  }

  /// WebP is the one that is not a prefix: `RIFF`, four bytes of length, then
  /// `WEBP`.
  static bool _isWebP(Uint8List bytes) =>
      _leadsWith(bytes, _riff) && _matchesAt(bytes, _webp, 8);

  static bool _leadsWith(Uint8List bytes, List<int> magic) =>
      _matchesAt(bytes, magic, 0);

  static bool _matchesAt(Uint8List bytes, List<int> magic, int offset) {
    if (bytes.length < offset + magic.length) return false;
    for (var index = 0; index < magic.length; index++) {
      if (bytes[offset + index] != magic[index]) return false;
    }
    return true;
  }

  static const List<int> _png = [
    0x89,
    0x50,
    0x4e,
    0x47,
    0x0d,
    0x0a,
    0x1a,
    0x0a,
  ];
  static const List<int> _jpeg = [0xff, 0xd8, 0xff];
  static const List<int> _gif87 = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61];
  static const List<int> _gif89 = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61];
  static const List<int> _riff = [0x52, 0x49, 0x46, 0x46];
  static const List<int> _webp = [0x57, 0x45, 0x42, 0x50];
  static const List<int> _bmp = [0x42, 0x4d];
}
