import 'dart:typed_data';

/// Where a picture comes into a note from: the device's gallery, or its
/// camera.
///
/// A port rather than a plugin call, and what it buys is that the plugin is
/// named in exactly one file (`notes/data/device_image_source.dart`). Neither
/// this domain nor a screen ever holds a type belonging to it — a declined
/// permission arrives here as [ImageSourceDenied], and a picture arrives as
/// bytes.
///
/// Bytes, not files. What is attached is a blob, and every judgement made
/// about a picture — its size, its type, its dimensions — is made on the
/// bytes themselves ([AttachableImage]), because a path and a declared media
/// type are both things the device can be wrong about.
///
/// **Bounding the picture is the implementation's, not the caller's.** An
/// adapter asks the platform for a picture no larger than this client wants
/// to seal, which is the only place where a photograph can be made smaller
/// without decoding and re-encoding it here.
abstract interface class NoteImageSource {
  /// The pictures the user chose from the gallery, in the order the device
  /// hands them over.
  ///
  /// Several at once, because choosing five photographs is one gesture in
  /// every gallery this app runs against. Empty for a pick the user backed
  /// out of, which is not a failure.
  ///
  /// Throws [ImageSourceDenied] where the device refuses access outright.
  Future<List<Uint8List>> pickFromGallery();

  /// The photograph the camera took, or null when the user came back without
  /// one.
  ///
  /// One at a time: a camera hands back a picture and closes, so a second
  /// photograph is a second gesture.
  ///
  /// Throws [ImageSourceDenied] where the device refuses the camera.
  Future<Uint8List?> takePhoto();
}

/// The device would not open the camera or the gallery.
///
/// This project's own type rather than the plugin's `PlatformException`, so
/// that the thing a screen catches to say "permission was declined" is one
/// the domain declares.
///
/// **Not the same as coming back empty-handed.** A user who opens the gallery
/// and backs out has chosen nothing, which is an ordinary outcome; this is
/// the device saying the question may not be asked at all, and it is the one
/// outcome that has to be reported.
class ImageSourceDenied implements Exception {
  const ImageSourceDenied();

  @override
  String toString() =>
      'ImageSourceDenied: this device refused access to its pictures';
}
