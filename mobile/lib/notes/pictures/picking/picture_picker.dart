import 'picked_picture.dart';

/// Where a note's pictures come from: the device's gallery and camera.
///
/// A port, so that everything above it runs in `fvm flutter test`
/// with no platform channel answering. The one implementation that
/// names a plugin is `device_picture_picker.dart`.
abstract interface class PicturePicker {
  /// Every picture the person chose, in the order chosen, each measured
  /// or marked unreadable. Empty for a person who came back with
  /// nothing, which is an ordinary thing and says nothing.
  ///
  /// Throws [PickingDeclined] where the device refuses access outright.
  Future<List<Picked>> pickFromGallery();

  /// The one photograph taken, or null for a person who came back
  /// without taking it.
  ///
  /// Throws [PickingDeclined] where the device refuses the camera.
  Future<Picked?> takePhoto();
}

/// The device refused to open its gallery or its camera at all.
///
/// Only a refusal is this; every other way the platform fails is left
/// as it is, because "access was declined" sends a person to a setting
/// that will not help with a broken channel.
final class PickingDeclined implements Exception {
  const PickingDeclined();

  @override
  String toString() => 'PickingDeclined: the device refused access';
}
