import 'package:drift/drift.dart';

/// Which blobs a note holds, one row per reference, in the note's own order.
///
/// The wire carries these as an array inside the note's snapshot, because a
/// record is one opaque blob. Locally they are a real relation, for the same
/// reason `note_labels` is: the question the drop rule asks when a write
/// takes a picture off a note -- does any note still name this hash --
/// is a query here (`NoteRepository.namedAmong`) rather than a scan that
/// decodes a payload per note
/// (`doc/adr/0014-attachments-as-content-addressed-blobs.md` §5,
/// `doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
///
/// [position] is the note's own order, and it is a column because the order
/// is the user's: this is what a grid draws in. `note_labels` deliberately
/// has no such column -- labels are shown sorted by name, so their pairs are
/// a set -- and copying that here would let a round trip reorder somebody's
/// photographs.
///
/// [width] and [height] are nullable because only a picture is laid out to a
/// size; the rule that an `image/` entry must carry both is the payload's,
/// in `NoteAttachment`, so a row this device wrote already passed it.
///
/// No foreign key, matching `documents` and `note_labels`: rows for a
/// deleted note are removed explicitly by whoever deletes it, rather than
/// relying on a pragma that has to be switched on per connection.
@DataClassName('NoteAttachmentRow')
@TableIndex(name: 'note_attachments_by_hash', columns: {#ciphertextHash})
class NoteAttachments extends Table {
  TextColumn get noteId => text()();

  /// Where this reference sits in the note's list, from zero.
  IntColumn get position => integer()();

  /// The blob's address, as the note names it.
  TextColumn get ciphertextHash => text()();

  TextColumn get mime => text()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();

  @override
  Set<Column> get primaryKey => {noteId, position};
}
