import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/note_repository.dart';
import '../../../sync/data/sync_repository.dart';
import '../../domain/note.dart';
import '../../../sync/domain/sync_engine.dart';
import 'notes_list_state.dart';

class NotesListCubit extends Cubit<NotesListState> {
  NotesListCubit({
    required NoteRepository noteRepository,
    required SyncRepository syncRepository,
    required SyncEngine syncEngine,
  }) : _noteRepository = noteRepository,
       _syncRepository = syncRepository,
       _syncEngine = syncEngine,
       super(
         const NotesListState(
           notes: [],
           showArchived: false,
           pendingSyncCount: 0,
         ),
       ) {
    _subscribeToNotes();
    unawaited(refreshPendingCount());
  }

  final NoteRepository _noteRepository;
  final SyncRepository _syncRepository;
  final SyncEngine _syncEngine;
  StreamSubscription<List<Note>>? _notesSubscription;

  void _subscribeToNotes() {
    unawaited(_notesSubscription?.cancel());
    _notesSubscription = _noteRepository
        .watchNotes(archived: state.showArchived)
        .listen((notes) => emit(state.copyWith(notes: notes)));
  }

  void showActiveNotes() {
    if (!state.showArchived) return;
    emit(state.copyWith(showArchived: false, notes: const []));
    _subscribeToNotes();
  }

  void showArchivedNotes() {
    if (state.showArchived) return;
    emit(state.copyWith(showArchived: true, notes: const []));
    _subscribeToNotes();
  }

  Future<Note> createNote() => _noteRepository.createNote();

  Future<void> togglePinned(String noteId) =>
      _noteRepository.togglePinned(noteId);

  Future<void> toggleArchived(String noteId) async {
    await _noteRepository.toggleArchived(noteId);
    await refreshPendingCount();
  }

  Future<void> syncNow() async {
    await _syncEngine.flush();
    await refreshPendingCount();
  }

  Future<void> refreshPendingCount() async {
    final count = await _syncRepository.pendingChangeCount();
    emit(state.copyWith(pendingSyncCount: count));
  }

  @override
  Future<void> close() {
    unawaited(_notesSubscription?.cancel());
    return super.close();
  }
}
