import 'package:drift/drift.dart';

/// Note-domain state, in the client's own table (architecture.md).
///
/// A note's labels are **not** here: they are a relation, in `note_labels`
/// next to this file. The array a snapshot carries exists only on the wire.
@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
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
