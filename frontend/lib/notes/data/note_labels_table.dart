import 'package:drift/drift.dart';

/// Which labels a note carries, one row per pair.
///
/// The wire carries a note's labels as an array inside its snapshot, because
/// a record is one opaque blob. Locally they are a real relation: the record
/// abstraction stops at the wire boundary, and everything the client wants to
/// ask -- which notes carry this label, which labels no note uses -- is a
/// query here rather than a scan that decodes JSON per row
/// (`doc/adr/0018-records-on-the-wire.md`).
///
/// [labelId] is stored **exactly as the note carries it**, never resolved
/// through its aliases. It may name an entry that was merged or purged, so
/// reads still go through `LabelIndex`; normalising on write would inject
/// changes the user did not make into the note's retained history.
///
/// No order column: labels are shown sorted by name, so the pairs are a set.
/// No foreign key either, matching `documents` -- rows for a deleted note are
/// removed explicitly by whoever deletes it, rather than relying on a pragma
/// that has to be switched on per connection.
@DataClassName('NoteLabelRow')
@TableIndex(name: 'note_labels_by_label', columns: {#labelId})
class NoteLabels extends Table {
  TextColumn get noteId => text()();
  TextColumn get labelId => text()();

  @override
  Set<Column> get primaryKey => {noteId, labelId};
}
