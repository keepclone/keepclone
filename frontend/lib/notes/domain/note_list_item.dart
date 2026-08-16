import 'package:freezed_annotation/freezed_annotation.dart';

import 'note.dart';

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

    /// The document's leading plain text, read from the row the document
    /// write produced (`documents_table.dart`). Empty for a note nobody has
    /// opened, which has no document row at all.
    ///
    /// **Plain text is a deferral, not the answer.** A card is meant to draw
    /// the note's own formatting — the editor's relative styling and the line
    /// breaks a return makes, at the card's size rather than the editor's.
    /// What is stored is plain because deriving it once on write was the
    /// decision (`F053`); what a card *shows* was never decided here. When it
    /// is, this field changes type and both cards follow.
    required String preview,
  }) = _NoteListItem;
}
