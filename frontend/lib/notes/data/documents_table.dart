import 'package:drift/drift.dart';

/// Document content, one row per note, keyed by `Note.id`.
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

  /// The document's leading plain text, derived from [contentJson] by the
  /// same write that stores it.
  ///
  /// Local and derived: it is never sent, never received, and adding it
  /// changed no payload format (`doc/adr/0026-payload-format-versioning.md`).
  /// It exists so the notes list can render a card from one query row
  /// instead of parsing a document per card — which is also what lets a card
  /// state its height before it is built.
  ///
  /// Defaulted rather than nullable: a document always has a preview, even
  /// when that preview is empty, and a note nobody has opened has no row here
  /// at all.
  TextColumn get preview => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {noteId};
}
