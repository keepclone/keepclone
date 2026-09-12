import 'package:drift/drift.dart';

import '../../database/app_database.dart';

/// The `blobs` table: which attachments this device holds, and which of them
/// the server has confirmed.
///
/// Rows and queries only. *When* a blob is kept, what refuses one and what a
/// pending row costs are decided above this, in `BlobStore` and
/// `BlobService`. The bytes are not here at all -- they live behind
/// `BlobBytes`, and the two are ordered by the store.
class BlobRepository {
  BlobRepository(this._db);

  final AppDatabase _db;

  /// Records a blob this device holds, replacing whatever the same address
  /// already had.
  ///
  /// [uploadedAt] is null for a blob this device sealed and has not
  /// delivered, and the moment the server confirmed it for one that arrived
  /// from there -- a downloaded blob is on the server by definition, so
  /// uploading it back would be a round trip that proves what the download
  /// already did.
  Future<void> upsert({
    required String ciphertextHash,
    required String plaintextHash,
    required int sizeBytes,
    required DateTime storedAt,
    DateTime? uploadedAt,
  }) async {
    await _db
        .into(_db.blobs)
        .insertOnConflictUpdate(
          BlobsCompanion.insert(
            ciphertextHash: ciphertextHash,
            plaintextHash: plaintextHash,
            sizeBytes: sizeBytes,
            storedAt: storedAt,
            uploadedAt: Value(uploadedAt),
          ),
        );
  }

  /// The address this device already holds for these plaintext bytes, oldest
  /// first, or null when it holds none.
  ///
  /// Oldest rather than newest because the index is deliberately not unique:
  /// with two addresses for one plaintext, the one that has been here longest
  /// is the one siblings are most likely to have too.
  Future<String?> addressForPlaintext(String plaintextHash) async {
    final row =
        await (_db.select(_db.blobs)
              ..where((t) => t.plaintextHash.equals(plaintextHash))
              ..orderBy([
                (t) => OrderingTerm.asc(t.storedAt),
                // A tiebreak, so two rows stored in the same millisecond
                // still answer the same way on every call.
                (t) => OrderingTerm.asc(t.ciphertextHash),
              ])
              ..limit(1))
            .getSingleOrNull();
    return row?.ciphertextHash;
  }

  Future<BlobRow?> find(String ciphertextHash) => (_db.select(
    _db.blobs,
  )..where((t) => t.ciphertextHash.equals(ciphertextHash))).getSingleOrNull();

  /// Every blob the server has not confirmed, oldest first.
  ///
  /// The order is what the user attached first, which is the order they are
  /// most likely to want drawn on another device.
  Future<List<String>> pendingUploads() async {
    final rows =
        await (_db.select(_db.blobs)
              ..where((t) => t.uploadedAt.isNull())
              ..orderBy([(t) => OrderingTerm.asc(t.storedAt)]))
            .get();
    return rows.map((row) => row.ciphertextHash).toList(growable: false);
  }

  /// Which of [ciphertextHashes] this device has a row for.
  ///
  /// Asked by the collection sweep's self-heal, which re-pins a blob the
  /// account has lost and this device still holds. It answers in rows rather
  /// than in bytes on purpose: the row is what makes a blob pending, and
  /// reading the byte strings to count them would spend the whole cache to
  /// answer a question about addresses.
  ///
  /// An empty argument asks nothing and reads nothing.
  Future<Set<String>> heldAmong(Iterable<String> ciphertextHashes) async {
    final asked = ciphertextHashes.toList(growable: false);
    if (asked.isEmpty) return const {};
    final rows = await (_db.select(
      _db.blobs,
    )..where((t) => t.ciphertextHash.isIn(asked))).get();
    return {for (final row in rows) row.ciphertextHash};
  }

  /// Writes when the server confirmed it holds a blob, or clears that back to
  /// null to put the blob into the pending set again.
  Future<void> setUploadedAt(String ciphertextHash, DateTime? when) async {
    await (_db.update(_db.blobs)
          ..where((t) => t.ciphertextHash.equals(ciphertextHash)))
        .write(BlobsCompanion(uploadedAt: Value(when)));
  }

  /// Forgets a row. The bytes are removed by whoever owns them.
  Future<void> forget(String ciphertextHash) async {
    await (_db.delete(
      _db.blobs,
    )..where((t) => t.ciphertextHash.equals(ciphertextHash))).go();
  }
}
