import 'package:drift/drift.dart';

import '../../database/app_database.dart';

/// The `blobs` table: which attachments this device holds, and which of them
/// the server has confirmed.
///
/// Rows and queries only. *When* a blob is kept or freed, what refuses one
/// and what a pending row costs are decided above this, in `BlobStore` and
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
    required int sizeBytes,
    required DateTime storedAt,
    DateTime? uploadedAt,
  }) async {
    await _db
        .into(_db.blobs)
        .insertOnConflictUpdate(
          BlobsCompanion.insert(
            ciphertextHash: ciphertextHash,
            sizeBytes: sizeBytes,
            storedAt: storedAt,
            uploadedAt: Value(uploadedAt),
          ),
        );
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

  /// Every pending blob the server has not refused as too large, oldest
  /// first: what an upload would send if it could.
  ///
  /// One query, and the only definition of "still deliverable". The transfer
  /// pass picks its next upload from it and the closing tab asks whether it
  /// is empty, so the two cannot come to disagree about what is still owed.
  Future<List<String>> deliverableUploads() async {
    final rows =
        await (_db.select(_db.blobs)
              ..where(
                (t) => t.uploadedAt.isNull() & t.refusedTooLargeAt.isNull(),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.storedAt)]))
            .get();
    return rows.map((row) => row.ciphertextHash).toList(growable: false);
  }

  /// Every blob the server has confirmed.
  Future<Set<String>> confirmedAddresses() async {
    final query = _db.selectOnly(_db.blobs)
      ..addColumns([_db.blobs.ciphertextHash])
      ..where(_db.blobs.uploadedAt.isNotNull());
    return _addressesOf(query);
  }

  /// Every blob this device holds a row for, confirmed or not.
  Future<Set<String>> heldAddresses() => _addressesOf(
    _db.selectOnly(_db.blobs)..addColumns([_db.blobs.ciphertextHash]),
  );

  Future<Set<String>> _addressesOf(
    JoinedSelectStatement<HasResultSet, dynamic> query,
  ) async {
    final rows = await query.get();
    return {
      for (final row in rows)
        if (row.read(_db.blobs.ciphertextHash) case final String address)
          address,
    };
  }

  /// Every blob the server has not confirmed, and again each time that
  /// changes.
  Stream<Set<String>> watchPendingUploads() {
    final query = _db.select(_db.blobs)..where((t) => t.uploadedAt.isNull());
    return query.watch().map(
      (rows) => {for (final row in rows) row.ciphertextHash},
    );
  }

  /// Every pending blob the server refused as too large, and again each time
  /// that changes.
  Stream<Set<String>> watchTooLarge() {
    final query = _db.select(_db.blobs)..where(_isTooLarge);
    return query.watch().map(
      (rows) => {for (final row in rows) row.ciphertextHash},
    );
  }

  /// Every pending blob the server refused as too large.
  Future<Set<String>> tooLargeAddresses() => _addressesOf(
    _db.selectOnly(_db.blobs)
      ..addColumns([_db.blobs.ciphertextHash])
      ..where(_isTooLarge(_db.blobs)),
  );

  /// Pending, and refused as too large: a confirmed row's refusal is history.
  Expression<bool> _isTooLarge($BlobsTable t) =>
      t.refusedTooLargeAt.isNotNull() & t.uploadedAt.isNull();

  /// Writes when the server refused a blob as past its per-blob limit.
  Future<void> setRefusedTooLargeAt(
    String ciphertextHash,
    DateTime when,
  ) async {
    await (_db.update(_db.blobs)
          ..where((t) => t.ciphertextHash.equals(ciphertextHash)))
        .write(BlobsCompanion(refusedTooLargeAt: Value(when)));
  }

  /// Forgets every refusal as too large, so each such blob is tried again.
  Future<void> clearRefusedTooLarge() async {
    await (_db.update(_db.blobs)..where((t) => t.refusedTooLargeAt.isNotNull()))
        .write(const BlobsCompanion(refusedTooLargeAt: Value(null)));
  }

  /// Writes when the server confirmed it holds a blob.
  Future<void> setUploadedAt(String ciphertextHash, DateTime when) async {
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

  /// Forgets a row the server has confirmed, and leaves a pending one alone.
  ///
  /// The condition is in the statement rather than trusted of the caller: a
  /// pending row is the only copy there is.
  Future<void> forgetConfirmed(String ciphertextHash) async {
    await (_db.delete(_db.blobs)..where(
          (t) =>
              t.ciphertextHash.equals(ciphertextHash) &
              t.uploadedAt.isNotNull(),
        ))
        .go();
  }

  /// Owes the server a delete of [ciphertextHash]. Queuing an address that is
  /// already queued changes nothing.
  Future<void> queueDelete(String ciphertextHash) async {
    await _db
        .into(_db.pendingBlobDeletes)
        .insert(
          PendingBlobDeletesCompanion.insert(ciphertextHash: ciphertextHash),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// Every address this device owes the server a delete of.
  Future<List<String>> queuedDeletes() async {
    final rows = await _db.select(_db.pendingBlobDeletes).get();
    return rows.map((row) => row.ciphertextHash).toList(growable: false);
  }

  /// How many deletes this device owes the server.
  Future<int> queuedDeleteCount() async {
    final count = _db.pendingBlobDeletes.ciphertextHash.count();
    return (_db.selectOnly(
      _db.pendingBlobDeletes,
    )..addColumns([count])).map((row) => row.read(count) ?? 0).getSingle();
  }

  /// Settles a queued delete, once the server has answered for it.
  Future<void> forgetQueuedDelete(String ciphertextHash) async {
    await (_db.delete(
      _db.pendingBlobDeletes,
    )..where((t) => t.ciphertextHash.equals(ciphertextHash))).go();
  }
}
