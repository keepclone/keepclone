import 'package:drift/drift.dart';

/// Materialized state for the Note domain (architecture.md).
///
/// `labelIdsJson` stores a JSON-encoded `List<String>` of **label ids**
/// rather than a normalized join table: the set is tiny and label filtering
/// resolves aliases in Dart anyway (`LabelIndex`), so a join would buy
/// nothing here.
///
/// Ids, not names, so renaming a label is one write
/// (`doc/adr/0018-records-on-the-wire.md`). The ids are stored exactly as
/// they were written -- never normalised through their aliases, because that
/// would inject changes the user did not make into retained history.
@DataClassName('NoteRow')
class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  BoolColumn get pinned => boolean().withDefault(const Constant(false))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get labelIdsJson => text().withDefault(const Constant('[]'))();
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
