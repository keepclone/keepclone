import 'dart:convert';

import '../../database/app_database.dart';
import '../../sync/data/snapshot_queue.dart';

/// The single funnel that applies Document-domain transactions
/// (`frontend/doc/architecture.md`, "One funnel").
///
/// Each call overwrites the materialized `documents` row immediately, so it
/// is never stale, and then asks [SnapshotQueue] to queue the note. The
/// queue owns the debouncing, and it snapshots the note as a whole -- title
/// and labels included -- because that is the unit the wire deals in.
class DocumentRepository {
  DocumentRepository(this._db, this._snapshots);

  final AppDatabase _db;
  final SnapshotQueue _snapshots;

  Future<String?> loadDocumentJson(String noteId) async {
    final row = await (_db.select(
      _db.documents,
    )..where((t) => t.noteId.equals(noteId))).getSingleOrNull();
    return row?.contentJson;
  }

  /// Overwrites the note's document and schedules the note, in one
  /// transaction: a process ending between the two would leave text that is
  /// safe on this device and invisible to every other one
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> recordTransaction({
    required String noteId,
    required Map<String, Object?> documentJson,
  }) {
    return _db.transaction(() async {
      await _db
          .into(_db.documents)
          .insertOnConflictUpdate(
            DocumentsCompanion.insert(
              noteId: noteId,
              contentJson: jsonEncode(documentJson),
              updatedAt: DateTime.now(),
            ),
          );
      await _snapshots.scheduleNote(noteId);
    });
  }

  /// Queues any pending snapshot immediately, bypassing the debounce window.
  ///
  /// Called when an [EditorSession] closes so a change isn't lost to a timer
  /// that never got to fire -- and so the version a user would recognise as
  /// "what I wrote" is the one that reaches their history.
  Future<void> flushPending(String noteId) => _snapshots.flush(noteId);
}
