import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../domain/note.dart';
import '../domain/note_sort_order.dart';
import '../../sync/data/snapshot_queue.dart';

/// The single funnel that mutates Note-domain state: every method here
/// updates the materialized `notes` row and then asks [SnapshotQueue] to
/// queue the note, so the sync queue can never drift out of sync with what
/// the UI reads.
///
/// What gets queued is the *whole* note, content included -- the Note and
/// Document domains stay separate locally but travel together
/// (`doc/adr/0011-one-snapshot-per-note.md`). That is why this class needs
/// the queue rather than writing change rows itself.
class NoteRepository {
  NoteRepository(this._db, this._snapshots, {Uuid? uuid})
    : _uuid = uuid ?? const Uuid();

  final AppDatabase _db;
  final SnapshotQueue _snapshots;
  final Uuid _uuid;

  /// The notes list, ordered as the UI is showing it.
  ///
  /// Label filtering is deliberately **not** here: a note carries raw label
  /// ids, and deciding whether one of them means the label being filtered on
  /// needs the label set to resolve aliases against. That join happens where
  /// both are available, over `LabelIndex.carriesLabel`.
  Stream<List<Note>> watchNotes({
    required bool archived,
    NoteSortOrder order = NoteSortOrder.lastEdited,
  }) {
    final query = _db.select(_db.notes)
      ..where((t) => t.archived.equals(archived) & t.trashed.equals(false))
      ..orderBy([
        // Pinned first always: pinning exists to override the ordering.
        (t) => OrderingTerm.desc(t.pinned),
        switch (order) {
          NoteSortOrder.lastEdited => (t) => OrderingTerm.desc(t.updatedAt),
          NoteSortOrder.dateCreated => (t) => OrderingTerm.desc(t.createdAt),
          NoteSortOrder.title => (t) => OrderingTerm.asc(t.title),
        },
      ]);
    return query.watch().map(
      (rows) => rows.map(_rowToNote).toList(growable: false),
    );
  }

  Stream<List<Note>> watchTrash() {
    final query = _db.select(_db.notes)
      ..where((t) => t.trashed.equals(true))
      ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]);
    return query.watch().map(
      (rows) => rows.map(_rowToNote).toList(growable: false),
    );
  }

  Future<Note?> getNote(String id) async {
    final row = await (_db.select(
      _db.notes,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _rowToNote(row);
  }

  Future<Note> createNote() async {
    final now = DateTime.now();
    final note = Note(
      id: _uuid.v4(),
      title: '',
      pinned: false,
      archived: false,
      labelIds: const [],
      createdAt: now,
      updatedAt: now,
    );
    await _db
        .into(_db.notes)
        .insert(
          NotesCompanion.insert(
            id: note.id,
            title: Value(note.title),
            createdAt: note.createdAt,
            updatedAt: note.updatedAt,
          ),
        );
    _snapshots.scheduleNote(note.id);
    return note;
  }

  Future<void> updateTitle(String noteId, String title) =>
      _write(noteId, NotesCompanion(title: Value(title)));

  Future<void> togglePinned(String noteId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    await _write(noteId, NotesCompanion(pinned: Value(!note.pinned)));
  }

  Future<void> toggleArchived(String noteId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    await _write(noteId, NotesCompanion(archived: Value(!note.archived)));
  }

  /// Moves a note to the trash.
  ///
  /// This is an ordinary edit, not a deletion: it syncs as a snapshot like
  /// any other, so every device learns about it through normal sync and runs
  /// its own retention timer. Only once that elapses does a client ask the
  /// server to purge the note
  /// (`doc/adr/0013-deletion-via-tombstone-and-purge.md`).
  Future<void> trash(String noteId) =>
      _write(noteId, const NotesCompanion(trashed: Value(true)));

  /// Restores a trashed note, with its history intact.
  Future<void> restore(String noteId) =>
      _write(noteId, const NotesCompanion(trashed: Value(false)));

  /// Attaches a label to a note by id.
  ///
  /// The label itself is `LabelRepository`'s to create; this only records the
  /// reference, and stores the id exactly as given rather than canonicalising
  /// it -- normalising here would show label edits nobody made in a note's
  /// retained history (`doc/adr/0018-records-on-the-wire.md`).
  Future<void> addLabel(String noteId, String labelId) async {
    final note = await getNote(noteId);
    if (note == null || note.labelIds.contains(labelId)) return;
    await _writeLabelIds(noteId, [...note.labelIds, labelId]);
  }

  Future<void> removeLabel(String noteId, String labelId) async {
    final note = await getNote(noteId);
    if (note == null) return;
    await _writeLabelIds(
      noteId,
      note.labelIds.where((id) => id != labelId).toList(),
    );
  }

  Future<void> _writeLabelIds(String noteId, List<String> labelIds) =>
      _write(noteId, NotesCompanion(labelIdsJson: Value(jsonEncode(labelIds))));

  /// Applies one field change, stamps `updatedAt`, and queues the note.
  ///
  /// Every mutation goes through here so that "materialize, then queue" is
  /// one step rather than a pairing each caller has to remember.
  Future<void> _write(String noteId, NotesCompanion change) async {
    final updated =
        await (_db.update(_db.notes)..where((t) => t.id.equals(noteId))).write(
          change.copyWith(updatedAt: Value(DateTime.now())),
        );
    if (updated > 0) _snapshots.scheduleNote(noteId);
  }

  Note _rowToNote(NoteRow row) {
    return Note(
      id: row.id,
      title: row.title,
      pinned: row.pinned,
      archived: row.archived,
      labelIds: (jsonDecode(row.labelIdsJson) as List).cast<String>(),
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }
}
