import 'dart:convert';

import 'package:drift/drift.dart';

import '../domain/note_snapshot.dart';
import '../domain/sync_transport.dart';
import '../../database/app_database.dart';

/// Read/write access to the outgoing queue, the pull cursor, and the local
/// application of remote snapshots -- everything the sync layer touches and
/// nothing the UI does.
///
/// Kept separate from `NoteRepository`/`DocumentRepository`: those own the
/// *write* side of the queue, this owns the drain side. Crucially, applying
/// a remote snapshot here writes the materialized rows directly and does not
/// re-enter [SnapshotQueue] -- a device that queued everything it received
/// would push it straight back and never settle.
class SyncRepository {
  SyncRepository(this._db, {required this.deviceId});

  final AppDatabase _db;
  final String deviceId;

  static const _cursorKey = 'sync_cursor';

  Future<List<SnapshotRecord>> unsyncedSnapshots() async {
    final rows =
        await (_db.select(_db.noteSnapshots)
              ..where((t) => t.synced.equals(false))
              ..orderBy([(t) => OrderingTerm.asc(t.id)]))
            .get();
    return rows
        .map(
          (row) => SnapshotRecord(
            localId: row.id,
            clientChangeId: row.clientChangeId,
            recordId: row.noteId,
            contentJson: row.contentJson,
          ),
        )
        .toList(growable: false);
  }

  Future<void> markSynced(Iterable<int> localIds) async {
    if (localIds.isEmpty) return;
    await (_db.update(
      _db.noteSnapshots,
    )..where((t) => t.id.isIn(localIds))).write(
      const NoteSnapshotsCompanion(synced: Value(true)),
    );
  }

  Future<int> pendingChangeCount() async {
    final count = _db.noteSnapshots.id.count();
    return (_db.selectOnly(_db.noteSnapshots)
          ..addColumns([count])
          ..where(_db.noteSnapshots.synced.equals(false)))
        .map((row) => row.read(count) ?? 0)
        .getSingle();
  }

  /// The last position this device pulled, persisted so a restart resumes
  /// rather than replaying the account's whole history.
  Future<SyncCursor> loadCursor() async {
    final row = await (_db.select(
      _db.keyValueEntries,
    )..where((t) => t.key.equals(_cursorKey))).getSingleOrNull();
    return SyncCursor(value: row?.value);
  }

  Future<void> saveCursor(SyncCursor cursor) async {
    final value = cursor.value;
    if (value == null) return;
    await _db
        .into(_db.keyValueEntries)
        .insertOnConflictUpdate(
          KeyValueEntriesCompanion.insert(key: _cursorKey, value: value),
        );
  }

  /// Applies one snapshot another device pushed, last-write-wins.
  ///
  /// Ordering is what makes that well defined: snapshots arrive in sequence
  /// order, so the newest is simply the last one written. Nothing here
  /// merges, because there is nothing to merge -- a snapshot is the whole
  /// note.
  Future<void> applyRemote(RemoteSnapshot remote) async {
    if (remote.deleted) {
      await _forget(remote.recordId);
      return;
    }

    final payload = remote.contentJson;
    if (payload == null) return;
    final snapshot = NoteSnapshot.decode(payload);

    await _db.transaction(() async {
      await _db
          .into(_db.notes)
          .insertOnConflictUpdate(
            NotesCompanion.insert(
              id: remote.recordId,
              title: Value(snapshot.title),
              pinned: Value(snapshot.pinned),
              archived: Value(snapshot.archived),
              labelsJson: Value(jsonEncode(snapshot.labels)),
              rank: Value(snapshot.rank),
              trashed: Value(snapshot.trashed),
              createdAt: snapshot.createdAt,
              updatedAt: snapshot.updatedAt,
            ),
          );

      // Labels have no wire representation of their own, so a label reaches
      // this device inside the notes carrying it. Registering them here is
      // what keeps the drawer's list healing itself; only an empty label
      // stays local to the device that made it.
      for (final label in snapshot.labels) {
        if (label.trim().isEmpty) continue;
        await _db
            .into(_db.labels)
            .insert(
              LabelsCompanion.insert(
                name: label,
                createdAt: snapshot.createdAt,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }

      final document = snapshot.document;
      if (document != null) {
        await _db
            .into(_db.documents)
            .insertOnConflictUpdate(
              DocumentsCompanion.insert(
                noteId: remote.recordId,
                contentJson: jsonEncode(document),
                updatedAt: snapshot.updatedAt,
              ),
            );
      }
    });
  }

  /// Notes trashed longer ago than [retention], which a client may now ask
  /// the server to purge.
  Future<List<String>> notesPastTrashRetention(Duration retention) async {
    final cutoff = DateTime.now().subtract(retention);
    final rows =
        await (_db.select(_db.notes)..where(
              (t) => t.trashed.equals(true) & t.updatedAt.isSmallerThanValue(cutoff),
            ))
            .get();
    return rows.map((row) => row.id).toList(growable: false);
  }

  /// Drops every trace of a note locally, without queueing anything.
  Future<void> forgetPurgedNote(String noteId) => _forget(noteId);

  Future<void> _forget(String noteId) async {
    await _db.transaction(() async {
      await (_db.delete(_db.notes)..where((t) => t.id.equals(noteId))).go();
      await (_db.delete(
        _db.documents,
      )..where((t) => t.noteId.equals(noteId))).go();
      // Pending pushes for a note that no longer exists would resurrect it.
      await (_db.delete(_db.noteSnapshots)
            ..where((t) => t.noteId.equals(noteId) & t.synced.equals(false)))
          .go();
    });
  }
}
