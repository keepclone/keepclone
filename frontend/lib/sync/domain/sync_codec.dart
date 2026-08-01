import 'dart:convert';

/// Wraps and unwraps everything the client syncs, so content leaves the device
/// in a self-describing envelope:
///
/// ```json
/// {"v": 1, "enc": "none", "data": "<payload>"}
/// ```
///
/// The backend never looks inside it (backend/doc/architecture.md), which is
/// what allows end-to-end encryption to be added later as a client-only
/// change: an encrypting codec sets `enc` to its scheme and puts ciphertext in
/// `data`, and the server keeps storing the same opaque string.
///
/// The envelope exists from v1 precisely so that migration finds a version
/// marker already in place, and so a device running an older build can tell
/// "this is encrypted and I cannot read it" apart from "this is corrupt".
abstract class SyncCodec {
  /// Wraps [payload] for transmission.
  String encode(String payload);

  /// Unwraps a payload produced by [encode], on this or another device.
  ///
  /// Throws [SyncCodecException] when the envelope is unreadable, including
  /// when it was written by a codec this one cannot handle.
  String decode(String envelope);
}

class SyncCodecException implements Exception {
  const SyncCodecException(this.message);

  final String message;

  @override
  String toString() => 'SyncCodecException: $message';
}

/// The v1 codec: envelopes payloads without encrypting them.
///
/// Appropriate for the current deployment target, a server the user runs
/// themselves on a private network. Opting into encryption later means
/// swapping in a different [SyncCodec], not changing any caller.
class PlaintextSyncCodec implements SyncCodec {
  const PlaintextSyncCodec();

  static const int _version = 1;
  static const String _encoding = 'none';

  @override
  String encode(String payload) =>
      jsonEncode({'v': _version, 'enc': _encoding, 'data': payload});

  @override
  String decode(String envelope) {
    final Object? decoded;
    try {
      decoded = jsonDecode(envelope);
    } on FormatException catch (error) {
      throw SyncCodecException('payload is not valid JSON: ${error.message}');
    }

    if (decoded is! Map<String, Object?>) {
      throw SyncCodecException('expected an envelope object, got $decoded');
    }

    final encoding = decoded['enc'];
    if (encoding != _encoding) {
      throw SyncCodecException(
        'cannot read payloads encoded with "$encoding"; '
        'this build only understands "$_encoding"',
      );
    }

    final data = decoded['data'];
    if (data is! String) {
      throw const SyncCodecException('envelope has no string "data" field');
    }
    return data;
  }
}
