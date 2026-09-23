import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'measure_picture.dart';
import 'picked_picture.dart';
import 'picture_picker.dart';

/// The device's own gallery and camera, behind [PicturePicker].
///
/// **The one file in this tree that names `image_picker`.** Everything
/// above it deals in [Picked] and [PickingDeclined], so the plugin can
/// be swapped or faked without an edit outside this file.
///
/// No permission is asked for and none is declared. Android's Photo
/// Picker hands a picture over without any storage permission, and the
/// camera is the camera app's own intent; declaring the camera
/// permission is what would turn that intent into a runtime dialog.
class DevicePicturePicker implements PicturePicker {
  const DevicePicturePicker();

  /// The longest edge a picture is asked for, and the quality it is
  /// re-encoded at — the numbers `frontend/` shipped.
  ///
  /// **Load-bearing twice.** It is what makes a phone camera's photo
  /// small enough for the core's byte cap. And on Android asking for a
  /// bounded copy re-encodes: a gallery HEIC, which the core does not
  /// read, comes back as a JPEG it does. The re-encode turns no pixel —
  /// the camera's rotation tag is copied across — so a photo's upright
  /// shape is [measurePicture]'s to find, not this bound's.
  static const double _longestEdge = 2560;
  static const int _quality = 88;

  @override
  Future<List<Picked>> pickFromGallery() => _asking(() async {
    final files = await ImagePicker().pickMultiImage(
      maxWidth: _longestEdge,
      maxHeight: _longestEdge,
      imageQuality: _quality,
    );
    return [for (final file in files) await _measured(file)];
  });

  @override
  Future<Picked?> takePhoto() => _asking(() async {
    final file = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: _longestEdge,
      maxHeight: _longestEdge,
      imageQuality: _quality,
    );
    return file == null ? null : _measured(file);
  });

  Future<Picked> _measured(XFile file) async =>
      measurePicture(await file.readAsBytes(), mime: file.mimeType ?? '');

  /// Runs [ask], turning a refused gallery or camera into
  /// [PickingDeclined] and leaving every other failure as it is.
  Future<T> _asking<T>(Future<T> Function() ask) async {
    try {
      return await ask();
    } on PlatformException catch (error) {
      if (_isADenial(error.code)) throw const PickingDeclined();
      rethrow;
    }
  }

  static bool _isADenial(String code) =>
      code == 'camera_access_denied' ||
      code == 'photo_access_denied' ||
      code == 'camera_access_restricted';
}
