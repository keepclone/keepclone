import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../domain/label_entry.dart';
import '../domain/label_index.dart';
import 'label_rows.dart';

/// The `labels` table, and the note rows a purge has to reach.
///
/// Rows only. What a label may become, which name resolves to which id and
/// when the set is owed to the account are [LabelService]'s
/// (`doc/adr/0022-features-are-modules.md`).
///
/// **A row is never deleted.** A label leaves through its state, because the
/// labels record merges by union and any device holding an older copy would
/// otherwise resurrect it (`doc/adr/0018-records-on-the-wire.md`).
class LabelRepository {
  LabelRepository(this._db);

  final AppDatabase _db;

  Stream<LabelIndex> watchIndex() =>
      _db.select(_db.labels).watch().map(_indexOf);

  Future<LabelIndex> index() async =>
      _indexOf(await _db.select(_db.labels).get());

  /// Writes one entry, whatever state it is in.
  Future<void> write(LabelEntry entry) async {
    await _db
        .into(_db.labels)
        .insert(labelRowOf(entry), mode: InsertMode.insertOrReplace);
  }

  /// Writes a whole set at once, as arriving records do.
  Future<void> writeAll(Iterable<LabelEntry> entries) {
    return _db.batch((batch) {
      for (final entry in entries) {
        batch.insert(
          _db.labels,
          labelRowOf(entry),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }

  /// Removes [labelIds] from every note carrying any of them, and returns the
  /// notes those rows named.
  ///
  /// The affected notes are asked for rather than searched for: `note_labels`
  /// is indexed by label, so this costs what it changes instead of a pass
  /// over every note in the account.
  ///
  /// **No `notes` row is written here.** What a changed label means for the
  /// note carrying it -- the `updatedAt` stamp, and whether the note is owed
  /// to the account at all -- is the note domain's, and `NoteService.touch`
  /// is where every other cross-table change goes through
  /// (`doc/adr/0022-features-are-modules.md`). A returned id is therefore a
  /// note to offer that funnel, not one already updated: `note_labels` has no
  /// foreign key, so one of them may name a note that no longer exists.
  Future<Set<String>> stripFromNotes(Set<String> labelIds) async {
    final affected = await (_db.select(
      _db.noteLabels,
    )..where((t) => t.labelId.isIn(labelIds))).get();
    if (affected.isEmpty) return const {};

    await (_db.delete(
      _db.noteLabels,
    )..where((t) => t.labelId.isIn(labelIds))).go();

    return affected.map((row) => row.noteId).toSet();
  }

  LabelIndex _indexOf(List<LabelRow> rows) =>
      LabelIndex({for (final row in rows) row.id: labelEntryFromRow(row)});
}
