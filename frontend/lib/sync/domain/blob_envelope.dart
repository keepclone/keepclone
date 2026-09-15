import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../auth/domain/keyring.dart';
import '../../core/crypto/crypto_suite.dart';

/// SHA-256 over [bytes], lowercase hex.
///
/// The shape every blob address has, on this side and on the server's:
/// `CIPHERTEXT_HASH_PATTERN` in the backend's `AttachmentDtos.kt` is these
/// same 64 characters, and an upload is verified by hashing the body again.
///
/// The device-local plaintext index goes through the same function, because
/// the two hashes are one digest over different bytes -- the address is over
/// what is uploaded, the index over what was sealed.
String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Whether [value] is shaped like a blob address at all.
///
/// One predicate rather than a regular expression per caller: the shape is a
/// cross-client contract, and two copies of it drift. An address reaches a
/// caller from a note record another device wrote, so everything that takes
/// one -- the file store that turns it into a path, the note entry that
/// carries it -- asks the same question here.
bool isBlobAddress(String value) => _blobAddress.hasMatch(value);

/// Refuses [value] unless it is shaped like a blob address.
///
/// What every implementation of `BlobBytes` calls before it stores or looks
/// anything up, so that the two of them cannot come to accept different
/// things: one has to check because a filename is a path, and the other
/// checks so that the refusal belongs to the port rather than to whatever
/// happens to be underneath it.
///
/// Throws [ArgumentError] naming `ciphertextHash`, which is what the port
/// calls this everywhere it appears.
void requireBlobAddress(String value) {
  if (isBlobAddress(value)) return;
  throw ArgumentError.value(
    value,
    'ciphertextHash',
    'a blob address is 64 lowercase hex characters',
  );
}

final RegExp _blobAddress = RegExp(r'^[0-9a-f]{64}$');

/// A byte string that is not a blob this build can read.
///
/// Separate from [DecryptionFailure], which is what a blob that *is* framed
/// correctly and does not open throws: this one says the framing was wrong
/// before any key was tried, and no key would have helped.
class BlobEnvelopeException implements Exception {
  const BlobEnvelopeException(this.message);

  final String message;

  @override
  String toString() => 'BlobEnvelopeException: $message';
}

/// One sealed blob: the byte string that is uploaded, and the address it is
/// uploaded to.
class SealedBlob {
  const SealedBlob({required this.ciphertextHash, required this.bytes});

  /// SHA-256 of [bytes], which is where this blob lives on the server and
  /// what a note record names it by.
  final String ciphertextHash;

  final Uint8List bytes;
}

/// Turns attachment bytes into the byte string that is stored and uploaded,
/// and back.
///
/// The blob is **self-contained**: a fixed binary header in front of the
/// ciphertext, and the address is SHA-256 over the whole thing. Written out
/// here field by field because it is a cross-client contract -- another
/// implementation has to reproduce it byte for byte, and `doc/encryption.md`
/// is where it is specified:
///
/// ```text
/// offset  size   field
/// ------  ----   -----------------------------------------
/// 0       1      format version (1)
/// 1       4      epoch number, uint32 big-endian
/// 5       24     wrapped-key nonce
/// 29      48     wrapped content key (32 key + 16 tag)
/// 77      24     content nonce
/// 101     ...    ciphertext + Poly1305 tag
/// ```
///
/// **Fixed offsets rather than length prefixes.** Every field has exactly one
/// size in `aead-1`, and a length a reader trusts is a length an attacker
/// sets. Version 1 *is* `aead-1`, the way the record envelope's `enc` names
/// its suite; a version byte that is not 1 is refused rather than guessed at.
///
/// **Binary rather than the record envelope's JSON and base64url.** Base64
/// would cost a third of 10 MiB on the wire and again in heap, twice over.
/// The structure is [Aead1SyncCodec]'s -- a fresh content key per blob,
/// wrapped under the account's active epoch -- and the encoding deliberately
/// is not; that difference is the whole reason the two are not one class.
///
/// **No additional authenticated data.** A record binds its id because a host
/// could otherwise splice one record's ciphertext onto another. A blob has no
/// such address to be moved to: its name *is* the hash of these bytes, and
/// the note that names it is sealed under its own record id
/// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
class BlobEnvelope {
  const BlobEnvelope({required CryptoSuite suite, required Keyring keyring})
    : _suite = suite,
      _keyring = keyring;

  /// The one framing this build writes and the only one it reads.
  static const int formatVersion = 1;

  static const int _epochOffset = 1;
  static const int _wrappedKeyNonceOffset = 5;
  static const int _wrappedKeyOffset = 29;
  static const int _contentNonceOffset = 77;

  /// Where the ciphertext starts, which is also how long the header is.
  static const int headerLength = 101;

