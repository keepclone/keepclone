import 'package:drift/drift.dart';

/// Materialized state for the Note domain (architecture.md).
///
/// `labelsJson` stores a JSON-encoded `List<String>` rather than a
/// normalized join table: this prototype has no label-based filtering or
/// FTS yet, so the simpler column avoids a join for no current benefit.
@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get labelsJson => text().withDefault(const Constant('[]'))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// Lexicographic manual-order key (see `util/rank_between.dart`), null
  /// until the note is first reordered. A string rather than an integer so
  /// that moving one note rewrites one row -- which matters here, because a
  /// note is also the unit of sync.
  TextColumn get rank => text().nullable()();

  /// In the trash, awaiting the retention period. Kept locally so the note
  /// can be restored with its history intact; only after the period elapses
  /// does a client ask the server to purge it.
  BoolColumn get trashed => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}
