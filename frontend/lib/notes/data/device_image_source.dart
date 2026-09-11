import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import '../domain/note_image_source.dart';

/// The device's own gallery and camera, behind [NoteImageSource].
///
/// **The one file in the tree that names `image_picker`.** Everything above
/// it deals in bytes and in this project's own [ImageSourceDenied], so the
/// plugin can be swapped, faked or removed without a single edit outside this
/// file — and a screen cannot accidentally start depending on an `XFile`.
///
/// No permission is asked for and none is declared. Android's system photo
/// picker hands over a picture without the app holding any storage
/// permission, and the camera intent is the camera app's own; adding a
/// permission library would buy a dialog nobody needs and a permission this
/// app does not want.
class DeviceImageSource implements NoteImageSource {
  DeviceImageSource({ImagePicker? picker}) : _picker = picker ?? ImagePicker();

  final ImagePicker _picker;

  /// The longest edge a picked picture is asked for, and the quality it is
  /// asked for it at.
  ///
  /// **This is where a photograph is made small enough to attach**, and the
  /// only place it happens: a modern phone camera produces something several
  /// times the blob cap, and asking the platform for a bounded copy costs
  /// nothing here, where re-encoding one in Dart would cost seconds of the
  /// UI isolate and lose a PNG's transparency on the way. Android and iOS
  /// honour it; the desktops and the web ignore it and hand over the file as
  /// it is, which is what the cap is for.
  ///
  /// Bounding on Android has a second effect worth knowing about: it
  /// re-encodes, which is what turns a HEIC the gallery offers into
  /// something this client can draw. What it comes back as is not knowable in
  /// advance, which is why nothing downstream trusts a declared type.
  static const double _longestEdge = 2560;
  static const int _quality = 88;

  @override
  Future<List<Uint8List>> pickFromGallery() {
    return _asking(() async {
      final picked = await _picker.pickMultiImage(
        maxWidth: _longestEdge,
        maxHeight: _longestEdge,
        imageQuality: _quality,
      );
      return [for (final file in picked) await file.readAsBytes()];
    });
  }

  @override
  Future<Uint8List?> takePhoto() {
    return _asking(() async {
      final picked = await _picker.pickImage(
        source: ImageSource.camera,
        maxWidth: _longestEdge,
        maxHeight: _longestEdge,
        imageQuality: _quality,
      );
      if (picked == null) return null;
      return picked.readAsBytes();
    });
  }

  /// Runs [ask] and turns a refused camera or gallery into this project's own
  /// [ImageSourceDenied].
  ///
  /// Only the denials are translated. Everything else the platform can fail
  /// with — a device with no camera at all, a decoder that gave up, a channel
  /// that broke — is left as it is for the caller to report and log: a
  /// failure dressed up as "permission declined" sends the user to a settings
  /// screen that will not help.
  Future<T> _asking<T>(Future<T> Function() ask) async {
    try {
      return await ask();
    } on PlatformException catch (error) {
      if (_isADenial(error.code)) throw const ImageSourceDenied();
      rethrow;
    }
  }

  static bool _isADenial(String code) =>
      code == 'camera_access_denied' ||
      code == 'photo_access_denied' ||
      code == 'camera_access_restricted';
}
