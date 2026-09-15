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
    requireBlobAddress(ciphertextHash);
    await _database
        .into(_database.blobContents)
        .insertOnConflictUpdate(
          BlobContentsCompanion.insert(
            ciphertextHash: ciphertextHash,
            // A sealed blob arrives as a `Uint8List` already
            // (`BlobEnvelope.seal`) and is up to 10 MiB, so copying it to
            // satisfy the column's type would double the largest allocation
            // this app makes and buy nothing: a blob is immutable at its
            // address, so nobody writes to those bytes again.
            bytes: bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
          ),
        );
  }

  @override
  Future<List<int>?> read(String ciphertextHash) async {
    requireBlobAddress(ciphertextHash);
    final row =
        await (_database.select(_database.blobContents)
              ..where((row) => row.ciphertextHash.equals(ciphertextHash)))
            .getSingleOrNull();
    return row?.bytes;
  }

  @override
  Future<void> remove(String ciphertextHash) async {
    requireBlobAddress(ciphertextHash);
    await (_database.delete(
      _database.blobContents,
    )..where((row) => row.ciphertextHash.equals(ciphertextHash))).go();
  }
}
