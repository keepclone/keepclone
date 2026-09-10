import 'package:keepclone/sync/domain/blob_bytes.dart';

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
