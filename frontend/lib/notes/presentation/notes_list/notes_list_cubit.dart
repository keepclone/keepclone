import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../sync/data/sync_repository.dart';
import '../../../sync/domain/sync_engine.dart';
import '../../data/note_repository.dart';
import '../../domain/note.dart';
import '../../domain/note_sort_order.dart';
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
           view: NotesView.active,
           labelFilter: null,
           columnCount: 2,
           sortOrder: NoteSortOrder.lastEdited,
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
        .watchNotes(
          archived: state.view == NotesView.archived,
          label: state.view == NotesView.label ? state.labelFilter : null,
          order: state.sortOrder,
        )
        .listen((notes) => emit(state.copyWith(notes: notes)));
  }

  /// Switches the visible slice, clearing the list first so the previous
  /// view's notes do not linger for the frame before the query re-runs.
  void _switchTo(NotesView view, {String? label}) {
    if (state.view == view && state.labelFilter == label) return;
    emit(state.copyWith(view: view, labelFilter: label, notes: const []));
    _subscribeToNotes();
  }

  void showActiveNotes() => _switchTo(NotesView.active);

  void showArchivedNotes() => _switchTo(NotesView.archived);

  void showLabel(String label) => _switchTo(NotesView.label, label: label);

  /// Drops back to all notes when the label being shown no longer exists.
  void forgetLabel(String label) {
    if (state.view == NotesView.label && state.labelFilter == label) {
      showActiveNotes();
    }
  }

  void setColumnCount(int columns) {
    if (state.columnCount == columns) return;
    emit(state.copyWith(columnCount: columns));
  }

  void setSortOrder(NoteSortOrder order) {
    if (state.sortOrder == order) return;
    emit(state.copyWith(sortOrder: order));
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
