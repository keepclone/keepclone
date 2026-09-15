import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/blob_bytes.dart';
import '../domain/blob_envelope.dart';

/// Attachment bytes as one file per address, in a directory of their own.
///
/// What every build with a filesystem reaches the port through; a browser has
/// none and keeps the bytes in the database instead
/// (`database_blob_bytes.dart`).
///
/// The directory is handed in rather than resolved here. Asking the platform
/// where this installation writes belongs to the composition root
/// (`platform_storage.dart`); a slice that asked as well would be a second
/// opinion about it.
class FileBlobBytes implements BlobBytes {
  FileBlobBytes(this._directory);

  final Directory _directory;

  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    final target = _fileFor(ciphertextHash);
    await _directory.create(recursive: true);
    // Written beside the target and renamed onto it, because a process that
    // dies mid-write must not leave a truncated file that looks whole: a
    // rename within one directory is atomic, so the address either has all
    // of its bytes or none of them.
    final partial = File('${target.path}.part');
    await partial.writeAsBytes(bytes, flush: true);
    await partial.rename(target.path);
  }

  @override
  Future<List<int>?> read(String ciphertextHash) async {
    final file = _fileFor(ciphertextHash);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> remove(String ciphertextHash) async {
    final file = _fileFor(ciphertextHash);
    if (await file.exists()) await file.delete();
  }

  /// The only names this will open or create.
  ///
  /// An address reaches here from a note record, which is content another
  /// device wrote: without [requireBlobAddress], a hash of
  /// `../keepclone.sqlite` would be a path rather than a refusal. Checking it
  /// costs one match per call and makes the filename question closed.
  File _fileFor(String ciphertextHash) {
    requireBlobAddress(ciphertextHash);
    return File(p.join(_directory.path, ciphertextHash));
  }
}
