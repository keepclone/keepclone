import 'dart:convert';

import '../../auth/domain/keyring.dart';
import '../../core/crypto/crypto_suite.dart';

/// Wraps and unwraps everything the client syncs, so content leaves the device
/// in a self-describing envelope:
///
/// ```json
/// {"v": 1, "enc": "none", "data": "<payload>"}
/// ```
///
/// The backend never looks inside it (`backend/doc/architecture/slices.md`),
/// which is what makes end-to-end encryption a client-only concern: an
/// encrypting codec sets `enc` to its scheme and puts ciphertext in `data`,
/// and the server keeps storing the same opaque string.
///
/// The envelope carries a version marker from v1 precisely so a device running
/// an older build can tell "this is encrypted and I cannot read it" apart from
/// "this is corrupt".
///
/// [recordId] is not decoration: it is bound into the ciphertext as additional
/// authenticated data, so a host cannot move one record's content onto
/// another. Codecs that do not encrypt ignore it (`doc/encryption.md`).
abstract class SyncCodec {
  /// Wraps [payload] for transmission.
  Future<String> encode(String payload, {required String recordId});

  /// Unwraps a payload produced by [encode], on this or another device.
  ///
  /// Throws [SyncCodecException] when the envelope is unreadable, including
  /// when it was written by a codec this one cannot handle, and when
  /// [recordId] is not the record it was sealed for.
  Future<String> decode(String envelope, {required String recordId});
}

class SyncCodecException implements Exception {
  const SyncCodecException(this.message);

  final String message;

  @override
  String toString() => 'SyncCodecException: $message';
}

/// Envelopes payloads without encrypting them.
///
/// Kept, and still a legal value of `enc`, for two reasons: the tests and
/// fixtures are far easier to read against it, and records written before
/// encryption existed carry `enc: "none"` and must stay readable. Nothing in
/// the shipping app writes these any more
/// (`doc/adr/0005-end-to-end-encryption-is-always-on.md`).
class PlaintextSyncCodec implements SyncCodec {
  const PlaintextSyncCodec();

  static const int _version = 1;
  static const String _encoding = 'none';

  @override
  Future<String> encode(String payload, {required String recordId}) async =>
      jsonEncode({'v': _version, 'enc': _encoding, 'data': payload});

