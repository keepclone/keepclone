import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/blob_bytes.dart';
import '../domain/blob_envelope.dart';

/// Attachment bytes as one row per address, in the app's own database.
///
/// What the web build reaches the port through, because a browser has no
/// filesystem and one storage is what was decided for it
/// (`doc/adr/0037-web-is-a-supported-target.md`). Nothing in here is
/// browser-specific: it is plain drift, so the contract it owes the port is
/// proved on the VM over an in-memory database rather than in a browser.
class DatabaseBlobBytes implements BlobBytes {
  const DatabaseBlobBytes(this._database);

  final AppDatabase _database;

  /// One statement, so there is no moment at which half the bytes are
  /// readable -- the write-beside-and-rename `FileBlobBytes` needs has no
  /// counterpart here, and needs none.
  @override
  Future<void> write(String ciphertextHash, List<int> bytes) async {
    _requireAddress(ciphertextHash);
    await _database
        .into(_database.blobContents)
        .insertOnConflictUpdate(
          BlobContentsCompanion.insert(
            ciphertextHash: ciphertextHash,
            bytes: Uint8List.fromList(bytes),
          ),
        );
  }

  @override
  Future<List<int>?> read(String ciphertextHash) async {
    _requireAddress(ciphertextHash);
    final row =
        await (_database.select(_database.blobContents)
              ..where((row) => row.ciphertextHash.equals(ciphertextHash)))
            .getSingleOrNull();
    return row?.bytes;
  }

  @override
  Future<void> remove(String ciphertextHash) async {
    _requireAddress(ciphertextHash);
    await (_database.delete(
      _database.blobContents,
    )..where((row) => row.ciphertextHash.equals(ciphertextHash))).go();
  }

  /// The only values this will store or look up.
  ///
  /// An address arrives here from a note record another device wrote, and a
  /// port whose two implementations disagree about what they accept is a port
  /// with two contracts. `FileBlobBytes` has to check because a filename is a
  /// path; nothing bad happens to a row keyed by a strange string, so this
  /// one checks to keep the refusal the port's rather than the filesystem's.
  void _requireAddress(String ciphertextHash) {
    if (isBlobAddress(ciphertextHash)) return;
    throw ArgumentError.value(
      ciphertextHash,
      'ciphertextHash',
      'a blob address is 64 lowercase hex characters',
    );
  }
}
