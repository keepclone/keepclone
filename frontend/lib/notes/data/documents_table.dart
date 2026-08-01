import 'package:drift/drift.dart';

/// Materialized document content, one row per note, keyed by `Note.id`.
///
/// This is the Document half of the note: `contentJson` holds the full
/// AppFlowy `Document.toJson()` output, and there is no domain class over it
/// because AppFlowy's own `Document` is the model. It is overwritten on every
/// local transaction so it is never stale, independent of how `SnapshotQueue`
/// debounces what gets synced.
@DataClassName('DocumentRow')
class Documents extends Table {
  TextColumn get noteId => text()();
  TextColumn get contentJson => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {noteId};
}
