import 'dart:typed_data';
import 'dart:ui' as ui;

import 'picked_picture.dart';

/// Measures [bytes] with the platform's decoder: the header only, no
/// frame decoded, both native handles released whatever happens.
///
/// A decoder that cannot read them answers [UnreadablePicture] rather
/// than throwing: that is the one refusal this shell can know before
/// the core is asked, and it is about these bytes, not the account.
///
/// **The numbers are the picture as it is seen**, the camera's rotation
/// tag applied: the decoder turns a photo stored on its side before it
/// answers, as it does when it draws one. A width and height read
/// straight off the header would be transposed for most phone photos,
/// because the picker hands back the pixels as the sensor stored them
/// (`mobile/doc/architecture/pictures.md`).
Future<Picked> measurePicture(Uint8List bytes, {required String mime}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    return PickedPicture(
      bytes: bytes,
      width: descriptor.width,
      height: descriptor.height,
      mime: mime,
    );
  } on Object {
    return const UnreadablePicture();
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
