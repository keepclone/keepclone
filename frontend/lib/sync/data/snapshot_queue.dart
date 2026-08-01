import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../domain/note_snapshot.dart';
import '../../database/app_database.dart';

class _Pending {
  Timer? timer;
}

/// The single place a note becomes something to sync.
///
/// Both `NoteRepository` (metadata) and `DocumentRepository` (content) call
/// [schedule] after writing their materialized row. This reads *both* rows
/// back at flush time and queues one whole-note snapshot, which is the unit
/// the wire deals in (`doc/adr/0011-one-snapshot-per-note.md`).
///
/// Assembling at flush time rather than at schedule time matters: a burst of
/// edits to the title and the body coalesces into a single snapshot holding
/// the latest of each, instead of two racing partial ones.
class SnapshotQueue {
  SnapshotQueue(
    this._db, {
    Duration debounce = const Duration(seconds: 5),
    Uuid? uuid,
  }) : _debounce = debounce,
       _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final Duration _debounce;
  final Uuid _uuid;
  final Map<String, _Pending> _pending = {};

  /// Queues [noteId] once the note has been quiet for the debounce window.
  ///
  /// Five seconds rather than one: it cuts queued rows roughly fivefold, and
  /// every queued row becomes a retained server-side version
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`). The materialized
  /// rows still update on every keystroke, so nothing on screen waits for
  /// this.
  void schedule(String noteId) {
    final pending = _pending.putIfAbsent(noteId, () => _Pending());
    pending.timer?.cancel();
    pending.timer = Timer(_debounce, () => unawaited(flush(noteId)));
  }

  /// Queues [noteId] immediately, bypassing the debounce window.
  ///
  /// Called when an editor closes on a dirty note. That version is the one a
  /// user would recognise as "what I wrote", where the debounced ones are
  /// backups; it is also the version that would otherwise be lost to a timer
  /// that never got to fire.
  ///
  /// A no-op when the note has nothing outstanding. That matters: opening a
  /// note and closing it again must not deposit a version identical to the
  /// last one, or history fills with edits nobody made.
  Future<void> flush(String noteId) async {
    final pending = _pending.remove(noteId);
    if (pending == null) return;
    pending.timer?.cancel();

    final snapshot = await _assemble(noteId);
    if (snapshot == null) return;

    await _db
        .into(_db.noteSnapshots)
        .insert(
          NoteSnapshotsCompanion.insert(
            clientChangeId: _uuid.v4(),
            noteId: noteId,
            contentJson: snapshot.encode(),
            createdAt: DateTime.now(),
          ),
        );
  }

  /// Flushes every note with work outstanding, e.g. as the app backgrounds.
  Future<void> flushAll() async {
    for (final noteId in _pending.keys.toList()) {
      await flush(noteId);
    }
  }

  /// Reads the materialized rows and builds the payload.
  ///
  /// Returns null when the note no longer exists -- a note deleted between
  /// scheduling and flushing has nothing to say.
  Future<NoteSnapshot?> _assemble(String noteId) async {
    final note = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(noteId))).getSingleOrNull();
    if (note == null) return null;

    final document = await (_db.select(
      _db.documents,
    )..where((t) => t.noteId.equals(noteId))).getSingleOrNull();

    return NoteSnapshot(
      title: note.title,
      pinned: note.pinned,
      archived: note.archived,
      labels: (jsonDecode(note.labelsJson) as List).cast<String>(),
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      rank: note.rank,
      trashed: note.trashed,
      document: document == null
          ? null
          : (jsonDecode(document.contentJson) as Map).cast<String, Object?>(),
    );
  }

  /// Drops every buffered schedule without writing it.
  ///
  /// A pending timer holds a reference to the database, so it has to be
  /// cancelled before that database is closed -- otherwise it fires against
  /// a closed connection. Use [flushAll] when the buffered edits still
  /// matter.
  void dispose() {
    for (final pending in _pending.values) {
      pending.timer?.cancel();
    }
    _pending.clear();
  }
}
