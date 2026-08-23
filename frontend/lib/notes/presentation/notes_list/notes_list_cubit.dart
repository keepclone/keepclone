import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../settings/domain/device_preferences_service.dart';
import '../../../sync/sync_module.dart';
import '../../domain/label_index.dart';
import '../../domain/label_service.dart';
import '../../domain/note.dart';
import '../../domain/note_copy_mark.dart';
import '../../domain/note_copy_notice.dart';
import '../../domain/note_list_item.dart';
import '../../domain/note_service.dart';
import '../../domain/note_sort_direction.dart';
import '../../domain/note_sort_order.dart';
import '../../domain/notes_list_preferences.dart';
import 'notes_list_state.dart';

/// The notes list, joined with the label set.
///
/// Both are watched, because a note stores raw label ids and *both* sides of
/// a label comparison have to be resolved through [LabelIndex] before they
/// mean anything. Filtering on a raw id does not fail loudly -- it quietly
/// returns fewer notes (`doc/adr/0018-records-on-the-wire.md`).
class NotesListCubit extends Cubit<NotesListState> {
  NotesListCubit({
    required NoteService noteService,
    required LabelService labelService,
    required SyncModule syncModule,
    required DevicePreferencesService devicePreferencesService,
  }) : _noteService = noteService,
       _labelService = labelService,
       _syncModule = syncModule,
       _preferences = devicePreferencesService,
       super(
         NotesListState(
           notes: const [],
           view: NotesView.active,
           labelFilterId: null,
           labelIndex: LabelIndex.empty,
           columnCount: NotesListPreferences.defaults.columnCount,
           sortOrder: NotesListPreferences.defaults.sortOrder,
           sortDirection: NotesListPreferences.defaults.sortDirection,
           selectedNoteIds: const {},
           copyMarks: const {},
         ),
       ) {
    unawaited(_restoreView());
    _labelsSubscription = _labelService.watchIndex().listen(_onLabels);
    _copyMarksSubscription = _noteService.watchCopyMarks().listen(_onCopyMarks);
  }

  final NoteService _noteService;
  final LabelService _labelService;
  final SyncModule _syncModule;
  final DevicePreferencesService _preferences;
  StreamSubscription<List<NoteListItem>>? _notesSubscription;
  StreamSubscription<LabelIndex>? _labelsSubscription;
  StreamSubscription<Map<String, NoteCopyMark>>? _copyMarksSubscription;

  /// The most recent of each source, kept because either can emit alone and
  /// the visible list is a function of both.
  List<NoteListItem> _notes = const [];
  LabelIndex _labelIndex = LabelIndex.empty;

  /// Whether the stored view controls have been read yet. Until they have,
  /// [_subscribeToNotes] does nothing -- see [_restoreView].
  bool _restored = false;

  /// Puts the list back in the order, direction and column count this device
  /// was last left in, before it asks for a note.
  ///
  /// The query carries its `ORDER BY`, so subscribing first and correcting
  /// afterwards would show one frame of an order nobody chose. Nothing is
  /// lost by waiting: the notes stream's own first emission was never
  /// synchronous either, so this adds a key-value read to a path that already
  /// had a gap in it.
  ///
  /// Read once and not watched. This cubit is the only writer of the three,
  /// so a stream here would be a second source of truth racing the emits it
  /// already makes.
  Future<void> _restoreView() async {
    final preferences = await _preferences.notesListPreferences();
    // A widget test that pumps and pops inside a frame lands here on a
    // disposed cubit, and emitting then throws.
    if (isClosed) return;
    _restored = true;
    emit(
      state.copyWith(
        sortOrder: preferences.sortOrder,
        sortDirection: preferences.sortDirection,
        columnCount: preferences.columnCount,
      ),
    );
    _subscribeToNotes();
  }

  void _subscribeToNotes() {
    if (!_restored) return;
    unawaited(_notesSubscription?.cancel());
    _notesSubscription = _noteService
        .watchNotes(
          archived: state.view == NotesView.archived,
          order: state.sortOrder,
          direction: state.sortDirection,
        )
        .listen((notes) {
          _notes = notes;
          _emitVisibleNotes();
        });
  }

