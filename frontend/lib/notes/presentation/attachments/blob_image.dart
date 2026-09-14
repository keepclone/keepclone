import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:logging/logging.dart';

import '../../../core/crypto/crypto_suite.dart';
import '../../../sync/domain/blob_service.dart';

final _logger = Logger('BlobImage');

/// An attachment's bytes as an [ImageProvider], addressed by the blob's
/// ciphertext hash.
///
/// **Keyed on the hash alone, deliberately.** That is what makes Flutter's
/// own [ImageCache] dedup the decoded frame across the card, the editor and
/// the viewer: one decode for one picture, however many times it is on
/// screen. It is safe because an address is SHA-256 over bytes sealed under a
/// per-blob random content key — two accounts sharing an address means they
/// hold byte-identical sealed blobs, which is the same blob
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
///
/// **There is no cache of this task's own.** The image cache above already
/// dedups by key across every screen, and the bytes underneath are the blob
/// store's, which keeps every picture a note names and lets go only of what
/// none does (`frontend/doc/architecture/attachments.md`).
///
/// **The pipeline is read where it is used and never captured.** It belongs
/// to one session and is rebuilt when that changes, so a provider holding one
/// directly would go on asking the previous account's keys for bytes and draw
/// placeholders that never resolve. [blobService] is asked at the moment the
/// load runs.
class BlobImage extends ImageProvider<String> {
  BlobImage(this.ciphertextHash, {required this.blobService});

  /// The blob's address, which is both what is fetched and the cache key.
  final String ciphertextHash;

  /// The account's attachment pipeline as it stands now, or null with nobody
  /// signed in.
  final BlobService? Function() blobService;

  @override
  Future<String> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<String>(ciphertextHash);

  @override
  ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _decoded(key, decode),
      scale: 1,
      debugLabel: 'BlobImage($key)',
    );
  }

  /// The blob, opened and decoded once.
  ///
  /// Every failure reaches the tile as it is: which of them is a picture that
  /// may still arrive and which is one that never will is the tile's
  /// decision, not this one's ([blobCanStillArrive]).
  Future<ui.Codec> _decoded(String key, ImageDecoderCallback decode) async {
    final service = blobService();
    if (service == null) throw const NobodyIsSignedIn();
    final plaintext = await service.open(key);
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      Uint8List.fromList(plaintext),
    );
    return decode(buffer);
  }

  /// Two providers for one blob are one provider, so a rebuild that mints a
  /// fresh closure does not re-resolve the stream.
  @override
  bool operator ==(Object other) =>
      other is BlobImage && other.ciphertextHash == ciphertextHash;

  @override
  int get hashCode => ciphertextHash.hashCode;

  @override
  String toString() => 'BlobImage($ciphertextHash)';
}

/// No session, so there is nobody to ask for the bytes yet.
///
/// Not a missing blob: signing back in is what fixes it, which is why it
/// reads as a picture that has not arrived rather than as a broken one.
class NobodyIsSignedIn implements Exception {
  const NobodyIsSignedIn();

  @override
  String toString() => 'NobodyIsSignedIn: no session holds the account keys';
}

/// Whether [error] draws the flat placeholder or the broken glyph.
///
/// Both fill exactly the box the picture would have filled. The placeholder
/// is for a picture that may still turn up, and the glyph for bytes that
/// arrived and can never be drawn.
///
/// ```yaml
/// placeholder:  [in flight, no session, BlobNotYetStored, DecryptionFailure,
///                BlobDeleted]
/// broken glyph: [BlobAddressMismatch, BlobEnvelopeException]
/// ```
///
/// [BlobNotYetStored] is on the hopeful side because a note reaches the
/// account before its bytes: the device that attached the picture uploads
/// it on a pass of its own, the address is asked for again, and the tile
/// draws the picture once it arrives
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md`, "What a device
/// draws"). [DecryptionFailure] is there because a keyring arriving later
/// opens the bytes this device already holds, and the account is entitled
/// to them -- the wrong key for an epoch and an epoch this keyring does not
/// hold yet alike. [BlobAddressMismatch] is on the other side because the server
/// handed back bytes that are not the ones the note named, and nothing about
/// waiting changes that — it is logged severe where it is drawn, because it
/// is a server or a build being wrong rather than an account missing
/// something. Bytes that are not a blob this build reads are the same.
///
/// **[BlobDeleted] never draws the glyph**, though it will never arrive
/// either. The answer is remembered, and the notes read models leave the
/// picture out from then on, so the card, the grid and the viewer lay out
/// without it a moment later. A broken tile or a "removed" mark in between
/// would tell the user about something they did not do here and cannot act
/// on (`doc/adr/0014-attachments-as-content-addressed-blobs.md`, "What a
/// device draws").
bool blobCanStillArrive(Object error) => switch (error) {
  NobodyIsSignedIn() => true,
  BlobNotYetStored() => true,
  DecryptionFailure() => true,
  BlobDeleted() => true,
  _ => false,
};

/// Says loudly what only a wrong server or a wrong build can produce.
///
/// Called by the tile that drew the failure rather than by the load, so it
/// is said once per picture on screen instead of once per retry of a stream
/// nobody is watching.
void reportIfTheServerIsWrong(Object error) {
  if (error is BlobAddressMismatch) _logger.severe('$error');
}
