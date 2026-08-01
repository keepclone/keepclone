import 'package:freezed_annotation/freezed_annotation.dart';

import '../../domain/note.dart';

part '../../../_gen/notes/presentation/notes_list/notes_list_state.freezed.dart';

@freezed
abstract class NotesListState with _$NotesListState {
  const factory NotesListState({
    required List<Note> notes,
    required bool showArchived,
    required int pendingSyncCount,
  }) = _NotesListState;
}
