/// The fallback for an engine with no header reader, everywhere but a
/// browser: one decoded frame, and its size.
///
/// No engine this app ships on takes it — `ImageDescriptor` is real on
/// Android, Linux and the VM — so it exists for an engine that loses its
/// reader rather than for one that has none today. The browser's half of
/// this pair is `picture_size_web.dart`, and what selects between them is
/// on `AttachableImage._measure`.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'attachable_image.dart';

/// The picture's size, taken off its first decoded frame.
///
/// [mime] is not read here: the engine sniffs the bytes itself. It is in
/// the signature because the browser's half needs it, and the two halves
/// are one contract.
///
/// A width or height of zero is refused for the reason a failure is: either
/// way there is no picture to lay out.
///
/// The codec is created by the first call and disposed in the `finally`,
/// because the call that fails is usually the second one: reading the header
/// succeeds and decoding the pixels does not, which would otherwise leave a
/// codec behind on every picture this client refuses.
///
/// Throws [ImageRefused], and nothing else.
Future<({int width, int height})> measurePictureSize(
  Uint8List bytes,
  String mime,
) async {
  final size = await _decodedSize(bytes);
  if (size.width <= 0 || size.height <= 0) {
    throw const ImageRefused(ImageRefusal.cannotBeDrawn);
  }
  return size;
}

Future<({int width, int height})> _decodedSize(Uint8List bytes) async {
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
