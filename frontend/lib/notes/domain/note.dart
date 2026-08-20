import 'package:freezed_annotation/freezed_annotation.dart';

part '../../_gen/notes/domain/note.freezed.dart';
part '../../_gen/notes/domain/note.g.dart';

/// Note-domain application state: everything about a note except its
/// editable document content.
///
/// That content has no domain model of its own -- it is AppFlowy's
/// `Document`, stored verbatim as JSON in the `Documents` table
/// (`documents_table.dart`, next to this file) and loaded through
/// `DocumentRepository`. The two are joined by [id].
///
/// Locally the split is real; on the wire it is not. A note syncs as one
/// snapshot carrying both halves -- see
/// `doc/adr/0011-one-snapshot-per-note.md`.
@freezed
abstract class Note with _$Note {
  const factory Note({
    required String id,
    required String title,
    required bool pinned,
    required bool archived,

    /// Label ids, raw. An id may be an alias, so resolve through
    /// `LabelIndex` before comparing or displaying it -- skipping that does
    /// not crash, it silently misses matches.
    required List<String> labelIds,
    required DateTime createdAt,
    required DateTime updatedAt,

    /// The note's place in the user's own order, minted when it was created
    /// and rewritten only by a drag (`core/util/rank_between.dart`).
    ///
    /// Here rather than only on the row, because a drop computes the new
    /// rank from the ranks of the notes it lands between -- and the list
    /// already holds those notes. Reading them back out of the database in
    /// the middle of a gesture would be a second answer to a question the
    /// screen has in its hand.
    required String rank,

    /// The note's colour as `#RRGGBB`, or null for Default.
    ///
    /// The raw string the record carries, not a parsed colour: the palette
    /// resolves it at render time, and a value this build cannot read
    /// renders uncoloured rather than being lost on the way in
    /// (`core/theme/note_palette.dart`).
    String? colour,

    /// When the note went to the trash, or null while it is live.
    ///
    /// Here rather than passed to the screens that care, so that a note
    /// trashed or restored underneath an open editor takes it with it: the
    /// editor already watches this row, and a flag handed in beside it would
    /// be a claim the database could disagree with.
    DateTime? trashedAt,
  }) = _Note;

  factory Note.fromJson(Map<String, dynamic> json) => _$NoteFromJson(json);
}
