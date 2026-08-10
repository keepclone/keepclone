import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../database/app_database.dart';
import '../domain/note.dart';
import '../domain/note_sort_order.dart';
import '../../sync/data/snapshot_queue.dart';
import '../../sync/domain/note_snapshot.dart';

/// The single funnel that mutates Note-domain state: every method here
/// updates the `notes` row and then asks [SnapshotQueue] to queue the note,
/// so the sync queue can never drift out of sync with what the UI reads.
///
/// [applyRemote] is the one exception, and only to the queueing half: a
/// version another device already pushed is written here and deliberately
/// not queued back.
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
  /// Label filtering is deliberately **not** here: a note references raw
  /// label ids, and deciding whether one of them means the label being
  /// filtered on needs the label set to resolve aliases against. That join
  /// happens where both are available, over `LabelIndex.carriesLabel`.
  Stream<List<Note>> watchNotes({
    required bool archived,
    NoteSortOrder order = NoteSortOrder.lastEdited,
  }) {
    return _withLabels(
      _db.select(_db.notes)
        ..where((t) => t.archived.equals(archived) & t.trashed.equals(false))
        ..orderBy([
          // Pinned first always: pinning exists to override the ordering.
          (t) => OrderingTerm.desc(t.pinned),
          switch (order) {
            NoteSortOrder.lastEdited => (t) => OrderingTerm.desc(t.updatedAt),
            NoteSortOrder.dateCreated => (t) => OrderingTerm.desc(t.createdAt),
            NoteSortOrder.title => (t) => OrderingTerm.asc(t.title),
          },
        ]),
    ).watch().map(_groupByNote);
  }

  Stream<List<Note>> watchTrash() {
    return _withLabels(
      _db.select(_db.notes)
        ..where((t) => t.trashed.equals(true))
        ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]),
    ).watch().map(_groupByNote);
  }

  Future<Note?> getNote(String id) async {
    final rows = await _withLabels(
      _db.select(_db.notes)..where((t) => t.id.equals(id)),
    ).get();
    final notes = _groupByNote(rows);
    return notes.isEmpty ? null : notes.single;
  }

  /// Joins each note to the labels it carries.
  ///
  /// A left join, so a note with no labels is still a row -- an inner join
  /// would silently drop every unlabelled note, which is most of them.
  /// Watching it re-runs when either table changes, so adding a label to a
  /// note updates the list without anything having to say so.
  JoinedSelectStatement<HasResultSet, dynamic> _withLabels(
    SimpleSelectStatement<$NotesTable, NoteRow> notes,
  ) {
    return notes.join([
      leftOuterJoin(
        _db.noteLabels,
        _db.noteLabels.noteId.equalsExp(_db.notes.id),
      ),
    ]);
  }

  /// Collapses the joined rows back into one [Note] each, keeping the order
  /// the query returned them in.
  List<Note> _groupByNote(List<TypedResult> rows) {
    final notes = <String, NoteRow>{};
    final labelIds = <String, List<String>>{};
    for (final row in rows) {
      final note = row.readTable(_db.notes);
      notes[note.id] = note;
      final labelId = row.readTableOrNull(_db.noteLabels)?.labelId;
      if (labelId != null) {
        labelIds.putIfAbsent(note.id, () => []).add(labelId);
      }
    }
    return [
      for (final note in notes.values)
        _toNote(note, labelIds[note.id] ?? const []),
    ];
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
    await _db.transaction(() async {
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
      await _snapshots.scheduleNote(note.id);
    });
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
  Future<void> addLabel({required String noteId, required String labelId}) {
    return _db.transaction(() async {
      final inserted = await _db
          .into(_db.noteLabels)
          .insert(
            NoteLabelsCompanion.insert(noteId: noteId, labelId: labelId),
            mode: InsertMode.insertOrIgnore,
          );
      if (inserted > 0) await _touch(noteId);
    });
  }

  Future<void> removeLabel({required String noteId, required String labelId}) {
    return _db.transaction(() async {
      final removed =
          await (_db.delete(_db.noteLabels)..where(
                (t) => t.noteId.equals(noteId) & t.labelId.equals(labelId),
              ))
              .go();
      if (removed > 0) await _touch(noteId);
    });
  }

  /// Overwrites a note with a version another device pushed.
  ///
  /// Nothing is queued: a device that queued what it received would push it
  /// straight back and never settle. That is why this cannot go through
  /// [_write], and why it is the only write here that leaves the outbox
  /// untouched.
  ///
  /// The overwrite is blind and total -- every column, the label set and the
  /// document -- because a snapshot *is* the whole note as of its version
  /// (`doc/adr/0011-one-snapshot-per-note.md`), so anything kept from the
  /// local row would be a field nobody chose to keep. Records arrive in
  /// sequence order, so last-write-wins needs no comparison here.
  ///
  /// One transaction, so a note can never end up with one version's title
  /// and another's labels.
  Future<void> applyRemote(String noteId, NoteSnapshot snapshot) {
    return _db.transaction(() async {
      await _db
          .into(_db.notes)
          .insertOnConflictUpdate(
            NotesCompanion.insert(
              id: noteId,
              title: Value(snapshot.title),
              pinned: Value(snapshot.pinned),
              archived: Value(snapshot.archived),
              rank: Value(snapshot.rank),
              trashed: Value(snapshot.trashed),
              createdAt: snapshot.createdAt,
              updatedAt: snapshot.updatedAt,
            ),
          );
      await _replaceLabels(noteId, snapshot.labelIds);
      await _replaceDocument(noteId, snapshot);
    });
  }

  /// Replaced wholesale rather than diffed: the labels a snapshot names are
  /// the complete set as of that version.
  Future<void> _replaceLabels(String noteId, List<String> labelIds) async {
    await (_db.delete(
      _db.noteLabels,
    )..where((t) => t.noteId.equals(noteId))).go();
    await _db.batch((batch) {
      batch.insertAll(_db.noteLabels, [
        for (final labelId in labelIds)
          NoteLabelsCompanion.insert(noteId: noteId, labelId: labelId),
      ], mode: InsertMode.insertOrIgnore);
    });
  }

  /// Writes the snapshot's document, if it carries one.
  ///
  /// A snapshot with no document is a note nobody has opened, which is not
  /// the same as one whose content was emptied -- so the local row is left
  /// alone rather than cleared.
  Future<void> _replaceDocument(String noteId, NoteSnapshot snapshot) async {
    final document = snapshot.document;
    if (document == null) return;
    await _db
        .into(_db.documents)
        .insertOnConflictUpdate(
          DocumentsCompanion.insert(
            noteId: noteId,
            contentJson: jsonEncode(document),
            updatedAt: snapshot.updatedAt,
          ),
        );
  }

  /// Applies one field change, stamps `updatedAt`, and queues the note.
  ///
  /// Every mutation goes through here so that "write the row, then queue" is
  /// one step rather than a pairing each caller has to remember -- and one
  /// transaction, so that a process ending between the two cannot leave an
  /// edit nothing will ever push
  /// (`doc/adr/0016-snapshot-cadence-and-retention.md`).
  Future<void> _write(String noteId, NotesCompanion change) {
    return _db.transaction(() async {
      final updated =
          await (_db.update(_db.notes)..where((t) => t.id.equals(noteId)))
              .write(change.copyWith(updatedAt: Value(DateTime.now())));
      if (updated > 0) await _snapshots.scheduleNote(noteId);
    });
  }

  /// Records that something about the note changed even though no column of
  /// its own did -- a label came or went, which lives in another table.
  Future<void> _touch(String noteId) => _write(noteId, const NotesCompanion());

  Note _toNote(NoteRow row, List<String> labelIds) {
    return Note(
      id: row.id,
      title: row.title,
      pinned: row.pinned,
      archived: row.archived,
      labelIds: labelIds,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }
}
