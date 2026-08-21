import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/note_copy_mark.dart';
import '../../domain/note_service.dart';
import 'conflict_review_state.dart';

/// One conflict, and the three ways out of it.
///
/// **The marks stream drives everything.** Whether there is still something
/// to review is derived from the two notes rather than stored beside them
/// (`notes/data/note_repository.dart`), so every outcome ends the same way:
/// the mark for this copy stops arriving, the state goes to
/// [ConflictReviewStatus.gone], and the screen takes itself off. That holds
/// whether the resolution happened here or on another device — both sides are
/// ordinary synced notes.
///
/// The two notes are read rather than watched. What can change underneath
/// this screen is whether the conflict is still open, and that is the stream;
/// re-reading on each of its emissions is what keeps the pair in step with it
/// without a second subscription that could disagree.
class ConflictReviewCubit extends Cubit<ConflictReviewState> {
  ConflictReviewCubit({required NoteService noteService, required this.copyId})
    : _notes = noteService,
      super(ConflictReviewState.loading) {
    _marks = _notes.watchCopyMarks().listen(_onMarks);
  }

  final NoteService _notes;

  /// The copy under review. The pair is addressed by it and never by the
  /// original: an original may have more than one copy against it, and each
  /// is its own conflict.
  final String copyId;

  late final StreamSubscription<Map<String, NoteCopyMark>> _marks;

  Future<void> _onMarks(Map<String, NoteCopyMark> marks) async {
    final mark = marks[copyId];
    if (mark == null) {
      emit(const ConflictReviewState(status: ConflictReviewStatus.gone));
      return;
    }
    final mine = await _notes.listItem(copyId);
    final originalId = mark.originalId;
    final theirs = originalId == null
        ? null
        : await _notes.listItem(originalId);
    // The stream can outrun a read: two emissions land, the first's reads
    // finish last, and a state built from them would put a resolved conflict
    // back on screen.
    if (isClosed) return;
    if (mine == null || (originalId != null && theirs == null)) {
      emit(const ConflictReviewState(status: ConflictReviewStatus.gone));
      return;
    }
    emit(
      ConflictReviewState(
        status: theirs == null
            ? ConflictReviewStatus.dangling
            : ConflictReviewStatus.comparing,
        mark: mark,
        mine: mine,
        theirs: theirs,
      ),
    );
  }

  /// Keeps both notes and stops marking either of them.
  Future<void> keepBoth() => _notes.keepBothOf(copyId);

  /// Keeps the note the copy forked off, and trashes the copy.
  Future<void> keepTheirs() => _notes.keepTheirsOf(copyId);

  /// Puts the copy's content on the note it forked off, and trashes the copy.
  ///
  /// Does nothing while there is nothing to keep it onto, which is what
  /// [ConflictReviewStatus.dangling] means. The button is not offered there
  /// either; this is the same reading made twice, because the state can
  /// change between the build and the tap.
  Future<void> keepMine() async {
    final originalId = state.mark?.originalId;
    if (originalId == null) return;
    await _notes.keepMineOf(copyId, originalId: originalId);
  }

  /// Takes the marking off a copy there is nothing left to compare, which is
  /// the whole of what "Got it" does.
  Future<void> acknowledge() => _notes.keepBothOf(copyId);

  @override
  Future<void> close() {
    unawaited(_marks.cancel());
    return super.close();
  }
}
