import 'package:freezed_annotation/freezed_annotation.dart';

part '../../_gen/notes/domain/note.freezed.dart';
part '../../_gen/notes/domain/note.g.dart';

/// Note-domain application state (architecture.md's "Note Domain"):
/// everything about a note except its editable document content, which
/// lives separately in the Document domain.
@freezed
abstract class Note with _$Note {
  const factory Note({
    required String id,
    required String title,
    required bool pinned,
    required bool archived,
    required List<String> labels,
    required DateTime createdAt,
    required DateTime updatedAt,
  }) = _Note;

  factory Note.fromJson(Map<String, dynamic> json) => _$NoteFromJson(json);
}
