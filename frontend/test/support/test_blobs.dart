import 'dart:typed_data';

import 'package:keepclone/database/app_database.dart';
import 'package:keepclone/sync/domain/blob_bytes.dart';
import 'package:keepclone/sync/domain/blob_transport.dart';

/// Every blob address more than one note on this device names, with the
/// notes that name it. Empty is the rule: an attachment belongs to exactly one
/// note (`doc/adr/0014-attachments-as-content-addressed-blobs.md`).
Future<Map<String, Set<String>>> addressesNamedByTwoNotes(
  AppDatabase database,
) async {
  final notesByAddress = <String, Set<String>>{};
  for (final row in await database.select(database.noteAttachments).get()) {
    notesByAddress.putIfAbsent(row.ciphertextHash, () => {}).add(row.noteId);
  }
  return {
    for (final entry in notesByAddress.entries)
      if (entry.value.length > 1) entry.key: entry.value,
  };
}

/// Attachment bytes in a map, which is what the port exists for: a test can
/// hold a blob without a directory, and can make a write fail on demand.
class InMemoryBlobBytes implements BlobBytes {
  final Map<String, List<int>> written = {};

  /// Set to make the next and every following [write] throw, standing in for
  /// a device that cannot write the bytes at all.
  bool refuseWrites = false;

  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    if (refuseWrites) {
      throw const FileSystemFailure('this device cannot write blob bytes');
    }
    written[ciphertextHash] = List<int>.unmodifiable(bytes);
  }

  @override
  Future<List<int>?> read(String ciphertextHash) async =>
      written[ciphertextHash];

  @override
  Future<void> remove(String ciphertextHash) async {
    written.remove(ciphertextHash);
  }
}

/// What [InMemoryBlobBytes] throws when it is told to refuse.
///
/// A type of its own so a test asserts on the failure it arranged rather than
/// on whatever else might have thrown.
class FileSystemFailure implements Exception {
  const FileSystemFailure(this.message);

  final String message;

  @override
  String toString() => 'FileSystemFailure: $message';
}

/// A blob server that fails whatever it is asked, so a test that reaches it
/// fails loudly instead of waiting on a transfer nothing under test should
/// start.
class UnreachableBlobServer implements BlobTransport {
  @override
  Future<void> upload(String ciphertextHash, List<int> bytes) =>
      throw StateError('nothing here reaches a blob server');

  @override
  Future<Uint8List?> download(String ciphertextHash) =>
      throw StateError('nothing here reaches a blob server');

  @override
  Future<List<StoredBlob>> storedSet() =>
      throw StateError('nothing here reaches a blob server');

  @override
  Future<CollectionOutcome> collect({
    required int observedSeq,
    required List<String> ciphertextHashes,
  }) => throw StateError('nothing here reaches a blob server');
}