  /// Drops back to all notes when the label being shown stopped being one --
  /// trashed, purged or merged away on this or another device. Staying put
  /// would leave the user on an empty list with a stale title.
  void _onLabels(LabelIndex index) {
    _labelIndex = index;
    final labelId = state.labelFilterId;
    if (state.view == NotesView.label &&
        labelId != null &&
        index.nameOf(labelId) == null) {
      showActiveNotes();
      return;
    }
    _emitVisibleNotes();
  }

  /// The conflicts still open in the account.
  ///
  /// Watched beside the notes rather than derived from them: both sides of a
  /// conflict have to be markable, and the note a copy forked off may sit in
  /// a view this list is not showing.
  void _onCopyMarks(Map<String, NoteCopyMark> marks) =>
      emit(state.copyWith(copyMarks: marks));

  void _emitVisibleNotes() {
    final labelId = state.view == NotesView.label ? state.labelFilterId : null;
    final visible = labelId == null
        ? _notes
        : _notes
              .where(
                (item) => _labelIndex.carriesLabel(item.note.labelIds, labelId),
              )
              .toList(growable: false);
    emit(
      state.copyWith(
        notes: visible,
        labelIndex: _labelIndex,
        selectedNoteIds: _stillVisible(visible),
      ),
    );
  }

  /// The selection with everything that has left the list dropped.
  ///
  /// A note trashed, archived or filtered away on this device or another one
  /// is not something the next press may act on, and the count must not read
  /// higher than what is on screen. Pruning to empty leaves multi-select,
  /// which is the same rule as deselecting the last note by hand -- and it is
  /// what ends the mode after an archive or a delete, since those take every
  /// selected note out of the view they were selected in.
  Set<String> _stillVisible(List<NoteListItem> visible) {
    if (state.selectedNoteIds.isEmpty) return const {};
    final ids = {for (final item in visible) item.note.id};
    return {
      for (final id in state.selectedNoteIds)
        if (ids.contains(id)) id,
    };
  }

  /// Switches the visible slice, clearing the list first so the previous
  /// view's notes do not linger for the frame before the query re-runs.
  void _switchTo(NotesView view, {String? labelId}) {
    if (state.view == view && state.labelFilterId == labelId) return;
    _notes = const [];
    emit(
      state.copyWith(
        view: view,
        labelFilterId: labelId,
        labelIndex: _labelIndex,
        notes: const [],
        // The archive and the main list are different sets of notes, and a
        // selection carried across is a selection of notes nobody can see.
        selectedNoteIds: const {},
      ),
    );
    _subscribeToNotes();
  }

  void showActiveNotes() => _switchTo(NotesView.active);

  void showArchivedNotes() => _switchTo(NotesView.archived);

  void showLabel(String labelId) =>
      _switchTo(NotesView.label, labelId: labelId);

  /// Adds a note to the selection, or takes it out.
  ///
  /// The one way in and the one way out: a long press and a tap while
  /// selecting both land here, so entering multi-select and adding the
  /// second note are the same operation.
  void toggleSelected(String noteId) {
    final selected = {...state.selectedNoteIds};
    if (!selected.remove(noteId)) selected.add(noteId);
    emit(state.copyWith(selectedNoteIds: selected));
  }

  /// Leaves multi-select, which is what close and the back gesture do.
  void clearSelection() {
    if (state.selectedNoteIds.isEmpty) return;
    emit(state.copyWith(selectedNoteIds: const {}));
  }

  /// Pins every note named, or unpins them all.
  ///
  /// The selection survives it: the notes are still in the list, under the
  /// pinned header, and the bar's control has become its opposite. What ends
  /// multi-select is the notes leaving the view, which pinning does not do.
  Future<void> setPinned(List<String> noteIds, {required bool pinned}) =>
      _act(() => _noteService.setPinned(noteIds, pinned: pinned));

  /// Archives every note named, or takes them back out of the archive.
  ///
  /// Both directions through one method, because the bar's entry is one
  /// control reading the view it is in -- and because the undo beside
  /// "archived" is this call with the value flipped.
  Future<void> setArchived(List<String> noteIds, {required bool archived}) =>
      _act(() => _noteService.setArchived(noteIds, archived: archived));

  /// Gives every note named the same colour, or clears them all.
  Future<void> setColour(List<String> noteIds, String? colour) =>
      _act(() => _noteService.setColourOfAll(noteIds, colour));