  static const int _nonceLength = 24;
  static const int _wrappedKeyLength = 48;

  /// The Poly1305 tag the suite appends to every ciphertext.
  static const int tagLength = 16;

  /// What sealing costs on top of the plaintext, so a caller can refuse
  /// bytes that would exceed the server's per-blob ceiling before it seals
  /// them.
  static const int overheadBytes = headerLength + tagLength;

  final CryptoSuite _suite;
  final Keyring _keyring;

  /// Seals [plaintext] under a fresh content key and answers with the bytes
  /// to upload and the address they belong at.
  Future<SealedBlob> seal(List<int> plaintext) async {
    final epoch = _keyring.activeEpoch;
    if (epoch.number < 0 || epoch.number > 0xffffffff) {
      throw BlobEnvelopeException(
        'epoch ${epoch.number} does not fit the four bytes the framing '
        'gives it',
      );
    }

    final contentKey = _suite.newKey();
    final content = await _suite.seal(key: contentKey, plaintext: plaintext);
    final wrappedKey = await _suite.seal(key: epoch.key, plaintext: contentKey);
    _requireFraming(content, wrappedKey);

    final bytes = Uint8List(headerLength + content.ciphertext.length);
    bytes[0] = formatVersion;
    _writeEpoch(bytes, epoch.number);
    bytes.setRange(_wrappedKeyNonceOffset, _wrappedKeyOffset, wrappedKey.nonce);
    bytes.setRange(
      _wrappedKeyOffset,
      _contentNonceOffset,
      wrappedKey.ciphertext,
    );
    bytes.setRange(_contentNonceOffset, headerLength, content.nonce);
    bytes.setRange(headerLength, bytes.length, content.ciphertext);

    return SealedBlob(ciphertextHash: sha256Hex(bytes), bytes: bytes);
  }

  /// Opens what [seal] produced, on this or another device.
  ///
  /// Throws [BlobEnvelopeException] when [bytes] are not this framing at all,
  /// and [DecryptionFailure] when they are and no key on this device opens
  /// them -- the distinction a caller needs, because the first can never
  /// become readable and the second becomes readable the moment the right
  /// epoch arrives.
  Future<List<int>> open(List<int> bytes) async {
    if (bytes.length < overheadBytes) {
      throw BlobEnvelopeException(
        'a blob is at least $overheadBytes bytes; this one is '
        '${bytes.length}',
      );
    }
    if (bytes[0] != formatVersion) {
      throw BlobEnvelopeException(
        'cannot read blob format ${bytes[0]}; this build writes and reads '
        'format $formatVersion',
      );
    }

    final number = _readEpoch(bytes);
    final epoch = _keyring.epoch(number);
    if (epoch == null) {
      // A key this device does not hold yet, and not bytes that are wrong:
      // the framing read, and the epoch arriving is what opens them.
      throw DecryptionFailure(
        'no key on this device opens this blob; it was sealed under epoch '
        '$number, which this keyring does not hold yet',
      );
    }

    final contentKey = await _suite.open(
      key: epoch.key,
      sealed: Sealed(
        nonce: bytes.sublist(_wrappedKeyNonceOffset, _wrappedKeyOffset),
        ciphertext: bytes.sublist(_wrappedKeyOffset, _contentNonceOffset),
      ),
    );

    return _suite.open(
      key: contentKey,
      sealed: Sealed(
        nonce: bytes.sublist(_contentNonceOffset, headerLength),
        ciphertext: bytes.sublist(headerLength),
      ),
    );
  }

  /// Refuses a suite whose fields are not the sizes the fixed offsets above
  /// were cut for, rather than writing a blob nothing can ever open.
  void _requireFraming(Sealed content, Sealed wrappedKey) {
    final wrong =
        content.nonce.length != _nonceLength ||
        wrappedKey.nonce.length != _nonceLength ||
        wrappedKey.ciphertext.length != _wrappedKeyLength;
    if (wrong) {
      throw BlobEnvelopeException(
        'the crypto suite produced fields this framing has no room for; '
        'format $formatVersion is ${_suite.name} and nothing else',
      );
    }
  }

  void _writeEpoch(Uint8List bytes, int number) {
    bytes[_epochOffset] = (number >> 24) & 0xff;
    bytes[_epochOffset + 1] = (number >> 16) & 0xff;
    bytes[_epochOffset + 2] = (number >> 8) & 0xff;
    bytes[_epochOffset + 3] = number & 0xff;
  }

  int _readEpoch(List<int> bytes) =>
      (bytes[_epochOffset] << 24) |
      (bytes[_epochOffset + 1] << 16) |
      (bytes[_epochOffset + 2] << 8) |
      bytes[_epochOffset + 3];
}
