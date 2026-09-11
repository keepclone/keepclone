import 'package:freezed_annotation/freezed_annotation.dart';

import 'note.dart';
import 'note_attachment.dart';
import 'note_preview.dart';

part '../../_gen/notes/domain/note_list_item.freezed.dart';

/// A note as a card renders it -- on the notes list or in the trash: the note
/// itself, plus what a card shows that is not note state.
///
/// A card's read model, and deliberately not a wider [Note]. A note is the
/// note domain's entity and crosses into the editor, the sync gateway and
/// the snapshot; [preview] is meaningless in every one of those. Keeping it
/// here means the card gets everything it draws from one value, which is
/// what lets the list compute a card's height before building it. State that
/// really belongs to a note stays on the note and travels in its payload.
///
/// **One value for both screens, because it is one concept.** Nothing derived
/// from a card's geometry belongs here — that lives with the list, in
/// `presentation/notes_list/layout/`, keyed by an item rather than carried on
/// one. Should the trash ever need a field the list has no use for, splitting
/// this is mechanical at that point.
@freezed
abstract class NoteListItem with _$NoteListItem {
  const factory NoteListItem({
    required Note note,

    /// What a card draws for this note, read from the row the document write
    /// produced (`documents_table.dart`). [NotePreview.empty] for a note
    /// nobody has opened, which has no document row at all.
    ///
    /// **The note's own formatting, not its plain text.** A card renders the
    /// editor's relative styling at the card's own size, and a checklist
    /// note gets Keep's checklist card; the value carries the lines, their
    /// headings and their runs, and decodes the first time something asks
    /// (`note_preview.dart`). It stays derived at the one write path, which
    /// is what lets a card be measured before it is built.
    required NotePreview preview,

    /// The blobs the note holds, in the note's own order -- the order
    /// `position` stores and `attachmentsOf` reads back, never the order a
    /// collage draws them in (`presentation/attachments/`).
    ///
    /// Here for the reason [preview] is: a card draws these, and its height
    /// is a declared function of what it draws, so a card that had to go and
    /// fetch them could not be measured before it was built
    /// (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`). What lays
    /// out is the dimensions on each entry and never a byte of the blob
    /// (`doc/adr/0034-attachments-are-a-list-on-the-note-record.md`).
    ///
    /// Defaulted, because most notes hold none and every value built outside
    /// the query means exactly that.
    @Default(<NoteAttachment>[]) List<NoteAttachment> attachments,
  }) = _NoteListItem;
}
