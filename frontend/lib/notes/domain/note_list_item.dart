import 'package:freezed_annotation/freezed_annotation.dart';

import 'note.dart';

part '../../_gen/notes/domain/note_list_item.freezed.dart';

/// A note as the notes list renders it: the note itself, plus what a card
/// shows that is not note state.
///
/// The list's read model, and deliberately not a wider [Note]. A note is the
/// note domain's entity and crosses into the editor, the sync gateway and
/// the snapshot; [preview] is meaningless in every one of those. Keeping it
/// here means the card gets everything it draws from one value, which is
/// what lets the list compute a card's height before building it. State that
/// really belongs to a note stays on the note and travels in its payload.
@freezed
abstract class NoteListItem with _$NoteListItem {
  const factory NoteListItem({
    required Note note,

    /// The document's leading plain text, read from the row the document
    /// write produced (`documents_table.dart`). Empty for a note nobody has
    /// opened, which has no document row at all.
    required String preview,
  }) = _NoteListItem;
}
