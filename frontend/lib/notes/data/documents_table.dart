import 'package:drift/drift.dart';

/// Materialized state for the Document domain (architecture.md).
///
/// One row per note. `contentJson` holds the full AppFlowy `Document.toJson()`
/// output; it is overwritten on every local transaction so it is never stale,
/// independent of how the `document_changes` change log is queued/coalesced.
@DataClassName('DocumentRow')
class Documents extends Table {
  TextColumn get noteId => text()();
  TextColumn get contentJson => text()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {noteId};
}