  /// How many live notes outside [noteIds] hold their past under one of
  /// them, which is what the question before a batch trash has to say
  /// (`doc/adr/0027-fork-detection-and-resolution.md` §4).
  ///
  /// A read, so it does not go through [_act]: nothing was written and the
  /// sync count cannot have moved.
  Future<int> countHistoryDependentsOf(List<String> noteIds) =>
      _noteService.countHistoryDependentsOf(noteIds);

  /// Moves every note named to the trash.
  Future<void> trashNotes(List<String> noteIds) =>
      _act(() => _noteService.trashAll(noteIds));

  /// Takes every note named back out of the trash, which is the undo beside
  /// "moved to trash".
  Future<void> restoreNotes(List<String> noteIds) =>
      _act(() => _noteService.restoreAll(noteIds));

  /// One write, and a fresh reading of what sync is owed afterwards.
  ///
  /// The count on the header is a function of the queue, and a batch adds a
  /// row per note to it. Reading it here is the same courtesy the screen
  /// already does on the way back from the editor.
  Future<void> _act(Future<void> Function() write) async {
    await write();
    await refreshStatus();
  }

  /// Draws the list in [columns], and remembers it on this device.
  ///
  /// Unlike the order this is not query state: the count is an argument to
  /// the layout (`doc/adr/0031-the-notes-list-computes-its-own-layout.md`),
  /// so the emit is the whole of the change and the write only has to
  /// outlive the launch.
  Future<void> setColumnCount(int columns) async {
    if (state.columnCount == columns) return;
    emit(state.copyWith(columnCount: columns));
    await _preferences.setNotesListColumnCount(columns);
  }

  /// Puts the list in [order], running [direction].
  ///
  /// Both, because a drift stream carries its `ORDER BY`: a direction is a
  /// different query and not a list to be reversed in memory, exactly as an
  /// order is. Which is also why the guard needs both -- re-subscribing on a
  /// re-pick of what is already showing would drop the stream and rebuild
  /// the list for nothing.
  /// Both are remembered on this device, so the next launch opens on them.
  /// The write is last: the list has already changed by the time it lands,
  /// and nothing on screen waits for it.
  Future<void> setSortOrder(
    NoteSortOrder order,
    NoteSortDirection direction,
  ) async {
    if (state.sortOrder == order && state.sortDirection == direction) return;
    emit(state.copyWith(sortOrder: order, sortDirection: direction));
    _subscribeToNotes();
    await _preferences.setNotesListOrder(order, direction);
  }

  /// Puts the note at [rank], which is where a drop left it.
  ///
  /// One write for one note: the rank was computed to sort between the
  /// notes it landed between, so nothing around it moves
  /// (`doc/adr/0015-ordering-via-rank-strings.md`). Through [_act] like
  /// every other write here, so the badge is re-read.
  Future<void> moveNote(String noteId, String rank) =>
      _act(() => _noteService.setRank(noteId, rank));

  /// Copies this device made without asking, as they are created.
  ///
  /// Passed through rather than folded into the state: it is an event, and a
  /// state field would have to be cleared again by whoever showed it
  /// (`doc/adr/0027-fork-detection-and-resolution.md`).
  Stream<NoteCopyNotice> get copyNotices => _noteService.copyNotices;

  /// Notes thrown away for never having been written in, as they go.
  ///
  /// Passed through for the reason [copyNotices] is, and heard here rather
  /// than in the editor: the editor is gone by the time its note is settled,
  /// and this screen is the one the user is looking at when it happens.
  Stream<String> get discardedNotes => _noteService.discardedNotes;

  Future<Note> createNote() => _noteService.createNote();

  /// Asks for a flush and re-reads the status either way.
  ///
  /// It goes through [SyncModule] rather than the engine so it cannot start
  /// a second flush alongside the periodic one, and so an unreachable
  /// server stays the expected state it is rather than an exception here.
  Future<void> syncNow() async {
    await _syncModule.syncNow();
    await refreshStatus();
  }

  /// Tells sync to re-read what is outstanding, after an edit this screen
  /// made or one it came back from.
  ///
  /// Delegated rather than copied into the state: what is outstanding is one
  /// value that `SyncModule` publishes, and a second copy of the count in
  /// here is exactly what drifted from the account screen's before.
  Future<void> refreshStatus() => _syncModule.refreshStatus();

  @override
  Future<void> close() {
    unawaited(_notesSubscription?.cancel());
    unawaited(_labelsSubscription?.cancel());
    unawaited(_copyMarksSubscription?.cancel());
    return super.close();
  }
}