  @override
  Future<String> decode(String envelope, {required String recordId}) async {
    final decoded = _envelopeOf(envelope);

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

/// The `aead-1` codec: every record version sealed under its own content key.
///
/// The layout is specified in `doc/encryption.md` and written out here field
/// by field, because it is a cross-client contract — another implementation
/// has to reproduce it byte for byte:
///
/// ```json
/// {
///   "v": 1,
///   "enc": "aead-1",
///   "wrapped_keys": [
///     {"scheme": "epoch", "epoch": 1, "nonce": "…", "key": "…"}
///   ],
///   "nonce": "…",
///   "data": "…"
/// }
/// ```
///
/// A **fresh content key per record version**, wrapped under the account's
/// epoch key, rather than encrypting content under the epoch key directly.
/// That indirection is what lets sharing add a second entry to `wrapped_keys`
/// later without re-encrypting a byte of content.
///
/// It also reads records this codec did not write: `enc: "none"` envelopes
/// from before encryption existed still open, because refusing them would
/// strand an account's history rather than protect it.
class Aead1SyncCodec implements SyncCodec {
  const Aead1SyncCodec({required CryptoSuite suite, required Keyring keyring})
    : _suite = suite,
      _keyring = keyring;

  static const int _version = 1;
  static const String _encoding = 'aead-1';
  static const String _epochScheme = 'epoch';

  final CryptoSuite _suite;
  final Keyring _keyring;

  @override
  Future<String> encode(String payload, {required String recordId}) async {
    final epoch = _keyring.activeEpoch;
    final aad = _aad(recordId);
    final contentKey = _suite.newKey();

    final content = await _suite.seal(
      key: contentKey,
      plaintext: utf8.encode(payload),
      aad: aad,
    );
    final wrappedKey = await _suite.seal(
      key: epoch.key,
      plaintext: contentKey,
      aad: aad,
    );

    return jsonEncode({
      'v': _version,
      'enc': _encoding,
      'wrapped_keys': [
        {
          'scheme': _epochScheme,
          'epoch': epoch.number,
          'nonce': _encodeBytes(wrappedKey.nonce),
          'key': _encodeBytes(wrappedKey.ciphertext),
        },
      ],
      'nonce': _encodeBytes(content.nonce),
      'data': _encodeBytes(content.ciphertext),
    });
  }

  @override
  Future<String> decode(String envelope, {required String recordId}) async {
    final decoded = _envelopeOf(envelope);

    final encoding = decoded['enc'];
    if (encoding == PlaintextSyncCodec._encoding) {
      return const PlaintextSyncCodec().decode(envelope, recordId: recordId);
    }
    if (encoding != _encoding) {
      throw SyncCodecException(
        'cannot read payloads encoded with "$encoding"; '
        'this build understands "$_encoding" and "none"',
      );
    }

    final aad = _aad(recordId);
    final contentKey = await _unwrapContentKey(decoded, aad);

    try {
      return utf8.decode(
        await _suite.open(
          key: contentKey,
          sealed: Sealed(
            nonce: _decodeBytes(decoded['nonce'], 'nonce'),
            ciphertext: _decodeBytes(decoded['data'], 'data'),
          ),
          aad: aad,
        ),
      );
    } on DecryptionFailure catch (error) {
      // Reached when the content was tampered with, or when it was sealed for
      // a different record: the id is bound in, so a spliced ciphertext fails
      // here rather than opening as somebody else's note.
      throw SyncCodecException(
        'cannot open record $recordId: ${error.message}',
      );
    }
  }

  /// Opens the first wrapped key this device holds the epoch for.
  ///
  /// A list rather than a single key because sharing will add entries to it;
  /// today an account has one epoch and every record carries exactly one.
  Future<List<int>> _unwrapContentKey(
    Map<String, Object?> envelope,
    List<int> aad,
  ) async {
    final wraps = envelope['wrapped_keys'];
    if (wraps is! List || wraps.isEmpty) {
      throw const SyncCodecException('envelope carries no wrapped key');
    }

    for (final wrap in wraps) {
      if (wrap is! Map<String, Object?>) continue;
      if (wrap['scheme'] != _epochScheme) continue;

      final number = wrap['epoch'];
      final epoch = number is int ? _keyring.epoch(number) : null;
      if (epoch == null) continue;

      try {
        return await _suite.open(
          key: epoch.key,
          sealed: Sealed(
            nonce: _decodeBytes(wrap['nonce'], 'wrapped key nonce'),
            ciphertext: _decodeBytes(wrap['key'], 'wrapped key'),
          ),
          aad: aad,
        );
      } on DecryptionFailure catch (error) {
        throw SyncCodecException('cannot unwrap content key: ${error.message}');
      }
    }

    throw const SyncCodecException(
      'no key on this device opens this record; it was written under an '
      'epoch this keyring does not hold',
    );
  }

  /// The record id, bound into every seal in the envelope.
  ///
  /// Both the content and the wrapped key take it, so neither can be moved to
  /// another record without the open failing.
  List<int> _aad(String recordId) => utf8.encode(recordId);
}

Map<String, Object?> _envelopeOf(String envelope) {
  final Object? decoded;
  try {
    decoded = jsonDecode(envelope);
  } on FormatException catch (error) {
    throw SyncCodecException('payload is not valid JSON: ${error.message}');
  }

  if (decoded is! Map<String, Object?>) {
    throw SyncCodecException('expected an envelope object, got $decoded');
  }
  return decoded;
}

String _encodeBytes(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

List<int> _decodeBytes(Object? value, String field) {
  if (value is! String) {
    throw SyncCodecException('envelope needs a string "$field", got $value');
  }
  try {
    return base64Url.decode(base64Url.normalize(value));
  } on FormatException {
    throw SyncCodecException('envelope field "$field" is not base64url');
  }
}
