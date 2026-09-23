import 'dart:typed_data';

/// One picture a pick handed over: measured, or one the platform's
/// decoder could not read.
sealed class Picked {
  const Picked();
}

/// A picture as the core is handed it: the bytes, and what the
/// platform's decoder measured.
///
/// **The numbers are this shell's, the rules are the core's.** The core
/// checks both caps against them and sniffs the type from the bytes
/// itself; [mime] is what the picker declared, quoted back in a refusal
/// and written nowhere.
final class PickedPicture extends Picked {
  const PickedPicture({
    required this.bytes,
    required this.width,
    required this.height,
    required this.mime,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final String mime;
}

/// A picture the decoder found no frame in. It is refused before the
/// core is asked: nothing about the account follows from it, only that
/// this device cannot draw it.
final class UnreadablePicture extends Picked {
  const UnreadablePicture();
}
